import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'net_retry.dart';
import 'rust/api_all.dart' as rust;

import 'app_settings.dart';
import 'lru.dart';
import 'playback.dart';
import 'toast.dart';
import 'i18n/i18n.dart';

/// 把 AppSettings 里的播放参数(R2/R2b/R5/R7)翻成一次 FFI 调用。
///
/// 单独抽成无副作用的纯映射, 便于单测"设置值 → 请求参数";
/// 真正调用 Rust/Media3 的 [applyAudioTuning] 两个平台都能跑。
class AudioTuningRequest {
  const AudioTuningRequest({
    required this.gainDb,
    required this.fadeMs,
    required this.eqText,
    this.gainSlewDbPerSec = kGainSlewDefaultDbPerSec,
    this.loudnessGainDb = 0.0,
    this.audioFocus = AudioFocusPolicy.followSystem,
  });

  /// 最终送给播放器的增益(dB): 用户精细音量 + 响度均衡增益, 钳到 -40..+12
  final double gainDb;

  /// 淡入时长(ms): **只作用于从暂停恢复**(2026-11-23); 切歌/首次起播不淡入
  ///
  /// 两端的包络并不相同(D09): Android 是等响感知曲线 `1-(1-t)^3`, 且暂停/停止
  /// 有淡出; 桌面(`ncm-playback` 的 `ramp_scale`)是线性, 且暂停/停止**没有**淡出。
  /// 用户看到的文案按平台分开写, 见设置页的 `fadeCardText`。
  final int fadeMs;

  /// AutoEQ 曲线原文; null = 旁路
  final String? eqText;

  /// 增益变化限速(dB/s): 0 = 瞬时, [kGainSlewDynamicDbPerSec] = 动态 AGC 防 pump。
  ///
  /// 三端同一口径(P-03): 开关只看设置里的「动态响度」, 与平台无关 —— Android 走
  /// Media3 的 ValueAnimator 斜坡, 桌面走 Rust 的 GainLimiter, 斜率值完全一样。
  final double gainSlewDbPerSec;

  /// 响度均衡给出的静态增益(RG 2.0 语义), 仅用于测试与调试回显
  final double loudnessGainDb;

  /// 被其他媒体抢占时的播放行为(Android 音频焦点策略; 桌面平台无此概念, 透传即可)。
  ///
  /// 放进请求里是为了让「设置里改了这一项」也能走本文件那条统一的
  /// `configure` 落地链路(见 [applyAudioTuning]): 否则改完要等下次起播才生效。
  final AudioFocusPolicy audioFocus;

