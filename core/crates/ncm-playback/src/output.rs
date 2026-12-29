//! 输出事件与播放请求代次(ADR A1 第 3 条): 纯可测逻辑 + 假输出.
//!
//! 平台适配器(Swift/CPAL 回调, A1c 接线)只把系统事件交进来, 由这里按**请求代次**
//! 决定要不要暂停/恢复、是否忽略过期回调、失败如何落到显式非播放态。本模块不碰
//! 音频设备、线程、FFI, 因此无设备即可离线测试。
//!
//! 语义约定:
//! - 每次**新的播放请求**(切歌/重播)推进一代, 旧代次的回调(中断结束、输出失败、
//!   旧下载完成等)一律 `Ignored`, 不得影响新曲。
//! - 中断开始/结束重复投递只生效一次(去重), 系统禁止恢复时不恢复。
//! - 用户暂停、拔耳机之后都不自动续播; 拔耳机绝不自动切扬声器续播。
//! - 失败必须返回显式非播放态(`MarkUnavailable`), 不能留下假播放。
//! - 旧下载完成不会改变播放意图(不自动续播); 只有当前代次且仍在播放时才交给换源/待跳。

/// 播放请求代次. `0` = 尚无请求; 每次新播放请求 +1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default)]
pub struct RequestGeneration(u64);

impl RequestGeneration {
    /// 代次数值(便于日志/状态投影)
    pub fn value(self) -> u64 {
        self.0
    }

    fn next(self) -> Self {
        Self(self.0.saturating_add(1))
    }
}

/// 每次重建的唯一回执。同一首歌也可能经历多次重建，不能只比较曲目代次。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RebuildId {
    generation: RequestGeneration,
    sequence: u64,
}

/// 系统/输出侧投递的事件, 必须携带发起时的请求代次.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OutputEvent {
    /// 系统中断开始(来电/系统告警等)
    InterruptionBegan { generation: RequestGeneration },
    /// 系统中断结束; `allow_resume` = 系统是否允许恢复
    InterruptionEnded {
        generation: RequestGeneration,
        allow_resume: bool,
    },
    /// 输出路由断开(拔耳机/蓝牙断开): 只暂停, 不自动切扬声器续播
    RouteDisconnected { generation: RequestGeneration },
    /// 路由重新接上: 清除路由丢失标记, 但**不**自动恢复播放
    RouteConnected { generation: RequestGeneration },
    /// 输出设备/会话失败
    OutputFailed {
        generation: RequestGeneration,
        detail: String,
    },
    /// 系统媒体服务重置/睡眠唤醒: 需由控制线程重建输出
    MediaServicesReset { generation: RequestGeneration },
    /// 下载完成(渐进源可换源/应用待跳)
    DownloadCompleted { generation: RequestGeneration },
}

/// 协调器产出的动作. 实际播放器/假输出据此执行.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OutputAction {
    /// 过期代次、重复事件或当前不适用: 不产生任何播放变化
    Ignored,
    /// 暂停输出
    Pause,
    /// 恢复输出
    Resume,
    /// 重建输出(设备变化/媒体服务重置); 失败须走 `MarkUnavailable`
    RebuildOutput(RebuildId),
    /// 用完整下载源换源(保持当前播放/暂停意图, 不改变播放意图)
    ApplyDeferredUpgrade,
    /// 显式非播放态(输出不可用/失败), 可由上层展示重试
    MarkUnavailable { detail: String },
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
enum Intent {
    #[default]
    Inactive,
    Playing,
    UserPaused,
    Paused,
    ResumeOnEnd,
    ResumeOnRebuild,
}

/// 只维护意图和输出状态。回调必须携带发起时的代次，不能在投递时重新读取。
#[derive(Debug, Clone, Default)]
pub struct OutputCoordinator {
    generation: RequestGeneration,
    intent: Intent,
    interrupted: bool,
    route_lost: bool,
    rebuild_sequence: u64,
    pending_rebuild: Option<RebuildId>,
}

impl OutputCoordinator {
    pub fn generation(&self) -> RequestGeneration {
        self.generation
    }

    pub fn is_playing(&self) -> bool {
        self.intent == Intent::Playing
    }

    pub fn is_interrupted(&self) -> bool {
        self.interrupted
    }

    pub fn is_active(&self) -> bool {
        self.intent != Intent::Inactive
    }

    /// 显式切歌/重播使旧回调失效；换歌不能假定已重新接上耳机。
    pub fn begin_play_request(&mut self) -> RequestGeneration {
        self.user_stop();
        self.generation = self.generation.next();
        self.intent = if self.route_lost {
            Intent::Paused
        } else {
            Intent::Playing
        };
        self.generation
    }

