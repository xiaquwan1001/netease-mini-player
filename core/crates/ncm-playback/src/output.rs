//! 输出事件与播放请求代次(ADR A1 第 3 条): 生产控制线程与无设备测试共用。
//!
//! 平台适配器(Swift/CPAL 回调)只把系统事件交进来, 由这里按**请求代次**
//! 决定要不要暂停/恢复、是否忽略过期回调、失败如何落到显式非播放态。本模块不碰
//! 音频设备、线程、FFI, 因此无设备即可离线测试。
//!
//! 语义约定:
//! - 每次**新的播放请求**(切歌/重播)推进一代, 旧代次的回调(中断结束、输出失败、
//!   旧下载完成等)一律 `Ignored`, 不得影响新曲。
//! - 中断开始/结束重复投递只生效一次(去重), 系统禁止恢复时不恢复。
//! - 用户暂停、拔耳机之后都不自动续播; 拔耳机绝不自动切扬声器续播。
//! - 失败必须返回显式非播放态(`MarkUnavailable`), 不能留下假播放。
//! - 旧下载完成不会改变播放意图(不自动续播); 当前代次的待跳可以在暂停中换源。

use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};

/// S3a 宿主通知。中断结束须使用开始时捕获的代次，不能重新查询当前曲目。
#[derive(Debug, Clone, Copy)]
pub enum HostOutputEvent {
    /// 前台限定：进入后台即撤销恢复意图；回前台只能由用户手动继续。
    Backgrounded,
    InterruptionBegan,
    InterruptionEnded {
        allow_resume: bool,
    },
    RouteDisconnected,
    RouteConnected,
    MediaServicesReset,
    OutputFailed,
}

// 高位是代次，低位合并尚未消费的通知；换代与清空必须是同一个原子操作。
// 不能在回调中分配、等命令线程或获取 PlayerState 锁。拔出即使随后接回也必须先暂停；
// 同批重复结束取更严格的许可，最后一次是开始则不能因先前的结束而恢复。
const BEGAN: u64 = 1;
const ENDED: u64 = 2;
const DENIED: u64 = 4;
const LOST: u64 = 8;
const CONNECTED: u64 = 16;
const RESET: u64 = 32;
const FAILED: u64 = 64;
const BACKGROUND: u64 = 128;
const SHIFT: u32 = 8;
const EVENTS: u64 = (1 << SHIFT) - 1;

#[derive(Default)]
pub(crate) struct OutputMailbox {
    word: AtomicU64,
    // 控制线程可能正在重建设备，排队的撤销操作必须在开放新流之前生效。
    cancellations: AtomicUsize,
}

impl OutputMailbox {
    pub(crate) fn generation(&self) -> u64 {
        self.word.load(Ordering::Acquire) >> SHIFT
    }

    pub(crate) fn publish(&self, generation: RequestGeneration) -> Option<bool> {
        let old = self
            .word
            .swap(generation.value() << SHIFT, Ordering::AcqRel);
        // 切歌瞬间刚刚到达的路由变化仍然是设备事实，不能被清空邮箱吞掉。
        (old & (LOST | CONNECTED) != 0).then_some(old & CONNECTED != 0)
    }

    pub(crate) fn cancelling(&self) {
        self.cancellations.fetch_add(1, Ordering::Release);
    }

    pub(crate) fn cancelled(&self) {
        self.cancellations.fetch_sub(1, Ordering::Release);
    }

    pub(crate) fn pending(&self) -> bool {
        self.word.load(Ordering::Acquire) & EVENTS != 0
    }

    pub(crate) fn post(&self, generation: u64, event: HostOutputEvent) -> bool {
        use HostOutputEvent::*;
        let (set, clear) = match event {
            Backgrounded => (BACKGROUND, 0),
            InterruptionBegan => (BEGAN, ENDED),
            InterruptionEnded { allow_resume: true } => (ENDED, 0),
            InterruptionEnded {
                allow_resume: false,
            } => (ENDED | DENIED, 0),
            RouteDisconnected => (LOST, CONNECTED),
            RouteConnected => (CONNECTED, 0),
            MediaServicesReset => (RESET, 0),
            OutputFailed => (FAILED, 0),
        };
        self.word
            .try_update(Ordering::AcqRel, Ordering::Acquire, |word| {
                (generation != 0 && word >> SHIFT == generation).then_some((word & !clear) | set)
            })
            .is_ok()
    }

    /// 旧流以及尚未由控制线程处理的停播通知都只能输出静音。
    pub(crate) fn muted(&self, generation: RequestGeneration) -> bool {
        let word = self.word.load(Ordering::Acquire);
        word >> SHIFT != generation.value()
            || word & (BEGAN | LOST | FAILED | BACKGROUND) != 0
            || self.cancellations.load(Ordering::Acquire) != 0
    }

    pub(crate) fn take(&self) -> impl Iterator<Item = OutputEvent> {
        let word = self.word.fetch_and(!EVENTS, Ordering::AcqRel);
        let generation = RequestGeneration(word >> SHIFT);
        let has = |flag| word & flag != 0;
        [
            has(BACKGROUND).then_some(OutputEvent::Backgrounded { generation }),
            has(LOST).then_some(OutputEvent::RouteDisconnected { generation }),
            has(CONNECTED).then_some(OutputEvent::RouteConnected { generation }),
            has(BEGAN).then_some(OutputEvent::InterruptionBegan { generation }),
            has(ENDED).then_some(OutputEvent::InterruptionEnded {
                generation,
                allow_resume: !has(DENIED),
            }),
            has(FAILED).then(|| OutputEvent::OutputFailed {
                generation,
                detail: "host audio output failed".into(),
            }),
            has(RESET).then_some(OutputEvent::MediaServicesReset { generation }),
        ]
        .into_iter()
        .flatten()
    }
}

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
    /// 前台播放器进后台：等同用户暂停，不能由中断结束或唤醒自动恢复。
    Backgrounded { generation: RequestGeneration },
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
    Unavailable,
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
        !matches!(self.intent, Intent::Inactive | Intent::Unavailable)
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
        if self.intent == Intent::Inactive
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
            Backgrounded { generation }
            | InterruptionBegan { generation }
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
            _ if self.intent == Intent::Inactive => {}
            Backgrounded { .. } => {
                let was_playing = self.is_playing();
                self.user_pause();
                if was_playing {
                    return OutputAction::Pause;
                }
            }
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
            OutputFailed { detail, .. } if self.is_active() => {
                // 保留原队列给显式 Resume 重试，不能因重置或中断结束自动重试。
                self.intent = Intent::Unavailable;
                self.pending_rebuild = None;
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
            DownloadCompleted { .. } if self.is_active() && self.pending_rebuild.is_none() => {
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
            OutputAction::ApplyDeferredUpgrade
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
