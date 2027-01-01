//! 播放抽象与 rodio/CPAL 后端.
//!
//! 设计约束:
//! - core 只定义状态机与命令, 具体后端按平台实现
//! - Android 用 Media3(Kotlin), Linux/Windows/macOS/iOS 用 rodio/CPAL
//! - UI 轮询 PlayerState, 不订阅复杂回调(M0/M2 够用)

use serde::{Deserialize, Serialize};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

pub mod agc;
pub mod biquad;
pub mod loudness;
pub mod output;
pub use output::HostOutputEvent;
use output::OutputMailbox;

/// 播放期的可调参数(R2/R5/R7 的落点). 全部由设置页写入, 默认值 = 完全不改变现状.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlaybackTuning {
    /// R2 精细音量: -40..=+12 dB, 与系统音量相乘(0 = 不变)。
    ///
    /// 上限是 +12 而不是 0: 响度均衡(R2b)对安静曲目要能给出**正增益**
    /// (ReplayGain 2.0 语义 `target - measured`), 用户自己的音量滑块仍限制在 -40..0。
    /// 正增益实际被"系统音量满格"自然封顶(乘法链钳 0..1), 所以不会引入额外削波。
    pub gain_db: f32,
    /// R5 暂停恢复的淡入: 0 / 200 / 500 / 1000 ms(切歌不淡入, 见 `INSTANT_FADE`)
    pub fade_ms: u32,
    /// R7 自定义响度曲线(AutoEQ ParametricEQ); None = 旁路
    pub eq: Option<ncm_domain::EqProfile>,
    /// 增益变化限速(dB/s): **0 = 瞬时**, >0 = 每个 tick 按该斜率逼近目标(P-03).
    ///
    /// 三端同一口径: 设置页开着"动态响度(AGC)"传 3.0(防 pump), 关着传 0.0(滑杆直感).
    /// 默认 3.0 = 限速器一直以来的行为, 老调用方(CLI/未传该参数的 FFI)不回归.
    pub gain_slew_db_per_sec: f32,
}

impl Default for PlaybackTuning {
    fn default() -> Self {
        Self {
            gain_db: 0.0,
            fade_ms: 0,
            eq: None,
            gain_slew_db_per_sec: agc::DEFAULT_MAX_SLEW_DB_PER_SEC,
        }
    }
}

impl PlaybackTuning {
    /// 收敛到合法范围(设置页与 FFI 都可能传越界值, 防御性处理)
    pub fn sanitized(self) -> Self {
        Self {
            gain_db: if self.gain_db.is_finite() {
                self.gain_db.clamp(-40.0, 12.0)
            } else {
                0.0
            },
            fade_ms: self.fade_ms.min(5_000),
            eq: self.eq,
            gain_slew_db_per_sec: if self.gain_slew_db_per_sec.is_finite()
                && self.gain_slew_db_per_sec >= 0.0
            {
                // 0 是合法值(= 瞬时), 不要在这里被"当成未设置"改成默认值
                self.gain_slew_db_per_sec
            } else {
                agc::DEFAULT_MAX_SLEW_DB_PER_SEC
            },
        }
    }

    /// 精细音量的线性倍数(0 dB => 1.0)
    pub fn gain_linear(&self) -> f32 {
        biquad::db_to_linear(self.gain_db.clamp(-40.0, 12.0))
    }
}

/// `play_opened_file` 的起播回执(R10 / ADR A1).
///
/// 只有 [`PlayOpenOutcome::CacheUnreadable`] 允许调用方回落「重新获取缓存」;
/// 输出设备/命令通道/回执超时一律是**可见失败**, 既不能当缓存未命中重下,
/// 也不能当成「已经在放」(否则就是假播放)。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PlayOpenOutcome {
    /// 解码器真的建起来并开始播放
    Started,
    /// 缓存文件打不开或解不出来: **唯一**允许调用方回落重新下载的情形
    CacheUnreadable(String),
    /// 没有可用输出设备 / 音频线程起不来
    OutputUnavailable(String),
    /// 命令通道已断开(音频线程已退出, 或回执发送端被丢弃)
    ChannelClosed,
    /// 音频线程在等待上限内没有回执(设备挂死/解码阻塞等)
    ReplyTimeout,
}

impl PlayOpenOutcome {
    /// 是否真的开播
    pub fn is_started(&self) -> bool {
        matches!(self, PlayOpenOutcome::Started)
    }

    /// 是否属于「这份缓存不可读」—— 只有它才允许调用方重新获取
    pub fn should_redownload(&self) -> bool {
        matches!(self, PlayOpenOutcome::CacheUnreadable(_))
    }
}

impl std::fmt::Display for PlayOpenOutcome {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PlayOpenOutcome::Started => write!(f, "started"),
            PlayOpenOutcome::CacheUnreadable(s) => write!(f, "cache unreadable: {s}"),
            PlayOpenOutcome::OutputUnavailable(s) => write!(f, "output unavailable: {s}"),
            PlayOpenOutcome::ChannelClosed => write!(f, "playback channel closed"),
            PlayOpenOutcome::ReplyTimeout => write!(f, "playback reply timed out"),
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PlayerState {
    pub track_id: Option<u64>,
    pub playing: bool,
    pub position_ms: u64,
    pub duration_ms: u64,
    pub volume: f32,
    /// 当前曲目能否响应 seek。渐进播放(边下边播)**下载完成前**为 false —— 那时
    /// 解码器是以 `with_seekable(false)` 构建的, seek 只能排队; 下载完成后立刻变 true,
    /// 第一次 seek 会重建可 seek 的解码器(P-10 方案 B)。
    #[serde(default)]
    pub seekable: bool,
    /// 最近一次 seek 失败的原因(None = 上次 seek 成功 / 从未 seek)。
    /// 以前这个错误被 `let _ = player.try_seek(..)` 丢掉, 现在既写日志也回传给调用方。
    #[serde(default)]
    pub seek_error: Option<String>,
    /// 渐进播放期用户拖到、但**暂时无法真正跳转**的位置(ms)。
    ///
    /// P-10 方案 B: 渐进期 seek 不再失败, 而是登记成这样一条待跳, 下载完成后自动
    /// 重建解码器并应用; 应用/换曲/确定失败后清空。None = 没有挂起的跳转。
    #[serde(default)]
    pub pending_seek_ms: Option<u64>,
    /// 初次打开或重建输出失败；重新连接成功后清除，不触发缓存重下。
    #[serde(default)]
    pub output_error: Option<String>,
}

#[derive(Debug, Clone)]
pub enum PlaybackError {
    NoBackend(String),
    Io(String),
    Decode(String),
    /// 当前源不支持该操作(典型: 边下边播期 seek)
    Unsupported(String),
}

impl std::fmt::Display for PlaybackError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            PlaybackError::NoBackend(s) => write!(f, "no audio backend: {s}"),
            PlaybackError::Io(s) => write!(f, "io: {s}"),
            PlaybackError::Decode(s) => write!(f, "decode: {s}"),
            PlaybackError::Unsupported(s) => write!(f, "unsupported: {s}"),
        }
    }
}

impl std::error::Error for PlaybackError {}

impl From<std::io::Error> for PlaybackError {
    fn from(e: std::io::Error) -> Self {
        PlaybackError::Io(e.to_string())
    }
}

/// 播放数据的来源(桌面端).
#[derive(Debug, Clone)]
pub enum PlaySource {
    /// 已完整落盘的文件(可以精确 seek, 时长可靠)
    File(String),
    /// 边下边播: `.part` 文件会持续增长, [`done`] 置位后不再有新字节.
    ///
    /// 为什么不直接喂 HTTP 流: rodio 0.23 的 Decoder 要求 `Read + Seek`, 纯流没有
    /// seek 能力; 而"下完再播"要等整首歌(用户反馈切歌/开播太慢). 折中方案是下载
    /// 线程写本地文件、播放线程读同一个文件, 读到 EOF 时阻塞等下一块.
    Growing {
        path: String,
        /// 下载完成后 rename 到的正式缓存路径(P-10 方案 B: 用它重建可 seek 的解码器).
        /// None = 调用方不知道最终路径, 只能等重播后才可 seek.
        final_path: Option<String>,
        done: Arc<std::sync::atomic::AtomicBool>,
    },
}

impl PlaySource {
    /// 这个源能否精确 seek: **只有完整落盘的文件可以**。
    ///
    /// 边下边播的 `.part` 还在增长, 解码器以 `with_seekable(false)` 构建(否则 symphonia
    /// 会为了算时长/建索引扫全文件, 等于把「边下边播」退化成「下完再播」);
    /// rodio 对非 seekable 源的 `try_seek` 必然失败, 所以这里报的是**当前解码器**能不能跳。
    ///
    /// 「下载完成后用完整文件重建解码器」这条升级路径见 [`resolve_source_status`]
    /// 与 [`SeekPlanner`](P-10 方案 B)。
    pub fn seekable(&self) -> bool {
        matches!(self, PlaySource::File(_))
    }
}

/// 渐进源(P-10 方案 B)的 seek 能力分级。
///
/// [`PlaySource::seekable`] 只回答"当前这个解码器能不能跳"; 渐进下载**已完成**时
/// 真实答案是"当前不能, 但可以拿完整文件重建一个能跳的解码器", 所以要再分一档。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SourceStatus {
    /// 完整落盘文件: 直接 `try_seek`
    Seekable,
    /// 渐进下载进行中: 只能登记待跳
    Growing,
    /// 渐进下载已完成, 携带完整文件路径: 可重建解码器后再跳
    GrowingComplete(String),
    /// 渐进下载结束但没有完整文件(失败/被清理): 跳不了, 只能如实报错
    GrowingFailed,
}

impl SourceStatus {
    /// 现在收到 seek 能不能兑现(直接跳或重建后跳都算)
    pub fn is_seekable(&self) -> bool {
        matches!(
            self,
            SourceStatus::Seekable | SourceStatus::GrowingComplete(_)
        )
    }
}

/// 一条 seek 请求的处置方式(决策结果, 还没执行)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SeekAction {
    /// 当前解码器就能跳: 直接下发
    Direct(u64),
    /// 渐进期不能跳: 登记待跳, 下载完成后自动应用
    Queue(u64),
    /// 渐进下载已完成: 用完整文件重建解码器, 再跳到该位置
    Rebuild(u64),
}

/// 一条 seek 请求的最终结果(回传给调用方的语义)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SeekOutcome {
    /// 真的跳到了目标位置
    Applied,
    /// 渐进期无法立刻跳: 已登记, 下载完成后自动应用到该位置 —— **不是失败**
    Queued,
}

/// 待跳登记 + 决策(纯逻辑: 不碰音频设备、不读文件, 便于无设备单测)。
#[derive(Debug, Default)]
pub struct SeekPlanner {
    pending: Option<(output::RequestGeneration, u64)>,
}

impl SeekPlanner {
    pub fn new() -> Self {
        Self::default()
    }

    /// 当前挂着、等待下载完成后应用的跳转位置
    pub fn pending(&self) -> Option<u64> {
        self.pending.map(|(_, target)| target)
    }

    /// 清掉待跳(已应用 / 换曲 / 已确定无法应用)
    pub fn reset(&mut self) {
        self.pending = None;
    }

    /// 收到一条 seek: 决定「直接跳 / 登记 / 重建后跳」。
    pub fn request(
        &mut self,
        status: &SourceStatus,
        target_ms: u64,
    ) -> Result<SeekAction, PlaybackError> {
        self.request_for(output::RequestGeneration::default(), status, target_ms)
    }

    fn request_for(
        &mut self,
        generation: output::RequestGeneration,
        status: &SourceStatus,
        target_ms: u64,
    ) -> Result<SeekAction, PlaybackError> {
        match status {
            SourceStatus::Seekable => {
                self.pending = None;
                Ok(SeekAction::Direct(target_ms))
            }
            // 渐进期: 登记. 后到的 seek 覆盖先到的(UI 只关心"最终拖到哪")
            SourceStatus::Growing => {
                self.pending = Some((generation, target_ms));
                Ok(SeekAction::Queue(target_ms))
            }
            SourceStatus::GrowingComplete(_) => {
                self.pending = None;
                Ok(SeekAction::Rebuild(target_ms))
            }
            SourceStatus::GrowingFailed => Err(PlaybackError::Unsupported(
                "边下边播的下载没有完成(或缓存文件已被清理): 解码器不可 seek, 也无法重建".into(),
            )),
        }
    }
}

/// 判定源当前处于哪一档(渐进源要看 `done` 与完整文件是否已经就位)。
pub fn resolve_source_status(source: &PlaySource) -> SourceStatus {
    match source {
        PlaySource::File(_) => SourceStatus::Seekable,
        PlaySource::Growing {
            final_path, done, ..
        } => {
            if !done.load(std::sync::atomic::Ordering::Acquire) {
                return SourceStatus::Growing;
            }
            match final_path.as_deref().and_then(complete_file) {
                Some(path) => SourceStatus::GrowingComplete(path),
                None => SourceStatus::GrowingFailed,
            }
        }
    }
}

/// 完整文件是否已经就位(下载线程**先 rename 再置 done**, 所以 done 之后一般都在)
fn complete_file(path: &str) -> Option<String> {
    match std::fs::metadata(path) {
        Ok(meta) if meta.is_file() && meta.len() > 0 => Some(path.to_string()),
        _ => None,
    }
}

enum Cmd {
    Play {
        track_id: u64,
        source: PlaySource,
        /// 接口给的预期时长(边下边播时解码器还不知道时长, 先用它撑进度条)
        expected_duration_ms: Option<u64>,
        /// 调用方**已经打开过**的完整文件句柄(R10, 只给 [`Player::play_opened_file`]).
        ///
        /// 有它就复用(同一个 inode, 之后被删/rename 也不影响解码), 没它才按路径 `open`。
        opened: Option<std::fs::File>,
        /// 起播回执(R10 / ADR A1): 命令线程如实回一个 [`PlayOpenOutcome`],
        /// 区分「真的放起来了 / 缓存不可读 / 输出不可用 / 通道失败 / 超时」。
        /// 只有 [`Player::play_opened_file`] 会要(只有缓存不可读才允许回落重下)。
        reply: Option<mpsc::SyncSender<PlayOpenOutcome>>,
    },
    Pause,
    Resume,
    Stop,
    /// seek 的结果**回传**给调用方(P-10): 以前这里是 `let _ = player.try_seek(..)`,
    /// 失败被整个吞掉, UI 拖完进度条只会看到位置弹回原处、没有任何提示。
    ///
    /// 结果分两态: 立即跳成功(`SeekOutcome::Applied`)与渐进期登记成功
    /// (`SeekOutcome::Queued`, 下载完成后自动应用)。
    Seek {
        position_ms: u64,
        reply: Option<mpsc::SyncSender<Result<SeekOutcome, PlaybackError>>>,
    },
    Volume(f32),
    /// 更新播放参数(增益/淡入/EQ). 增益即时生效, EQ 在下一首开始时套用,
    /// 淡入作用于下一次从暂停恢复
    Configure(PlaybackTuning),
    #[cfg(test)]
    Barrier(mpsc::Sender<()>),
    Shutdown,
}

/// seek 回执的等待上限: 音频线程最多 200ms 醒一次处理命令, 1.5s 足够;
/// 又不会在阻塞读(边下边播等数据/设备挂死)时把 FFI 调用方一起拖住。
pub const SEEK_REPLY_TIMEOUT: Duration = Duration::from_millis(1_500);

/// 起播回执的等待上限(R10): 音频线程最多 200ms 醒一次处理命令, 建解码器是纯 CPU;
/// 1.5s 足够, 又不会在设备挂死时把 FFI 调用方一起拖住。
const PLAY_REPLY_TIMEOUT: Duration = Duration::from_millis(1_500);

/// 起播/输出失败时把可轮询状态清成「没在播」—— 不能把失败留在假播放态。
fn mark_playback_unavailable(state: &Mutex<PlayerState>) {
    if let Ok(mut st) = state.lock() {
        *st = PlayerState {
            volume: st.volume,
            ..Default::default()
        };
    }
}

/// 单实例播放器: 命令进 channel, 音频线程独占输出设备.
pub struct Player {
    tx: Sender<Cmd>,
    state: Arc<Mutex<PlayerState>>,
    tuning: Arc<Mutex<PlaybackTuning>>,
    output_error: Arc<OnceLock<String>>,
    mailbox: Arc<OutputMailbox>,
}

impl Player {
    pub fn new() -> Self {
        Self::with_backend(backend::run)
    }

    fn with_backend(
        run: impl FnOnce(
                &mpsc::Receiver<Cmd>,
                Arc<Mutex<PlayerState>>,
                Arc<Mutex<PlaybackTuning>>,
                Arc<OutputMailbox>,
            ) -> Result<(), String>
            + Send
            + 'static,
    ) -> Self {
        let (tx, rx) = mpsc::channel::<Cmd>();
        let state = Arc::new(Mutex::new(PlayerState {
            volume: 1.0,
            ..Default::default()
        }));
        let tuning = Arc::new(Mutex::new(PlaybackTuning::default()));
        let thread_state = Arc::clone(&state);
        let thread_tuning = Arc::clone(&tuning);
        let output_error = Arc::new(OnceLock::new());
        let thread_error = Arc::clone(&output_error);
        let mailbox = Arc::new(OutputMailbox::default());
        let thread_mailbox = mailbox.clone();
        if let Err(e) = std::thread::Builder::new()
            .name("ncm-audio".into())
            .spawn(move || {
                // run 只借用 rx: 先保存初始化失败原因, 再丢弃队列及其中的回执发送端。
                if let Err(e) = run(&rx, thread_state, thread_tuning, thread_mailbox) {
                    log::warn!("[playback] no audio output: {e}");
                    let _ = thread_error.set(e);
                }
            })
        {
            let _ = output_error.set(format!("ncm-audio: {e}"));
        }
        Self {
            tx,
            state,
            tuning,
            output_error,
            mailbox,
        }
    }

