//! 设备和队列生命周期分开。每次创建 sink 都有独立信号，迟到回调碰不到下一次输出。
use super::*;
use rodio::queue::SourcesQueueOutput;
use std::sync::atomic::{AtomicU8, Ordering};

const RESET: u8 = 1;
const LOST: u8 = 2;
const UNPLUG: u8 = 4;
const MUTED: u8 = 8;

#[derive(Default, Clone)]
pub(super) struct Signal(Arc<AtomicU8>);

impl Signal {
    // CPAL 回调仅投递事件；丢失路由优先于重建，避免拔耳机后切扬声器。
    pub(super) fn notify(&self, kind: rodio::CpalErrorKind) {
        use rodio::CpalErrorKind::*;
        let event = match kind {
            Xrun | RealtimeDenied => return,
            StreamInvalidated => RESET,
            // CPAL/iOS 的 OldDeviceUnavailable 和 macOS 默认设备自动改道。
            // Windows/Linux 仍按原有的丢失设备 + 用户重试处理。
            DeviceChanged if cfg!(any(target_os = "ios", target_os = "macos", test)) => UNPLUG,
            _ => LOST,
        };
        self.0.fetch_or(event, Ordering::Release);
    }
}

/// iOS 宿主在首次播放前注册：切到 .playback 并激活 AVAudioSession。
/// 在控制线程每次打开（含重建）前调用。未注册或激活失败时不探测设备。
#[cfg(target_os = "ios")]
pub static IOS_SESSION_ACTIVATOR: OnceLock<fn() -> Result<(), String>> = OnceLock::new();

#[cfg(any(target_os = "ios", test))]
fn activate_session(activate: Option<fn() -> Result<(), String>>) -> Result<(), String> {
    let activate = activate.ok_or("AVAudioSession activation unavailable")?;
    activate()
}

#[cfg(test)]
#[test]
fn ios_session_is_required_and_activation_failure_propagates() {
    assert!(activate_session(None).is_err());
    assert_eq!(
        activate_session(Some(|| Err("denied".into()))),
        Err("denied".into())
    );
    assert_eq!(activate_session(Some(|| Ok(()))), Ok(()));
}

pub(super) fn open(
    signal: Signal,
    source: RetainedQueue,
) -> Result<rodio::MixerDeviceSink, String> {
    #[cfg(target_os = "ios")]
    activate_session(IOS_SESSION_ACTIVATOR.get().copied())?;

    let callback = move |error: rodio::CpalError| signal.notify(error.kind());
    let sink = DeviceSinkBuilder::from_default_device().and_then(|builder| {
        builder
            .with_error_callback(callback.clone())
            .open_sink_or_fallback()
    });
    // 与 rodio 的 open_default_sink 一样，在原桌面平台允许备用设备。
    // Apple 只用系统选中的路由，不能在耳机失效后擅自转到扬声器。
    #[cfg(any(target_os = "linux", target_os = "windows"))]
    let sink = sink.or_else(|original| {
        use rodio::{cpal::traits::HostTrait, DeviceTrait};
        rodio::cpal::default_host()
            .output_devices()
            .ok()
            .and_then(|mut devices| {
                devices.find_map(|device| {
                    if device.description().ok()?.driver()? == "null" {
                        return None;
                    }
                    DeviceSinkBuilder::from_device(device)
                        .ok()?
                        .with_error_callback(callback.clone())
                        .open_sink_or_fallback()
                        .ok()
                })
            })
            .ok_or(original)
    });
    let mut sink = sink.map_err(|e| e.to_string())?;
    sink.log_on_drop(false);
    sink.mixer().add(source);
    Ok(sink)
}

// 重新接上原队列而不是重开文件：渐进源可能还不能 seek，文件也可能已被 unlink。
// 只有队列所有权跨线程移动；不对逐样本路径加锁。
pub(super) struct RetainedQueue {
    source: Option<SourcesQueueOutput>,
    recycle: mpsc::SyncSender<SourcesQueueOutput>,
    signal: Signal,
    mailbox: Arc<OutputMailbox>,
    generation: RequestGeneration,
}

impl Drop for RetainedQueue {
    fn drop(&mut self) {
        if let Some(source) = self.source.take() {
            let _ = self.recycle.try_send(source);
        }
    }
}

