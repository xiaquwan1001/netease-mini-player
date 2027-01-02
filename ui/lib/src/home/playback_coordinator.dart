import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_settings.dart';
import '../audio_tuning.dart';
import '../cover_art.dart' show fetchImageBytes, httpsImageUrl, neteaseThumbUrl;
import '../local_audio.dart';
import '../net_retry.dart' show friendlyError, retryNetwork;
import '../playback.dart';
import '../playback_bridge.dart' show ExpandPlaylist, LoadMoreSongs;
import '../playback_policy.dart' show shouldSkipVipSong;
import '../playback_state.dart';
import '../queue.dart';
import '../queue_guide.dart' show QueueShape;
import '../rust/api_all.dart' as rust;
import '../sleep_timer.dart';
import '../song_actions.dart' show SongActionSource;
import '../stream_note.dart' show StreamNote, publishStreamNote;
import 'lyric_controller.dart';
import '../i18n/i18n.dart';

/// 一次起播尝试的结果。
///
/// [playbackFailed] 与 [skipped] 必须分开: 取不到直链/无版权可以跳到下一首,
/// 但输出不可用/失效流不是"这首歌不能播", 必须停在当前曲目等用户重试。
enum _StartOutcome { started, skipped, playbackFailed }

/// 心动 / FM 首批取数：相同操作连点只发一次，换歌或切号后可以立即重开。
/// 每个入口各持一份；跨入口由同一个播放意图序号互斥。
class GuideStartGate {
  bool Function()? _pending;

  /// 返回本次请求的失效判据；null 表示当前不能发起或已有有效请求。
  bool Function()? begin(bool Function() invalid) {
    if (invalid() || _pending?.call() == false) return null;
    final action = PlaybackCoordinator.bumpPlayActionSeq();
    bool stale() => action != PlaybackCoordinator.playActionSeq || invalid();
    _pending = stale;
    return stale;
  }

  void finish(bool Function() stale) {
    if (identical(_pending, stale)) _pending = null;
  }
}

/// 单次引导续播的候选队列。补批、跳过只动这份游标，起播成功才对外提交。
typedef GuideCursor = ({
  PlayQueue<rust.SongDto> queue,
  bool Function() isStale,
});

/// 播放协调器(从 main.dart 的 `_HomePageState` 搬出, 2026-11 拆壳 S4)。
///
/// 搬的是什么(逐行等价搬运, 不改时序/不改阈值):
/// - **播放态快照** [player]: 拆分前页面里的 `_player`。这是"当前播放态"的唯一
///   真相, 页面只读不写(改播放器的地方回灌给 [adoptPlayer])。
/// - **轮询**: 500ms 的 `_ticker` 与 [poll](原 `_pollPlayer`: 值不变不重建 /
///   换曲时同步响度增益 / 补测缓存 / 歌词跟随 / 播放中每 5s 落盘 / 播完兜底判定)。
/// - **续播**: [onNativeTrackEnded](原生 STATE_ENDED 即时通知) 与播完兜底共用
///   同一临界区, 自动续播与取链间隙([playSong] → [_resolveAndPlay] → 预取直链)。
/// - **现场**: [restoreFromDisk] / [clearSavedState] 与 5s 节流的落盘。
/// - **预取**: 下一首直链([_prefetchNextTrack], 4 分钟时效 + 一次性使用)与
///   通知栏封面字节([_artworkFor], 300ms 超时, 最多 8 张)。
///
/// 所有权边界(为什么有些东西仍留在页面):
/// - **队列** `PlayQueue` 由页面持有并【注入引用】，仅引导续播暂存候选: 队列面板的
///   拖拽/删除/清空、`_sourceSongs`、播放条快照都直接读同一份对象。
/// - **歌词索引计算**仍归 [LyricController]: 这里只在 [poll] 里 `followPlayer`
///   喂位置; 歌词展开期的高频刷新是 LyricController 自己的 120ms ticker 回调
///   [poll], **ticker 只有一处**(不要在两边都 tick)。
/// - **需要 BuildContext 的东西**一律不进来: toast / 取封面主色 / 同步通知栏按钮
///   / seek / 起播后的列表标题, 全部由页面构造注入回调。
/// - **帧后投递契约不变**: `playerBarSlot` / `playerBarData` / `nowPlayingSongId`
///   仍在页面的 `_publishPlayerBar` 里 `addPostFrameCallback` 写, 这里不碰。
/// - **页面仍保留用户起播入口**(`_playFromSearch` / `_heartMode` / `_appendSongToQueue`
///   等): 它们同时改搜索态/列表态, 属于页面语义; 真正"上播放器"的动作走
///   [playSongsList] / [playSong] / [toggle]。
///
/// 状态变化一律 [notifyListeners]; 页面用 `addListener(→setState)` 订阅,
/// 与拆分前"每处状态变更各自 setState"的重建语义一一对应。
class PlaybackCoordinator extends ChangeNotifier {
  PlaybackCoordinator({
    required this.playback,
    required this.queue,
    required this.lyric,
    required this.dataDirOf,
    required this.libraryTitleOf,
    required this.toast,
    required this.toastError,
    required this.dragActive,
    required this.seekTo,
    required this.onPlaybackStarted,
    required this.onRestored,
    required this.guideOf,
    required this.guideNext,
    this.sessionGeneration,
    required this.queueChanged,
    required this.syncCoverPalette,
    required this.syncActionState,
    this.sleepTimer,
  });

  /// 播放门面(Android=Media3, 其它=Rust). 与页面共用**同一个实例**。
  final Playback playback;

  /// 播放队列(真相在页面, 这里只持有引用)。
  final PlayQueue<rust.SongDto> queue;

  /// 歌词状态机: 这里只在换曲时 `load`、轮询时 `followPlayer`。
  final LyricController lyric;

  /// Core 的 dataDir(未初始化时为 null); 现场落盘/清理用。
  final String? Function() dataDirOf;

  /// 当前"歌单浏览态"标题(现场文件里的 libraryTitle 字段; 恢复时不用)。
  final String? Function() libraryTitleOf;

  /// 普通提示(页面实现: mounted 判断 + `showToast`)。
  final void Function(String message) toast;

  /// 错误提示(页面实现: mounted 判断 + `showToast(..., isError: true)`)。
  final void Function(String message) toastError;

  /// 用户是否正在拖进度条: 拖动期间不做"播完"判定(原 `_dragMs != null`)。
  final bool Function() dragActive;

  /// 跳播放位置(页面持有拖动临时值 + 歌词跟随恢复, 所以留在页面)。
  final Future<void> Function(double ms) seekTo;

  /// 用一批曲目重置队列后的页面态(原 `_playSongsList` 里的 setState:
  /// `_libraryTitle='正在播放'` / `_queuePlaylistId` / `_playSource`)。
  final void Function(BigInt? playlistId, SongActionSource source)
  onPlaybackStarted;

  /// 启动恢复现场后页面的 `setState`(原 `_restorePlayback` 里同时清掉的
  /// 歌单浏览态标题、队列来源和心动种子歌单)。
  final void Function() onRestored;

  /// 当前引导态(心动模式/私人FM; 真相在 QueueSheetController)。
  ///
  /// 引导态下**播完一首不看 PlayMode**: 下一首由 provider 续（见 [guideNext]）。
  /// 用户反馈的现场就是反的 —— FM 只有 2 首, 播完以后被随机/单曲循环接管,
  /// 于是「切下一首列表不跟随刷新」「一直在两首里循环」。
  final QueueGuide Function() guideOf;

  /// 仅在回调入口读取本轮 [guideCursor]，顺序前进或续一批，返回 null 表示没有更多。
  final Future<rust.SongDto?> Function() guideNext;

  /// 切号提交时即失效，不等到新账号资料同步、UI 换代。
  final int Function()? sessionGeneration;

  GuideCursor? _guideCursor;
  GuideCursor get guideCursor => _guideCursor!;

  /// 队列内容/当前下标被本类改过(自动续播、跳过曲目)时通知队列面板重排。
  ///
  /// PlayQueue 是普通对象不是 ChangeNotifier, 面板订阅的是 QueueSheetController
  /// ⇒ 续播后不叫这一声, 面板的高亮与「N 首」会停在旧状态(用户反馈
  /// 「切下一首时列表不跟随刷新」)。
  final void Function() queueChanged;

  /// 换曲后重算封面主色(原 `_syncCoverPalette`, 需要 setState)。
  final Future<void> Function() syncCoverPalette;