    /// 控制线程已接收的播放请求；0 = 无请求。宿主应在事件发起时捕获，
    /// 特别是中断结束必须沿用开始时的值。只读原子，不开设备、不等命令回执。
    pub fn output_generation(&self) -> u64 {
        self.mailbox.generation()
    }

    /// 仅向现有播放器投递，不触发播放器初始化。false 表示代次过期或无请求；
    /// true 仅代表已合并入邮箱，不代表已经恢复播放，播放事实仍以 state() 为准。
    pub fn post_output_event(&self, generation: u64, event: HostOutputEvent) -> bool {
        self.mailbox.post(generation, event)
    }

    /// 更新播放参数(增益/淡入/EQ): 淡入值是"暂停恢复"的斜坡时长
    pub fn configure(&self, tuning: PlaybackTuning) {
        let tuning = tuning.sanitized();
        if let Ok(mut t) = self.tuning.lock() {
            *t = tuning.clone();
        }
        let _ = self.tx.send(Cmd::Configure(tuning));
    }

    /// 当前生效的播放参数
    pub fn tuning(&self) -> PlaybackTuning {
        self.tuning.lock().map(|t| t.clone()).unwrap_or_default()
    }

    fn send_cancelling(&self, command: Cmd) -> Result<(), mpsc::SendError<Cmd>> {
        self.mailbox.cancelling();
        self.tx.send(command)
    }

    pub fn play_file(&self, track_id: u64, path: impl Into<String>) {
        let _ = self.send_cancelling(Cmd::Play {
            track_id,
            source: PlaySource::File(path.into()),
            expected_duration_ms: None,
            opened: None,
            reply: None,
        });
    }

    /// 起播一个**调用方已经打开过**的完整文件, 并等音频线程回执"真的放起来了吗"。
    ///
    /// 存在理由(R10): 缓存命中(`AudioCache::cached_with_level`)只是一次 `stat`, 真正的
    /// `File::open` 在音频线程 —— 这中间 `cache_enforce_limit` 可能把文件删掉, 于是这首曲子
    /// 静默无声。调用方先自己 `File::open` 再把句柄交进来(同一个 inode, 删掉也还能读),
    /// 万一文件本身解不出来, 这里如实回 [`PlayOpenOutcome::CacheUnreadable`], 调用方据此
    /// 回落「重新下载并播」。
    ///
    /// 其余失败一律**不允许**假播放或二次下载(ADR A1): 无输出设备 / 命令通道断开 /
    /// 回执超时分别回 [`PlayOpenOutcome::OutputUnavailable`]、
    /// [`PlayOpenOutcome::ChannelClosed`]、[`PlayOpenOutcome::ReplyTimeout`], 调用方必须
    /// 把它当可见失败上报。
    pub fn play_opened_file(
        &self,
        track_id: u64,
        path: impl Into<String>,
        file: std::fs::File,
    ) -> PlayOpenOutcome {
        self.play_opened_file_timeout(track_id, path.into(), file, PLAY_REPLY_TIMEOUT)
    }

    fn play_opened_file_timeout(
        &self,
        track_id: u64,
        path: String,
        file: std::fs::File,
        timeout: Duration,
    ) -> PlayOpenOutcome {
        // 零容量交接: Started 发送成功意味着调用方确实收到了回执, 不会在超时后才放音。
        let (reply_tx, reply_rx) = mpsc::sync_channel(0);
        let sent = self.send_cancelling(Cmd::Play {
            track_id,
            source: PlaySource::File(path),
            expected_duration_ms: None,
            opened: Some(file),
            reply: Some(reply_tx),
        });
        if sent.is_ok() {
            match reply_rx.recv_timeout(timeout) {
                Ok(outcome) => return outcome,
                Err(mpsc::RecvTimeoutError::Timeout) => return PlayOpenOutcome::ReplyTimeout,
                Err(mpsc::RecvTimeoutError::Disconnected) => {}
            }
        }
        mark_playback_unavailable(&self.state);
        match self.output_error.get() {
            Some(e) => PlayOpenOutcome::OutputUnavailable(e.clone()),
            None => PlayOpenOutcome::ChannelClosed,
        }
    }

    /// 边下边播: 立即开始解码已经到达的字节, 剩余部分由下载线程继续追加.
    ///
    /// `final_path` 是下载完成后 rename 到的正式缓存路径: 渐进期 seek 会登记成
    /// 待跳, 下载完成后据此重建可 seek 的解码器并跳到那里(P-10 方案 B)。
    /// 传 None 就退回旧行为(渐进期不可 seek, 得重播一次)。
    pub fn play_stream(
        &self,
        track_id: u64,
        path: impl Into<String>,
        final_path: Option<String>,
        done: Arc<std::sync::atomic::AtomicBool>,
        expected_duration_ms: Option<u64>,
    ) {
        let _ = self.send_cancelling(Cmd::Play {
            track_id,
            source: PlaySource::Growing {
                path: path.into(),
                final_path,
                done,
            },
            expected_duration_ms,
            opened: None,
            reply: None,
        });
    }

    pub fn pause(&self) {
        let _ = self.send_cancelling(Cmd::Pause);
    }

    pub fn resume(&self) {
        let _ = self.tx.send(Cmd::Resume);
    }

    pub fn stop(&self) {
        let _ = self.send_cancelling(Cmd::Stop);
    }

    /// seek 到 [position_ms]. **不再静默失败**, 也不再一律拒绝:
    ///
    /// - 源可 seek(完整文件 / 渐进下载已完成) ⇒ `SeekOutcome::Applied`;
    /// - 渐进下载进行中 ⇒ `SeekOutcome::Queued`(位置记进
    ///   `PlayerState::pending_seek_ms`, 下载完成后自动重建解码器并跳过去);
    /// - 下载失败等确实兑现不了的情况 ⇒ `Unsupported` 等错误, 同时由后端把原因写进
    ///   `PlayerState::seek_error` 并打一条 warn 日志。
    ///
    /// 等待是**有界**的(音频线程阻塞在读数据时不会把调用方一起拖死),
    /// 超时按要求报错而不是假装成功。
    pub fn seek(&self, position_ms: u64) -> Result<SeekOutcome, PlaybackError> {
        let (reply_tx, reply_rx) = mpsc::sync_channel(1);
        if self
            .tx
            .send(Cmd::Seek {
                position_ms,
                reply: Some(reply_tx),
            })
            .is_err()
        {
            let e = PlaybackError::NoBackend("音频线程已退出, seek 无法送达".into());
            log::warn!("[playback] seek 未生效: {e}");
            return Err(e);
        }
        match reply_rx.recv_timeout(SEEK_REPLY_TIMEOUT) {
            Ok(result) => result,
            Err(_) => {
                let e = PlaybackError::Io(format!(
                    "seek 在 {}ms 内没有回执(音频线程忙着解码/等数据)",
                    SEEK_REPLY_TIMEOUT.as_millis()
                ));
                log::warn!("[playback] seek 未生效: {e}");
                Err(e)
            }
        }
    }

    pub fn set_volume(&self, volume: f32) {
        let _ = self.tx.send(Cmd::Volume(volume.clamp(0.0, 1.0)));
    }

    pub fn state(&self) -> PlayerState {
        self.state.lock().map(|s| s.clone()).unwrap_or_default()
    }
}

impl Default for Player {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        let _ = self.send_cancelling(Cmd::Shutdown);
    }
}

/// 实际输出音量 = 系统音量 × 增益(线性), 两者相乘且都钳在 0..1。
/// [gain_db] 是**当前实际施加**的增益(可能被 GainLimiter 限速后还没到目标),
/// 与 [PlaybackTuning::gain_db] 的目标值区分开。抽成 crate 级纯函数, 便于无音频设备单测。
fn effective_volume_db(user_volume: f32, gain_db: f32) -> f32 {
    (user_volume * biquad::db_to_linear(gain_db.clamp(-40.0, 12.0))).clamp(0.0, 1.0)
}

/// 一次 seek 请求是否被允许(纯函数: 不需要音频设备就能测)。
///
/// 边下边播期的解码器是非 seekable 的, rodio 的 `try_seek` 对它必然失败 ——
/// 与其把错误吞掉让进度条弹回旧位置(用户以为播放器卡死), 不如在命令入口就如实拒绝,
/// 并把原因一路回传到 UI(P-10)。
pub fn check_seek(seekable: bool, position_ms: u64) -> Result<(), PlaybackError> {
    if seekable {
        return Ok(());
    }
    Err(PlaybackError::Unsupported(format!(
        "当前曲目仍在缓存(渐进播放, 目标 {position_ms}ms): 解码器非 seekable, 暂不可跳转"
    )))
}

/// 把一次 seek 的结果落到可轮询状态里, 失败时留一条 warn 日志。
///
/// 之前这里是 `let _ = player.try_seek(..)`: 失败既没日志也没回传, 调用方拿到的
/// 只是「没动」的旧位置。现在错误同时出现在 stderr 与 `PlayerState::seek_error`,
/// UI 侧还有 `PlayerState::seekable` 可以提前把进度条禁掉。
pub fn record_seek_outcome(
    state: &Mutex<PlayerState>,
    result: &Result<SeekOutcome, PlaybackError>,
) {
    match result {
        // 立即跳到 / 已排队都算「这次请求被接受了」, 不留错误态
        Ok(_) => {
            if let Ok(mut st) = state.lock() {
                st.seek_error = None;
            }
        }
        Err(e) => {
            log::warn!("[playback] seek 未生效: {e}");
            if let Ok(mut st) = state.lock() {
                st.seek_error = Some(e.to_string());
            }
        }
    }
}

#[cfg(target_os = "ios")]
pub use backend::device::IOS_SESSION_ACTIVATOR;

#[cfg(any(
    target_os = "linux",
    target_os = "windows",
    target_os = "macos",
    target_os = "ios"
))]
mod backend {
    mod control;
    pub(super) mod device;
    #[cfg(test)]
    mod events_tests;
    #[cfg(all(unix, any(target_os = "macos", target_os = "ios", test)))]
    mod positioned;
    use super::*;
    use control::Control;
    use device::{Output, RetainedQueue, Signal};
    use output::{OutputAction, OutputCoordinator, OutputEvent, RequestGeneration};
    use rodio::{
        source::SeekError, ChannelCount, Decoder, DeviceSinkBuilder, Player as RodioPlayer, Sample,
        SampleRate, Source,
    };
    use std::fs::File;
    // `Seek` 供探测重试时把 `try_clone` 出来的句柄倒回文件头(见 `attempt_pending_play`)
    use std::io::Seek;
    // Instant 只被桌面后端用(GrowingFile 判死线 / 恢复淡入斜坡的计时), 放在模块内
    // 而不是文件顶部: 否则 Android 侧(非桌面 backend)会报 unused import。
    use std::time::Instant;

    /// EQ 包装源: 逐样本处理, 不缓冲(因此 span/时长与原始 decoder 完全对齐)
    struct EqSource<I> {
        input: I,
        chain: biquad::EqChain,
        channel: usize,
        channels: usize,
        /// EQ 关闭(链是纯旁路)时逐样本只做一个分支, 不碰 modulo/增益运算。
        ///
        /// R8(2026-11-28 Rust 审计): `is_passthrough()` 早就有了但没人用 ——
        /// 默认设置下每个样本都在实时线程上白跑 `% channels` + 乘法 + clamp。
        /// 构造时定一次, 播放中不再改(EQ 曲线变了要换源, 见 `Cmd::Configure`)。
        bypass: bool,
    }

    impl<I> EqSource<I>
    where
        I: Source<Item = Sample>,
    {
        fn new(input: I, chain: biquad::EqChain) -> Self {
            let channels = input.channels().get() as usize;
            let bypass = chain.is_passthrough();
            Self {
                input,
                chain,
                channel: 0,
                channels,
                bypass,
            }
        }
    }

    impl<I> Iterator for EqSource<I>
    where
        I: Source<Item = Sample>,
    {
        type Item = Sample;

        fn next(&mut self) -> Option<Self::Item> {
            if self.bypass {
                // EQ 关闭: 样本原样透传(不轮转声道计数, 也就没有 modulo)
                return self.input.next();
            }
            let x = self.input.next()?;
            let y = self.chain.process_sample(self.channel, x);
            self.channel = (self.channel + 1) % self.channels.max(1);
            Some(y)
        }

        fn size_hint(&self) -> (usize, Option<usize>) {
            self.input.size_hint()
        }
    }

    impl<I> Source for EqSource<I>
    where
        I: Source<Item = Sample>,
    {
        fn current_span_len(&self) -> Option<usize> {
            self.input.current_span_len()
        }

        fn channels(&self) -> ChannelCount {
            self.input.channels()
        }

        fn sample_rate(&self) -> SampleRate {
            self.input.sample_rate()
        }

        fn total_duration(&self) -> Option<Duration> {
            self.input.total_duration()
        }

        /// seek 必须**透传**给内层 decoder。
        ///
        /// `Source::try_seek` 的默认实现直接返回 `NotSupported`, 而我们的 EQ 包装层
        /// 以前没实现它 —— 于是连完整落盘的文件都无法跳转(错误又被 `let _ =` 吞掉,
        /// 表现就是拖进度条静默弹回)。这是 P-10 顺带查出的真实缺陷。
        fn try_seek(&mut self, pos: Duration) -> Result<(), SeekError> {
            self.input.try_seek(pos)
        }
    }

    // ---- ThreadedSource: 解码/磁盘 IO 离开音频回调线程(ADR: docs/archive/plans-2026-11/adr-playback-threaded-source.md) ----

    /// 一块解码好的样本 = 1024 **帧**(乘声道数), 保证帧对齐不劈开重采样边界.
    const DECODE_BLOCK_FRAMES: usize = 1024;
    /// 块通道深度: 4 块 ≈ 最坏 93ms 预读(44.1kHz 立体声).
    const DECODE_CHANNEL_BLOCKS: usize = 4;
    /// seek 回执的等待上限. 只在**完整文件**上用(解码线程读盘不会长阻塞),
    /// 渐进源根本走不到这条路径(见 [`ThreadedSource::try_seek`]).
    const SEEK_ACK_TIMEOUT: Duration = Duration::from_secs(2);

    /// 解码线程 → 消费侧的两类消息(走**同一条**通道, 顺序因此天然成立).
    enum DecodeMsg {
        Block(Vec<Sample>),
        SeekDone(Result<(), SeekError>),
    }

    /// 消费侧 → 解码线程的控制消息(目前只有 seek).
    struct DecodeCtrl {
        pos: Duration,
    }

    /// 把 `Source` 的解码搬进专用线程, 消费侧只做 `pop`.
    ///
    /// # 为什么需要它
    ///
    /// rodio 的 `MixerSource::next` 在 **cpal 音频回调线程**上就地拉每个源的 `next()`
    /// (`rodio-0.23.0/src/mixer.rs:111-130`), 于是 `Decoder` 的 symphonia 解码、`File::read`
    /// 以及 `GrowingFile` 等下载的 10ms 自旋**全都在回调线程里**. 后果有两层:
    /// ①这一段是真的 underrun(回调返回不及 → 声卡讨不到数据 → 噼嗒/掉帧);
    /// ②`Player::clear()`(`sleep_until_end`)要等同一个回调把队列吐完, 弱网切歌/暂停
    /// 会被拖到 `stall_limit`(90s)量级 —— 也就是审计里的「点暂停像卡住」.
    ///
    /// 现在解码线程持 `Decoder`, 用 `sync_channel(4)` 推 1024 帧一块; 消费侧 `next()`
    /// **永不阻塞**: 通道空 ⇒ 吐静音(`0.0`, 混音里中性), 通道断 ⇒ `None`(真 EOF).
    /// 「暂时没数据」与「播完了」正是靠这个区分, 语义与 `GrowingFile` 的 `done` 一致.
    ///
    /// EQ/淡入**留在消费侧**(`EqSource`/`FadeIn` 包在外层): 纯算术、无 IO, 曲线与换源
    /// 淡入的语义因此与改动前完全一致.
    struct ThreadedSource {
        rx: mpsc::Receiver<DecodeMsg>,
        /// `None` = 解码线程已退出(spawn 失败/自己结束)
        ctrl: Option<mpsc::Sender<DecodeCtrl>>,
        /// 当前块与读到第几个样本
        block: Vec<Sample>,
        pos: usize,
        /// 构造时快照(rodio 的 `UniformSourceIterator::new` 只在追加时读一次)
        channels: ChannelCount,
        sample_rate: SampleRate,
        total_duration: Option<Duration>,
        /// 内层解码器是否支持 seek(渐进源 = false, 见 [`ThreadedSource::try_seek`])
        seekable: bool,
        /// 渐进源的「探测完就阻塞等下载」开关: drop 时置 false, 让阻塞中的
        /// `GrowingFile::read` 立刻按 EOF 返回, 解码线程随之退出(否则弱网切歌会留下
        /// 一条最长 `stall_limit` 的僵尸线程).
        cancel: Option<Arc<std::sync::atomic::AtomicBool>>,
    }

    impl ThreadedSource {
        /// 完整文件(可 seek)
        fn seekable<I>(inner: I) -> std::io::Result<Self>
        where
            I: Source<Item = Sample> + Send + 'static,
        {
            Self::spawn(inner, true, None)
        }

        /// 渐进源(不可 seek): 带上 `wait_for_more` 开关, 用于 drop 时取消阻塞等待
        fn growing<I>(
            inner: I,
            wait_flag: Arc<std::sync::atomic::AtomicBool>,
        ) -> std::io::Result<Self>
        where
            I: Source<Item = Sample> + Send + 'static,
        {
            Self::spawn(inner, false, Some(wait_flag))
        }