    pub fn user_pause(&mut self) {
        if self.is_active() {
            self.intent = Intent::UserPaused;
        }
    }

    pub fn user_resume(&mut self) -> OutputAction {
        if !self.is_active()
            || self.is_playing()
            || self.interrupted
            || self.route_lost
            || self.pending_rebuild.is_some()
        {
            return OutputAction::Ignored;
        }
        self.intent = Intent::Playing;
        OutputAction::Resume
    }

    pub fn user_stop(&mut self) {
        self.intent = Intent::Inactive;
        self.interrupted = false;
        self.pending_rebuild = None;
    }

    pub fn handle(&mut self, event: OutputEvent) -> OutputAction {
        use OutputEvent::*;
        let generation = match &event {
            InterruptionBegan { generation }
            | InterruptionEnded { generation, .. }
            | RouteDisconnected { generation }
            | RouteConnected { generation }
            | OutputFailed { generation, .. }
            | MediaServicesReset { generation }
            | DownloadCompleted { generation } => *generation,
        };
        if generation != self.generation {
            return OutputAction::Ignored;
        }
        match event {
            RouteDisconnected { .. } => {
                self.route_lost = true;
                let was_playing = self.is_playing();
                if self.is_active() && self.intent != Intent::UserPaused {
                    self.intent = Intent::Paused;
                }
                if was_playing {
                    return OutputAction::Pause;
                }
            }
            RouteConnected { .. } => self.route_lost = false,
            _ if !self.is_active() => {}
            InterruptionBegan { .. } if !self.interrupted => {
                self.interrupted = true;
                if self.is_playing() {
                    self.intent = Intent::ResumeOnEnd;
                    return OutputAction::Pause;
                }
                // 重建时没有在播放，不能因两个回调的先后顺序而自动恢复。
                if self.intent == Intent::ResumeOnRebuild {
                    self.intent = Intent::Paused;
                }
            }
            InterruptionEnded { allow_resume, .. } if self.interrupted => {
                self.interrupted = false;
                if self.intent == Intent::ResumeOnEnd {
                    self.intent = Intent::Paused;
                    if allow_resume {
                        return self.user_resume();
                    }
                }
            }
            OutputFailed { detail, .. } => {
                self.user_stop();
                return OutputAction::MarkUnavailable { detail };
            }
            MediaServicesReset { .. } if self.is_playing() => {
                self.rebuild_sequence += 1;
                let id = RebuildId {
                    generation,
                    sequence: self.rebuild_sequence,
                };
                self.pending_rebuild = Some(id);
                self.intent = Intent::ResumeOnRebuild;
                return OutputAction::RebuildOutput(id);
            }
            DownloadCompleted { .. } if self.is_playing() => {
                return OutputAction::ApplyDeferredUpgrade
            }
            _ => {}
        }
        OutputAction::Ignored
    }

