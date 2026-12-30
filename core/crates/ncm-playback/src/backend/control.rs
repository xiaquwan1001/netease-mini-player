//! 仅在 ncm-audio 上执行协调器动作。设备/队列是执行器，不能反推用户意图。
use super::*;

pub(super) struct Control<S, F> {
    pub(super) player: RodioPlayer,
    pub(super) output: Output<S>,
    pub(super) coordinator: OutputCoordinator,
    pub(super) state: Arc<Mutex<PlayerState>>,
    mailbox: Arc<OutputMailbox>,
    open: F,
}

impl<S, F: FnMut(Signal, RetainedQueue) -> Result<S, String>> Control<S, F> {
    pub(super) fn new(
        state: Arc<Mutex<PlayerState>>,
        mailbox: Arc<OutputMailbox>,
        open: F,
    ) -> Self {
        let (player, output) = Output::new();
        Self {
            player,
            output,
            coordinator: OutputCoordinator::default(),
            state,
            mailbox,
            open,
        }
    }

    pub(super) fn retire(&mut self) {
        let generation = self.coordinator.generation();
        self.coordinator.user_stop();
        if let Some(connected) = self.mailbox.publish(RequestGeneration::default()) {
            self.coordinator.handle(if connected {
                OutputEvent::RouteConnected { generation }
            } else {
                OutputEvent::RouteDisconnected { generation }
            });
        }
    }

    pub(super) fn stop(&mut self) {
        self.retire();
        self.output.disconnect();
        (self.player, self.output) = Output::new();
        mark_playback_unavailable(&self.state);
    }

    pub(super) fn begin(&mut self) -> RequestGeneration {
        // 新代次先原子接管投递，再拆旧设备；不能在耗时的 drop 期间发布 0 吞掉拔出。
        let generation = self.coordinator.begin_play_request();
        match self.mailbox.publish(generation) {
            Some(false) => {
                self.coordinator
                    .handle(OutputEvent::RouteDisconnected { generation });
            }
            Some(true) => {
                self.coordinator
                    .handle(OutputEvent::RouteConnected { generation });
            }
            None => {}
        }
        self.output.disconnect();
        (self.player, self.output) = Output::new();
        mark_playback_unavailable(&self.state);
        generation
    }

    fn connect(&mut self) -> Result<(), String> {
        self.output
            .connect(self.coordinator.generation(), &self.mailbox, &mut self.open)
    }

    /// 首块就绪之后才允许打开设备。在建流期间到达的系统事件必须先于起播回执。
    pub(super) fn prepare(&mut self) -> Result<(), String> {
        self.poll();
        if self.coordinator.is_playing() {
            self.connect()?;
            self.poll();
            if self.coordinator.is_playing() && !self.output.connected() {
                return Err("audio output invalidated during startup".into());
            }
        }
        Ok(())
    }

    pub(super) fn can_seek(&self) -> bool {
        // Apple 换源不等设备；中断、用户暂停、等首块期间还没开过设备也可以兑现待跳。
        self.output.connected() || (POSITION_OFF_STREAM && self.coordinator.is_active())
    }

    pub(super) fn failed(&mut self, detail: String) {
        let action = self.coordinator.handle(OutputEvent::OutputFailed {
            generation: self.coordinator.generation(),
            detail,
        });
        self.apply(action);
    }

    fn pause(&self) {
        self.player.pause();
        self.state.lock().unwrap_or_else(|e| e.into_inner()).playing = false;
    }

    pub(super) fn user_pause(&mut self) {
        self.coordinator.user_pause();
        self.pause();
    }

    pub(super) fn user_resume(&mut self) -> bool {
        let action = self.coordinator.user_resume();
        let resume = action == OutputAction::Resume;
        self.apply(action);
        resume
    }

    fn apply(&mut self, action: OutputAction) {
        match action {
            OutputAction::Pause => self.pause(),
            OutputAction::Resume if !self.player.empty() => {
                if let Err(e) = self.connect() {
                    self.failed(e);
                    return;
                }
                self.state
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .output_error = None;
                self.player.play();
            }
            OutputAction::MarkUnavailable { detail } => {
                self.player.pause();
                self.output.disconnect();
                device::failed(&self.state, detail);
            }
            OutputAction::RebuildOutput(id) => {
                self.pause();
                self.output.disconnect();
                // 原队列的渐进解码器、预读、相对位置和待跳全部保留。不为等首块开设备。
                let result = if self.player.empty() {
                    Ok(())
                } else {
                    self.connect()
                };
                // 重建期间发生的中断/拔出要先撤销恢复意图。当前重建已覆盖同批次
                // 的宿主 Reset；新流自己报错则由下一次 poll 处理，不能当旧信号丢掉。
                for event in self.mailbox.take() {
                    if !matches!(event, OutputEvent::MediaServicesReset { .. }) {
                        self.dispatch(event);
                    }
                }
                let outcome = self.coordinator.rebuild_output_result(id, result);
                self.apply(outcome);
            }
            // 完成换源由掌握当前源、待跳和位置基准的 P-10 分支执行。
            OutputAction::Ignored | OutputAction::Resume | OutputAction::ApplyDeferredUpgrade => {}
        }
    }

    fn dispatch(&mut self, event: OutputEvent) {
        match event {
            OutputEvent::RouteDisconnected { .. } => {
                self.output.disconnect();
                if self.coordinator.is_active() {
                    device::failed(&self.state, "audio route disconnected".into());
                }
            }
            // CPAL iOS 自行停止 RemoteIO；ShouldResume 被拒或 setActive 失败时它不会
            // 恢复。丢弃该流，下一次允许 Resume 必须重新激活会话并检查建流结果。
            OutputEvent::InterruptionBegan { .. } if cfg!(any(target_os = "ios", test)) => {
                self.output.disconnect();
            }
            _ => {}
        }
        let action = self.coordinator.handle(event);
        self.apply(action);
    }

    // 同批次先处理暂停、拔出和失败，最后至多重建一次。旧 sink 的通知不跨越重建。
    pub(super) fn poll(&mut self) {
        let generation = self.coordinator.generation();
        let cpal = self.output.event(generation);
        if cpal.is_none() && !self.mailbox.pending() {
            return;
        }
        self.output.mute();
        let mut reset = false;
        let mut resumed = false;
        for event in cpal.into_iter().chain(self.mailbox.take()) {
            if matches!(event, OutputEvent::MediaServicesReset { .. }) {
                reset = true;
            } else {
                let connected = self.output.connected();
                self.dispatch(event);
                // 这一批的中断结束已经重开过流时，不为同一个重置再打开一次。
                resumed |= !connected && self.output.connected();
            }
        }
        if reset && !resumed && self.output.connected() {
            // 在暂停/中断中失效也要丢弃旧设备，但等允许恢复时才重新打开。
            self.output.disconnect();
            let action = self
                .coordinator
                .handle(OutputEvent::MediaServicesReset { generation });
            self.apply(action);
        }
    }

    pub(super) fn unmute_if_playing(&self) {
        if self.coordinator.is_playing() && !self.player.is_paused() {
            self.output.unmute();
        }
    }
}