  /// 从设置快照构造。
  ///
  /// [loudnessGainDb] 由 [applyLoudnessForTrack] 从测量结果算好传进来:
  /// 未开响度均衡 / 未测到 / 关闭时一律为 0(即"不改变现状")。
  factory AudioTuningRequest.fromSettings(
    AppSettings s, {
    double loudnessGainDb = 0.0,
  }) {
    final text = s.eqProfileText?.trim();
    final loudness = s.loudnessNormalize ? loudnessGainDb : 0.0;
    return AudioTuningRequest(
      gainDb: (s.volumeGainDb + loudness).clamp(-40.0, 12.0),
      fadeMs: s.fadeMs,
      eqText: (text == null || text.isEmpty) ? null : s.eqProfileText,
      gainSlewDbPerSec: gainSlewForSettings(s),
      loudnessGainDb: loudness,
      audioFocus: s.audioFocus,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AudioTuningRequest &&
      other.gainDb == gainDb &&
      other.fadeMs == fadeMs &&
      other.eqText == eqText &&
      other.gainSlewDbPerSec == gainSlewDbPerSec &&
      other.audioFocus == audioFocus;

  @override
  int get hashCode =>
      Object.hash(gainDb, fadeMs, eqText, gainSlewDbPerSec, audioFocus);

  @override
  String toString() =>
      'AudioTuningRequest(gain=$gainDb dB, fade=$fadeMs ms, '
      'slew=$gainSlewDbPerSec dB/s, focus=${audioFocus.id})';
}

/// 动态响度(AGC)的增益限速(dB/s): 防 pump 的验收口径(任务书 §5 "<= 3 dB/s")。
const double kGainSlewDynamicDbPerSec = 3.0;

/// 静态响度均衡/纯手动时的限速: 0 = 瞬时(拖滑杆立刻听到变化)。
const double kGainSlewDefaultDbPerSec = 0.0;

/// 设置快照 → 增益限速(dB/s)。Android 与桌面共用这一条口径(P-03)。
double gainSlewForSettings(AppSettings s) =>
    s.loudnessDynamic ? kGainSlewDynamicDbPerSec : kGainSlewDefaultDbPerSec;

/// 曲线校验(R7 导入时用): 成功返回生效滤波器数, 失败抛出带 "第 N 行" 的错误。
Future<rust.EqValidationDto> validateEqProfile(String text) =>
    rust.eqProfileValidate(text: text);

/// 平台门面(无状态: 只做通道/Rust 的分发)
final Playback _facade = Playback();

/// 每个曲目测得的响度增益缓存(避免每次切歌都过一遍 FFI)。
///
/// 必须有上限(2026-11-28 缓存审计 C12): 以前是裸 Map, 按听过的曲目线性增长。
/// 每条只是个 double, 512 首 ≈ 几 KB, 但收口后内存不再随听歌数无界增长。
final LruMap<int, double> _loudnessGainCache = LruMap<int, double>(
  maxEntries: 512,
);

/// 当前响度账本对应的曲目(`applyLoudnessForTrack` / [applyAudioTuningForTrack] 更新)。
///
/// 设置变更触发的调音请求只有音量/EQ/焦点新值、不知道当前曲的测量结果;
/// 靠它把已缓存的响度增益带上(无缓存回落 0), 并让测量晚到的旧曲识别出
/// "当前曲已换"而不覆盖新曲(P2-1)。
int? _loudnessTrackId;

/// 冷启动「播放器还没就绪」的重试退避(ms): 最多 3 次, 合计再等 1.7s。
///
/// 竞态来源(P-06): `main.dart` 的 `_bootstrap` 里 `unawaited(applyAudioTuning())`
/// 与 Android `PlaybackService` 的创建(MediaController.Builder)无任何同步, 服务
/// 还没起来时 `configure` 返回 `not_ready`; 早先这里 `catch (_) {}` 整个吞掉 ⇒
/// 用户保存的音量/淡入/EQ 一次全没落地, 连一条日志都没有。
const List<int> kTuningRetryDelaysMs = <int>[200, 500, 1000];

/// 一次调音调用是"播放器还没就绪"(值得重试)还是"真失败"。
///
/// - Android: 通道错误码 `not_ready`(MainActivity 的 configure 分支);
/// - 桌面: Rust core 还没 init 时抛的 "core not initialized"。
bool isTuningNotReady(Object error) {
  if (error is PlatformException) return error.code == 'not_ready';
  final text = error.toString().toLowerCase();
  return text.contains('not_ready') || text.contains('not initialized');
}

/// 「最新请求优先」序号: 每次调音([applyAudioTuning])与每次按曲测响度
/// ([applyLoudnessForTrack])都在 await 之前领一个号; 只有仍等于本值的那张票才
/// 有资格落地、重试、提示。
///
/// 竞态来源(2026-12-19 竞态审计 P1-5): 旧请求进了 `not_ready` 退避重试, 期间新
/// 请求已把新参数应用到播放器, 旧请求重试成功又把参数改回旧值; 或切歌后旧曲的
/// 响度测量才完成, 拿旧曲增益覆盖正在播的新曲。
int _tuningSeq = 0;

/// 这张请求票是否仍是最新(被更新的调音/响度请求取代后返回 false)。
bool _isCurrentTuning(int seq) => seq == _tuningSeq;

/// EQ 旁路是否已经提示过(同一状态只打扰一次: 播放 tick 会反复调本函数)。
bool _eqBypassNotified = false;

/// 调音最终失败是否已经提示过(冷启动连续失败同样只提示一次)。
bool _tuningFailureNotified = false;

/// 测试用: 清掉"已经提示过"的去重状态。
@visibleForTesting
void resetAudioTuningNotices() {
  _eqBypassNotified = false;
  _tuningFailureNotified = false;
}

/// 消费 Android `configure` 的回显(`eqApplied/eqError/eqFilters`)。
///
/// Kotlin 侧解析失败时 EQ 会被旁路(播放照常进行), 但以前 Dart 侧把回显整个丢掉,
/// 用户改了曲线"没生效"却毫无线索(P-05 立即项)。现在: logcat 打 `NCM-EQ` 前缀,
/// 并在**状态变化**时给一次 UI 提示 —— 每次 tick 都弹会把人烦死。
void _reportEqEcho(Map<String, Object?>? echo) {
  if (echo == null) return; // 桌面/老版本不回显: 无事可做
  final applied = echo['eqApplied'];
  if (applied == true) {
    if (_eqBypassNotified) {
      _eqBypassNotified = false;
      debugPrint('NCM-EQ 曲线已生效(此前被旁路)');
    }
    return;
  }
  if (applied != false) return; // 不回显 EQ 结果的老版本: 不误报
  final error = (echo['eqError'] as String?)?.trim();
  final detail = (error == null || error.isEmpty) ? tr('原因未知') : error;
  final filters = echo['eqFilters'];
  debugPrint('NCM-EQ 曲线未生效, 已旁路(filters=$filters): $detail');
  if (_eqBypassNotified) return;
  _eqBypassNotified = true;
  showGlobalToast(trArgs('自定义响度曲线未生效: {0}', <Object?>[detail]), isError: true);
}

/// 真正调一次底层(不含重试/上报), 把两个平台分支与重试逻辑分开。
///
/// [seq] = 本次调音请求的序号: 回显只在仍是当前请求时消费, 旧请求的回显不能
/// 清掉/弹出 EQ 旁路提示(那是更新的状态才该管的事)。
Future<void> _applyTuningOnce(AudioTuningRequest request, int seq) async {
  if (_facade.isAndroid) {
    // Android: Media3(S3)消费同一份参数 —— 增益乘系统音量档、淡入用 ValueAnimator、
    // 硬解/边听边存/缓存上限/EQ 由 Kotlin 侧建 player 时套用
    final echo = await _facade.applyTuning(
      gainDb: request.gainDb,
      fadeMs: request.fadeMs,
      hardwareDecode: AppSettings.instance.hardwareDecode,
      streamCache: AppSettings.instance.streamCache,
      cacheLimitMb: AppSettings.instance.cacheLimitMb,
      eqText: request.eqText,
      // 动态 AGC 才限速 3 dB/s(防 pump); 静态 RG2.0(默认)保持瞬时。
      // 桌面分支把**同一个值**交给 Rust 的 GainLimiter(P-03)。
      gainSlewDbPerSec: request.gainSlewDbPerSec,
      // 音频焦点策略(「总是在后台播放」/「总是停止播放」/「跟随系统」)
      audioFocus: request.audioFocus.id,
    );
    if (_isCurrentTuning(seq)) _reportEqEcho(echo);
    return;
  }
  // 桌面(Linux/Windows): rodio + Rust 的 GainLimiter。斜率与 Android 同口径:
  // 0 = 瞬时(静态/手动), 3 dB/s = 动态 AGC 防 pump。
  await rust.playerConfigure(
    gainDb: request.gainDb,
    fadeMs: request.fadeMs,
    eqText: request.eqText,
    gainSlewDbPerSec: request.gainSlewDbPerSec,
  );
}

/// 把当前设置的播放参数应用到播放器。
///
/// - Android: 走 Media3(S3 车道)的 `ncm/player` configure;
/// - 其它平台(Linux 桌面): 走 Rust rodio。
/// 失败不抛给调用方: 播放参数属于"锦上添花", 不能因为它把播放/启动流程打断;
/// 但**不再静默** —— 冷启动竞态按 [kTuningRetryDelaysMs] 有限次重试, 仍失败则
/// 打日志 + 一次性提示, 其它异常同样留日志(P-06)。
///
/// [loudnessGainDb] 不传(null)时沿用当前曲已缓存的响度增益:
/// 设置变更(EQ/音量/焦点)用默认请求重配时不能把当前曲的响度增益冲成 0 dB;
/// 启动时还没有当前曲、或当前曲未测到时安全回落 0(P2-1)。
///
/// [retryDelaysMs] 仅供测试缩短退避, 生产调用方不用传。
Future<void> applyAudioTuning({
  double? loudnessGainDb,
  List<int> retryDelaysMs = kTuningRetryDelaysMs,
}) async {
  final seq = ++_tuningSeq;
  final trackId = _loudnessTrackId;
  final effectiveLoudness =
      loudnessGainDb ??
      (trackId == null ? 0.0 : (_loudnessGainCache[trackId] ?? 0.0));
  final request = AudioTuningRequest.fromSettings(
    AppSettings.instance,
    loudnessGainDb: effectiveLoudness,
  );
  final maxAttempts = retryDelaysMs.length + 1;
  for (var attempt = 1; ; attempt++) {
    // 退避等待结束后(以及每轮循环开头)复查: 已被更新的请求取代就静默作废,
    // 旧参数绝不能晚到覆盖新参数
    if (!_isCurrentTuning(seq)) return;
    try {
      await _applyTuningOnce(request, seq);
      if (!_isCurrentTuning(seq)) return;
      _tuningFailureNotified = false;
      return;
    } catch (e) {
      // 旧请求的失败/重试/提示都不再有意义: 静默丢弃, 不误报"播放参数暂未生效"
      if (!_isCurrentTuning(seq)) return;
      final retryIndex = attempt - 1;
      if (isTuningNotReady(e) && retryIndex < retryDelaysMs.length) {
        final delayMs = retryDelaysMs[retryIndex];
        debugPrint(
          'NCM-TUNING 播放器未就绪, ${delayMs}ms 后重试($attempt/$maxAttempts)',
        );
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        continue;
      }
      // 走到这里就是最终失败: 不可重试(如通道参数错), 或重试用完
      debugPrint('NCM-TUNING 播放参数未生效($attempt/$maxAttempts): $e');
      if (!_tuningFailureNotified) {
        _tuningFailureNotified = true;
        showGlobalToast(tr('播放参数暂未生效, 下次启动会重新应用'), isError: true);
      }
      return;
    }
  }
}

/// 设置变更(EQ/音量/焦点等)后按当前曲重配调音。
///
/// [trackId] 以播放协调器给的当前曲为准(本地音频/无曲时也同步过来, 避免
/// 沿用上一首的缓存增益); 无缓存时安全回落 0 dB。
Future<void> applyAudioTuningForTrack(int? trackId) {
  _loudnessTrackId = trackId;
  return applyAudioTuning();
}

/// R2b: 为某首曲目应用响度均衡。
///
/// 顺序: 缓存命中 → 直接用; 未测且音频已缓存 → 后台测量并写 `loudness.json`;
/// 都没拿到(未缓存/未解码能力) → 按 0 dB 播放(任务书 §2.1 的验收口径)。
Future<void> applyLoudnessForTrack(int trackId, {String? streamUrl}) async {
  // 在测量 await **之前**领号: 测量期间若已有更新的调音请求或切歌(新曲会再调
  // 本函数/applyAudioTuning), 这张票即作废。不能"测完再领号"—— 那样旧曲的
  // 测量照样会调 applyAudioTuning 并把正在播的新曲增益覆盖成旧曲的。
  final seq = ++_tuningSeq;
  final settings = AppSettings.instance;
  if (!settings.loudnessNormalize) {
    _loudnessTrackId = null;
    await applyAudioTuning();
    return;
  }
  _loudnessTrackId = trackId;
  var gain = _loudnessGainCache[trackId];
  if (gain == null) {
    final target = settings.loudnessTargetLufs;
    try {
      var dto = await rust.loudnessCached(
        trackId: BigInt.from(trackId),
        targetLufs: target,
      );
      // Android: 音频在 Media3 的 SimpleCache 里, 先问 Kotlin 要缓存文件路径再让 Rust 解码测量
      if (dto == null && streamUrl != null && _facade.isAndroid) {
        final path = await _facade.cachedAudioFile(streamUrl);
        if (path == null) {
          debugPrint('[R2b] 播放中还没有可测的缓存文件 track=$trackId');
        } else {
          dto = await rust.loudnessMeasurePath(
            trackId: BigInt.from(trackId),
            path: path,
            targetLufs: target,
            formatHint: _formatHintFromUrl(streamUrl),
          );
        }
      }
      dto ??= await rust.loudnessMeasureCached(
        trackId: BigInt.from(trackId),
        targetLufs: target,
      );
      if (dto != null) {
        gain = dto.gainDb;
      } else {
        debugPrint('[R2b] 未拿到测量结果 track=$trackId(先按 0 dB 播)');
      }
    } catch (e) {
      // 测量失败(未缓存 / 解码失败)就让这首按 0 dB 播, 但要留下可查的日志
      debugPrint('[R2b] 测量失败 track=$trackId: ${describeError(e)}');
    }
  }
  // 只有真的测到才记进缓存: 否则 0 dB 会被当成"已知", 之后的补测就不会再发生了
  if (gain != null) _loudnessGainCache.put(trackId, gain);
  // 测量期间被更新的调音请求或切歌取代:
  // - 同一首仍是当前曲(设置变更抢占了这张票, 新请求按缓存缺失回落成 0 dB):
  //   把刚入缓存的增益按最新设置补落地, 否则当前曲停在 0 dB 直到换曲/重启;
  // - 已切歌/换曲(`_loudnessTrackId` 已变): 丢弃, 旧曲增益不能套到新曲上。
  if (!_isCurrentTuning(seq)) {
    if (gain != null && _loudnessTrackId == trackId) {
      await applyAudioTuning(loudnessGainDb: gain);
    }
    return;
  }
  await applyAudioTuning(loudnessGainDb: gain ?? 0.0);
}

/// Media3 缓存文件没有扩展名, symphonia 的 m4a/mp4 解封装需要扩展名提示 ⇒ 从直链里猜
String? _formatHintFromUrl(String url) {
  for (final ext in const ['mp3', 'flac', 'm4a', 'mp4', 'ogg', 'wav']) {
    if (url.toLowerCase().contains('.$ext')) return ext;
  }
  return null;
}

/// 某首曲目的响度增益是否已经算出来过(用于"还没测到就隔一会儿再试")
bool hasLoudnessGain(int trackId) => _loudnessGainCache.containsKey(trackId);

/// 忘记某首曲目的响度增益缓存(切换目标电平后要重算)
void forgetLoudnessGain({int? trackId}) {
  if (trackId == null) {
    _loudnessGainCache.clear();
    _loudnessTrackId = null;
  } else {
    _loudnessGainCache.remove(trackId);
  }
}

/// 上限收敛的最小间隔(P2-9, 2026-11-28 缓存审计)。
///
/// `cache_enforce_limit` 在 Rust 侧是**全目录 walk + stat**(几百个文件), 而桌面每次切歌
/// 都会调一次 —— 连播/跳歌时这是纯浪费 IO。10 分钟内重复调用直接跳过: 跳过只会让
/// 淘汰晚一点发生, 不会让缓存超限失控(真正的兜底仍是上限本身)。
const Duration kCacheEnforceInterval = Duration(minutes: 10);

DateTime? _lastCacheEnforceAt;
int _cacheEnforceRuns = 0;

/// 测试用: 清空节流状态与计数。
@visibleForTesting
void debugResetCacheEnforceThrottle() {
  _lastCacheEnforceAt = null;
  _cacheEnforceRuns = 0;
}

/// 测试用: 真正去扫描了几次(节流命中时不自增)。
@visibleForTesting
int debugCacheEnforceRuns() => _cacheEnforceRuns;

/// 按设置里的上限收敛音频缓存(R5)。[keepTrackId] = 正在播放的曲目, 永不删除。
///
/// [force] = 用户在设置页显式点"立即清理"这类动作, 不受节流限制。
Future<void> enforceCacheLimit({int? keepTrackId, bool force = false}) async {
  final settings = AppSettings.instance;
  if (settings.cacheLimitMb <= 0) return;
  if (!force) {
    final last = _lastCacheEnforceAt;
    if (last != null &&
        DateTime.now().difference(last) < kCacheEnforceInterval) {
      return;
    }
  }
  _lastCacheEnforceAt = DateTime.now();
  _cacheEnforceRuns++;
  try {
    // Android 用 Media3 的 SimpleCache + LeastRecentlyUsedCacheEvictor 自己收敛上限,
    // 这里不重复调用(两边缓存目录是隔离的, 见 PlaybackService 注释)
    if (_facade.isAndroid) return;
    await rust.cacheEnforceLimit(
      limitMb: settings.cacheLimitMb,
      keepTrackId: keepTrackId == null ? null : BigInt.from(keepTrackId),
    );
  } catch (_) {
    // 同上: 缓存清理失败不影响播放
  }
}