  /// 换曲后把红心/播放模式回传原生通知栏(原 `_syncActionState`)。
  final Future<void> Function() syncActionState;

  /// 睡眠定时(定时关闭): 到点判定挂在**既有**的 500ms 轮询与曲末处理上,
  /// 不另起一套轮询; null = 未接线(测试/无宿主)。
  final SleepTimer? sleepTimer;

  bool _disposed = false;

  // ---------------- 播放态快照(唯一真相) ----------------

  PlayerView? _player;

  /// 当前播放态快照(原页面 `_player`)。页面只读。
  PlayerView? get player => _player;

  /// 当前源能否**立即**精确 seek(桌面「边下边播」期 = false)。
  ///
  /// 注意: false **不等于不能跳**。P-10 方案 B 之后渐进期的 seek 会被 Rust 登记成
  /// 待跳([PlayerView.pendingSeekMs]), 缓存完成自动跳过去 ⇒ 进度条(播放条的
  /// [PlayerBarData.canSeek])一律可拖。这里保留的只是「立即生效」这一层信息,
  /// 给需要区分「已跳」与「已排队」的调用方/测试用。
  bool get canSeek => _player?.seekable ?? false;

  /// 轮询/暂停/seek 之后回灌快照(原 `setState(() => _player = state)`)。
  void adoptPlayer(PlayerView state) {
    if (_disposed) return;
    // 任何显式状态回灌(seek/暂停/停止/起播快照)都代表用户意图已落地:
    // 之前那次起播的"等原生确认"守卫到此结束(起播路径会在调用后重新装上),
    // 同时在途的老 poll 也必须作废 —— 否则它们晚到会用旧快照盖掉新状态。
    _playerEpoch++;
    _settleTrackId = null;
    _settleMinPositionMs = 0;
    _settleDurationMs = 0;
    _expectStopped = false;
    _player = state;
    notifyListeners();
  }

  // ---------------- 轮询 ----------------

  Timer? _ticker;

  /// 轮询序号: 并发/乱序完成的旧 poll 不能盖掉后发起 poll 的结果。
  int _pollSeq = 0;

  /// 显式状态回灌代际: 在途 poll 若跨越了一次 adoptPlayer, 结果作废。
  int _playerEpoch = 0;

  /// 显式状态回灌代际(getter 给页面做 seek 响应的代际守卫)。
  ///
  /// 任何 [adoptPlayer](seek/暂停/停止/起播快照)都会 ++: 在途 seek 的回包若跨过
  /// 一次显式回灌 —— 含换歌在途后新曲落地 adopt —— 捕获的旧代与当前不一致即作废。
  int get playerEpoch => _playerEpoch;