    /// 只消费一次当前重建的回执。用户暂停、拔出或中断均会撤销恢复意图。
    pub fn rebuild_output_result(
        &mut self,
        id: RebuildId,
        result: Result<(), String>,
    ) -> OutputAction {
        if self.pending_rebuild != Some(id) {
            return OutputAction::Ignored;
        }
        self.pending_rebuild = None;
        if let Err(detail) = result {
            return self.handle(OutputEvent::OutputFailed {
                generation: id.generation,
                detail,
            });
        }
        if self.intent == Intent::ResumeOnRebuild {
            return self.user_resume();
        }
        OutputAction::Ignored
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 假输出: 离线测试用的动作记录器, 取代真实音频硬件.
    ///
    /// 它只记录协调器发出的动作与假播放态, 不做任何 I/O.
    #[derive(Debug, Default, Clone)]
    struct FakeOutput {
        coordinator: OutputCoordinator,
        actions: Vec<OutputAction>,
        playing: bool,
    }

    impl FakeOutput {
        fn new() -> Self {
            Self::default()
        }

        /// 新播放请求: 推进代次并记一次模拟起播
        fn start_play_request(&mut self) -> RequestGeneration {
            let gen = self.coordinator.begin_play_request();
            self.playing = self.coordinator.is_playing();
            gen
        }

        /// 投递事件并执行动作(只记录)
        fn dispatch(&mut self, event: OutputEvent) -> OutputAction {
            let action = self.coordinator.handle(event);
            self.record(action.clone());
            action
        }

        fn user_pause(&mut self) {
            self.coordinator.user_pause();
            self.playing = false;
        }

        fn user_resume(&mut self) -> OutputAction {
            let action = self.coordinator.user_resume();
            self.record(action.clone());
            action
        }

        fn user_stop(&mut self) {
            self.coordinator.user_stop();
            self.playing = false;
        }

        fn reset(&mut self, generation: RequestGeneration) -> RebuildId {
            let OutputAction::RebuildOutput(id) =
                self.dispatch(OutputEvent::MediaServicesReset { generation })
            else {
                panic!("expected rebuild")
            };
            assert!(!self.is_playing());
            id
        }

        fn rebuild_result(&mut self, id: RebuildId, result: Result<(), String>) -> OutputAction {
            let action = self.coordinator.rebuild_output_result(id, result);
            self.record(action.clone());
            action
        }

        fn is_playing(&self) -> bool {
            self.playing
        }

        fn is_interrupted(&self) -> bool {
            self.coordinator.is_interrupted()
        }

        fn is_active(&self) -> bool {
            self.coordinator.is_active()
        }

        fn actions(&self) -> &[OutputAction] {
            &self.actions
        }

        fn record(&mut self, action: OutputAction) {
            match &action {
                OutputAction::Pause
                | OutputAction::MarkUnavailable { .. }
                | OutputAction::RebuildOutput(_) => self.playing = false,
                OutputAction::Resume => self.playing = true,
                OutputAction::Ignored | OutputAction::ApplyDeferredUpgrade => {}
            }
            self.actions.push(action);
            assert_eq!(self.playing, self.coordinator.is_playing());
        }
    }

    fn started() -> (FakeOutput, RequestGeneration) {
        let mut out = FakeOutput::new();
        let gen = out.start_play_request();
        (out, gen)
    }

    #[test]
    fn interruption_pauses_once_and_dedups_repeated_notifications() {
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Pause
        );
        assert!(!out.is_playing());

        // CPAL 与原生通知双投递: 第二次不得再产生动作
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Ignored
        );
        assert_eq!(out.actions(), &[OutputAction::Pause, OutputAction::Ignored]);