impl Iterator for RetainedQueue {
    type Item = Sample;
    fn next(&mut self) -> Option<Sample> {
        // 在控制线程收到通知前，CPAL 可能已经自动改道。不能让这段窗口泄露样本。
        if cfg!(any(target_os = "macos", target_os = "ios", test))
            && (self.signal.0.load(Ordering::Acquire) != 0 || self.mailbox.muted(self.generation))
        {
            return Some(0.0);
        }
        self.source.as_mut()?.next()
    }
}

impl Source for RetainedQueue {
    fn channels(&self) -> ChannelCount {
        self.source.as_ref().unwrap().channels()
    }
    fn sample_rate(&self) -> SampleRate {
        self.source.as_ref().unwrap().sample_rate()
    }
    fn current_span_len(&self) -> Option<usize> {
        self.source.as_ref()?.current_span_len()
    }
    fn total_duration(&self) -> Option<Duration> {
        None
    }
}

pub(super) struct Output<S> {
    sink: Option<S>,
    signal: Signal,
    tx: mpsc::SyncSender<SourcesQueueOutput>,
    rx: mpsc::Receiver<SourcesQueueOutput>,
}

impl<S> Output<S> {
    pub(super) fn new() -> (RodioPlayer, Self) {
        let (player, queue) = RodioPlayer::new();
        player.pause();
        let (tx, rx) = mpsc::sync_channel(1);
        tx.send(queue).unwrap();
        (
            player,
            Self {
                sink: None,
                signal: Signal::default(),
                tx,
                rx,
            },
        )
    }

    pub(super) fn connected(&self) -> bool {
        self.sink.is_some()
    }

    pub(super) fn connect(
        &mut self,
        generation: RequestGeneration,
        mailbox: &Arc<OutputMailbox>,
        open: &mut impl FnMut(Signal, RetainedQueue) -> Result<S, String>,
    ) -> Result<(), String> {
        if self.connected() {
            return Ok(());
        }
        let queue = self
            .rx
            .recv_timeout(Duration::from_millis(200))
            .map_err(|_| "previous output has not released queue")?;
        self.signal = Signal::default();
        self.mute();
        let opened = open(
            self.signal.clone(),
            RetainedQueue {
                source: Some(queue),
                recycle: self.tx.clone(),
                signal: self.signal.clone(),
                mailbox: mailbox.clone(),
                generation,
            },
        );
        let flags = self.signal.0.load(Ordering::Acquire);
        // 建流途中拔出，失败流之后不会再被 poll；不能随 sink 把路由丢失一起丢掉。
        if flags & UNPLUG != 0 {
            mailbox.post(generation.value(), HostOutputEvent::RouteDisconnected);
        }
        let sink = opened?;
        if flags & !MUTED != 0 {
            return Err("audio output failed during startup".into());
        }
        self.sink = Some(sink);
        Ok(())
    }

    pub(super) fn disconnect(&mut self) {
        self.mute();
        self.sink = None;
    }

    pub(super) fn mute(&self) {
        self.signal.0.fetch_or(MUTED, Ordering::Release);
    }

    pub(super) fn unmute(&self) {
        self.signal.0.fetch_and(!MUTED, Ordering::Release);
    }

    // 信号只属于这一条流。消费失败/重置后必丢弃 sink，旧 Signal 不会投给新流。
    pub(super) fn event(&self, generation: RequestGeneration) -> Option<OutputEvent> {
        if !self.connected() {
            return None;
        }
        let flags = self.signal.0.load(Ordering::Acquire);
        if flags & UNPLUG != 0 {
            Some(OutputEvent::RouteDisconnected { generation })
        } else if flags & LOST != 0 {
            Some(OutputEvent::OutputFailed {
                generation,
                detail: "audio output lost".into(),
            })
        } else if flags & RESET != 0 {
            Some(OutputEvent::MediaServicesReset { generation })
        } else {
            None
        }
    }
}

pub(super) fn failed(state: &Mutex<PlayerState>, detail: String) {
    let mut st = state.lock().unwrap_or_else(|e| e.into_inner());
    st.playing = false;
    st.output_error = Some(detail);
}