        fn spawn<I>(
            inner: I,
            seekable: bool,
            cancel: Option<Arc<std::sync::atomic::AtomicBool>>,
        ) -> std::io::Result<Self>
        where
            I: Source<Item = Sample> + Send + 'static,
        {
            let channels = inner.channels();
            let sample_rate = inner.sample_rate();
            let total_duration = inner.total_duration();
            let ch = channels.get().max(1) as usize;
            let (tx, rx) = mpsc::sync_channel(DECODE_CHANNEL_BLOCKS);
            let (ctrl_tx, ctrl_rx) = mpsc::channel();
            std::thread::Builder::new()
                .name("ncm-decode".into())
                .spawn(move || decode_loop(inner, tx, ctrl_rx, DECODE_BLOCK_FRAMES, ch))?;
            Ok(Self {
                rx,
                ctrl: Some(ctrl_tx),
                block: Vec::new(),
                pos: 0,
                channels,
                sample_rate,
                total_duration,
                seekable,
                cancel,
            })
        }
    }

    impl Drop for ThreadedSource {
        fn drop(&mut self) {
            // 1) 渐进源: 让阻塞中的 `read` 立刻返回 EOF(见字段注释)
            if let Some(flag) = &self.cancel {
                flag.store(false, std::sync::atomic::Ordering::Release);
            }
            // 2) 丢控制端 ⇒ 解码线程下一次 `try_recv` 见 Disconnected 就退出;
            //    同时 `rx` 随结构体一起 drop, 阻塞在 `send` 的线程也会立刻失败返回.
            self.ctrl = None;
        }
    }

    /// 解码线程主循环: 先看控制消息(seek), 再攒一块推给消费侧.
    fn decode_loop<I>(
        mut inner: I,
        tx: mpsc::SyncSender<DecodeMsg>,
        ctrl_rx: mpsc::Receiver<DecodeCtrl>,
        frames: usize,
        channels: usize,
    ) where
        I: Source<Item = Sample> + Send + 'static,
    {
        let block_len = frames * channels.max(1);
        let mut buf: Vec<Sample> = Vec::with_capacity(block_len);
        loop {
            // 1) seek 优先(消费侧在 `try_seek` 里会边排空旧块边等回执, 所以这里发不出去
            //    只可能是消费侧已经走了)
            match ctrl_rx.try_recv() {
                Ok(DecodeCtrl { pos }) => {
                    let r = inner.try_seek(pos);
                    let failed = r.is_err();
                    if tx.send(DecodeMsg::SeekDone(r)).is_err() {
                        return;
                    }
                    if !failed {
                        // 旧块作废: buf 里是 seek 之前攒的样本
                        buf.clear();
                    }
                    continue;
                }
                Err(mpsc::TryRecvError::Disconnected) => return,
                Err(mpsc::TryRecvError::Empty) => {}
            }
            // 2) 攒一块(短块 = 内层真的到底了)
            buf.clear();
            while buf.len() < block_len {
                match inner.next() {
                    Some(s) => buf.push(s),
                    None => break,
                }
            }
            let eof = buf.len() < block_len;
            if !buf.is_empty() && tx.send(DecodeMsg::Block(std::mem::take(&mut buf))).is_err() {
                return;
            }
            if eof {
                // 通道随 `tx` 一起 drop ⇒ 消费侧读到 Disconnected ⇒ `None`(真 EOF)
                return;
            }
        }
    }

    impl Iterator for ThreadedSource {
        type Item = Sample;

        /// **永不阻塞**(这是整个改动的判据): 无数据 ⇒ 静音, 通道断 ⇒ EOF.
        fn next(&mut self) -> Option<Self::Item> {
            loop {
                if self.pos < self.block.len() {
                    let s = self.block[self.pos];
                    self.pos += 1;
                    return Some(s);
                }
                self.block.clear();
                self.pos = 0;
                match self.rx.try_recv() {
                    Ok(DecodeMsg::Block(b)) => {
                        self.block = b;
                        continue;
                    }
                    // seek 回执正常只出现在 `try_seek` 里; 漏到这里就丢掉(不该发生)
                    Ok(DecodeMsg::SeekDone(_)) => continue,
                    // 解码线程还在跑(比如正阻塞在等下载) ⇒ 这一段用静音顶上
                    Err(mpsc::TryRecvError::Empty) => return Some(0.0),
                    Err(mpsc::TryRecvError::Disconnected) => return None,
                }
            }
        }
    }

    impl Source for ThreadedSource {
        /// 与 `MixerSource` 一致: 不声明 span(块边界与 span 无关)
        fn current_span_len(&self) -> Option<usize> {
            None
        }

        fn channels(&self) -> ChannelCount {
            self.channels
        }

        fn sample_rate(&self) -> SampleRate {
            self.sample_rate
        }

        fn total_duration(&self) -> Option<Duration> {
            self.total_duration
        }

        /// seek **转发给解码线程**(完整文件唯一的 seek 路径: `apply_rebuild` 的
        /// `SourceStatus::Seekable` 分支走 `player.try_seek` → 这里).
        ///
        /// 两条刻意的选择:
        /// - 渐进源直接 `NotSupported`: 解码线程此刻可能正阻塞在 `GrowingFile::read` 等下载
        ///   (最长 `stall_limit`), 把回调线程派去等网络是不可接受的. 渐进期 seek 的语义
        ///   不变 —— 仍由 `apply_rebuild` + `upgrade_to_complete` 重建解码器(P-10 方案 B).
        /// - 等待回执时**边排空块通道边等**: 通道容量只有 4 块, 不排空的话解码线程会卡在
        ///   `send` 上永远看不到控制消息(死锁).
        fn try_seek(&mut self, pos: Duration) -> Result<(), SeekError> {
            let not_supported = SeekError::NotSupported {
                underlying_source: std::any::type_name::<Self>(),
            };
            if !self.seekable {
                return Err(not_supported);
            }
            let Some(ctrl) = self.ctrl.as_ref() else {
                return Err(not_supported);
            };
            if ctrl.send(DecodeCtrl { pos }).is_err() {
                return Err(not_supported);
            }
            loop {
                match self.rx.recv_timeout(SEEK_ACK_TIMEOUT) {
                    // seek 之前攒下的块: 位置已经过了/要跳走, 直接丢
                    Ok(DecodeMsg::Block(_)) => {}
                    Ok(DecodeMsg::SeekDone(r)) => {
                        if r.is_ok() {
                            self.block.clear();
                            self.pos = 0;
                        }
                        return r;
                    }
                    Err(_) => return Err(not_supported),
                }
            }
        }
    }

    /// 增长中的本地文件: 下载线程还在追加字节时, 读到 EOF **阻塞等待**而不是返回 0.
    ///
    /// 这是"边下边播"的关键: rodio/symphonia 只认 `Read + Seek`, 看到 EOF 就会
    /// 认为曲子播完了. 这里把"暂时没有数据"和"真的没有数据"区分开 ——
    /// 只有 `done` 置位(下载成功/失败都会置位)才返回 EOF.
    ///
    /// # 阻塞边界
    ///
    /// rodio 在 CPAL 数据回调里就地调用 `next()`，所以这里的增长等待只能发生在
    /// `ncm-decode` 线程。命令线程探测时不等后续字节；音频侧只拉 `ThreadedSource`
    /// 的已就绪块，饥饿时补静音。Apple 直跳同样不能在数据回调上等 seek 回执。
    struct GrowingFile {
        file: File,
        done: Arc<std::sync::atomic::AtomicBool>,
        /// 读到"暂时没有新字节"时要不要阻塞等下载.
        ///
        /// 播放期**必须**等(否则播到已下载末尾就当播完); 建解码器期间的探测
        /// **不许**等 —— symphonia 探测是逐字节扫 marker(上限 1MiB)、mp3 还要整块读
        /// ID3, 空 `.part` 上做 `Decoder::build()` 会落进下面的等待循环(上限 90s),
        /// 而这段代码跑在音频**命令线程**上, 期间 Pause/Stop/Seek/Volume 全排队。
        /// 开关做成共享原子量是为了"探测完立刻切成等待": 解码器被移进播放器后
        /// 拿不到 `GrowingFile` 本体了(见 [`build_growing`])。
        wait_for_more: Arc<std::sync::atomic::AtomicBool>,
        /// **最近一次拿到新字节**的时刻(不是"打开文件"的时刻).
        ///
        /// T2(2026-11-18) 修的真实缺陷: 以前这个字段叫 `since` 且只在 open 时赋值,
        /// 于是"打开后 90s"就成了判死线 —— 一首在慢网上下载的 5 分钟歌曲, 只要
        /// 播放线程(比下载快)在 90s 后偶尔读空一次, 就会被当成 EOF **提前结束**。
        /// 现在每次读到字节都刷新, 判死口径变成"连续这么久没有任何新字节"。
        last_data: Instant,
        /// 无新字节的忍耐上限(可配, 见 [`stall_limit_from`])
        limit: Duration,
    }

    /// 静止判死阈值: 默认 90s, 可用 `NCM_GROWING_STALL_SECS` 覆盖(最小 5s).
    ///
    /// 为什么默认仍是 90s: 桌面下载器本身有 20s 读间隔超时(ncm-service `cache::READ_TIMEOUT`),
    /// 真的 stalled 会在那里先失败并把 `done` 置位 —— 这里的阈值只兜"下载线程整个消失"
    /// 的病态情况, 阈值太小反而会把**正常慢网**判死。
    fn stall_limit_from(raw: Option<&str>) -> Duration {
        const DEFAULT_SECS: u64 = 90;
        const MIN_SECS: u64 = 5;
        let secs = raw
            .and_then(|v| v.trim().parse::<u64>().ok())
            .filter(|s| *s >= MIN_SECS)
            .unwrap_or(DEFAULT_SECS);
        Duration::from_secs(secs)
    }

    fn stall_limit() -> Duration {
        let raw = std::env::var("NCM_GROWING_STALL_SECS").ok();
        stall_limit_from(raw.as_deref())
    }

    impl GrowingFile {
        /// 播放期的构造(wait_for_more = true). 生产路径走 [`build_growing`]
        /// (先不等待地探测, 成功后再置位), 这里只给"就该阻塞等数据"的用例用。
        #[cfg(test)]
        fn open(path: &str, done: Arc<std::sync::atomic::AtomicBool>) -> std::io::Result<Self> {
            Ok(Self::from_file(File::open(path)?, done, true))
        }

        /// `wait_for_more` = 读到"暂时没有新字节"时是不是阻塞等下载
        fn from_file(
            file: File,
            done: Arc<std::sync::atomic::AtomicBool>,
            wait_for_more: bool,
        ) -> Self {
            Self {
                file,
                done,
                wait_for_more: Arc::new(std::sync::atomic::AtomicBool::new(wait_for_more)),
                last_data: Instant::now(),
                limit: stall_limit(),
            }
        }

        /// 等待开关: 探测成功后由 [`build_growing`] 置 true
        fn wait_flag(&self) -> Arc<std::sync::atomic::AtomicBool> {
            Arc::clone(&self.wait_for_more)
        }
    }