  /// 启动 500ms 轮询(调用点与拆分前 `initState` 末尾的 `Timer.periodic` 一致)。
  void startPolling() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) => poll());
  }

  /// 轮询播放态(原 `_pollPlayer`)。歌词展开期间由 LyricController 的 120ms
  /// ticker 复用同一个 [poll], 全仓只有这一处"读播放器 + 追帧"的实现。
  Future<void> poll() async {
    final seq = ++_pollSeq;
    final epoch = _playerEpoch;
    PlayerView state;
    try {
      state = await playback.state();
    } catch (_) {
      return; // 播放后端未就绪(MediaController 连接中)时忽略
    }
    if (_disposed) return;
    // 并发/乱序: 后发起的 poll 已经拿到结果(bump seq), 或期间有显式动作落地
    // (adopt/seek/暂停/起播 bump epoch) ⇒ 这份旧快照作废, 不许回灌。
    if (seq != _pollSeq || epoch != _playerEpoch) return;
    // 暂停命令失败或原生开流晚到时，不能把一次后台暂停当成新的播放意图。
    if (_backgroundPaused && state.playing) {
      if (_pausingGen != _playGen) await _pauseBackend(_playGen);
      return;
    }
    // 恢复出来的"未加载现场": 播放器实际是空的, 别用它覆盖恢复出来的播放条
    if (_restoredFromDisk && state.trackId == null) return;
    // 停止请求刚发出: 命令到达服务前 poll 可能仍读到旧曲目, 别把清空的播放条复活。
    // 只拦旧曲快照回灌 `_player`: 把它按空播放态处理, 后面的轮询心跳(歌词/响度/
    // 通知/播完判定)照跑, 否则停止期间整段心跳被跳过。等原生快照清空才收敛。
    if (_expectStopped) {
      if (state.trackId != null) {
        state = PlayerView.empty;
      } else {
        _expectStopped = false;
      }
    }
    // 刚起播时 Android 的 play 返回值是用请求参数拼的(含续播位置), 而
    // MediaController 的 PlayerInfo 要等 binder 回调才刷新: 期间的 500ms 轮询
    // 会读到旧/空快照(trackId 为 null 或位置 0), 直接把进度条冲回开头, 随后
    // 真状态回来又弹回记忆位置(有时抖两次)。守到原生快照追上起播事实为止。
    if (_settleTrackId != null) {
      final stale =
          state.trackId != _settleTrackId ||
          state.positionMs < BigInt.from(_settleMinPositionMs) ||
          (_settleDurationMs > 0 && state.durationMs == BigInt.zero);
      if (stale) return;
      _settleTrackId = null;
      _settleMinPositionMs = 0;
      _settleDurationMs = 0;
    }
    final wasPlaying = _player?.playing ?? false;
    // 值没变就不重建: 暂停时每 500ms 一次无意义的整页重建,
    // 除了费电还会让 uiautomator 之类"等空闲"的工具永远等不到稳定帧。
    final prev = _player;
    if (prev == null ||
        prev.trackId != state.trackId ||
        prev.playing != state.playing ||
        prev.positionMs != state.positionMs ||
        prev.durationMs != state.durationMs ||
        prev.volume != state.volume ||
        // seek 能力随源变(边下边播期 = false), 变了就必须重建,
        // 否则进度条会一直停在旧的可用/禁用态(P-10)
        prev.seekable != state.seekable ||
        // 待跳登记/生效同样必须重建: 否则「已排队→mm:ss」与拇指位置会停在旧值,
        // 直到下一次位置变化才更新(P-10 方案 B 的 UI 面)。
        prev.pendingSeekMs != state.pendingSeekMs ||
        // 输出错误出现/清除同样必须通知: 失败可见与重试清除都要立刻反映。
        prev.outputError != state.outputError) {
      _player = state;
      notifyListeners();
    }
    // 异步输出失败: 同一故障不重复提示; 旧曲/新起播快照不弹。
    _reportOutputFailure(state);
    // R2b: 曲目一换就按新曲目的响度给一次增益(未测则后台补测, 先按 0 dB 播)
    final playingId = state.trackId?.toInt();
    // 本地音频(ACTION_VIEW 打开的文件)没有封面主色/红心/响度缓存这些云端状态要跟:
    // 拿哨兵 id 去查网易接口只会白跑一趟。
    final localPlaying = isLocalAudioTrackId(state.trackId);
    if (playingId != _loudnessAppliedTrackId) {
      _loudnessAppliedTrackId = playingId;
      if (!localPlaying) {
        // 歌词页背景跟随封面主色(node-vibrant 思路, 纯 Dart; 同 URL 有 LRU 缓存)
        unawaited(syncCoverPalette());
        // 通知栏红心按钮跟当前曲目走
        unawaited(syncActionState());
      }
      if (playingId != null && !localPlaying) {
        unawaited(
          applyLoudnessForTrack(
            playingId,
            streamUrl: _streamUrlByTrack[playingId],
          ),
        );
        unawaited(enforceCacheLimit(keepTrackId: playingId));
      }
    }
    // Android: 边听边存要整首存完才有"完整缓存 span", 所以播放中每 20s 补测一次
    if (playingId != null &&
        !localPlaying &&
        AppSettings.instance.loudnessNormalize &&
        !hasLoudnessGain(playingId)) {
      final now = DateTime.now();
      final last = _lastLoudnessRetry;
      if (last == null || now.difference(last) > const Duration(seconds: 20)) {
        _lastLoudnessRetry = now;
        unawaited(
          applyLoudnessForTrack(
            playingId,
            streamUrl: _streamUrlByTrack[playingId],
          ),
        );
      }
    }
    // 睡眠定时: 用同一份播放态心跳更新剩余时间, 并在到点(立刻停/播完这首)时
    // 通过 SleepTimer.onExpire 停播，是否退出由平台策略决定。不新起轮询。
    sleepTimer?.onPlaybackTick(playing: state.playing);
    // 通知栏图标自愈(P-02): 定时幂等重推一次红心/模式。
    // 值没变时 Playback.setActionState 直接短路(不跨通道/不刷新通知), 所以这里只是
    // 一次内存比较; 上一次推送失败(服务未就绪)或原生侧状态被重置时, 靠它自愈。
    _maybeSyncActionState();
    // 位置/播放中两个高频 notifier + 高亮行(顺序与条件由控制器保持原样)
    lyric.followPlayer(state);
    // 状态记忆: 播放中每 5s 落一次盘(暂停/换曲时会另有 force 落盘)
    if (state.playing) _persist();
    if (_looksEnded(wasPlaying, state)) {
      await _onTrackEnded();
    }
  }

  /// 上一次定时重推通知栏按钮状态的时间(节流: 每 5s 最多一次, 与落盘节流同口径)
  DateTime? _lastActionStateSync;

  /// 节流版 syncActionState: 真正的幂等判断在 Playback.setActionState 里(值未变不跨通道)
  void _maybeSyncActionState() {
    final now = DateTime.now();
    final last = _lastActionStateSync;
    if (last != null && now.difference(last) < const Duration(seconds: 5)) {
      return;
    }
    _lastActionStateSync = now;
    unawaited(syncActionState());
  }

  /// 播完判定: 从播放态落到非播放态, 且位置已在末尾附近.
  /// Media3/rodio 都不保证把 "ENDED" 送到 UI 层, 所以用轮询兜底.
  bool _looksEnded(bool wasPlaying, PlayerView s) {
    // 正在为一次新起播取链/起播: 旧曲此刻到末尾不能触发自动续播(否则会盖掉用户选的新曲)
    if (userStopped ||
        _backgroundPaused ||
        _advancing ||
        _playLoadingGen != null ||
        !wasPlaying ||
        s.playing ||
        // 输出失败不是自然播完: 停在当前曲目等用户重试, 不自动续播下一首。
        s.outputError != null) {
      return false;
    }
    if (s.durationMs == BigInt.zero) return false;
    return s.positionMs + BigInt.from(800) >= s.durationMs;
  }

  /// 当前播放项是本地文件且队列没有其它曲目时，播完就停；混合队列仍按
  /// 队列顺序续播云端曲目。打开本地文件时会先把队列换成单项，但用户随后
  /// 从搜索「下一首播放」插入云端曲目后，不能再把本地哨兵当成整条队列。
  bool _isOnlyLocalTrackPlaying() =>
      isLocalAudioTrackId(_player?.trackId) && queue.items.length <= 1;

  /// 连续不可播曲目的保护上限只用于正向引导续播。普通队列仍按自身
  /// 队列边界停止，不套用这个数字；引导批次可以动态追加，不能用当前长度
  /// 作为停止条件。
  static const int _maxGuideSkipAttempts = 32;

  // ---------------- 续播 ----------------

  /// 用户主动停止后不再自动续播(原 `_userStopped`)
  bool userStopped = false;

  /// 续播临界区: 防止一次结束被处理两遍(轮询 500ms + 异步取链)
  bool _advancing = false;

  /// 起播代际: 每次 [playSong] 入口 ++, 取链期间的旧结果靠它作废(审计 U1, 2026-11-25)。
  ///
  /// 为什么需要: 从 [playSong] 到真正上播放器要经过两个真实 `await`(取链 + 取封面),
  /// 连点两首歌时**谁后返回谁赢** —— 播放器上是一首、`queue.index`/播放条/落盘是另一首。
  /// 触发面: 快速连点; 播完自动续播取链期间用户点另一首([_advancing] 只互斥续播自己);
  /// 私人FM 的 [guideNext] 与用户点歌并发。
  ///
  /// 范式与 `paged_list_view.dart` 的 `_generation` / `detail_faces.dart` 的 `_bigToken` 一致。
  int _playGen = 0;

  /// 正在取链/起播的代际(null = 当前没有起播在途); 用于抑制旧曲播完的自动续播。
  int? _playLoadingGen;

  /// 已提示过的输出故障(同一曲/同一故障只提示一次; 新起播或错误清除后重置)。
  ({BigInt trackId, rust.PlaybackFailure failure})? _reportedOutputFailure;

  /// 同一曲的同一输出故障只弹一次错误提示(轮询每 500ms 会重复读到同一快照)。
  void _reportPlaybackFailure(BigInt trackId, rust.PlaybackFailure failure) {
    final last = _reportedOutputFailure;
    if (last != null && last.trackId == trackId && last.failure == failure) {
      return;
    }
    _reportedOutputFailure = (trackId: trackId, failure: failure);
    if (!_disposed) toastError(playbackFailureMessage(failure));
  }

  /// 轮询到的输出失败只属于当前曲目: 新起播在途/旧曲快照/停止/后台/恢复占位期
  /// 一律不提示, 避免旧曲错误污染新曲或打断新起播回执。
  void _reportOutputFailure(PlayerView state) {
    final failure = state.outputError;
    final current = queue.current?.id;
    if (failure == null) {
      if (state.trackId == current) _reportedOutputFailure = null;
      return;
    }
    final trackId = state.trackId;
    if (trackId == null || trackId != current) return;
    if (_playLoadingGen != null ||
        _expectStopped ||
        _backgroundPaused ||
        _restoredFromDisk) {
      return;
    }
    _reportPlaybackFailure(trackId, failure);
  }

  /// 当前起播代际(getter 给页面入口做 await 前后的代际守卫)。
  int get playGeneration => _playGen;

  /// 拖动只属于按下时的播放。起播回执前平台可能已经换曲，旧快照不能作为目标。
  (int, BigInt)? get seekTarget {
    final id = _player?.trackId;
    return id == null || _playLoadingGen != null ? null : (_playGen, id);
  }

  /// 全进程「用户播放意图」序号(跨协调器实例单调递增)。
  ///
  /// 给跨页面/拿不到协调器实例的入口用(心动模式 / 私人 FM / 联想点歌): 入口
  /// 捕获或 bump 一次, `await` 后若已变说明期间用户发起过更新的操作(点歌/停播/
  /// 切引导态), 这份旧回包必须整份作废。
  static int _playActionSeq = 0;

  static int get playActionSeq => _playActionSeq;

  /// 记一次新的用户播放意图, 返回本次序号(入口互相取代靠它)。
  static int bumpPlayActionSeq() => ++_playActionSeq;

  /// 这次起播是否已被后一次 [playSong] 取代
  bool _superseded(int gen) => gen != _playGen;

  /// 原生 STATE_ENDED → 队列续播(与轮询兜底共用 [_onTrackEnded] 的临界区)
  void onNativeTrackEnded() {
    if (_advancing) return;
    unawaited(_onTrackEnded());
  }

  Future<void> _onTrackEnded() async {
    // 原生 ENDED 和轮询都不能在拖动时抢播下一首，松手后仍可定位当前曲目。
    if (_backgroundPaused || _advancing || dragActive()) return;
    // 手动起播/切歌在途时, 旧曲的结束事件不能抢跑(否则会把用户的选择取代成自动下一首)
    if (_playLoadingGen != null) return;
    // 输出失败不是自然播完: 保留当前曲目等用户重试, 不自动跳下一首。
    final currentPlayer = _player;
    if (currentPlayer?.outputError != null &&
        currentPlayer?.trackId == queue.current?.id) {
      return;
    }
    _advancing = true;
    final endGen = _playGen;
    try {
      // 本地音频只有自己一项时播完就停；混合队列中它只是一个普通队列项，
      // 仍须把结束交给 PlayMode 处理，才能从本地文件续到用户插入的云端歌曲。
      if (_isOnlyLocalTrackPlaying()) {
        userStopped = true;
        if (!_disposed) notifyListeners();
        return;
      }
      final timer = sleepTimer;
      if (timer != null) {
        // 「播完这首」: 到点的这一曲播完就停, 不再续播下一首。
        // 已经由 poll 的 tick 触发过(fired)时 onTrackEnded 是空操作, 同样不续播。
        timer.onTrackEnded();
        if (timer.fired) {
          if (!_disposed) notifyListeners();
          return;
        }
      }
      // 引导态(心动模式/私人FM): 下一首由 provider 续播, 不受 PlayMode 约束。
      // 以前这里一律走 queue.onEnded() ⇒ 随机播放会打乱 FM 的顺序、单曲循环
      // 会把它钉成一首歌循环(用户反馈 4/5)。
      if (guideOf() != QueueGuide.none) {
        await playGuideNext();
        return;
      }
      var next = queue.onEnded();
      // 分页列表起的队列只含已加载的那几页: 顺序播放走到队尾且还有下一页时,
      // 先补一页再续播(否则连续播放会停在「第 100 首」)。repeatAll/shuffle 在
      // onEnded 里永远不会返回 null, 所以它们的行为一字不变。
      if (next == null) {
        final appended = await _appendQueuePage(endGen);
        if (_disposed || _superseded(endGen)) return;
        if (appended) next = queue.onEnded();
      }
      if (next == null) {
        // 顺序播放到队尾: 停在最后一首
        queueChanged();
        if (!_disposed) notifyListeners();
        return;
      }
      // 下标/队列已经变了，队列面板要跟着重排
      queueChanged();
      // 等待分页/引导期间用户可能已手动点了别的歌(playGen 变): 不抢走这次起播
      if (_superseded(endGen)) return;
      await playSong(next);
    } finally {
      _advancing = false;
    }
  }

  // 回前台只放行手动操作。暂停这一代仍屏蔽迟到的 ENDED 和曲末轮询，
  // 直到用户明确起播/继续，避免在最后 800ms 切后台被当成自然播完。
  bool _inBackground = false;
  int? _backgroundPauseGen;
  int? _pausingGen;
  bool get _backgroundPaused =>
      _inBackground || _backgroundPauseGen == _playGen;

  Future<void> pauseForBackground() async {
    if (_disposed || _inBackground) return;
    _inBackground = true;
    _backgroundPauseGen = ++_playGen;
    // 旧的取链/继续即使没回包，回前台后也应能立即手动继续。
    _resumeStarting = null;
    _toggleGen = null;
    bumpPlayActionSeq();
    _playLoadingGen = null;
    await _pauseBackend(_playGen);
  }

  void clearBackgroundPause() {
    _inBackground = false;
  }

  Future<void> _pauseBackend(int gen) async {
    _pausingGen = gen;
    try {
      final state = await playback.pause();
      if (_disposed || _superseded(gen)) return;
      if (_restoredFromDisk && state.trackId == null) return;
      adoptPlayer(state);
      _persist(force: true);
    } catch (_) {
      // 后端未就绪时保留暂停意图，若轮询仍读到播放中会重试。
    } finally {
      if (_pausingGen == gen) _pausingGen = null;
    }
  }

  // play/resume 已发到后端，丢弃过期快照还不够：若开流晚于暂停，须再次压停。
  // 新一代已由用户起播时绝不能补停。
  Future<void> _silenceLateStart(PlayerView state) async {
    if (!state.playing) return;
    if (sleepTimer?.fired == true) {
      await stopPlayback();
    } else if (_backgroundPaused) {
      await _pauseBackend(_playGen);
    }
  }

  // ---------------- 起播 ----------------

  int _beginPlay() {
    final gen = ++_playGen;
    bumpPlayActionSeq();
    _playLoadingGen = gen;
    _reportedOutputFailure = null;
    userStopped = false;
    // iOS 到点不退出。用户再次点歌后，旧计时器不能继续拦截自动续播。
    if (sleepTimer?.fired == true) sleepTimer!.cancel();
    return gen;
  }

  /// 用一批曲目重置队列并从 [index] 开始播放(专辑/播客/每日推荐/最近听过共用).
  /// [playlistId]: 来源歌单(歌单详情页"定位正在播放"用), 不传即非歌单队列。
  ///
  /// 这是 `PlaybackBridge.playSongs` 的绑定目标(main.dart 里接线一次)。
  /// [loadMore]: 分页列表的续页闭包(定义见 playback_bridge.dart 的 [LoadMoreSongs])。
  /// 注册点就在 `setAll` 这一处: 换一批队列即覆盖; 不传即清空(非分页队列)。
  Future<void> playSongsList(
    List<rust.SongDto> songs,
    int index, {
    BigInt? playlistId,
    SongActionSource source = SongActionSource.other,
    LoadMoreSongs? loadMore,
  }) async {
    if (_disposed || _inBackground || songs.isEmpty) return;
    final start = index.clamp(0, songs.length - 1);
    replaceQueue(songs, startAt: start, loadMore: loadMore);
    userStopped = false;
    onPlaybackStarted(playlistId, source);
    queueChanged();
    await playSong(songs[start], explicit: true);
  }

  /// 点中尚未翻到的搜索结果时, playSongsList 已同步起播所选歌曲。补齐期间
  /// 若用户换歌/停播或编辑了队列, 不再覆盖; 不为补齐重启播放器。
  Future<void> expandPlaylist(ExpandPlaylist expand) async {
    if (_inBackground || _disposed) return;
    final gen = _playGen;
    final selected = queue.current;
    if (selected == null) return;
    final before = queue.items;
    bool current() =>
        !_disposed && !_superseded(gen) && identical(queue.current, selected);
    try {
      final all = await expand(current);
      if (!current() || !listEquals(before, queue.items)) return;
      final index = all.indexWhere((s) => s.id == selected.id);
      if (index < 0) return;
      replaceQueue(all, startAt: index);
      queueChanged();
      _persist(force: true);
    } catch (_) {
      // 不影响已起播的曲目, 也不把后台补队列失败当成播放错误。
    }
  }

  /// 分页队列的续页闭包 + 注册时的队列前缀(判「队列被换过/重排过」)。
  ///
  /// 队列本身是页面持有的普通对象, 队列面板的拖拽/倒序/删歌不经过本类 ⇒
  /// 续页前对一遍前缀: 前缀对不上就当作「这已经不是那一份分页列表」,
  /// 宁可停在队尾, 也不要把下一页拼到别的顺序后面。
  LoadMoreSongs? _queueLoadMore;
  List<BigInt>? _queueLoadMoreSeed;

  /// 续页并发保护(只在协调器侧; 页面侧另有一份)
  bool _queueLoadMoreBusy = false;

  /// 整批换队列时一起换分页游标。心动模式/本地文件/恢复现场也不能沿用旧闭包。
  void replaceQueue(
    List<rust.SongDto> songs, {
    required int startAt,
    LoadMoreSongs? loadMore,
  }) {
    queue.setAll(songs, startAt: startAt);
    _queueLoadMore = loadMore;
    _queueLoadMoreSeed = loadMore == null
        ? null
        : [for (final song in songs) song.id];
  }

  bool get _queueLoadMoreApplies {
    final seed = _queueLoadMoreSeed;
    if (seed == null) return false;
    final items = queue.items;
    if (items.length < seed.length) return false;
    for (var i = 0; i < seed.length; i++) {
      if (items[i].id != seed[i]) return false;
    }
    return true;
  }

  /// 顺序播放到队尾: 补一页进队列(只补一页)。返回是否真的追加到了新曲目。
  ///
  /// 失败/空页/闭包缺失一律返回 false —— 调用方按原行为停在最后一首。
  Future<bool> _appendQueuePage(int endGen) async {
    if (_queueLoadMoreBusy) return false;
    final loadMore = _queueLoadMore;
    if (loadMore == null || !_queueLoadMoreApplies) return false;
    _queueLoadMoreBusy = true;
    final shape = QueueShape.of(queue);
    try {
      final page = await loadMore();
      // 和引导续播一样, 先验代际和队列再落地, 不能先污染新队列再检查。
      if (_disposed ||
          _superseded(endGen) ||
          !identical(_queueLoadMore, loadMore) ||
          !shape.matches(queue)) {
        return false;
      }
      final known = <BigInt>{for (final s in queue.items) s.id};
      var appended = false;
      for (final song in page) {
        if (!known.add(song.id)) continue;
        queue.append(song);
        appended = true;
      }
      if (appended) _queueLoadMoreSeed = [for (final s in queue.items) s.id];
      return appended;
    } catch (_) {
      return false;
    } finally {
      _queueLoadMoreBusy = false;
    }
  }

  /// 当前设置下这首歌要不要跳过(口径见 playback_policy.dart, 已单测)。
  bool _skipVip(rust.SongDto song) => shouldSkipVipSong(
    song,
    skipVipEnabled: AppSettings.instance.skipVipSongs,
  );

  /// 跳过取不到直链的曲目(会员/版权限制)与设置里要求跳过的 VIP 曲目, 最多绕队列一圈。
  ///
  /// VIP 跳过是用户自己开的策略, 所以静默跳过、整轮结束才提示一次 —— 否则自动续播
  /// 会连环弹窗(与无版权曲目的处理口径一致)。
  ///
  /// [explicit] = 用户主动点选的这一首: 「自动跳过 VIP」只约束自动续播/切歌,
  /// 用户亲手点的歌必须播(官方也是这么做的 —— 会员曲目能试听前 30s),
  /// 只有取链真的拿不到直链时才继续往后跳。
  ///
  /// [backward] = 这一轮是「上一首」发起的: 跳不可播/VIP 曲目时也必须**往后退**
  /// (用户反馈: 开着「自动跳过 VIP」按上一首, 先前那首是 VIP 时会被"弹回"原来那首).
  Future<void> playSong(
    rust.SongDto song, {
    bool explicit = false,
    bool backward = false,
  }) => _play(song, explicit: explicit, backward: backward);

  /// 手动下一首和自然结束必须与「跳过 VIP 后再续」共用同一个游标和动作代际。
  Future<void> playGuideNext() => _play(null);

  GuideCursor _beginGuide(QueueGuide guide, int gen) {
    final action = playActionSeq;
    final session = sessionGeneration?.call();
    final candidates = PlayQueue<rust.SongDto>()
      ..setAll(queue.items, startAt: queue.index);
    // 面板跳播、上一首等入口已定位到候选。若已播项仍在队中，先还原对外下标。
    final playing = _player?.trackId;
    if (playing != null && queue.current?.id != playing) {
      final index = queue.items.indexWhere((s) => s.id == playing);
      if (index >= 0) {
        queue.jumpTo(index);
        queueChanged();
      }
    }
    // provider 推进的是候选队列，还要防止用户在取数期间编辑了正式队列。
    final shape = QueueShape.of(queue);
    return (
      queue: candidates,
      isStale: () =>
          _disposed ||
          _superseded(gen) ||
          action != playActionSeq ||
          session != sessionGeneration?.call() ||
          guide != guideOf() ||
          !shape.matches(queue),
    );
  }

  Future<void> _play(
    rust.SongDto? song, {
    bool explicit = false,
    bool backward = false,
  }) async {
    if (_disposed || _inBackground) return;
    final guide = guideOf();
    if (song == null && guide == QueueGuide.none) return;
    // 本地音频(哨兵 id): 云端取链对它没有意义 —— 上一首/下一首/手动重播都回到同一个文件
    if (isLocalAudioTrackId(song?.id)) {
      final local = _localAudio;
      if (local != null) await playLocalAudio(local, keepQueue: true);
      return;
    }
    // 先抢代际: 后发起的这次一进来就让先前那次作废(它的取链结果晚到也不许落地)
    final gen = _beginPlay();
    // 恢复现场的占位播放条要撑到这次起播真的落地: 取链/取封面期间轮询仍可能读到
    // 空播放器, 提前清 _restoredFromDisk 会让 poll 把恢复出来的进度条冲成 00:00
    // (用户反馈: 续播先回退到开头、闪到记忆点再回到开头)。
    // 只有改播别的曲目才提前放开; 同一首续播的成功路径在 `_resolveAndPlay` 里清。
    if (_player?.trackId != song?.id) _restoredFromDisk = false;
    // 续播位置不在这里清: 同一首在 `_resolveAndPlay` 成功落地后才 consume
    // (失败/被取代保留); 改播别的曲目会在取位置时清掉上一首的记忆
    GuideCursor? cursor;
    try {
      if (guide != QueueGuide.none) {
        cursor = _guideCursor = _beginGuide(guide, gen);
      }
      var allowVip = explicit;
      var attempts = 0;
      var skippedVip = 0;
      void reportSkipped() {
        if (skippedVip > 0 && !_disposed) {
          toast(trArgs('已跳过 {0} 首 VIP 歌曲(可在设置里关闭)', <Object?>[skippedVip]));
        }
      }

      var target = song;
      while (true) {
        if (target == null) {
          if (cursor != null) {
            target = backward
                ? cursor.queue.previousSequential()
                : await guideNext();
            if (cursor.isStale()) return;
          } else {
            target = backward ? queue.previous() : queue.next();
            if (target != null) queueChanged();
          }
          if (target == null) {
            queueChanged();
            reportSkipped();
            return;
          }
        }
        // 本地哨兵只能交给文件播放器，绝不能落入 _resolveAndPlay 的云端
        // songUrl/retryNetwork 分支。它可能是混合队列中被跳过曲目的下一项。
        if (isLocalAudioTrackId(target.id)) {
          final local = _localAudio;
          if (local != null) {
            await playLocalAudio(local, keepQueue: true);
          }
          return;
        }
        if (!allowVip && _skipVip(target)) {
          skippedVip += 1;
        } else {
          final outcome = await _resolveAndPlay(target, gen, cursor);
          // 已经被后一次起播取代: 既不继续往后跳(那是给别人跳的), 也不落盘/提示 ——
          // 播放器、队列与现场此刻都属于新的那一次。
          if (_disposed || _superseded(gen)) return;
          if (outcome == _StartOutcome.skipped &&
              (cursor?.isStale() ?? false)) {
            return;
          }
          if (outcome == _StartOutcome.playbackFailed) {
            // 输出不可用/失效流不是"这首歌没直链": 保留当前曲目与队列位置，
            // 等用户重试，不跳到下一首也不把整队跳过。
            reportSkipped();
            return;
          }
          if (outcome == _StartOutcome.started) {
            reportSkipped();
            _playLoadingGen = null;
            _persist(force: true);
            return;
          }
        }
        // 跳过只发生在非主动点选的曲目上; 一旦绕到下一首就回到"自动续播"口径
        allowVip = false;
        attempts += 1;
        if (guide == QueueGuide.none && attempts >= queue.items.length) {
          if (!_disposed) notifyListeners();
          reportSkipped();
          return;
        }
        // 只有正向引导跳过才使用固定上限；反向只在当前批次内回退，
        // 普通队列则仍由 queue.previous/next 的队列边界结束。
        if (guide != QueueGuide.none &&
            !backward &&
            attempts >= _maxGuideSkipAttempts) {
          if (!_disposed) notifyListeners();
          reportSkipped();
          return;
        }
        target = null;
      }
    } finally {
      if (_playLoadingGen == gen) _playLoadingGen = null;
      if (cursor != null && identical(_guideCursor?.queue, cursor.queue)) {
        _guideCursor = null;
      }
    }
  }

  /// 当前这一个本地音频(ACTION_VIEW 打开的文件)。
  ///
  /// 只给「上一首/下一首/重播」用: 哨兵 id 没有直链可重新取, 再点就重播同一文件。
  /// 用户随后点云端曲目时它仍留着, 但只有哨兵 id 的队列条目才会读它。
  LocalAudioOpenIntent? _localAudio;

  /// 播放系统「打开方式」交来的本地音频(文件管理器/其它 App 的 ACTION_VIEW)。
  ///
  /// 与云端曲目共用同一个播放器(Android 走 Media3), 但这条路径**没有云端轨迹**:
  /// 取直链 / 歌词 / 听歌历史 / 喜欢 / 响度缓存 / 现场记忆全部跳过(trackId 是
  /// 哨兵 [localAudioTrackId])。队列换成这一个文件 —— 播放条的标题读
  /// `queue.current`, 不换队列就会显示上一首的歌名。
  Future<void> playLocalAudio(
    LocalAudioOpenIntent intent, {
    bool keepQueue = false,
  }) async {
    if (_inBackground) return;
    final error = intent.error;
    if (error != null) {
      if (!_disposed) toastError(trArgs('打开音频失败: {0}', <Object?>[error]));
      return;
    }
    if (_disposed) return;
    _localAudio = intent;
    // 外部 ACTION_VIEW 是一次新的播放列表，必须清掉旧队列；队内跳转到已
    // 入队的本地项则保留混合队列，不能把用户插入的云端项抹掉。
    final replaceWithLocal = !keepQueue;
    if (replaceWithLocal) {
      // 抢代际: 正在取链的那一次必须作废, 否则它晚到会把播放器改成别的曲目
      final gen = _beginPlay();
      _restoredFromDisk = false;
      // 本地音频不是分页列表: 上一份队列的续页闭包到此失效
      replaceQueue([_localSongDto(intent)], startAt: 0);
      onPlaybackStarted(null, SongActionSource.other);
      queueChanged();
      return _playLocalAudioPlayback(intent, gen);
    }
    if (!isLocalAudioTrackId(queue.current?.id)) return;
    // 队内跳转也要抢代际，但不重置队列/来源/引导态。
    final gen = _beginPlay();
    _restoredFromDisk = false;
    return _playLocalAudioPlayback(intent, gen);
  }

  Future<void> _playLocalAudioPlayback(
    LocalAudioOpenIntent intent,
    int gen,
  ) async {
    try {
      final state = await playback.play(
        trackId: localAudioTrackId,
        // 必须是 file:// URI: 裸路径没有 scheme, Media3 的数据源分不出 file 与 http
        // (见 PlaybackService.buildDataSourceFactory 的 DefaultDataSource)
        url: Uri.file(intent.path).toString(),
        title: intent.title,
        artist: '',
      );
      if (_disposed) return;
      if (_superseded(gen)) return await _silenceLateStart(state);
      adoptPlayer(state);
      // 歌词面可能一直展开，不能等下次 toggle 才清除上一首云端歌词。
      unawaited(lyric.load(localAudioTrackId));
      _armSettleGuard(
        trackId: localAudioTrackId,
        minPositionMs: 0,
        durationMs: state.durationMs.toInt(),
      );
    } catch (e) {
      if (_disposed || _superseded(gen)) return;
      // 原生侧失败(控制器未就绪/数据源报错)必须留痕: 这个入口没有可见的调用栈
      debugPrint('[NCM-PLAYER] 本地音频起播失败(${intent.title}): $e');
      final failure = playbackFailureFromError(e);
      toastError(
        failure != null ? playbackFailureMessage(failure) : friendlyError(e),
      );
    } finally {
      if (_playLoadingGen == gen) _playLoadingGen = null;
    }
  }

  /// 队列/播放条用的本地音频条目: 只有标题有意义, 云端字段一律 0/空。
  rust.SongDto _localSongDto(LocalAudioOpenIntent intent) => rust.SongDto(
    id: localAudioTrackId,
    name: intent.title,
    artist: '',
    artistId: BigInt.zero,
    album: '',
    albumId: BigInt.zero,
    durationMs: BigInt.zero,
    fee: 0,
    vip: false,
    paid: false,
    playable: true,
  );

  /// 预取的下一首直链(曲目 id → 直链 + 档位 + 取得时间)。
  ///
  /// 为什么预取: 播完一首再去取链(数百毫秒)+ 让播放器重新 prepare, 表现为
  /// 连续播放每首之间都"卡一下"。提前把下一条直链拿到手, 换曲就只剩播放器
  /// 自己的缓冲。直链有时效(约几分钟到几十分钟), 所以带时间戳, 超过 4 分钟不用。
  /// `note` 随直链一起存: 试听/降级是要在播放条上说的, 预取命中时不能丢。
  final Map<int, ({String url, String level, DateTime at, StreamNote? note})>
  _prefetchedUrls =
      <int, ({String url, String level, DateTime at, StreamNote? note})>{};

  /// 取出可用的预取直链(**复用, 不删**; 只靠 TTL + 档位判定失效)。
  ///
  /// 旧实现是"一次性"(命中即 `remove`), 于是**单曲循环每圈都要重新取链**:
  /// 每圈多一次上游请求 (有时还会重新解密) —— 2026-11-28 缓存审计 P1-4。
  /// 直链本身有时效(分钟级), 靠下面 4 分钟 TTL 与档位比对就能保证不用过期地址。
  ({String url, StreamNote? note})? _takePrefetchedUrl(
    int trackId,
    String level,
  ) {
    final hit = _prefetchedUrls[trackId];
    if (hit == null) return null;
    if (hit.level != level) return null;
    if (DateTime.now().difference(hit.at) > const Duration(minutes: 4)) {
      _prefetchedUrls.remove(trackId); // 过期了就挤掉, 不留给下一次
      return null;
    }
    return (url: hit.url, note: hit.note);
  }

  /// 后台预取"下一首"的直链(随机/单曲循环没有可预知的下一首, 直接跳过)。
  void _prefetchNextTrack() {
    // 引导态下"下一首"是顺序的下一格(随机/单曲循环的 peekNext 在这里恒为 null)
    final next = guideOf() == QueueGuide.none
        ? queue.peekNext()
        : queue.peekSequential();
    if (next == null || !next.playable || isLocalAudioTrackId(next.id)) {
      return;
    }
    final id = next.id.toInt();
    if (_prefetchedUrls.containsKey(id)) return;
    final level = AppSettings.instance.audioLevel;
    unawaited(() async {
      try {
        // 带上歌曲上下文: 插件侧要用它拼上游 musicInfo(name/singer 缺了, 关键词系脚本取不到链);
        // 内置 provider 不看这些字段。
        final stream = await rust.songUrl(
          trackId: next.id,
          level: level,
          name: next.name,
          singer: next.artist,
          albumName: next.album,
          interval: next.durationMs ~/ BigInt.from(1000),
        );
        final url = stream.url;
        if (url == null || url.isEmpty) return;
        _prefetchedUrls[id] = (
          url: url,
          level: level,
          at: DateTime.now(),
          note: StreamNote.fromStream(stream),
        );
        if (_prefetchedUrls.length > 8) {
          _prefetchedUrls.remove(_prefetchedUrls.keys.first);
        }
      } catch (_) {
        // 预取失败无所谓: 真正换曲时还会走一次正常取链
      }
    }());
  }

  /// 通知栏/锁屏封面缓存(按已经按档位裁好的 URL 存, 最多 8 张)。
  final Map<String, Uint8List> _notificationArtwork = <String, Uint8List>{};

  /// 取当前播放内容的封面字节给系统通知用(播客/歌曲/电台都走 coverUrl)。
  ///
  /// 超时 300ms 就放弃: 封面是锦上添花, 绝不能为了它把播放拖慢(用户要求
  /// "总是乐观播放已经得到的片段")。UI 上刚显示过的封面通常已在
  /// cover_art.dart 的字节 LRU 里, 这条 await 实际是微任务级别。
  Future<Uint8List?> _artworkFor(rust.SongDto song) async {
    final url = song.coverUrl;
    if (url == null || url.isEmpty) return null;
    final key = neteaseThumbUrl(httpsImageUrl(url), width: 512, height: 512);
    final cached = _notificationArtwork[key];
    if (cached != null) return cached;
    try {
      final bytes = await fetchImageBytes(key)
          .timeout(const Duration(milliseconds: 300));
      if (_notificationArtwork.length >= 8) {
        _notificationArtwork.remove(_notificationArtwork.keys.first);
      }
      _notificationArtwork[key] = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 取链 + 上播放器(原 `_resolveAndPlay`)。
  ///
  /// 取链优先用预取结果, 没有才真的去取(retryNetwork: 移动网络切网偶发
  /// connection reset, 取链幂等所以值得重试)。
  Future<_StartOutcome> _resolveAndPlay(
    rust.SongDto song,
    int gen,
    GuideCursor? cursor,
  ) async {
    bool stale() =>
        _disposed || _superseded(gen) || (cursor?.isStale() ?? false);
    // 没版权的曲目连取链都不用试; 自动续播时静默跳过(点列表才提示, 否则一路弹窗)
    if (!song.playable) return _StartOutcome.skipped;
    try {
      // 先用预取的直链(有就用, 省掉几百毫秒); 没有才真的去取。
      final level = AppSettings.instance.audioLevel;
      final prefetched = _takePrefetchedUrl(song.id.toInt(), level);
      String? url = prefetched?.url;
      var note = prefetched?.note;
      if (url == null) {
        // 移动网络切网时会偶发 connection reset, 取链是幂等的, 值得重试
        final stream = await retryNetwork(
          () => rust.songUrl(
            trackId: song.id,
            level: level,
            name: song.name,
            singer: song.artist,
            albumName: song.album,
            interval: song.durationMs ~/ BigInt.from(1000),
          ),
        );
        url = stream.url;
        // 试听片段 / 静默降级 如实带出来(方案 A: 信息无损)
        note = StreamNote.fromStream(stream);
      }
      // 代际守卫(第一个 await 之后): 取链期间用户又点了别的歌 ⇒ 这次结果作废,
      // 不提示、不改提示条、不上播放器、不动队列、不落盘。
      if (stale()) return _StartOutcome.skipped;
      if (url == null) {
        // 没拿到直链 ⇒ 清掉提示(不能让上一条曲目的「试听」标签挂在别的曲子上)
        publishStreamNote(null, null);
        if (!_disposed) {
          toastError(
            trArgs('《{0}》没有可用直链(会员曲目需先登录), 已跳过', <Object?>[song.name]),
          );
        }
        return _StartOutcome.skipped;
      }
      // Android 的响度均衡要靠这条直链去 Media3 的 SimpleCache 里找缓存文件;
      // 注意必须用**播放时实际用的**URL(playback.play 会把 http 升级成 https),
      // 否则 SimpleCache 的 key 对不上, 永远找不到缓存文件.
      final playingId = song.id.toInt();
      final cacheKeyUrl = preferHttpsStreamUrl(url);
      _streamUrlByTrack[playingId] = cacheKeyUrl;
      if (_streamUrlByTrack.length > 64) {
        _streamUrlByTrack.remove(_streamUrlByTrack.keys.first);
      }
      // 播放条上的「试听 mm:ss / 已降级 极高」提示(只读展示, 不参与播放控制)
      publishStreamNote(song.id, note);
      // 恢复现场的续播位置: 只对恢复出来的那一首有效; **成功落地才 consume**,
      // 这样同一首并发两次起播/一次失败重试都还能拿到记忆位置(取走即清会让
      // 后发起的那次拿到 0 并从开头起播)。改播别的曲目则立即清掉上一首的记忆。
      // 封面是第二个真实 await(命中缓存时是微任务级, 未命中要下载): 期间可能又被点歌
      final artwork = await _artworkFor(song);
      // 代际守卫(上播放器之前): 旧代绝不能把播放器改成自己要播的那首
      if (stale()) return _StartOutcome.skipped;
      final resumeMs = _resumePositionFor(song.id);
      final state = await playback.play(
        trackId: song.id,
        url: url,
        title: song.name,
        artist: song.artist,
        // 边下边播(桌面)时解码器拿不到总时长, 进度条用接口时长兜底
        durationMs: song.durationMs,
        // 通知栏图标 = 当前播放内容的封面(歌曲/播客统一走 coverUrl)
        artwork: artwork,
        // Android: 直接按这个位置起播(MediaItem 的起播位置, 不依赖 seek 通道的时序)
        startPositionMs: resumeMs > 0 ? BigInt.from(resumeMs) : null,
      );
      if (_disposed) return _StartOutcome.started;
      // 代际守卫(adoptPlayer 之前): 播放调用本身也是异步的 —— 它落地期间用户又切歌时,
      // 这份快照属于旧曲, 写回播放条/现场就是「播错歌」。真实状态由 500ms 轮询收敛。
      if (stale()) {
        await _silenceLateStart(state);
        return _StartOutcome.skipped;
      }
      // 新起播回执可能仍是上一首的快照(含旧输出错误): 只保留属于当前曲目的错误。
      final adopted = state.trackId == song.id
          ? state
          : state.withoutOutputError();
      // 播放真的落地了: 恢复占位态到此结束(失败路径保留它, 别把记忆位置冲掉)
      _restoredFromDisk = false;
      _consumeResumePosition(song.id, resumeMs);
      // 在发布播放态和预取下一首之前，一次提交实际起播的下标及新增批次。
      if (cursor != null) {
        queue.updateItems(cursor.queue.items, startAt: cursor.queue.index);
        queueChanged();
      }
      if (adopted.outputError != null) {
        adoptPlayer(adopted);
        _reportPlaybackFailure(song.id, adopted.outputError!);
        return _StartOutcome.playbackFailed;
      }
      adoptPlayer(adopted);
      // adoptPlayer 会清守卫; 起播后再装上, 等原生 PlayerInfo 追上这份起播快照。
      _armSettleGuard(
        trackId: song.id,
        minPositionMs: resumeMs,
        durationMs: adopted.durationMs.toInt(),
      );
      // 桌面(Rust)没有起播位置参数 ⇒ 起播后 seek 到同一位置;
      // Android 的起播位置已随 play(positionMs) 交给 ExoPlayer(setMediaItem(item, startMs)),
      // 补 seek 反而可能把已前进几十毫秒的进度回拨 ⇒ Android 分支跳过(审计 P2, 2026-11-23)。
      if (resumeMs > 0 && !_disposed && !playback.isAndroid) {
        await seekTo(resumeMs.toDouble());
        // 桌面续播的 seek 也是真实 await: 期间用户可能已点别的歌(playGen 变)或
        // 页面已销毁 —— 旧代到此为止, 响度账本/历史/歌词/预取都属于新曲, 不得再写。
        if (_disposed || _superseded(gen)) return _StartOutcome.skipped;
      }
      // 立刻按这首的响度给一次增益(未测到就先 0 dB, 轮询里会再补一次)
      _loudnessAppliedTrackId = playingId;
      unawaited(applyLoudnessForTrack(playingId, streamUrl: cacheKeyUrl));
      // 本地播放历史(未登录/离线时"最近听过"的来源); 失败不影响播放
      unawaited(rust.rememberPlay(song: song).catchError((_) => false));
      unawaited(lyric.load(song.id));
      // 播放已经起来了, 顺手把下一首的直链拿到手(让连续播放不再每首卡一下)
      _prefetchNextTrack();
      return _StartOutcome.started;
    } catch (e) {
      // 播放没起来: 同一首的续播位置仍在(只有成功落地才 consume), 重试仍从记忆位置续。
      // 改播别的曲目才会清掉它(见 `_resumePositionFor`)。
      // 被后一次起播取代的旧代失败也不许弹错(会盖掉新曲的操作反馈)。
      if (stale()) return _StartOutcome.skipped;
      final failure = playbackFailureFromError(e);
      if (failure != null) {
        _reportPlaybackFailure(song.id, failure);
        return _StartOutcome.playbackFailed;
      }
      toastError(friendlyError(e));
      return _StartOutcome.skipped;
    }
  }

  // ---------------- 播放/暂停/停止 ----------------

  /// 播放条"播放/暂停"(原 `_toggle`)。启动时恢复的现场 / 空播放器 → 按播放
  /// 等于"从保存的位置续播这一首"。
  Future<void> toggle() async {
    if (_inBackground) return;
    if (_restoredFromDisk || _player?.trackId == null) {
      final song = queue.current;
      if (song != null) {
        // 恢复现场的起播要取链(几百 ms): 连点两次播放不能并发起播两次
        // (会让两次各自取链、后一次把前一次取代, 还多一轮无谓的原生 play)。
        if (_resumeStarting != null) return;
        final request = _resumeStarting = Object();
        try {
          // 不在 `_resolveAndPlay` 落地前清 _restoredFromDisk: 取链期间轮询会拿空的
          // 播放器状态覆盖恢复出来的播放条。清理由 playSong/_resolveAndPlay 负责。
          // 续播位置不在这里 seek: 统一在 `_resolveAndPlay` 取,
          // 这样任何起播路径都吃得到, 不必每处记得再 seek 一次。
          await playSong(song, explicit: true);
        } finally {
          if (_resumeStarting == request) _resumeStarting = null;
        }
        return;
      }
    }
    if (_toggleGen != null) return;
    // 暂停回包可能还在路上，显式继续必须使其失效，不能反被旧快照盖掉。
    final resumeAfterBackground = _backgroundPaused;
    final gen = resumeAfterBackground ? ++_playGen : _playGen;
    // 暂停/继续也是用户播放意图: 在飞的心动模式/私人 FM 取数回包靠 playActionSeq
    // 判 stale, 只按暂停/继续若不推进序号, 旧回包到达时仍会整队覆盖并抢播。
    bumpPlayActionSeq();
    final playing = !resumeAfterBackground && (_player?.playing ?? false);
    _toggleGen = gen;
    try {
      final state = playing ? await playback.pause() : await playback.resume();
      // await 期间用户已换歌/起播: 这份旧的暂停/继续回包不能盖掉新状态
      if (_disposed) return;
      if (_superseded(gen)) return await _silenceLateStart(state);
      adoptPlayer(state);
      // 状态记忆: 暂停/继续都立刻记一次位置(退出时最多差 5s)
      _persist(force: true);
    } finally {
      if (_toggleGen == gen) _toggleGen = null;
    }
  }

  /// 清空队列后停播(原 `_stopAfterQueueEmpty` 里的 stop 部分)。
  /// 播放后端未就绪时忽略: 队列已经是空, UI 保持一致。
  Future<void> stopPlayback() async {
    // 停播也抢代际: 清空队列前若还有取链在途, 那份晚到的结果不许把歌又播起来
    final gen = ++_playGen;
    bumpPlayActionSeq();
    _playLoadingGen = null;
    _resumeAfterPlayMs = 0;
    _resumeAfterPlayTrackId = null;
    _restoredFromDisk = false;
    try {
      final state = await playback.stop();
      if (_disposed || _superseded(gen)) return;
      adoptPlayer(state);
      _expectStopped = true;
    } catch (_) {}
  }

  // ---------------- 现场恢复 / 落盘 ----------------

  /// 启动时从 play_state.json 恢复了上次的队列/曲目(尚未真正加载到播放器)。
  /// 这段时间里轮询到"播放器空"不能把恢复出来的播放条清掉; 用户按播放才真正续播。
  bool _restoredFromDisk = false;

  /// 恢复出来的续播位置(毫秒) + 它属于哪首: 用户按播放时**只**对这首生效, 且只取一次。
  ///
  /// 为什么要记 id: 恢复后用户可能直接从搜索另点一首, 那个位置不能套到新曲上。
  int _resumeAfterPlayMs = 0;
  BigInt? _resumeAfterPlayTrackId;

  /// 恢复现场的起播在途(连点播放去重)
  Object? _resumeStarting;

  /// 暂停/继续命令在途(连点 toggle 去重)
  int? _toggleGen;

  /// 停止请求刚发出、原生快照还没清空时为 true(防旧曲目被 poll 复活)
  bool _expectStopped = false;

  /// 起播落地后的"等原生确认"守卫: 记住刚起播的曲目/最小位置/时长。
  ///
  /// Android 的 `play` 返回值按请求拼出(立即有起播位置), 而 MediaController 的
  /// PlayerInfo 靠 binder 回调刷新, 500ms 轮询在追上之前可能读到空/旧快照。
  /// 守卫期间忽略不满足"同曲 + 位置不低于起播点 + 时长已回来"的轮询结果,
  /// 一旦追上或任何显式 adoptPlayer(seek/暂停/停止)即清掉。
  BigInt? _settleTrackId;
  int _settleMinPositionMs = 0;
  int _settleDurationMs = 0;

  /// 取"恢复现场的续播位置"(不清): 只对 [trackId] 这首有效。
  ///
  /// 同一首失败/被取代都保留(成功落地才由 [_consumeResumePosition] consume);
  /// 改播别的曲目返回 0 并立即清掉上一首的记忆(用户另点了别的歌, 以后再回到
  /// 这首不该沿用旧位置)。
  int _resumePositionFor(BigInt trackId) {
    final ms = _resumeAfterPlayMs;
    final id = _resumeAfterPlayTrackId;
    if (id != null && id != trackId) {
      _resumeAfterPlayMs = 0;
      _resumeAfterPlayTrackId = null;
      return 0;
    }
    if (ms <= 0 || id != trackId) return 0;
    return ms;
  }

  /// 同一首起播成功落地后清掉已用掉的续播位置(失败/被取代时保留, 重试仍从记忆
  /// 位置起; 改播别的曲目由 [_resumePositionFor] 立即清)。
  void _consumeResumePosition(BigInt trackId, int ms) {
    if (ms <= 0) return;
    if (_resumeAfterPlayTrackId == trackId && _resumeAfterPlayMs == ms) {
      _resumeAfterPlayMs = 0;
      _resumeAfterPlayTrackId = null;
    }
  }

  /// 装上"等原生确认"守卫(adoptPlayer 会清掉它, 所以起播路径在 adopt 之后调用)
  void _armSettleGuard({
    required BigInt trackId,
    required int minPositionMs,
    required int durationMs,
  }) {
    _settleTrackId = trackId;
    _settleMinPositionMs = minPositionMs;
    _settleDurationMs = durationMs;
  }

  /// 上次落盘播放现场的时间(节流: 每 5s 最多一次, 避免每 500ms 轮询都写文件)
  DateTime? _lastStateSave;

  /// 状态记忆: 恢复上次退出时的播放现场(队列 + 当前曲 + 位置)。
  ///
  /// 只恢复"看起来的样子", 不自动播放 —— 用户可能只是在后台/耳机里退出的,
  /// 重开 App 吓一跳不合适。点播放才真正取链, 并从保存的位置续播。
  Future<void> restoreFromDisk(String dataDir) async {
    if (dataDir.isEmpty || queue.items.isNotEmpty) return;
    final saved = await PlaybackStateStore(dataDir).load();
    if (saved == null || saved.songs.isEmpty || _disposed) return;
    if (queue.items.isNotEmpty) return; // 期间用户已经点歌了, 不覆盖
    // 恢复出来的队列没有分页上下文(续页闭包不可序列化)
    replaceQueue(saved.songs, startAt: saved.index);
    queue.mode = saved.mode;
    final song = saved.current;
    _player = PlayerView(
      trackId: song.id,
      playing: false,
      positionMs: BigInt.from(saved.positionMs),
      durationMs: song.durationMs,
      volume: 1.0,
    );
    _restoredFromDisk = true;
    // F7: 记住续播位置与它属于哪首 —— 用户下个动作若是"播放", 就从这里起播(不是 0)
    _resumeAfterPlayMs = saved.positionMs;
    _resumeAfterPlayTrackId = song.id;
    // 事件通知: 恢复出来的曲目不会走 `_playSong`(用户可能一直不点播放),
    // 歌词/歌曲信息就永远停在「暂无 / 信息不可用」。开 App 即提前取一次
    // (幂等, 失败只进 `LyricController.error`, 点播放时还会再试)。
    unawaited(lyric.load(song.id));
    // 只恢复队列与播放现场, **不进"歌单浏览态"**: 那是搜索页里的一个显示
    // 状态, 冷启动时把它填上会让 App 一开就停在"正在播放"列表(用户反馈)。
    // 队列本身仍可从播放条/播放队列看到。页面态的清零由 onRestored 的 setState 做
    // (与拆分前同一个 setState, 不额外多一次重建)。
    if (!_disposed) onRestored();
  }

  /// 状态记忆: 落盘当前现场(节流 5s; [force] 用于换曲/暂停等必须立刻记住的时刻)。
  void _persist({bool force = false}) {
    final dir = dataDirOf();
    if (dir == null || dir.isEmpty || _restoredFromDisk) return;
    // 取链中队列可能已换成 B，但暂停/轮询仍读到 A。保留上一次完整的现场，
    // 直到新曲起播且下标与播放器一致；本地文件和空播放器也不落盘。
    final player = _player;
    if (_playLoadingGen != null ||
        player == null ||
        player.trackId == null ||
        isLocalAudioTrackId(player.trackId) ||
        player.trackId != queue.current?.id) {
      return;
    }
    final now = DateTime.now();
    final last = _lastStateSave;
    if (!force &&
        last != null &&
        now.difference(last) < const Duration(seconds: 5)) {
      return;
    }
    _lastStateSave = now;
    unawaited(
      PlaybackStateStore(dir).save(
        SavedPlayback(
          songs: queue.items,
          index: queue.index,
          positionMs: player.positionMs.toInt(),
          mode: queue.mode,
          libraryTitle: libraryTitleOf(),
        ),
      ),
    );
  }

  /// 队列被清空时抹掉现场(否则下次启动会恢复出一个空壳播放条)。
  Future<void> clearSavedState() async {
    final dir = dataDirOf();
    if (dir == null || dir.isEmpty) return;
    await PlaybackStateStore(dir).clear();
  }

  // ---------------- 响度增益簿记(轮询里用) ----------------

  /// 已经为哪首曲目应用过响度增益(避免每 500ms 轮询都重算)
  ///
  /// 本地音频同样靠它去重: 轮询里对哨兵 id 只跳过一次, 不会每 500ms 重算一遍。
  int? _loudnessAppliedTrackId;

  /// 最近取到的直链(曲目 id -> url): Android 的响度测量要靠它去 SimpleCache 里找缓存文件
  final Map<int, String> _streamUrlByTrack = <int, String>{};

  /// 上一次"补测响度"的时间(Android 的缓存文件要整首存完才能测, 所以播放中隔一会儿重试)
  DateTime? _lastLoudnessRetry;

  /// 设置里改了响度参数时, 页面已重新应用增益 → 标记成"没换曲"(原
  /// `_loudnessAppliedTrackId = id`)。
  void markLoudnessApplied(int? trackId) => _loudnessAppliedTrackId = trackId;

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    super.dispose();
  }
}