        // 系统允许恢复且同一代次: 恢复一次
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Resume
        );
        assert!(out.is_playing());

        // 重复的结束回调去重
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Ignored
        );
        assert!(out.is_playing());
    }

    #[test]
    fn system_deny_resume_keeps_paused() {
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Pause
        );
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: false
            }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());
        assert!(!out.is_interrupted());
    }

    #[test]
    fn user_pause_during_or_before_interruption_never_auto_resumes() {
        // 中断期间用户暂停: 结束后即使系统允许也不恢复
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Pause
        );
        out.user_pause();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());

        // 用户先暂停, 再中断开始: 中断开始也不得改变暂停态, 结束不恢复
        let (mut out, gen) = started();
        out.user_pause();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Ignored
        );
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());
    }

    #[test]
    fn stale_interruption_events_after_track_switch_are_ignored() {
        let (mut out, old) = started();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: old }),
            OutputAction::Pause
        );

        // 切歌: 新代次开始播放
        let new = out.start_play_request();
        assert_ne!(old, new);
        assert_eq!(new, RequestGeneration::default().next().next());
        assert!(out.is_playing());

        // 旧代次的中断结束/失败/下载完成都不能影响新曲
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: old,
                allow_resume: true
            }),
            OutputAction::Ignored
        );
        assert_eq!(
            out.dispatch(OutputEvent::OutputFailed {
                generation: old,
                detail: "old".into()
            }),
            OutputAction::Ignored
        );
        assert_eq!(
            out.dispatch(OutputEvent::DownloadCompleted { generation: old }),
            OutputAction::Ignored
        );
        assert!(out.is_playing() && out.is_active());
    }

    #[test]
    fn unplugging_headphones_pauses_without_auto_resume_to_speaker() {
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::RouteDisconnected { generation: gen }),
            OutputAction::Pause
        );
        assert!(!out.is_playing());

        // 重复拔耳机通知去重
        assert_eq!(
            out.dispatch(OutputEvent::RouteDisconnected { generation: gen }),
            OutputAction::Ignored
        );

        // 路由恢复也不自动续播
        assert_eq!(
            out.dispatch(OutputEvent::RouteConnected { generation: gen }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());

        // 路由丢失期间迟到的中断结束也不得续播
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Pause
        );
        assert_eq!(
            out.dispatch(OutputEvent::RouteDisconnected { generation: gen }),
            OutputAction::Ignored
        );
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());
    }

    #[test]
    fn old_download_completion_never_resumes_or_pollutes_new_track() {
        let (mut out, old) = started();
        out.user_pause();
        // 暂停期间当前代次下载完成: 不自动续播
        assert_eq!(
            out.dispatch(OutputEvent::DownloadCompleted { generation: old }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());

        // 新曲播放中, 旧曲下载完成(旧代次)被忽略
        let new = out.start_play_request();
        assert_eq!(
            out.dispatch(OutputEvent::DownloadCompleted { generation: old }),
            OutputAction::Ignored
        );
        assert!(out.is_playing());
        // 当前代次下载完成才允许应用换源
        assert_eq!(
            out.dispatch(OutputEvent::DownloadCompleted { generation: new }),
            OutputAction::ApplyDeferredUpgrade
        );
    }

    #[test]
    fn output_failure_sets_explicit_non_playing_state_and_stale_failure_is_ignored() {
        let (mut out, gen) = started();
        assert_eq!(
            out.dispatch(OutputEvent::OutputFailed {
                generation: gen,
                detail: "device lost".into()
            }),
            OutputAction::MarkUnavailable {
                detail: "device lost".into()
            }
        );
        assert!(!out.is_playing());
        assert!(!out.is_active());
        assert!(!out.is_interrupted());

        // 之后的中断结束/下载完成都不能把失败曲目拉回播放
        assert_eq!(
            out.dispatch(OutputEvent::DownloadCompleted { generation: gen }),
            OutputAction::Ignored
        );
        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());
    }

    #[test]
    fn media_services_reset_rebuilds_and_failure_stays_unavailable() {
        let (mut out, gen) = started();
        let id = out.reset(gen);
        assert_eq!(out.user_resume(), OutputAction::Ignored);
        assert_eq!(
            out.rebuild_result(id, Err("reopen failed".into())),
            OutputAction::MarkUnavailable {
                detail: "reopen failed".into()
            }
        );
        assert!(!out.is_playing() && !out.is_active());
        let gen = out.start_play_request();
        let id = out.reset(gen);
        assert_eq!(out.rebuild_result(id, Ok(())), OutputAction::Resume);
        assert!(out.is_playing());
    }

    #[test]
    fn stale_rebuild_cannot_stop_new_track_or_resume_after_stop_or_pause() {
        let (mut out, old) = started();
        let stale = out.reset(old);
        let new = out.start_play_request();
        assert_eq!(
            out.rebuild_result(stale, Err("old".into())),
            OutputAction::Ignored
        );
        assert!(out.is_playing());
        let first = out.reset(new);
        out.user_pause();
        assert_eq!(out.rebuild_result(first, Ok(())), OutputAction::Ignored);
        assert!(!out.is_playing());
        assert_eq!(out.user_resume(), OutputAction::Resume);
        let second = out.reset(new);
        assert_eq!(out.rebuild_result(first, Ok(())), OutputAction::Ignored);
        assert!(!out.is_playing());
        out.user_stop();
        assert_eq!(out.rebuild_result(second, Ok(())), OutputAction::Ignored);
        assert_eq!(
            out.dispatch(OutputEvent::OutputFailed {
                generation: new,
                detail: "late".into()
            }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing() && !out.is_active());
    }

    #[test]
    fn unplug_during_rebuild_survives_track_change_and_reconnect() {
        let (mut out, generation) = started();
        let id = out.reset(generation);
        out.dispatch(OutputEvent::RouteDisconnected { generation });
        assert_eq!(out.rebuild_result(id, Ok(())), OutputAction::Ignored);
        let generation = out.start_play_request();
        assert!(!out.is_playing());
        assert_eq!(
            out.dispatch(OutputEvent::RouteConnected { generation }),
            OutputAction::Ignored
        );
        assert!(!out.is_playing());
        assert_eq!(out.user_resume(), OutputAction::Resume);
    }

    #[test]
    fn user_resume_is_blocked_while_interrupted_or_route_lost() {
        let (mut out, gen) = started();
        out.user_pause();
        assert_eq!(out.user_resume(), OutputAction::Resume);
        assert!(out.is_playing());

        assert_eq!(
            out.dispatch(OutputEvent::InterruptionBegan { generation: gen }),
            OutputAction::Pause
        );
        assert_eq!(out.user_resume(), OutputAction::Ignored);
        assert!(!out.is_playing());

        assert_eq!(
            out.dispatch(OutputEvent::InterruptionEnded {
                generation: gen,
                allow_resume: true
            }),
            OutputAction::Resume
        );
        assert_eq!(
            out.dispatch(OutputEvent::RouteDisconnected { generation: gen }),
            OutputAction::Pause
        );
        assert_eq!(out.user_resume(), OutputAction::Ignored);
        assert!(!out.is_playing());
    }
}