    impl std::io::Read for GrowingFile {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            // File 的 Read 实现直接可用(方法解析走 std::fs::File 的 inherent trait 导入链)
            loop {
                let n = self.file.read(buf)?;
                if n > 0 {
                    // 有新字节 ⇒ 重新计时(见 last_data 的注释: 以前漏了这一步)
                    self.last_data = Instant::now();
                    return Ok(n);
                }
                if self.done.load(std::sync::atomic::Ordering::Acquire) {
                    return Ok(0);
                }
                if !self
                    .wait_for_more
                    .load(std::sync::atomic::Ordering::Acquire)
                {
                    // 探测期: 不等数据, 把"暂时还没字节"报成 EOF 让 symphonia 立刻失败
                    // 返回给命令线程(调用方看到有新字节了再重试, 见 `PendingPlay`)。
                    return Ok(0);
                }
                if self.last_data.elapsed() > self.limit {
                    // **明确报错而不是静默 EOF**: 以前返回 Ok(0) 等于"这首曲目正常播完了",
                    // 用户听感是"无缘无故切下一首", 日志里也没有失败痕迹。
                    eprintln!(
                        "[playback] growing file stalled > {:?}, aborting this track",
                        self.limit
                    );
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::TimedOut,
                        format!(
                            "边下边播 stalled: 连续 {:?} 没有新字节(下载线程可能已挂死;                              NCM_GROWING_STALL_SECS 可调)",
                            self.limit
                        ),
                    ));
                }
                std::thread::sleep(Duration::from_millis(10));
            }
        }
    }

    impl std::io::Seek for GrowingFile {
        fn seek(&mut self, pos: std::io::SeekFrom) -> std::io::Result<u64> {
            self.file.seek(pos)
        }
    }

    /// 建一条"边下边播"的解码器, **探测期不阻塞**(R5).
    ///
    /// 两个阶段刻意分开:
    /// 1. 探测(symphonia 扫 marker + 读头部)在 `wait_for_more = false` 下做: 读空立刻当
    ///    EOF 返回, 于是"首块数据还没到"在毫秒级失败, 而不是把音频命令线程挂到 90s 判死线;
    /// 2. 探测成功才把开关置 true —— 这之后读到"暂时没新字节"必须阻塞等下载,
    ///    否则播到已下载末尾就当整首播完(边下边播的核心性质, 见 `blocks_at_eof_until_more_bytes_arrive`)。
    ///
    /// 返回 `Err` 表示**数据还不够建解码器**(慢网起播的正常状态), 由调用方登记重试。
    ///
    /// 返回的同时把 `wait_for_more` 开关交给调用方: 解码器装进 [`ThreadedSource`] 后,
    /// 只有这个开关能取消解码线程里阻塞中的等待(见 [`ThreadedSource`] 的 drop)。
    fn probe_growing(
        file: File,
        done: Arc<std::sync::atomic::AtomicBool>,
    ) -> Result<(Decoder<GrowingFile>, Arc<std::sync::atomic::AtomicBool>), String> {
        let source = GrowingFile::from_file(file, done, false);
        let wait = source.wait_flag();
        match Decoder::builder()
            .with_data(source)
            .with_seekable(false)
            .build()
        {
            Ok(decoder) => {
                wait.store(true, std::sync::atomic::Ordering::Release);
                Ok((decoder, wait))
            }
            Err(e) => Err(e.to_string()),
        }
    }

    /// 生产路径: 探测 + 装进解码线程([`ThreadedSource`])。
    fn build_growing_threaded(
        file: File,
        done: Arc<std::sync::atomic::AtomicBool>,
    ) -> Result<ThreadedSource, String> {
        let (decoder, wait) = probe_growing(file, done)?;
        ThreadedSource::growing(decoder, wait).map_err(|e| format!("ncm-decode: {e}"))
    }

    /// 只要裸解码器的版本(单测用): 断言 `GrowingFile` 的阻塞/EOF 语义本身没变。
    #[cfg(test)]
    fn build_growing(
        file: File,
        done: Arc<std::sync::atomic::AtomicBool>,
    ) -> Result<Decoder<GrowingFile>, String> {
        probe_growing(file, done).map(|(decoder, _wait)| decoder)
    }

    /// 把一条源套上 EQ 链与淡入(**纯构造**: 不碰播放器/输出设备, 因此没有声卡也能单测包络).
    ///
    /// 开播([`start_source`])与渐进下载完成后的换源([`upgrade_to_complete`])共用这一段:
    /// 两处的 EQ 链构造、淡入、声道/采样率读取必须完全一致, 否则换源后音色会变。
    fn tuned_source<I>(
        input: I,
        local: &PlaybackTuning,
        fade: Duration,
    ) -> impl Source<Item = Sample> + Send + 'static
    where
        I: Source<Item = Sample> + Send + 'static,
    {
        // EQ 链: 没有曲线时构造一条空链(纯旁路), 保持源类型固定
        let empty = ncm_domain::EqProfile::default();
        let profile = local.eq.as_ref().unwrap_or(&empty);
        let chain = biquad::EqChain::new(
            profile,
            input.sample_rate().get() as f32,
            input.channels().get() as usize,
        );
        EqSource::new(input, chain).fade_in(fade)
    }

    /// 开播/换曲**不淡入**(2026-11-23 用户口径): 新曲从头播本来就从静音开始, 再叠一个
    /// 用户设置的淡入会把歌曲开头真盖住(1s 淡入 = 前 1s 几乎听不见, 听感是"错过开头")。
    /// 用户设置的淡入只属于一个场景: 从暂停恢复(音频线程 `Cmd::Resume` 的音量斜坡);
    /// 换源防爆音另用固定的 [`SWAP_FADE`](与用户设置无关)。
    ///
    /// rodio 的 `fade_in` 会断言时长非零, 所以"立即"用 1ms 兜底; 抽成常量是为了让
    /// "开播 → 实际淡入时长"这条换算能被单测直接盯住(见 `fade_tests`)。
    const INSTANT_FADE: Duration = Duration::from_millis(1);

    /// 把一条源套上 EQ 链与淡入后追加进播放队列(**不碰状态**).
    fn append_source<I>(player: &RodioPlayer, input: I, local: &PlaybackTuning, fade: Duration)
    where
        I: Source<Item = Sample> + Send + 'static,
    {
        player.append(tuned_source(input, local, fade));
    }

    /// 两条来源(落盘文件 / 增长中文件)共用的一段: 套 EQ + 淡入后开始播, 并写回状态.
    fn start_source<I>(
        player: &RodioPlayer,
        input: I,
        local: &PlaybackTuning,
        track: &CurrentTrack,
        state: &Mutex<PlayerState>,
        reply: Option<mpsc::SyncSender<PlayOpenOutcome>>,
        paused: bool,
    ) -> bool
    where
        I: Source<Item = Sample> + Send + 'static,
    {
        // 边下边播时解码器还不知道总时长(非 seekable, 不扫全文件), 用接口给的时长兜底
        let duration = input
            .total_duration()
            .or_else(|| track.expected_duration_ms.map(Duration::from_millis));
        // 新队列从暂停态开始；收到回执前和用户已暂停时都不放音。
        player.pause();
        append_source(player, input, local, INSTANT_FADE);
        let mut st = state.lock().unwrap_or_else(|e| e.into_inner());
        // 不把因路由丢失而搁置的新请求伪报为 Started，也不能让调用方重下缓存。
        let suspended = paused && reply.is_some();
        let outcome = if paused {
            PlayOpenOutcome::OutputUnavailable("audio output suspended".into())
        } else {
            PlayOpenOutcome::Started
        };
        if reply.is_some_and(|tx| tx.send(outcome).is_err()) {
            // 等待方已超时: 只撤销这一条仍暂停的源, 不能排一个 Stop 误伤下一首。
            drop(st);
            player.stop();
            return false;
        }
        if !paused {
            player.play();
        }
        *st = PlayerState {
            track_id: Some(track.track_id),
            duration_ms: duration.map(|d| d.as_millis() as u64).unwrap_or(0),
            playing: !paused,
            seekable: track.source.seekable(),
            output_error: if paused {
                st.output_error
                    .take()
                    .or_else(|| suspended.then(|| "audio output suspended".into()))
            } else {
                None
            },
            volume: st.volume,
            ..Default::default()
        };
        true
    }

    /// 当前正在播的来源(P-10 方案 B: 渐进源下载完成后要据此重建可 seek 的解码器)
    #[derive(Clone)]
    struct CurrentTrack {
        generation: RequestGeneration,
        seek_file: Option<Arc<File>>,
        track_id: u64,
        source: PlaySource,
        /// 接口给的预期时长(渐进期解码器算不出时长, 换源时作兜底)
        expected_duration_ms: Option<u64>,
    }

    /// 当前源的分级(渐进源要看 done 与完整文件是否就位)
    fn current_status(track: &CurrentTrack) -> SourceStatus {
        resolve_source_status(&track.source)
    }

    /// 等首块数据期间暂存的起播请求(R5).
    ///
    /// 以前 `Cmd::Play` 直接在命令线程上 `Decoder::build()`, 慢网起播时那条线程被
    /// `GrowingFile` 的等待循环占住(上限 90s) ⇒ Pause/Stop/Seek/Volume 全排队、seek 的
    /// 1.5s 回执必超时。现在建不成解码器就登记在这里, 每个 tick 重试一次。
    struct PendingPlay {
        track: CurrentTrack,
        /// Play 时刻就打开的 `.part` 句柄: 下载完成会 rename 成正式缓存文件, 按路径
        /// 重开会 404, 而句柄一直指向同一个 inode(与改动前"开播即 open"的语义一致)。
        /// 重试靠 `try_clone` + `seek(0)` 复用这同一个 inode。
        file: Option<File>,
        /// 上次尝试时碰到的文件长度: 没有新字节就不重复探测(免得每个 tick 扫一遍)
        probed_len: u64,
        /// 最近一次**看到新字节**的时刻(判死口径与 `GrowingFile` 一致)
        progressed_at: Instant,
    }

    /// 一条待起播请求重试的结果
    enum PendingOutcome {
        /// 已经真的开播了
        Started,
        /// 数据还不够建解码器: 等下一块再试(正常状态, 不是错误)
        NotReady(String),
    }

    /// 尝试把"等首块"的起播请求真的开起来(**不阻塞**: 见 [`build_growing`])。
    fn attempt_pending_play<S>(
        control: &mut Control<S, impl FnMut(Signal, RetainedQueue) -> Result<S, String>>,
        pending: &mut PendingPlay,
        local: &PlaybackTuning,
    ) -> PendingOutcome {
        let PlaySource::Growing { path, done, .. } = &pending.track.source else {
            return PendingOutcome::NotReady("待起播的来源不是渐进源".into());
        };
        // 用 `try_clone` 而不是把句柄交出去: build 失败时句柄要留着下次再用
        let cloned = match &pending.file {
            Some(file) => file.try_clone().map_err(|e| e.to_string()),
            // 没拿到句柄(Play 时文件还没创建): 优先按 `.part` 路径开; 如果 `.part` 已经被
            // rename 成正式缓存文件(下得比起播还快), 就开那个完整文件
            None => match current_status(&pending.track) {
                SourceStatus::GrowingComplete(final_path) => {
                    File::open(&final_path).map_err(|e| format!("open {final_path} failed: {e}"))
                }
                _ => File::open(path).map_err(|e| format!("open {path} failed: {e}")),
            },
        };
        let mut file = match cloned {
            Ok(file) => file,
            Err(e) => return PendingOutcome::NotReady(e),
        };
        // 每次探测都从头开始(dup 出来的 fd 与原件共享读写位置)
        if let Err(e) = file.seek(std::io::SeekFrom::Start(0)) {
            return PendingOutcome::NotReady(format!("seek {path} failed: {e}"));
        }
        match build_growing_threaded(file, Arc::clone(done)) {
            Ok(decoder) => {
                // 没有首块、已暂停都不抢占设备。输出失败后保留队列，Resume 可直接重试。
                let error = control.prepare().err();
                start_source(
                    &control.player,
                    decoder,
                    local,
                    &pending.track,
                    &control.state,
                    None,
                    !control.coordinator.is_playing() || error.is_some(),
                );
                if let Some(e) = error {
                    control.failed(e);
                }
                PendingOutcome::Started
            }
            Err(e) => PendingOutcome::NotReady(e),
        }
    }

    /// 渐进源当前的文件长度(判"有没有新字节"用; 拿不到当 0)
    fn growing_len(track: &CurrentTrack) -> u64 {
        match &track.source {
            PlaySource::Growing { path, .. } | PlaySource::File(path) => {
                std::fs::metadata(path).map(|m| m.len()).unwrap_or(0)
            }
        }
    }

    /// 换源时的淡入时长: 足够盖住波形不连续(消爆音), 又短到听不出来
    const SWAP_FADE: Duration = Duration::from_millis(25);

    /// 完整文件的打开(R10): 调用方交了句柄就**用它**(同一个 inode), 没交才按路径现开。
    ///
    /// 为什么要这个分支: 缓存命中只是 `stat`, 而从 `stat` 到这里的 `open` 之间,
    /// `cache_enforce_limit` 可能已经把文件删掉(UI 每次换曲都 `unawaited` 调一次) ——
    /// 以前这就是"切了歌但没声音"。句柄已经拿到手的话, 即便文件被 unlink/rename,
    /// 读的还是同一个 inode。
    fn open_file_source(path: &str, opened: Option<File>) -> std::io::Result<File> {
        match opened {
            Some(file) => Ok(file),
            None => File::open(path),
        }
    }

    // iOS/macOS 必须允许在输出停止拉样本时定位。Unix 测试也走同一路径。
    const POSITION_OFF_STREAM: bool =
        cfg!(all(unix, any(target_os = "macos", target_os = "ios", test)));

    fn retain_for_seek(file: &File) -> std::io::Result<Option<Arc<File>>> {
        POSITION_OFF_STREAM
            .then(|| file.try_clone().map(Arc::new))
            .transpose()
    }

    fn build_file_threaded(
        path: &str,
        opened: Option<File>,
        seek_file: &mut Option<Arc<File>>,
    ) -> Result<ThreadedSource, PlayOpenOutcome> {
        let file = open_file_source(path, opened)
            .map_err(|e| PlayOpenOutcome::CacheUnreadable(format!("open {path}: {e}")))?;
        *seek_file = retain_for_seek(&file)
            .map_err(|e| PlayOpenOutcome::OutputUnavailable(format!("retain file: {e}")))?;
        let decoder = Decoder::try_from(file)
            .map_err(|e| PlayOpenOutcome::CacheUnreadable(format!("decode {path}: {e}")))?;
        ThreadedSource::seekable(decoder)
            .map_err(|e| PlayOpenOutcome::OutputUnavailable(format!("ncm-decode: {e}")))
    }

    /// 恢复淡入的斜坡比例(0→1 线性, 纯函数便于单测): `None` = 无斜坡(=1.0);
    /// 已到时自动清空并返回 1.0, 中间线性过渡。盖在最终音量上(乘法),
    /// 所以对用户音量/增益限速都是透明的。
    fn ramp_scale(ramp: &mut Option<(Instant, Duration)>, now: Instant) -> f32 {
        let Some((start, dur)) = ramp else {
            return 1.0;
        };
        let elapsed = now.saturating_duration_since(*start);
        if elapsed >= *dur || *dur == Duration::ZERO {
            *ramp = None;
            return 1.0;
        }
        (elapsed.as_secs_f32() / dur.as_secs_f32()).clamp(0.0, 1.0)
    }

    /// 把一次 seek 交给 rodio(错误按"不支持 / 其它"分类)
    #[cfg(not(all(unix, any(target_os = "macos", target_os = "ios", test))))]
    fn try_seek_player(player: &RodioPlayer, target_ms: u64) -> Result<(), PlaybackError> {
        player
            .try_seek(Duration::from_millis(target_ms))
            .map_err(|e| {
                if matches!(&e, SeekError::NotSupported { .. }) {
                    PlaybackError::Unsupported(e.to_string())
                } else {
                    PlaybackError::Decode(e.to_string())
                }
            })
    }

    /// 渐进下载完成后换源: 用**完整文件**重建可 seek 的解码器, 并跳到 [target_ms]。
    ///
    /// 顺序是刻意的:
    /// 1. 所有可能失败的 IO(打开完整文件、seek 到目标)都在**动当前播放之前**做完 ——
    ///    失败就原地返回, 正在播的源一个字节都不动;
    /// 2. Apple 排队跳过旧源而不等回调，原桌面端仍沿用 clear；两条路径保持暂停；
    /// 3. 新源用 [SWAP_FADE] 短淡入, 避免切换瞬间的波形不连续变成爆音;
    /// 4. 位置/时长/音量/EQ 链沿用原来那套(音量在 rodio 的 controls 上, 不受 clear 影响)。
    ///
    /// 位置计数: 新解码器是**先 seek 再追加**的, rodio 的相对位置从 0 开始, 所以调用方
    /// 要用 `pos_base_ms = target_ms` 把基准补回来(见 `run` 的注释)。
    fn upgrade_to_complete(
        player: &RodioPlayer,
        track: &CurrentTrack,
        path: &str,
        target_ms: u64,
        local: &PlaybackTuning,
        state: &Arc<Mutex<PlayerState>>,
    ) -> Result<Option<Arc<File>>, PlaybackError> {
        let target = Duration::from_millis(target_ms);
        let file = File::open(path)?;
        let seek_file = retain_for_seek(&file)?;
        // 在命令线程预定位，再把同一个解码器交给解码线程；不要二次打开路径。
        let mut decoder =
            Decoder::try_from(file).map_err(|e| PlaybackError::Decode(format!("{path}: {e}")))?;
        decoder.try_seek(target).map_err(|e| {
            PlaybackError::Unsupported(format!("完整文件无法 seek 到 {target_ms}ms: {e}"))
        })?;
        let duration = decoder
            .total_duration()
            .or_else(|| track.expected_duration_ms.map(Duration::from_millis));
        let source = ThreadedSource::seekable(decoder)
            .map_err(|e| PlaybackError::NoBackend(format!("ncm-decode: {e}")))?;
        let was_playing = !player.is_paused() && !player.empty();
        if POSITION_OFF_STREAM {
            player.skip_one();
        } else {
            player.clear();
        }
        append_source(player, source, local, SWAP_FADE);
        if was_playing {
            player.play();
        } else {
            player.pause();
        }
        // 3) 状态: 位置直接等于待跳位置, 播放态/时长沿用
        if let Ok(mut st) = state.lock() {
            st.track_id = Some(track.track_id);
            st.position_ms = target_ms;
            if let Some(d) = duration {
                st.duration_ms = d.as_millis() as u64;
            }
            st.playing = was_playing;
            st.seekable = true;
            st.seek_error = None;
            st.pending_seek_ms = None;
        }
        Ok(seek_file)
    }

    /// 把待跳/重建请求落成实际动作, 成功时返回新的位置基准(见 `run` 的注释)。
    ///
    /// - 完整文件: 原桌面端直接 `try_seek`；Apple 控制线程在原 inode 上预定位；
    /// - 渐进下载已完成: 换源重建([`upgrade_to_complete`])并把 `current` 的来源升级成
    ///   完整文件 —— 这样后续 seek 不再重复重建, 也顺手修掉「同一首歌下载完成后还要
    ///   重播一次才能 seek」的老毛病;
    /// - 还在下载 / 下载失败: 如实报错(调用方负责清待跳)。
    fn apply_rebuild<S, F>(
        control: &mut Control<S, F>,
        current: &mut Option<CurrentTrack>,
        target_ms: u64,
        local: &PlaybackTuning,
    ) -> Result<u64, PlaybackError> {
        let track = current
            .as_ref()
            .ok_or_else(|| PlaybackError::Unsupported("当前没有可跳转的曲目".into()))?;
        let path = match current_status(track) {
            SourceStatus::GrowingComplete(path) => path,
            SourceStatus::Seekable => {
                #[cfg(all(unix, any(target_os = "macos", target_os = "ios", test)))]
                {
                    let file = track
                        .seek_file
                        .clone()
                        .ok_or_else(|| PlaybackError::Unsupported("missing seek handle".into()))?;
                    let source = positioned::prepare(file, Duration::from_millis(target_ms))?;
                    if control.player.is_paused() {
                        // 暂停中没有回调替我们消费 skip_one。只保留最后一次拖动，避免
                        // 每次都在队列里留下一个解码线程；Resume 时再接回设备。
                        let volume = control.player.volume();
                        control.output.disconnect();
                        (control.player, control.output) = Output::new();
                        control.player.set_volume(volume);
                    } else {
                        control.player.skip_one();
                    }
                    append_source(&control.player, source, local, INSTANT_FADE);
                    return Ok(target_ms);
                }
                #[cfg(not(all(unix, any(target_os = "macos", target_os = "ios", test))))]
                {
                    try_seek_player(&control.player, target_ms)?;
                    return Ok(0);
                }
            }
            SourceStatus::Growing => {
                return Err(PlaybackError::Unsupported(
                    "渐进下载还没完成: 待跳位置暂时无法应用".into(),
                ))
            }
            SourceStatus::GrowingFailed => {
                return Err(PlaybackError::Unsupported(
                    "边下边播的下载没有完成(或缓存文件已被清理): 无法重建解码器".into(),
                ))
            }
        };
        let seek_file = upgrade_to_complete(
            &control.player,
            track,
            &path,
            target_ms,
            local,
            &control.state,
        )?;
        // 换源成功: 来源升级成完整文件，后续 seek 不再访问渐进源。
        if let Some(track) = current.as_mut() {
            track.seek_file = seek_file;
            track.source = PlaySource::File(path);
        }
        Ok(target_ms)
    }

    pub fn run(
        rx: &mpsc::Receiver<Cmd>,
        state: Arc<Mutex<PlayerState>>,
        tuning: Arc<Mutex<PlaybackTuning>>,
        mailbox: Arc<OutputMailbox>,
    ) -> Result<(), String> {
        run_commands(rx, state, tuning, mailbox, device::open);
        Ok(())
    }

    fn run_commands<S>(
        rx: &mpsc::Receiver<Cmd>,
        state: Arc<Mutex<PlayerState>>,
        tuning: Arc<Mutex<PlaybackTuning>>,
        mailbox: Arc<OutputMailbox>,
        open: impl FnMut(Signal, RetainedQueue) -> Result<S, String>,
    ) {
        let mut control = Control::new(state.clone(), mailbox.clone(), open);
        // user_volume 是"系统音量"(0..1), 精细音量(R2)/响度增益作为独立增益乘上去
        let mut user_volume = 1.0f32;
        let mut local = tuning.lock().map(|t| t.clone()).unwrap_or_default();
        // 增益限速器: Cmd::Configure 改的是目标增益, 每个 tick 按 GainLimiter 的斜率逼近,
        // 避免动态响度(AGC)在安静段/鼓点上突然抽一下(pump)。斜率来自 PlaybackTuning
        // (P-03: 0 = 瞬时, 3 dB/s = 动态模式), 三端同一口径。Cmd::Play 用 reset_to 立即到位,
        // Cmd::Volume(系统音量)完全不经过它, 保持瞬时。
        let mut limiter = agc::GainLimiter::with_slew(local.gain_slew_db_per_sec);
        limiter.reset_to(local.gain_db);
        let mut last_tick = Instant::now();
        // 当前曲目的来源(P-10 方案 B: 渐进源下载完成后要靠它找到完整文件并换源)
        let mut current: Option<CurrentTrack> = None;
        // 等首块数据的起播请求(R5): 建不成解码器就寄存在这里, 由 tick 分支重试,
        // 命令线程因此始终在 `rx.recv_timeout` 上, Pause/Stop/Seek/Volume 不会被阻塞
        let mut pending_play: Option<PendingPlay> = None;
        // 待跳登记: 渐进期 seek 先排队, 下载完成后自动应用
        let mut planner = SeekPlanner::new();
        // 新解码器先 seek 再追加时，用目标位置补上 rodio 的相对计数；
        // 原桌面端直接 try_seek 时 rodio 自己维护绝对位置，基准为 0。
        let mut pos_base_ms: u64 = 0;
        // 恢复淡入(2026-11-23 用户口径): 只有**从暂停恢复**才淡入(用户设置的 fade_ms),
        // 开播/换曲不淡入。记录 = (斜坡起点, 总时长); 音量在循环尾按 elapsed 线性爬升。
        let mut resume_ramp: Option<(Instant, Duration)> = None;
        control
            .player
            .set_volume(effective_volume_db(user_volume, limiter.current_db()));

        loop {
            // 淡入期间用细 tick(20ms), 让 200ms 级的斜坡也有 >=10 个台阶, 听不出阶梯;
            // Apple 活动请求用同一细 tick 消费原子邮箱；空闲和原桌面端仍用粗 tick。
            let tick = if resume_ramp.is_some()
                || (cfg!(any(target_os = "ios", target_os = "macos")) && current.is_some())
            {
                Duration::from_millis(20)
            } else {
                Duration::from_millis(200)
            };
            #[cfg(test)]
            let mut barrier = None;
            let command = rx.recv_timeout(tick);
            // 暂停、换曲和 Stop 撤销恢复意图；先关掉旧队列，再消费本批通知。
            if matches!(
                command,
                Ok(Cmd::Play { .. } | Cmd::Stop | Cmd::Pause | Cmd::Shutdown)
            ) {
                control.output.mute();
                control.user_pause();
                mailbox.cancelled();
            }
            control.poll();
            match command {
                Ok(Cmd::Play {
                    track_id,
                    source,
                    expected_duration_ms,
                    opened,
                    reply,
                }) => {
                    let generation = control.begin();
                    planner.reset();
                    pos_base_ms = 0;
                    // 新的一条 Play 取消上一条还没等到首块的起播
                    pending_play = None;
                    // 换曲: 记下来源(渐进源下载完成后要靠它换源), 能力先按当前解码器报
                    // 换曲即重置恢复淡入: 新曲目从头播, 不吃上一个暂停恢复的斜坡
                    resume_ramp = None;
                    let mut spec = CurrentTrack {
                        generation,
                        seek_file: None,
                        track_id,
                        source,
                        expected_duration_ms,
                    };
                    // 换曲: 增益立即对齐到当前目标, 不带着上一曲半截斜坡的残留、也不从 0 慢慢爬
                    limiter.reset_to(local.gain_db);
                    control
                        .player
                        .set_volume(effective_volume_db(user_volume, limiter.current_db()));
                    current = match &spec.source {
                        PlaySource::File(path) => {
                            match build_file_threaded(path, opened, &mut spec.seek_file).and_then(
                                |input| {
                                    control
                                        .prepare()
                                        .map_err(PlayOpenOutcome::OutputUnavailable)?;
                                    Ok(input)
                                },
                            ) {
                                Ok(input) => {
                                    if start_source(
                                        &control.player,
                                        input,
                                        &local,
                                        &spec,
                                        &state,
                                        reply,
                                        !control.coordinator.is_playing(),
                                    ) {
                                        Some(spec)
                                    } else {
                                        control.stop();
                                        None
                                    }
                                }
                                Err(outcome) => {
                                    log::warn!("[playback] {outcome}");
                                    if let PlayOpenOutcome::OutputUnavailable(detail) = &outcome {
                                        control.failed(detail.clone());
                                    }
                                    control.retire();
                                    if let Some(tx) = reply {
                                        let _ = tx.send(outcome);
                                    }
                                    None
                                }
                            }
                        }
                        // 边下边播: 文件还在增长, 报告"不可 seek"以免 symphonia 为算时长扫全文件
                        PlaySource::Growing { path, .. } => {
                            // 渐进源永远是按路径现开的(`play_stream` 不会带句柄)
                            debug_assert!(opened.is_none(), "渐进源不接受调用方句柄");
                            // R5: 句柄在 Play 时刻就拿在手上(数据下完 `.part` 会被 rename),
                            // 首块数据没到也不在这里等 —— 建不成解码器就登记到 tick 重试,
                            // 命令线程立刻回去收 Pause/Stop/Seek/Volume。
                            let mut pending = PendingPlay {
                                track: spec.clone(),
                                file: File::open(path).ok(),
                                probed_len: std::fs::metadata(path).map(|m| m.len()).unwrap_or(0),
                                progressed_at: Instant::now(),
                            };
                            if let PendingOutcome::NotReady(e) =
                                attempt_pending_play(&mut control, &mut pending, &local)
                            {
                                log::info!("[playback] 等首块数据: {e}");
                                pending_play = Some(pending);
                            }
                            // 等首块的也算当前曲目, 以便登记待跳。
                            Some(spec)
                        }
                    };
                }
                Ok(Cmd::Pause) => resume_ramp = None,
                Ok(Cmd::Resume) => {
                    if control.user_resume() {
                        // 只有从暂停恢复才淡入，开播/重建不叠加斜坡。
                        resume_ramp = (local.fade_ms > 0).then(|| {
                            (
                                Instant::now(),
                                Duration::from_millis(local.fade_ms.min(5_000) as u64),
                            )
                        });
                    }
                }
                Ok(Cmd::Stop) => {
                    control.stop();
                    current = None;
                    // 还在等首块的起播也一并取消: stop 不得等首字节
                    pending_play = None;
                    planner.reset();
                    pos_base_ms = 0;
                }
                Ok(Cmd::Seek { position_ms, reply }) => {
                    // P-10 方案 B: 渐进期不再一律拒绝 —— 能跳就跳, 下完的源换个解码器再跳,
                    // 还在下的先登记成待跳并如实回"已排队"(下载完成后自动应用)。
                    let result: Result<SeekOutcome, PlaybackError> = match current.as_ref() {
                        None => Err(PlaybackError::Unsupported(
                            "当前没有可跳转的曲目: seek 已忽略".into(),
                        )),
                        Some(_) if pending_play.is_none() && !control.can_seek() => {
                            Err(PlaybackError::NoBackend("audio output disconnected".into()))
                        }
                        Some(track) => {
                            // 还没起播(等首块)时一律先登记待跳: 此时播放队列是空的,
                            // 直接去重建/跳转没有意义; 起播后 tick 分支会把待跳应用上去
                            let status = if pending_play.is_some() {
                                SourceStatus::Growing
                            } else {
                                current_status(track)
                            };
                            // 命令 FIFO 决定 seek 属于哪条 Play；跨 tick 的待跳必须带上该代次。
                            match planner.request_for(track.generation, &status, position_ms) {
                                Ok(SeekAction::Queue(_)) => Ok(SeekOutcome::Queued),
                                Ok(SeekAction::Rebuild(target) | SeekAction::Direct(target)) => {
                                    apply_rebuild(&mut control, &mut current, target, &local).map(
                                        |base| {
                                            pos_base_ms = base;
                                            SeekOutcome::Applied
                                        },
                                    )
                                }
                                Err(e) => Err(e),
                            }
                        }
                    };
                    record_seek_outcome(&state, &result);
                    // 待跳 / 能力变化都如实落到可轮询状态(UI 据此显示"已排队")
                    if let Ok(mut st) = state.lock() {
                        st.pending_seek_ms = planner.pending();
                        if let Some(track) = current.as_ref() {
                            st.seekable = current_status(track).is_seekable();
                        }
                    }
                    if let Some(tx) = reply {
                        let _ = tx.send(result);
                    }
                }
                Ok(Cmd::Volume(v)) => {
                    user_volume = v;
                    // 系统音量瞬时生效(拧音量键必须立刻响应), 但增益部分仍用限速后的当前值;
                    // 恢复淡入期间按斜坡比例缩放
                    control.player.set_volume(
                        effective_volume_db(user_volume, limiter.current_db())
                            * ramp_scale(&mut resume_ramp, Instant::now()),
                    );
                    if let Ok(mut st) = state.lock() {
                        st.volume = v;
                    }
                }
                Ok(Cmd::Configure(t)) => {
                    local = t;
                    if let Ok(mut shared) = tuning.lock() {
                        *shared = local.clone();
                    }
                    // 斜率可以运行期改(切"动态响度"): 不改当前值, 从当前位置按新斜率继续
                    limiter.set_slew(local.gain_slew_db_per_sec);
                    // 不在这里直接改音量: 目标增益已更新, 由循环尾部的 tick 按限速逐步逼近;
                    // EQ/淡入仍在下一首开始时套用(换曲时重新追加源)
                }
                #[cfg(test)]
                Ok(Cmd::Barrier(tx)) => barrier = Some(tx),
                Ok(Cmd::Shutdown) | Err(mpsc::RecvTimeoutError::Disconnected) => break,
                Err(mpsc::RecvTimeoutError::Timeout) => {}
            }

            // 增益限速 tick: 循环最多 200ms 醒一次, 用真实流逝时间算步长(命令到达会提前醒,
            // 不能固定按 200ms 算, 否则限速不精确)。只有目标增益在变时 step 才会真的移动。
            let now = Instant::now();
            let dt = (now - last_tick).as_secs_f32();
            last_tick = now;
            let applied_gain = limiter.step(local.gain_db, dt);
            // 恢复淡入斜坡: 线性 0→1 盖在最终音量上; 斜坡结束(或不存在)时 = 1.0 无影响
            control.player.set_volume(
                effective_volume_db(user_volume, applied_gain) * ramp_scale(&mut resume_ramp, now),
            );

            // R5: 等首块数据的起播重试(慢网起播)。只在**有新字节**或下载结束时才重新探测:
            // 空 `.part` 不会每 200ms 被扫一遍, 而命令线程始终停在 `recv_timeout` 上 ——
            // 所以等首块期间 Pause/Stop/Seek/Volume 照常响应。
            if let Some(mut pending) = pending_play.take() {
                let len = growing_len(&pending.track);
                let done = matches!(
                    current_status(&pending.track),
                    SourceStatus::GrowingComplete(_) | SourceStatus::GrowingFailed
                );
                if done || len > pending.probed_len {
                    if len > pending.probed_len {
                        pending.probed_len = len;
                        pending.progressed_at = Instant::now();
                    }
                    match attempt_pending_play(&mut control, &mut pending, &local) {
                        PendingOutcome::Started => {}
                        PendingOutcome::NotReady(e) => {
                            if done {
                                // 下载已结束(成功但数据不够解码 / 失败): 再等不会有新字节
                                eprintln!("[playback] stream decode failed: {e}");
                                current = None;
                                control.retire();
                                planner.reset();
                            } else {
                                pending_play = Some(pending);
                            }
                        }
                    }
                } else if pending.progressed_at.elapsed() > stall_limit() {
                    // 与 `GrowingFile` 的判死口径一致: 下载线程整个消失时不无限等
                    eprintln!(
                        "[playback] growing file stalled > {:?}, aborting this track",
                        stall_limit()
                    );
                    current = None;
                    control.retire();
                    planner.reset();
                } else {
                    pending_play = Some(pending);
                }
            }

            // P-10：首块和完整下载可能同一轮到达，先兑现本代次待跳，再允许队列出声。
            // 每条待跳只尝试一次；即使在中断中换源，也不改变协调器的恢复意图。
            control.poll();
            if let Some((generation, target)) = planner
                .pending
                .filter(|_| pending_play.is_none() && control.can_seek())
            {
                match current.as_ref().map(current_status) {
                    Some(SourceStatus::GrowingComplete(_) | SourceStatus::GrowingFailed)
                        if control
                            .coordinator
                            .handle(OutputEvent::DownloadCompleted { generation })
                            == OutputAction::ApplyDeferredUpgrade =>
                    {
                        planner.reset();
                        match apply_rebuild(&mut control, &mut current, target, &local) {
                            Ok(base) => pos_base_ms = base,
                            Err(e) => record_seek_outcome(&state, &Err(e)),
                        }
                    }
                    _ => {}
                }
            }

            // 打开设备、探测解码器、换源期间仍可能有系统通知到达。开声前再合并一次。
            control.poll();
            control.unmute_if_playing();
            // skip_one 是异步的。旧源离队前不能把旧的相对位置叠加到新基准。
            let pos = if control.player.len() > 1 {
                0
            } else {
                control.player.get_pos().as_millis() as u64
            };
            let empty = control.player.empty();
            let paused = control.player.is_paused();
            if let Ok(mut st) = state.lock() {
                if st.track_id.is_some() {
                    // 换源路径把解码器预先 seek 过, rodio 的相对计数要从基准补回来
                    st.position_ms = pos_base_ms.saturating_add(pos);
                    st.playing = control.coordinator.is_playing()
                        && control.output.connected()
                        && !mailbox.muted(control.coordinator.generation())
                        && !paused
                        && !empty;
                    if let Some(track) = current.as_ref() {
                        if !st.seekable {
                            st.seekable = current_status(track).is_seekable();
                        }
                    }
                    st.pending_seek_ms = planner.pending();
                }
            }
            #[cfg(test)]
            if let Some(tx) = barrier {
                let _ = tx.send(());
            }
        }
    }

    #[cfg(test)]
    mod growing_tests {
        use super::*;
        use std::io::{Read, Write};

        /// T2: 边下边播的"判死阈值"可配, 且不会被配成把正常慢网判死的值。
        #[test]
        fn stall_limit_is_configurable_with_a_floor() {
            // 默认 90s
            assert_eq!(stall_limit_from(None), Duration::from_secs(90));
            // 正常值生效
            assert_eq!(stall_limit_from(Some("45")), Duration::from_secs(45));
            // 前后空白可接受
            assert_eq!(stall_limit_from(Some(" 120 ")), Duration::from_secs(120));
            // 非数字/过小(小于 5s 会把正常慢网判死)⇒ 回落默认
            assert_eq!(stall_limit_from(Some("abc")), Duration::from_secs(90));
            assert_eq!(stall_limit_from(Some("1")), Duration::from_secs(90));
            assert_eq!(stall_limit_from(Some("0")), Duration::from_secs(90));
        }

        /// 造一个 16bit/mono/8kHz 的 WAV(只剩 header, data 由调用方按块追加).
        fn wav_header(samples: usize) -> Vec<u8> {
            let data_len = (samples * 2) as u32;
            let mut out = Vec::with_capacity(44);
            out.extend_from_slice(b"RIFF");
            out.extend_from_slice(&(36 + data_len).to_le_bytes());
            out.extend_from_slice(b"WAVEfmt ");
            out.extend_from_slice(&16u32.to_le_bytes()); // fmt chunk size
            out.extend_from_slice(&1u16.to_le_bytes()); // PCM
            out.extend_from_slice(&1u16.to_le_bytes()); // mono
            out.extend_from_slice(&8000u32.to_le_bytes()); // sample rate
            out.extend_from_slice(&16000u32.to_le_bytes()); // byte rate
            out.extend_from_slice(&2u16.to_le_bytes()); // block align
            out.extend_from_slice(&16u16.to_le_bytes()); // bits
            out.extend_from_slice(b"data");
            out.extend_from_slice(&data_len.to_le_bytes());
            out
        }

        fn temp_wav(tag: &str) -> (std::path::PathBuf, std::path::PathBuf) {
            let dir = std::env::temp_dir().join(format!(
                "ncm-growing-{tag}-{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_nanos())
                    .unwrap_or(0)
            ));
            std::fs::create_dir_all(&dir).unwrap();
            let path = dir.join("t.wav");
            (dir, path)
        }

        /// R10: 调用方交进来的句柄在文件被删/rename 之后仍然可读 —— 这就是
        /// "缓存命中(stat)与音频线程 open 之间被 `cache_enforce_limit` 删掉"的修法。
        #[test]
        fn caller_supplied_handle_survives_unlink() {
            let (dir, path) = temp_wav("r10-handle");
            let mut f = std::fs::File::create(&path).unwrap();
            f.write_all(&wav_header(16)).unwrap();
            f.flush().unwrap();
            drop(f);

            let handle = File::open(&path).unwrap();
            // 模拟缓存淘汰: 文件在"交给播放器之后"被删（POSIX 上 unlink 不影响已开句柄）
            std::fs::remove_file(&path).unwrap();
            assert!(!path.exists(), "文件确实已经没了");

            let mut opened = open_file_source(path.to_str().unwrap(), Some(handle))
                .expect("句柄还在手上, 不应该再按路径开");
            let mut head = [0u8; 4];
            opened.read_exact(&mut head).unwrap();
            assert_eq!(&head, b"RIFF", "句柄读到的仍是原 inode 的内容");

            let _ = std::fs::remove_dir_all(&dir);
        }

        /// R10 的另一半: 没带句柄且路径也不在了 ⇒ 如实报错(调用方据此回 `false`,
        /// `ncm-ffi` 的 `play_cached` 于是回落"重新下载并播"而不是静默无声)。
        #[test]
        fn missing_file_without_handle_is_an_error() {
            let (dir, path) = temp_wav("r10-missing");
            let err = open_file_source(path.to_str().unwrap(), None)
                .expect_err("打不开就必须报错, 不能假装已开播");
            assert_eq!(err.kind(), std::io::ErrorKind::NotFound);
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 边下边播的核心性质: 读到 EOF 时**阻塞**等新字节, 而不是当作播放结束.
        ///
        /// 场景: 文件先只有 header + 一半样本, 解码开始; 50ms 后另一个线程追加剩余
        /// 样本并置 done。断言的样本数必须是"全部"而不是"先到的一半".
        #[test]
        fn blocks_at_eof_until_more_bytes_arrive() {
            let (dir, path) = temp_wav("grow");
            let total_samples = 4000usize;
            let half = total_samples / 2;
            let mut f = std::fs::File::create(&path).unwrap();
            f.write_all(&wav_header(total_samples)).unwrap();
            f.write_all(&vec![0u8; half * 2]).unwrap();
            f.flush().unwrap();
            drop(f);

            let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let file = GrowingFile::open(path.to_str().unwrap(), Arc::clone(&done)).unwrap();
            let writer = {
                let path = path.clone();
                let done = Arc::clone(&done);
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(50));
                    let mut f = std::fs::OpenOptions::new()
                        .append(true)
                        .open(&path)
                        .unwrap();
                    f.write_all(&vec![0u8; (total_samples - half) * 2]).unwrap();
                    f.flush().unwrap();
                    done.store(true, std::sync::atomic::Ordering::Release);
                })
            };

            let mut decoder = Decoder::builder()
                .with_data(file)
                .with_seekable(false)
                .build()
                .expect("wav 应该能解");
            let mut got = 0usize;
            while decoder.next().is_some() {
                got += 1;
                assert!(got <= total_samples, "解出的样本数不应超过文件里的样本数");
            }
            writer.join().unwrap();
            assert_eq!(got, total_samples, "下载线程后来追加的半段也必须能播到");
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// done 置位后立刻返回 EOF(下载结束/失败时不能把音频线程晾住)
        #[test]
        fn returns_eof_once_done() {
            let (dir, path) = temp_wav("done");
            std::fs::write(&path, wav_header(8)).unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(true));
            let mut f = GrowingFile::open(path.to_str().unwrap(), done).unwrap();
            let mut buf = [0u8; 16];
            let mut total = 0usize;
            loop {
                let n = f.read(&mut buf).unwrap();
                if n == 0 {
                    break;
                }
                total += n;
            }
            assert_eq!(total, 44, "只有 header 时读到 44 字节就该结束");
            let _ = std::fs::remove_dir_all(&dir);
        }

        // ---- R5: 建解码器不得阻塞音频命令线程 ----

        /// R5 判据: 首块数据还没到时建解码器**不得阻塞**。
        ///
        /// 改动前这里的 `Decoder::build()` 会落进 `GrowingFile::read` 的 10ms 等待循环
        /// (上限 `stall_limit` 90s), 而调用它的正是**音频命令线程** —— 那段时间
        /// Pause/Stop/Seek/Volume 全排队, seek 的 1.5s 回执必然超时。
        #[test]
        fn build_growing_does_not_block_on_empty_part() {
            let (dir, path) = temp_wav("empty-part");
            std::fs::write(&path, b"").unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let started = Instant::now();
            let err = match build_growing(File::open(&path).unwrap(), Arc::clone(&done)) {
                Ok(_) => panic!("空文件不应该能建出解码器"),
                Err(e) => e,
            };
            let elapsed = started.elapsed();
            assert!(
                elapsed < Duration::from_secs(1),
                "建解码器必须立刻失败, 实测 {elapsed:?}"
            );
            assert!(!err.is_empty(), "失败原因要能传给调用方");
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 探测期读空必须立刻报 EOF, 不能进等待循环(这是上一条的根因)。
        #[test]
        fn probe_reads_report_eof_instead_of_waiting() {
            let (dir, path) = temp_wav("no-wait");
            std::fs::write(&path, b"").unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let mut file = GrowingFile::from_file(File::open(&path).unwrap(), done, false);
            let started = Instant::now();
            let mut buf = [0u8; 16];
            assert_eq!(file.read(&mut buf).unwrap(), 0, "探测期读空要立刻报 EOF");
            assert!(started.elapsed() < Duration::from_millis(500));
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 探测成功之后必须切回"阻塞等新字节": 否则播到已下载末尾就当整首播完。
        ///
        /// 场景与 [`blocks_at_eof_until_more_bytes_arrive`] 相同, 但走生产路径
        /// [`build_growing`] (探测期不等待), 断言的样本数必须是"全部"而不是先到的一半。
        #[test]
        fn build_growing_waits_for_later_bytes_after_probe_succeeds() {
            let (dir, path) = temp_wav("probe-then-wait");
            let total_samples = 4000usize;
            let half = total_samples / 2;
            let mut f = std::fs::File::create(&path).unwrap();
            f.write_all(&wav_header(total_samples)).unwrap();
            f.write_all(&vec![0u8; half * 2]).unwrap();
            f.flush().unwrap();
            drop(f);

            let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let mut decoder = build_growing(File::open(&path).unwrap(), Arc::clone(&done))
                .expect("头部到齐就该能建解码器");
            let writer = {
                let path = path.clone();
                let done = Arc::clone(&done);
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(50));
                    let mut f = std::fs::OpenOptions::new()
                        .append(true)
                        .open(&path)
                        .unwrap();
                    f.write_all(&vec![0u8; (total_samples - half) * 2]).unwrap();
                    f.flush().unwrap();
                    done.store(true, std::sync::atomic::Ordering::Release);
                })
            };
            let mut got = 0usize;
            while decoder.next().is_some() {
                got += 1;
            }
            writer.join().unwrap();
            assert_eq!(got, total_samples, "探测完之后必须继续阻塞等新字节");
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// R5: 等首块期间的起播重试 —— 首块没到不动播放队列, 到了才开播;
        /// 期间用户按的暂停不能被起播吞掉。
        #[test]
        fn pending_play_starts_on_first_bytes_and_keeps_user_pause() {
            let (dir, path) = temp_wav("pending");
            std::fs::write(&path, b"").unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let state = Arc::new(Mutex::new(PlayerState::default()));
            let local = PlaybackTuning::default();
            let mut control = Control::new(
                state.clone(),
                Arc::default(),
                |_, _: RetainedQueue| -> Result<(), String> { panic!("no bytes or user paused") },
            );
            let generation = control.begin();
            control.user_pause();
            let mut pending = PendingPlay {
                track: CurrentTrack {
                    generation,
                    seek_file: None,
                    track_id: 11,
                    source: PlaySource::Growing {
                        path: path.to_string_lossy().to_string(),
                        final_path: None,
                        done: Arc::clone(&done),
                    },
                    expected_duration_ms: Some(50),
                },
                file: Some(File::open(&path).unwrap()),
                probed_len: 0,
                progressed_at: Instant::now(),
            };

            // 首块还没到: 不建解码器, 也不往播放队列里塞东西
            assert!(matches!(
                attempt_pending_play(&mut control, &mut pending, &local),
                PendingOutcome::NotReady(_)
            ));
            assert!(control.player.empty(), "首块没到就不能开播");
            assert!(state.lock().unwrap().track_id.is_none());

            // 首块到达(同一个 inode 被下载线程追加了整首): 重试要真的开播
            let mut bytes = wav_header(400);
            bytes.extend(std::iter::repeat_n(0u8, 800));
            std::fs::write(&path, bytes).unwrap();
            assert!(matches!(
                attempt_pending_play(&mut control, &mut pending, &local),
                PendingOutcome::Started
            ));
            assert!(!control.player.empty(), "首块到达后要真的把源塞进队列");
            assert!(
                control.player.is_paused(),
                "等首块期间按的暂停不能被起播吞掉"
            );
            let st = state.lock().unwrap().clone();
            assert_eq!(st.track_id, Some(11));
            assert!(!st.playing, "暂停中起播不能报在播");
            assert!(!st.seekable, "渐进期的解码器仍然不可 seek");

            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 写一个完整的 16bit/mono/8kHz WAV(header + samples 个静音样本)
        fn full_wav(tag: &str, samples: usize) -> (std::path::PathBuf, std::path::PathBuf) {
            let (dir, path) = temp_wav(tag);
            let mut bytes = wav_header(samples);
            bytes.extend(std::iter::repeat_n(0u8, samples * 2));
            std::fs::write(&path, bytes).unwrap();
            (dir, path)
        }

        fn empty_chain() -> biquad::EqChain {
            biquad::EqChain::new(&ncm_domain::EqProfile::default(), 8000.0, 1)
        }

        /// EQ 包装层必须把 seek 透传给内层 decoder。
        ///
        /// `Source::try_seek` 的默认实现返回 `NotSupported`, 而 EqSource 以前没实现它,
        /// 于是**连完整落盘的文件都跳不动**(错误又被 `let _ =` 吞掉, 只是静默弹回)。
        #[test]
        fn eq_source_forwards_seek_to_seekable_decoder() {
            let (dir, path) = full_wav("eqseek", 4000);
            let decoder = Decoder::try_from(File::open(&path).unwrap()).expect("wav 应该能解");
            let mut src = EqSource::new(decoder, empty_chain());
            assert!(
                src.try_seek(Duration::from_millis(300)).is_ok(),
                "完整落盘文件必须能 seek(透传到 symphonia)"
            );
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 对照组: 不实现 `try_seek` 的包装层只能拿到默认实现 —— 直接 NotSupported。
        ///
        /// 这就是 P-10 之前的 EqSource(以及任何自己包一层 Source 的地方):
        /// 不管内层能不能 seek, 默认实现一律报不支持。所以**透传不是可选项**。
        struct NoSeekWrapper;

        impl Iterator for NoSeekWrapper {
            type Item = Sample;

            fn next(&mut self) -> Option<Self::Item> {
                None
            }
        }

        impl Source for NoSeekWrapper {
            fn current_span_len(&self) -> Option<usize> {
                None
            }

            fn channels(&self) -> ChannelCount {
                std::num::NonZero::new(1).unwrap()
            }

            fn sample_rate(&self) -> SampleRate {
                std::num::NonZero::new(8000).unwrap()
            }

            fn total_duration(&self) -> Option<Duration> {
                None
            }
        }

        #[test]
        fn source_without_forwarding_cannot_seek() {
            let err = NoSeekWrapper
                .try_seek(Duration::from_millis(300))
                .expect_err("默认实现必然拒绝 seek");
            assert!(matches!(err, SeekError::NotSupported { .. }));
        }

        // ---- P-10 方案 B: 渐进下载完成后换源(重建可 seek 解码器) ----

        /// 造一个 16bit/mono/8kHz WAV: 前 [quiet] 个样本静音, 其余是半幅方波。
        ///
        /// 换源后"一上来就有声音"就是解码器**真的从待跳位置开始**的证据(从文件开头
        /// 开始只会有静音), 比只看 state 里的数字强得多。
        pub(super) fn half_loud_wav(
            tag: &str,
            total: usize,
            quiet: usize,
        ) -> (std::path::PathBuf, std::path::PathBuf) {
            let (dir, path) = temp_wav(tag);
            let mut bytes = wav_header(total);
            for i in 0..total {
                let v: i16 = if i < quiet { 0 } else { 16_000 };
                bytes.extend_from_slice(&v.to_le_bytes());
            }
            std::fs::write(&path, bytes).unwrap();
            (dir, path)
        }

        /// 模拟声卡的混音器: 按 8kHz 的实时速率从队列抽样本。
        ///
        /// 没有声卡也能让 rodio 的暂停/位置计数/队列切换逻辑真的跑起来;
        /// 抽得比实时快会把 2s 的源瞬间播完, 就测不到"正在播的时候换源"了。
        fn spawn_drainer(
            mut out: impl Iterator<Item = Sample> + Send + 'static,
            stop: Arc<std::sync::atomic::AtomicBool>,
            sink: Arc<Mutex<Vec<f32>>>,
        ) -> std::thread::JoinHandle<()> {
            std::thread::spawn(move || {
                while !stop.load(std::sync::atomic::Ordering::Acquire) {
                    for _ in 0..160 {
                        if let Some(s) = out.next() {
                            if let Ok(mut v) = sink.lock() {
                                v.push(s);
                            }
                        }
                    }
                    std::thread::sleep(Duration::from_millis(20));
                }
            })
        }

        /// 等待 drainer 实际消费到指定数量的样本，而不是用固定墙钟延时猜测
        /// 音频线程何时完成换源。超时仍然使测试失败，不改变任何语义断言。
        fn wait_for_samples(sink: &Mutex<Vec<f32>>, minimum: usize) -> bool {
            let deadline = Instant::now() + Duration::from_secs(2);
            loop {
                if sink.lock().unwrap().len() >= minimum {
                    return true;
                }
                if Instant::now() >= deadline {
                    return false;
                }
                std::thread::sleep(Duration::from_millis(1));
            }
        }

        #[test]
        fn output_is_lazy_and_first_open_failure_is_retryable() {
            let (dir, path) = full_wav("lazy-output", 16000);
            let (send, opens) = mpsc::channel();
            let player = Player::with_backend(move |rx, state, tuning, mailbox| {
                let mut available = false;
                run_commands(rx, state, tuning, mailbox, |_, queue| {
                    send.send(()).unwrap();
                    if std::mem::replace(&mut available, true) {
                        Ok(queue)
                    } else {
                        Err("no device".into())
                    }
                });
                Ok(())
            });
            player.configure(PlaybackTuning::default());
            player.set_volume(0.4);
            player.resume();
            // seek 回执确保上面的命令已执行；轮询和空队列 Resume 均不能开设备。
            assert!(matches!(player.seek(0), Err(PlaybackError::Unsupported(_))));
            assert_eq!(player.state().volume, 0.4);
            assert!(!player.state().playing);
            let bad = dir.join("bad.wav");
            std::fs::write(&bad, b"not audio").unwrap();
            assert!(player
                .play_opened_file(1, bad.to_string_lossy(), File::open(&bad).unwrap())
                .should_redownload());
            assert!(opens.try_recv().is_err());
            let play =
                || player.play_opened_file(2, path.to_string_lossy(), File::open(&path).unwrap());
            assert_eq!(
                play(),
                PlayOpenOutcome::OutputUnavailable("no device".into())
            );
            assert!(!player.state().playing);
            assert_eq!(player.state().output_error.as_deref(), Some("no device"));
            assert_eq!(play(), PlayOpenOutcome::Started);
            assert!(player.state().playing);
            assert_eq!(player.state().output_error, None);
            assert_eq!(opens.try_iter().count(), 2);
            drop(player);
            let _ = std::fs::remove_dir_all(dir);
        }

        #[test]
        fn output_rebuild_failure_preserves_queue_for_explicit_retry() {
            use rodio::CpalErrorKind::{DeviceChanged, StreamInvalidated};
            let (dir, path) = full_wav("retry-output", 16000);
            let (send, opens) = mpsc::channel();
            let player = Player::with_backend(move |rx, state, tuning, mailbox| {
                let mut attempt = 0;
                run_commands(rx, state, tuning, mailbox, |signal, queue| {
                    attempt += 1;
                    send.send(signal).unwrap();
                    if attempt == 2 {
                        Err("reset failed".into())
                    } else {
                        // 模拟不再拉样本的设备；若重建中调用 clear()，此测试将超时。
                        Ok(queue)
                    }
                });
                Ok(())
            });
            let signal = || opens.recv_timeout(Duration::from_secs(2)).unwrap();
            let wait = |ready: fn(PlayerState) -> bool| {
                let deadline = Instant::now() + Duration::from_secs(2);
                while !ready(player.state()) {
                    assert!(Instant::now() < deadline, "{:?}", player.state());
                    std::thread::sleep(Duration::from_millis(5));
                }
            };
            assert_eq!(
                player.play_opened_file(7, path.to_string_lossy(), File::open(&path).unwrap()),
                PlayOpenOutcome::Started
            );
            let old = signal();
            old.notify(StreamInvalidated);
            let failed = signal();
            wait(|s| !s.playing && s.output_error.as_deref() == Some("reset failed"));
            assert!(matches!(player.seek(0), Err(PlaybackError::NoBackend(_))));
            player.resume();
            let live = signal();
            wait(|s| s.track_id == Some(7) && s.playing && s.output_error.is_none());
            old.notify(DeviceChanged);
            failed.notify(DeviceChanged);
            live.notify(StreamInvalidated);
            let rebuilt = signal();
            wait(|s| s.playing && s.track_id == Some(7));
            // 路由丢失不能自动切换设备重播，且 Stop 不等旧设备。
            rebuilt.notify(DeviceChanged);
            wait(|s| !s.playing && s.output_error.is_some());
            player.stop();
            assert!(matches!(player.seek(0), Err(PlaybackError::Unsupported(_))));
            assert!(opens.try_recv().is_err());
            drop(player);
            let _ = std::fs::remove_dir_all(dir);
        }

        /// 让命令线程在处理首条 Play 前停住, 确保它直到调用方超时才有机会起播。
        #[test]
        fn late_cached_play_stays_silent_and_does_not_stop_the_next_track() {
            let (dir, path) = half_loud_wav("late-play", 16_000, 0);
            let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let sink = Arc::new(Mutex::new(Vec::new()));
            let drain_stop = Arc::clone(&stop);
            let drain_sink = Arc::clone(&sink);
            let (send, drainers) = mpsc::channel();
            let (go, wait) = mpsc::channel();
            let player = Player::with_backend(move |rx, state, tuning, mailbox| {
                wait.recv().unwrap();
                run_commands(rx, state, tuning, mailbox, |_, out| {
                    send.send(spawn_drainer(out, drain_stop.clone(), drain_sink.clone()))
                        .unwrap();
                    Ok(())
                });
                Ok(())
            });
            let outcome = player.play_opened_file_timeout(
                1,
                path.to_string_lossy().into_owned(),
                File::open(&path).unwrap(),
                Duration::from_millis(30),
            );
            assert_eq!(outcome, PlayOpenOutcome::ReplyTimeout);
            go.send(()).unwrap();
            // seek 的回执是命令队列屏障: 迟到的源不得留下 current 或可恢复的声音。
            player.resume();
            assert!(matches!(player.seek(0), Err(PlaybackError::Unsupported(_))));
            assert_eq!(player.state().track_id, None);
            assert!(!player.state().playing);
            assert!(sink.lock().unwrap().iter().all(|&s| s == 0.0));

            let play = |id| {
                player.play_opened_file(id, path.to_string_lossy(), File::open(&path).unwrap())
            };
            assert_eq!(play(2), PlayOpenOutcome::Started);
            let st = player.state();
            assert_eq!(st.track_id, Some(2));
            assert!(st.playing && st.seekable);
            assert_eq!(st.duration_ms, 2000);
            assert!(st.seek_error.is_none());
            let bad = dir.join("bad.wav");
            std::fs::write(&bad, b"not audio").unwrap();
            let failed =
                player.play_opened_file(3, bad.to_string_lossy(), File::open(&bad).unwrap());
            assert!(matches!(failed, PlayOpenOutcome::CacheUnreadable(_)));
            assert_eq!(player.state().track_id, None);
            assert!(!player.state().playing);
            drop(player);
            stop.store(true, std::sync::atomic::Ordering::Release);
            for drainer in drainers {
                drainer.join().unwrap();
            }
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// ②③ 换源后位置 == 待跳位置, 且播放状态/内容都对得上。
        #[test]
        fn upgrade_applies_pending_position_and_keeps_playing() {
            // 2 秒的曲目, 前 1 秒静音: 待跳 1.2s 落在"有声音"的后半段
            let (dir, final_path) = half_loud_wav("swap", 16_000, 8_000);
            let part = dir.join("t.part");
            std::fs::copy(&final_path, &part).unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(true));

            let state = Arc::new(Mutex::new(PlayerState::default()));
            let (player, out) = RodioPlayer::new();
            let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let sink = Arc::new(Mutex::new(Vec::<f32>::new()));
            let drainer = spawn_drainer(out, Arc::clone(&stop), Arc::clone(&sink));

            // 渐进期的源: 非 seekable 解码器 + 1ms 淡入(与生产路径一致)
            let growing = Decoder::builder()
                .with_data(GrowingFile::open(part.to_str().unwrap(), Arc::clone(&done)).unwrap())
                .with_seekable(false)
                .build()
                .expect("wav 应该能解");
            append_source(
                &player,
                growing,
                &PlaybackTuning::default(),
                Duration::from_millis(1),
            );
            player.play();
            let spec = CurrentTrack {
                generation: RequestGeneration::default(),
                seek_file: None,
                track_id: 7,
                source: PlaySource::Growing {
                    path: part.to_string_lossy().to_string(),
                    final_path: Some(final_path.to_string_lossy().to_string()),
                    done: Arc::clone(&done),
                },
                expected_duration_ms: Some(2_000),
            };

            // 先让渐进源真的播一会儿(否则测的是"换掉一条没在播的源")
            std::thread::sleep(Duration::from_millis(120));
            let before = sink.lock().unwrap().len();
            assert!(before > 0, "渐进期的源应该在被消费");
            assert!(!player.empty(), "换源前必须还在播");

            let target_ms = 1_200;
            upgrade_to_complete(
                &player,
                &spec,
                final_path.to_str().unwrap(),
                target_ms,
                &PlaybackTuning::default(),
                &state,
            )
            .expect("完整文件应该能换源");
            // 以换源返回时的样本计数作为新源观测起点, 避免旁路探测/重建耗时
            // 被算进换源后的相对进度或内容窗口。
            let after_upgrade = sink.lock().unwrap().len();
            // 以内容样本数推进到断言所需的完整窗口(400..2800), 不以固定墙钟
            // 延时假定 Darwin 音频队列已经开始消费。这样既保留位置范围断言,
            // 也保留换源后的内容断言, 只消除调度/起播延迟造成的偶发红。
            assert!(
                wait_for_samples(&sink, after_upgrade + 2_800),
                "换源后必须实际消费完内容断言所需的样本窗口"
            );

            // ② 位置 == 待跳位置(进度条不会弹回原处)
            let st = state.lock().unwrap().clone();
            assert_eq!(st.position_ms, target_ms, "换源后位置必须等于待跳位置");
            assert_eq!(st.track_id, Some(7));
            assert!(st.seekable, "换完源就是可 seek 的了");
            assert!(st.pending_seek_ms.is_none());
            assert_eq!(st.duration_ms, 2_000, "完整文件能算出真实时长");
            // rodio 的相对位置从 0 开始(基准由调用方补), 没有双重计数
            let rel = player.get_pos().as_millis();
            assert!(
                (50..600).contains(&rel),
                "相对位置应该只算了换源之后的, 实测 {rel}ms"
            );

            // ③ 播放状态不变
            assert!(!player.is_paused(), "换源不能把播放变成暂停");
            assert!(st.playing, "state 也要报在播");

            // 停止并 join 后再取样本快照: 不让断言持有 sink 锁阻塞 drainer。
            stop.store(true, std::sync::atomic::Ordering::Release);
            drainer.join().unwrap();

            // 内容: 跳过 25ms 换源淡入后应该立刻有声音(证明从 1.2s 开始, 不是从 0)
            {
                let samples = sink.lock().unwrap();
                let after = &samples[after_upgrade.min(samples.len())..];
                assert!(
                    after.iter().skip(400).take(2_400).any(|s| s.abs() > 0.1),
                    "换源后必须从待跳位置(有声段)开始解码"
                );
            }
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// ③ 暂停中换源不能把曲目"放"起来。
        #[test]
        fn upgrade_preserves_paused_state() {
            let (dir, final_path) = half_loud_wav("swap-paused", 16_000, 8_000);
            let part = dir.join("t.part");
            std::fs::copy(&final_path, &part).unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(true));

            let state = Arc::new(Mutex::new(PlayerState::default()));
            let (player, out) = RodioPlayer::new();
            let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let sink = Arc::new(Mutex::new(Vec::<f32>::new()));
            let drainer = spawn_drainer(out, Arc::clone(&stop), Arc::clone(&sink));

            let growing = Decoder::builder()
                .with_data(GrowingFile::open(part.to_str().unwrap(), Arc::clone(&done)).unwrap())
                .with_seekable(false)
                .build()
                .expect("wav 应该能解");
            append_source(
                &player,
                growing,
                &PlaybackTuning::default(),
                Duration::from_millis(1),
            );
            player.play();
            std::thread::sleep(Duration::from_millis(60));
            player.pause();
            let spec = CurrentTrack {
                generation: RequestGeneration::default(),
                seek_file: None,
                track_id: 9,
                source: PlaySource::Growing {
                    path: part.to_string_lossy().to_string(),
                    final_path: Some(final_path.to_string_lossy().to_string()),
                    done: Arc::clone(&done),
                },
                expected_duration_ms: Some(2_000),
            };

            upgrade_to_complete(
                &player,
                &spec,
                final_path.to_str().unwrap(),
                800,
                &PlaybackTuning::default(),
                &state,
            )
            .expect("完整文件应该能换源");
            std::thread::sleep(Duration::from_millis(80));

            assert!(player.is_paused(), "换源不能把暂停的曲目放起来");
            let st = state.lock().unwrap().clone();
            assert!(!st.playing);
            assert_eq!(st.position_ms, 800, "暂停时位置也要落在待跳位置上");

            stop.store(true, std::sync::atomic::Ordering::Release);
            drainer.join().unwrap();
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 换源只在"完整文件能打开且能 seek 到目标"时才动当前播放:
        /// 文件不存在时必须原地失败, 不能把正在播的源打断。
        #[test]
        fn upgrade_keeps_current_source_when_complete_file_is_unusable() {
            let (dir, final_path) = half_loud_wav("swap-bad", 8_000, 0);
            let done = Arc::new(std::sync::atomic::AtomicBool::new(true));
            let state = Arc::new(Mutex::new(PlayerState::default()));
            let (player, out) = RodioPlayer::new();
            let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let sink = Arc::new(Mutex::new(Vec::<f32>::new()));
            let drainer = spawn_drainer(out, Arc::clone(&stop), Arc::clone(&sink));

            let growing = Decoder::builder()
                .with_data(
                    GrowingFile::open(final_path.to_str().unwrap(), Arc::clone(&done)).unwrap(),
                )
                .with_seekable(false)
                .build()
                .expect("wav 应该能解");
            append_source(
                &player,
                growing,
                &PlaybackTuning::default(),
                Duration::from_millis(1),
            );
            player.play();
            let spec = CurrentTrack {
                generation: RequestGeneration::default(),
                seek_file: None,
                track_id: 3,
                source: PlaySource::File(final_path.to_string_lossy().to_string()),
                expected_duration_ms: None,
            };

            let missing = dir.join("nope.mp3");
            let err = upgrade_to_complete(
                &player,
                &spec,
                missing.to_str().unwrap(),
                500,
                &PlaybackTuning::default(),
                &state,
            )
            .expect_err("文件不存在必须报错");
            assert!(matches!(err, PlaybackError::Io(_)));
            // 当前播放没被打断: 队列里还有源, 播放态没变
            assert!(!player.empty(), "换源失败不能把正在播的源清掉");
            assert!(!player.is_paused());

            stop.store(true, std::sync::atomic::Ordering::Release);
            drainer.join().unwrap();
            let _ = std::fs::remove_dir_all(&dir);
        }

        // ---- ThreadedSource: 解码/磁盘 IO 不在音频回调线程上做 ----

        /// 计数 + 记账线程的 `Read` 包装: 每次 `read` 都记下**是哪个线程**在读.
        struct CountingRead<R> {
            inner: R,
            reads: Arc<std::sync::atomic::AtomicUsize>,
            threads: Arc<Mutex<Vec<std::thread::ThreadId>>>,
        }

        impl<R: std::io::Read> std::io::Read for CountingRead<R> {
            fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
                self.reads
                    .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                self.threads
                    .lock()
                    .unwrap()
                    .push(std::thread::current().id());
                self.inner.read(buf)
            }
        }

        impl<R: std::io::Seek> std::io::Seek for CountingRead<R> {
            fn seek(&mut self, pos: std::io::SeekFrom) -> std::io::Result<u64> {
                self.inner.seek(pos)
            }
        }

        /// R2 的核心判据: 消费侧 `next()` **一次 `Read` 都不做** —— 读盘/解码全在解码线程上。
        ///
        /// 断言方式刻意选"记账读线程"而不是"计数不变": 计数会与解码线程的预读赛跑,
        /// 而线程身份是确定性的 —— 只要有任何一次 `read` 落到调用线程, 这条就红。
        #[test]
        fn threaded_source_never_reads_on_the_caller_thread() {
            // 够大: 消费 100k 样本必然越过 symphonia 建解码器时预读的那一小段缓冲,
            // 于是"之后还有没有读盘"才测得出来
            let total = 800_000usize; // 8kHz mono = 100s
            let mut bytes = wav_header(total);
            for i in 0..total {
                let v: i16 = if i % 2 == 0 { 1_000 } else { -1_000 };
                bytes.extend_from_slice(&v.to_le_bytes());
            }
            let reads = Arc::new(std::sync::atomic::AtomicUsize::new(0));
            let threads = Arc::new(Mutex::new(Vec::<std::thread::ThreadId>::new()));
            let counting = CountingRead {
                inner: std::io::Cursor::new(bytes),
                reads: Arc::clone(&reads),
                threads: Arc::clone(&threads),
            };
            let decoder = Decoder::builder()
                .with_data(counting)
                .build()
                .expect("内存 wav 应该能解");
            // 建解码器的探测(symphonia 扫 marker)本来就在调用线程上做 —— 那是
            // `probe_growing` 的既定语义; 到这里之后的读取必须全部发生在解码线程。
            threads.lock().unwrap().clear();
            reads.store(0, std::sync::atomic::Ordering::Relaxed);
            let mut src = ThreadedSource::seekable(decoder).unwrap();

            let caller = std::thread::current().id();
            let mut got = 0usize;
            while got < 100_000 {
                match src.next() {
                    Some(_) => got += 1,
                    None => panic!("解码线程不该在 100k 个样本前结束"),
                }
            }
            assert_eq!(got, 100_000);
            assert!(
                reads.load(std::sync::atomic::Ordering::Relaxed) > 0,
                "解码线程必须真的读过盘(否则这条测不到东西)"
            );
            let seen = threads.lock().unwrap();
            assert!(
                seen.iter().all(|id| *id != caller),
                "消费侧线程上出现了 {} 次 Read —— 解码又回到音频回调线程了",
                seen.iter().filter(|id| **id == caller).count()
            );
        }

        /// 源暂时没数据时 `next()` **不得阻塞**: 吐静音(0.0),
        /// 这样 `Player::clear()` 的 `sleep_until_end` 不会被卡住(弱网切歌/暂停的关键)。
        #[test]
        fn threaded_source_returns_silence_instead_of_blocking_when_starved() {
            /// 永远攒不满一块的源: `next()` 阻塞在闸门上, 由测试最后放行(结束线程)。
            struct GatedSource {
                gate: mpsc::Receiver<()>,
            }
            impl Iterator for GatedSource {
                type Item = Sample;
                fn next(&mut self) -> Option<Sample> {
                    let _ = self.gate.recv();
                    None
                }
            }
            impl Source for GatedSource {
                fn current_span_len(&self) -> Option<usize> {
                    None
                }
                fn channels(&self) -> ChannelCount {
                    std::num::NonZero::new(2).unwrap()
                }
                fn sample_rate(&self) -> SampleRate {
                    std::num::NonZero::new(44_100).unwrap()
                }
                fn total_duration(&self) -> Option<Duration> {
                    None
                }
            }

            let (gate_tx, gate_rx) = mpsc::channel();
            let mut src = ThreadedSource::seekable(GatedSource { gate: gate_rx }).unwrap();
            let started = Instant::now();
            for i in 0..16 {
                assert_eq!(
                    src.next(),
                    Some(0.0),
                    "第 {i} 个样本: 没数据时必须吐静音而不是阻塞"
                );
            }
            let elapsed = started.elapsed();
            assert!(
                elapsed < Duration::from_millis(100),
                "16 个样本不应等数据, 实测 {elapsed:?}"
            );
            drop(src);
            drop(gate_tx); // 放行解码线程, 让它自己退出
        }

        /// 完整文件的 seek 必须真的转发给解码线程, 且 seek 之前攒下的旧块要丢掉
        /// (否则拖进度条会先播回跳转前的位置)。
        #[test]
        fn threaded_source_seek_forwards_and_discards_stale_blocks() {
            // 前 0.4s 静音, 后 0.6s 满幅(16bit/mono/8kHz)
            let (dir, path) = half_loud_wav("threaded-seek", 8_000, 3_200);
            let decoder = Decoder::try_from(File::open(&path).unwrap()).expect("wav 应该能解");
            let mut src = ThreadedSource::seekable(decoder).unwrap();

            // 先消费一点(此时全是静音), 让通道里攒下"跳转前"的块
            for _ in 0..64 {
                assert_eq!(src.next(), Some(0.0), "前 0.4s 应该都是静音");
            }
            src.try_seek(Duration::from_millis(600))
                .expect("完整文件必须可以 seek(FadeIn/EqSource 都透传这一层)");

            // seek 之后应当**很快**看到满幅样本: 允许通道瞬时排空带来的少量静音,
            // 但绝不允许回到开头那 3200 个静音样本(那说明旧块没丢)
            let mut silent_prefix = 0usize;
            let deadline = Instant::now() + Duration::from_secs(2);
            let mut found = false;
            while Instant::now() < deadline {
                match src.next() {
                    Some(v) if v.abs() > 0.1 => {
                        found = true;
                        break;
                    }
                    Some(_) => silent_prefix += 1,
                    None => break,
                }
                if silent_prefix.is_multiple_of(64) {
                    // 解码线程还要现读一小段, 让出时间片(消费侧本身是永不阻塞的)
                    std::thread::sleep(Duration::from_millis(2));
                }
            }
            assert!(found, "seek 到 0.6s 后应该立刻听到满幅样本(没等到)");
            assert!(
                silent_prefix < 2_500,
                "seek 后先走了 {silent_prefix} 个静音样本 —— 回到了开头那段, 旧块没丢"
            );
            let _ = std::fs::remove_dir_all(&dir);
        }

        /// 渐进源的 `try_seek` 必须**立刻**报不支持: 解码线程可能正阻塞在等下载,
        /// 转过去就是拿音频回调线程去等网络(渐进期 seek 走 `apply_rebuild` 重建)。
        #[test]
        fn threaded_growing_source_rejects_seek_without_blocking() {
            let (dir, path) = temp_wav("threaded-growing-seek");
            let mut bytes = wav_header(400);
            bytes.extend_from_slice(&vec![0u8; 400 * 2]);
            std::fs::write(&path, bytes).unwrap();
            let done = Arc::new(std::sync::atomic::AtomicBool::new(true));
            let mut src = build_growing_threaded(File::open(&path).unwrap(), Arc::clone(&done))
                .expect("数据齐了就该能建解码器");

            let started = Instant::now();
            let err = src.try_seek(Duration::from_millis(50)).unwrap_err();
            assert!(
                matches!(err, SeekError::NotSupported { .. }),
                "渐进源应报 NotSupported, 实测 {err:?}"
            );
            assert!(
                started.elapsed() < Duration::from_millis(100),
                "渐进源 seek 不能去等解码线程(它在等下载), 实测 {:?}",
                started.elapsed()
            );
            drop(src);
            let _ = std::fs::remove_dir_all(&dir);
        }
    }

    /// 淡入包络的单测(不需要声卡/音频设备)。
    ///
    /// 用户反馈 #3「选了淡入淡出, 听感上似乎没生效」的**可证伪判据**就在这里:
    /// 设置 fade_ms=200 时, 追加后的源前 200ms 幅度必须从 0 线性升到原值 ——
    /// 直接量样本, 不听感。桌面的淡入是**样本级**的(rodio 在源上做线性增益斜坡),
    /// 所以这段构造就是桌面真实播放的路径([`start_source`] / [`upgrade_to_complete`]
    /// 都经 [`tuned_source`])。
    #[cfg(test)]
    mod fade_tests {
        use super::*;
        use core::num::NonZero;
        use rodio::buffer::SamplesBuffer;

        const RATE: u32 = 8_000;

        /// 恒定 1.0 的源: 输出包络 = 淡入增益本身, 便于直接读幅度。
        fn const_source(samples: usize) -> SamplesBuffer {
            SamplesBuffer::new(
                NonZero::new(1u16).unwrap(),
                NonZero::new(RATE).unwrap(),
                vec![1.0 as Sample; samples],
            )
        }

        fn envelope(tuning: &PlaybackTuning, fade: Duration, samples: usize) -> Vec<Sample> {
            tuned_source(const_source(samples), tuning, fade)
                .take(samples)
                .collect()
        }

        /// 核心判据(2026-11-23 修订): **开播不淡入** —— 即使 fade_ms=200/1000,
        /// 曲目开头的包络也必须是满幅, 不能把歌曲前 1s 盖成静音。
        #[test]
        fn track_start_does_not_fade_in_even_with_long_user_fade() {
            for ms in [200u32, 1_000, 5_000] {
                let tuning = PlaybackTuning {
                    fade_ms: ms,
                    ..Default::default()
                };
                let s = envelope(&tuning, INSTANT_FADE, 64);
                // 1ms 兜底斜坡: 8kHz 下 8 个样本就得满幅, 之后全是原值
                for (i, v) in s[8..64].iter().enumerate() {
                    assert!(
                        (v - 1.0).abs() < 1e-4,
                        "fade_ms={ms} 时开播第 {i} 个样本应满幅(开播不淡入), 实测 {v}"
                    );
                }
            }
        }

        /// R8: EQ 关闭(空曲线/无 preamp)时 `EqSource` 必须走旁路 ——
        /// 实时线程上不再逐样本 `% channels` + 增益 + clamp, 样本逐位原样透传。
        #[test]
        fn eq_source_bypasses_when_chain_is_passthrough() {
            let empty = ncm_domain::EqProfile::default();
            let chain = biquad::EqChain::new(&empty, 8_000.0, 2);
            let mut src = EqSource::new(const_source(4), chain);
            assert!(src.bypass, "空曲线必须走旁路");
            let got: Vec<Sample> = src.by_ref().take(4).collect();
            assert_eq!(got, vec![1.0, 1.0, 1.0, 1.0]);

            // 有 preamp 就不再是旁路(必须逐样本处理)
            let shaped = ncm_domain::EqProfile::parse("Preamp: -6 dB\n").unwrap();
            let chain = biquad::EqChain::new(&shaped, 8_000.0, 1);
            let mut src = EqSource::new(const_source(2), chain);
            assert!(!src.bypass, "有增益的曲线不能旁路");
            assert!(src.next().unwrap() < 0.9, "preamp 必须真的作用在样本上");
        }

        /// 用户设置的淡入真正生效的地方是**暂停恢复**: 斜坡包络由 [`ramp_scale`] 给出,
        /// 线性 0→1 over fade_ms, 结束后固化在 1.0。
        #[test]
        fn resume_ramp_goes_linearly_from_zero_to_full_over_fade_ms() {
            // 按同一时钟的明确采样点测包络，避免把线程唤醒延迟算进半程。
            let start = Instant::now();
            let mut ramp = Some((start, Duration::from_millis(200)));
            for (ms, expected) in [(0, 0.0), (50, 0.25), (100, 0.5), (150, 0.75), (200, 1.0)] {
                let now = start + Duration::from_millis(ms);
                assert_eq!(ramp_scale(&mut ramp, now), expected, "淡入 {ms}ms");
            }
            assert!(ramp.is_none(), "斜坡结束后应被清空");
            let later = start + Duration::from_millis(230);
            assert_eq!(ramp_scale(&mut ramp, later), 1.0, "无斜坡时恒为 1.0");
        }

        /// fade_ms=0 ⇒ 恢复也不淡入(瞬时); 斜坡从未被建立。
        #[test]
        fn zero_fade_means_no_resume_ramp() {
            let mut no_ramp: Option<(Instant, Duration)> = None;
            assert_eq!(ramp_scale(&mut no_ramp, Instant::now()), 1.0);
        }

        /// 防爆音不回归: 换源用的 [`SWAP_FADE`](25ms)即使和用户的长淡入无关, 也必须
        /// 从 0 起、25ms 内升到满幅 —— 它是"波形不连续 → 爆音"的唯一防线。
        #[test]
        fn swap_fade_still_ramps_from_silence_to_avoid_clicks() {
            let tuning = PlaybackTuning {
                fade_ms: 1_000,
                ..Default::default()
            };
            let s = envelope(&tuning, SWAP_FADE, 400);
            assert!(s[0].abs() < 1e-6, "换源后半场起点必须是 0(防爆音)");
            // 25ms = 200 个样本: 100ms 处 = 0.5, 之后满幅(换源用的是 SWAP_FADE 不是用户值)
            assert!((s[100] - 0.5).abs() < 0.01, "实测 {}", s[100]);
            for (i, v) in s[200..400].iter().enumerate() {
                assert!((v - 1.0).abs() < 1e-4, "第 {i} 个样本应满幅, 实测 {v}");
            }
        }
    }
}

// Android 等交给平台层(Media3)，这里只保留同名 API 的桩。
#[cfg(not(any(
    target_os = "linux",
    target_os = "windows",
    target_os = "macos",
    target_os = "ios"
)))]
mod backend {
    use super::*;

    pub fn run(
        _rx: &mpsc::Receiver<Cmd>,
        _state: Arc<Mutex<PlayerState>>,
        _tuning: Arc<Mutex<PlaybackTuning>>,
        _mailbox: Arc<OutputMailbox>,
    ) -> Result<(), String> {
        Err("no backend for this platform (Android uses Media3)".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// P-10 方案 A 的兜底(`check_seek` / `record_seek_outcome`)仍然要**如实**工作。
    ///
    /// 方案 B 之后渐进期 seek 会先登记成待跳(见下面的 planner 测试), 只有"确定兑现
    /// 不了"的情形才走这里 —— 拒绝理由必须同时进日志与可轮询状态, 不能静默。
    #[test]
    fn check_seek_rejects_growing_source_and_records_reason() {
        // 判据来自 PlaySource 本身: File 可 seek, Growing 不可(解码器 with_seekable(false))
        assert!(PlaySource::File("/tmp/a.flac".into()).seekable());
        let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let growing = PlaySource::Growing {
            path: "/tmp/a.part".into(),
            final_path: None,
            done,
        };
        assert!(!growing.seekable());

        // 兜底拒绝: Unsupported, 且带上给用户看的原因
        let err = check_seek(growing.seekable(), 42_000).expect_err("渐进期 seek 必须被拒");
        assert!(matches!(err, PlaybackError::Unsupported(_)));
        assert!(err.to_string().contains("暂不可跳转"));

        // 失败的 seek 要在可轮询状态里留下原因(以前这里是静默的)
        let state = Mutex::new(PlayerState {
            seekable: false,
            ..Default::default()
        });
        record_seek_outcome(&state, &Err(err));
        assert!(state
            .lock()
            .unwrap()
            .seek_error
            .as_deref()
            .unwrap_or_default()
            .contains("暂不可跳转"));

        // 之后一次成功的 seek 清掉残留, 不让 UI 一直停在错误态
        record_seek_outcome(&state, &Ok(SeekOutcome::Applied));
        assert!(state.lock().unwrap().seek_error.is_none());

        // 可 seek 的源(完整落盘文件)直接放行
        assert!(check_seek(true, 42_000).is_ok());
    }

    /// P-10 方案 B ①: 渐进期 seek **先登记(『已排队』), 不是失败**; 其它档位的决策不变。
    #[test]
    fn seek_planner_queues_growing_and_directs_seekable() {
        let mut planner = SeekPlanner::new();
        assert_eq!(planner.pending(), None);

        // ① 渐进期: 登记待跳, 返回 Queue(绝不是 Err)
        let action = planner
            .request(&SourceStatus::Growing, 42_000)
            .expect("登记待跳不该失败");
        assert_eq!(action, SeekAction::Queue(42_000));
        assert_eq!(planner.pending(), Some(42_000));

        // 后到的 seek 覆盖先到的(UI 只关心"最终拖到哪")
        assert_eq!(
            planner.request(&SourceStatus::Growing, 60_000).unwrap(),
            SeekAction::Queue(60_000)
        );
        assert_eq!(planner.pending(), Some(60_000));

        // 下载完成后: 决策变成"用完整文件重建解码器, 再跳到目标"
        assert_eq!(
            planner
                .request(&SourceStatus::GrowingComplete("/tmp/a.mp3".into()), 5_000)
                .unwrap(),
            SeekAction::Rebuild(5_000)
        );
        assert_eq!(planner.pending(), None, "能立刻兑现时不留待跳");

        // ④ 没有待跳的日子一切照旧: 完整文件直接下发给 rodio
        assert_eq!(
            planner.request(&SourceStatus::Seekable, 1_000).unwrap(),
            SeekAction::Direct(1_000)
        );
        assert_eq!(planner.pending(), None);

        // 下载失败: 如实报错(不能假装排队, 否则 UI 会一直等一个永不发生的跳转)
        let err = planner
            .request(&SourceStatus::GrowingFailed, 2_000)
            .expect_err("下载失败必须报错");
        assert!(matches!(err, PlaybackError::Unsupported(_)));
        assert_eq!(planner.pending(), None);
    }

    /// 渐进源分级: 没下完 → Growing; 下完且完整文件在 → GrowingComplete;
    /// 下完但文件没了(下载失败/被清理) → GrowingFailed。
    #[test]
    fn resolve_source_status_tracks_download_completion() {
        let dir = std::env::temp_dir().join(format!(
            "ncm-status-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0)
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let part = dir.join("t.part");
        let final_path = dir.join("t.mp3");
        std::fs::write(&part, vec![0u8; 64]).unwrap();
        let done = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let src = PlaySource::Growing {
            path: part.to_string_lossy().to_string(),
            final_path: Some(final_path.to_string_lossy().to_string()),
            done: Arc::clone(&done),
        };

        assert_eq!(resolve_source_status(&src), SourceStatus::Growing);
        assert!(!resolve_source_status(&src).is_seekable());

        // done 已置位但完整文件还没就位(下载失败时就是这样) → 不能假装能跳
        done.store(true, std::sync::atomic::Ordering::Release);
        assert_eq!(resolve_source_status(&src), SourceStatus::GrowingFailed);

        // 完整文件就位 → 可重建
        std::fs::write(&final_path, vec![0u8; 128]).unwrap();
        assert_eq!(
            resolve_source_status(&src),
            SourceStatus::GrowingComplete(final_path.to_string_lossy().to_string())
        );
        assert!(resolve_source_status(&src).is_seekable());

        // 完整落盘文件永远是 Seekable, 行为与方案 A 之前一致
        assert_eq!(
            resolve_source_status(&PlaySource::File("/tmp/a.mp3".into())),
            SourceStatus::Seekable
        );
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn state_starts_empty() {
        let p = Player::new();
        let s = p.state();
        assert!(!s.playing);
        assert_eq!(s.position_ms, 0);
        assert_eq!(s.volume, 1.0);
    }

    #[test]
    fn tuning_allows_loudness_boost_but_clamps_both_ends() {
        let p = Player::new();
        p.configure(PlaybackTuning {
            gain_db: 30.0,
            fade_ms: 0,
            eq: None,
            ..Default::default()
        });
        assert_eq!(p.tuning().gain_db, 12.0);
        assert!((p.tuning().gain_linear() - 3.981).abs() < 0.01);
        p.configure(PlaybackTuning {
            gain_db: -99.0,
            fade_ms: 0,
            eq: None,
            ..Default::default()
        });
        assert_eq!(p.tuning().gain_db, -40.0);
        p.configure(PlaybackTuning {
            gain_db: f32::NAN,
            fade_ms: 0,
            eq: None,
            ..Default::default()
        });
        assert_eq!(p.tuning().gain_db, 0.0);
    }

    #[test]
    fn volume_is_clamped() {
        let p = Player::new();
        p.set_volume(3.0);
        std::thread::sleep(Duration::from_millis(120));
        assert!(p.state().volume <= 1.0);
    }

    #[test]
    fn effective_volume_db_zero_gain_is_passthrough_and_clamps() {
        // 0 dB = 不变(只乘系统音量)
        assert!((effective_volume_db(0.8, 0.0) - 0.8).abs() < 1e-6);
        // -6 dB ≈ ×0.501
        assert!((effective_volume_db(1.0, -6.0) - 0.501).abs() < 0.001);
        // 正增益在系统音量满格时被钳到 1, 不引入额外削波
        assert_eq!(effective_volume_db(1.0, 12.0), 1.0);
        // 越界增益先钳再算, 与 PlaybackTuning::sanitized 口径一致
        assert_eq!(
            effective_volume_db(1.0, 99.0),
            effective_volume_db(1.0, 12.0)
        );
        assert_eq!(
            effective_volume_db(1.0, -99.0),
            effective_volume_db(1.0, -40.0)
        );
    }

    /// 后端接线的策略回归: Configure 用 step(限速逼近), Play 用 reset_to(立即到位),
    /// 系统音量(Volume)直接按限速后的当前增益算, 三者口径不打架。
    #[test]
    fn configure_slews_play_resets_and_volume_follows_applied_gain() {
        let mut limiter = agc::GainLimiter::new();
        // Configure: 目标 +9 dB, 每 200ms 一个 tick(3 dB/s ⇒ 每 tick 最多 0.6 dB)
        let mut applied = 0.0;
        for _ in 0..5 {
            applied = limiter.step(9.0, 0.2);
        }
        assert!(
            (applied - 3.0).abs() < 1e-3,
            "1 秒后只应走 3 dB, 实测 {applied}"
        );
        // Play: 换曲立即对齐目标, 不从当前值(3 dB)慢慢爬
        limiter.reset_to(9.0);
        assert_eq!(limiter.current_db(), 9.0);
        // 系统音量瞬时变化: 用限速后的当前增益直接算音量, 不触发再次逼近
        let before = effective_volume_db(0.5, limiter.current_db());
        let after = effective_volume_db(0.5, limiter.current_db());
        assert_eq!(before, after);
    }

    /// P-03: 斜率是显式配置 —— 0 = 瞬时, 3 = 按 tick 渐进, 与 Android 同口径。
    ///
    /// 桌面以前恒为 3 dB/s(没法关), Android 在静态模式下是瞬时 ⇒ 同一份设置听感不同。
    #[test]
    fn gain_slew_is_explicit_zero_instant_three_ramps() {
        // 默认值 = 老行为(3 dB/s), 未传该参数的调用方不回归
        assert_eq!(
            PlaybackTuning::default().gain_slew_db_per_sec,
            agc::DEFAULT_MAX_SLEW_DB_PER_SEC
        );

        // 静态模式: Dart 传 0 ⇒ 瞬时(滑杆拖到哪立刻生效)
        let instant = PlaybackTuning {
            gain_db: 9.0,
            gain_slew_db_per_sec: 0.0,
            ..Default::default()
        }
        .sanitized();
        assert_eq!(instant.gain_slew_db_per_sec, 0.0, "0 不能被当成未设置");
        let mut limiter = agc::GainLimiter::with_slew(instant.gain_slew_db_per_sec);
        assert_eq!(limiter.step(instant.gain_db, 0.2), 9.0);

        // 动态模式: Dart 传 3 ⇒ 每个 200ms tick 最多 0.6 dB
        let dynamic = PlaybackTuning {
            gain_db: 9.0,
            gain_slew_db_per_sec: 3.0,
            ..Default::default()
        }
        .sanitized();
        let mut limiter = agc::GainLimiter::with_slew(dynamic.gain_slew_db_per_sec);
        let mut applied = 0.0;
        for _ in 0..5 {
            applied = limiter.step(dynamic.gain_db, 0.2);
        }
        assert!(
            (applied - 3.0).abs() < 1e-3,
            "动态模式 1 秒只应走 3 dB, 实测 {applied}"
        );
        // 稳态: 慢慢逼近到目标后停住, 不来回抖
        for _ in 0..100 {
            applied = limiter.step(dynamic.gain_db, 0.2);
        }
        assert!((applied - 9.0).abs() < 1e-3);

        // 非法斜率回落默认(避免"纹丝不动的增益"这种最难查的形态)
        let bad = PlaybackTuning {
            gain_slew_db_per_sec: -1.0,
            ..Default::default()
        }
        .sanitized();
        assert_eq!(bad.gain_slew_db_per_sec, agc::DEFAULT_MAX_SLEW_DB_PER_SEC);
    }

    fn play_test_file(player: &Player) -> PlayOpenOutcome {
        // 这些后端都不会解码; 只需一个能实际打开的本地文件。
        let path = concat!(env!("CARGO_MANIFEST_DIR"), "/Cargo.toml");
        player.play_opened_file(1, path, std::fs::File::open(path).unwrap())
    }

    #[test]
    fn output_init_error_survives_command_channel_shutdown() {
        let player = Player::with_backend(|_, _, _, _| Err("no device".into()));
        // 首次请求可能在初始化期间已入队, 再次请求时接收端一定已经退出。
        for _ in 0..2 {
            let outcome = play_test_file(&player);
            assert_eq!(
                outcome,
                PlayOpenOutcome::OutputUnavailable("no device".into())
            );
            assert!(!outcome.is_started() && !outcome.should_redownload());
            assert!(!player.state().playing);
        }
    }

    #[test]
    fn dropped_reply_and_closed_command_channel_clear_stale_state() {
        let player = Player::with_backend(|rx, _, _, _| {
            let _cmd = rx.recv().unwrap();
            Ok(())
        });
        for _ in 0..2 {
            *player.state.lock().unwrap() = PlayerState {
                track_id: Some(9),
                playing: true,
                position_ms: 1234,
                duration_ms: 5000,
                volume: 0.5,
                seekable: true,
                seek_error: Some("stale".into()),
                pending_seek_ms: Some(50),
                output_error: None,
            };
            assert_eq!(play_test_file(&player), PlayOpenOutcome::ChannelClosed);
            let st = player.state();
            assert!(!st.playing && !st.seekable);
            assert_eq!(st.track_id, None);
            assert_eq!((st.position_ms, st.duration_ms), (0, 0));
            assert_eq!(st.volume, 0.5);
            assert_eq!(st.seek_error, None);
            assert_eq!(st.pending_seek_ms, None);
        }
    }

    #[test]
    fn cache_unreadable_is_the_only_redownload_outcome() {
        assert!(PlayOpenOutcome::CacheUnreadable("bad bytes".into()).should_redownload());
        for o in [
            PlayOpenOutcome::Started,
            PlayOpenOutcome::OutputUnavailable("no device".into()),
            PlayOpenOutcome::ChannelClosed,
            PlayOpenOutcome::ReplyTimeout,
        ] {
            assert!(!o.should_redownload(), "{o:?} 不得触发重下");
        }
        assert!(PlayOpenOutcome::Started.is_started());
    }
}
