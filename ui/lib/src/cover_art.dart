import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'app_sheet.dart';
import 'file_platform.dart' show FileActionException;
import 'image/url_rewrite.dart';
import 'image_io.dart';
import 'lru.dart';
import 'net_retry.dart';
import 'state_views.dart';
import 'toast.dart';
import 'i18n/i18n.dart';

export 'image/url_rewrite.dart';

/// 图片请求头: 网易云 CDN 对 `Dart/3.x (dart:io)` 这个默认 UA 直接回 403
/// (2026-11-06 实测: 同一 URL, Dart UA 403 / 浏览器 UA 200), 必须显式覆盖.
///
/// 注意: 不能靠 `Image.network(headers: ...)` 来覆盖 UA —— NetworkImage 用的是
/// `HttpHeaders.add`, 会**追加**而不是替换 HttpClient 预置的 `Dart/3.x (dart:io)`,
/// 于是发出去的是 "Dart/3.9 (dart:io), Mozilla/..." 这种拼接值, CDN 照样 403
/// (2026-11-06 logcat 实测: 48 张图全部 statusCode 403)。所以这里自己实现
/// ImageProvider, 用 `HttpClient.userAgent` 彻底替换默认 UA。
const String kImageUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/// 瞬时网络异常(非 HTTP 状态码错误)的重试预算(2026-11-28 缓存审计 C10):
/// 不拉黑候选, 但也不能断网时无限刷请求 —— 有限次、带间隔。
const int kTransientImageRetries = 2;
const Duration kTransientImageRetryDelay = Duration(milliseconds: 400);

/// 测试注入点: 非 null 时图片下载改用它(假 client, 不联网), 只给单测赋值,
/// 用完必须清回 null(addTearDown)。生产代码永远是 null。
@visibleForTesting
HttpClient? debugImageHttpClient;

/// 带正确 UA 的网络图片 Provider.
///
/// 用 `==`/`hashCode` 按 URL 判等: Flutter 的 ImageCache 以 provider 为 key,
/// 因此同一 URL 只会下载/解码一次, tab 切换或列表重建时直接命中缓存,
/// 不再出现"占位符一闪一闪"。
@immutable
class _UaNetworkImage extends ImageProvider<_UaNetworkImage> {
  const _UaNetworkImage(this.url);

  final String url;

  /// 始终 1.0: 不接收外部参数, 保证同一 URL 的 provider 严格相等(命中 ImageCache)
  static const double scale = 1.0;

  /// 独占一个 HttpClient, 把默认 UA 换成浏览器 UA(不是追加, 是整体替换)
  ///
  /// `maxConnectionsPerHost = 6`: 默认(null)不限并发 ⇒ 一屏几十张封面首次加载时
  /// 会对同一个 CDN host 同时开几十条连接(审计 U8, 2026-11-25)。6 是浏览器的一贯取值,
  /// 既不会把 CDN 打到风控, 也足够把一个屏填满。
  static final HttpClient _client = HttpClient()
    ..userAgent = kImageUserAgent
    ..maxConnectionsPerHost = 6
    ..connectionTimeout = const Duration(seconds: 15);

  /// 已下载的**缩略图**字节(LRU: 200 张 / **16MB** 双上限): 避免 provider 重建时重复拉图.
  ///
  /// 只按条数的旧实现在"条目大小差两个数量级"时完全失控: 200 条里既有 20KB 的
  /// 列表缩略图也有 1–2MB 的原图, 上界就是 400MB; 16MB 能把一屏缩略图完整盖住,
  /// 又不至于和 Flutter 自己的 ImageCache 叠出上百 MB 峰值(2026-11-28 缓存审计 P1-2)。
  ///
  /// 原图已分出去(见 [_bigBytes]): 这个 16MB 现在**只装缩略图**, 一张也挤不掉。
  static const int kBytesCacheMaxBytes = 16 << 20;
  static final LruMap<String, Uint8List> _bytes = LruMap<String, Uint8List>(
    maxEntries: 200,
    maxBytes: kBytesCacheMaxBytes,
    sizeOf: (bytes) => bytes.lengthInBytes,
  );

  /// **原图**(不带 `?param=` 的 CDN 直链: 详情大图 / 全屏看图 / 降级链末档)
  /// 单独一个小池(2026-11-28 缓存审计 C9)。
  ///
  /// 以前它和缩略图共用 16MB 池: 一张 300–800KB 的原图占掉 2–5%, 按 15KB/张算
  /// 就是挤掉 20–50 张缩略图 ⇒ 回滚列表时重新下载。原图的复用率又极低(详情页自己
  /// 还留着当前歌的那一份, 换歌就换图), 所以给它一个 4MB/4 条的小池:
  /// 够盖住"同一张图连续取两次"(看图→保存原图就靠这个), 不会再把缩略图挤掉。
  static const int kBigBytesCacheMaxBytes = 4 << 20;
  static final LruMap<String, Uint8List> _bigBytes = LruMap<String, Uint8List>(
    maxEntries: 4,
    maxBytes: kBigBytesCacheMaxBytes,
    sizeOf: (bytes) => bytes.lengthInBytes,
  );

  /// 这个 URL 的字节该进哪个池: 带 `param=` 的是 CDN 缩略图(小), 不带的是原图。
  ///
  /// 按 URL 自身判而不是靠调用方传 flag: 调用点分散在 `detail_faces` / 全屏看图 /
  /// 取色里, 传 flag 总会漏; 而 `param=` 的有无就是"这张图是不是原图"的定义。
  static LruMap<String, Uint8List> _poolFor(String url) {
    final query = Uri.tryParse(url)?.queryParameters;
    final sized = query != null && query.containsKey('param');
    return sized ? _bytes : _bigBytes;
  }

  /// 同 URL 的在途请求(合并并发调用)。
  ///
  /// 必须在 `await` **之前** put(口径同 `lru.dart` 的注释: 存 `Future` 才能合并并发):
  /// 旧实现在 await 之后才落缓存, 同一 URL 的并发调用(列表里的 NetImage 与
  /// `fetchImageBytes` 看大图/取主色)各发一次请求 —— `fetchImageBytes` 还绕过了
  /// Flutter 的 ImageCache, 所以这是真实的两份下载。
  static final Map<String, Future<Uint8List>> _inflight =
      <String, Future<Uint8List>>{};

  /// 取字节(缓存 → 在途合并 → 真下载)
  static Future<Uint8List> _fetch(String url) {
    final pool = _poolFor(url);
    final cached = pool[url];
    // 已缓存: 保持"异步完成"的心智模型(旧实现是 async 函数), 不改调用方的重入假设
    if (cached != null) return Future<Uint8List>.value(cached);
    // 在途合并与原图/缩略图无关(同一 URL 只会走一个池), 仍按 URL 键
    final pending = _inflight[url];
    if (pending != null) return pending;
    // whenComplete 在完成时把在途条目摘掉(成功时字节已进 LRU; 失败时下次可以重试)
    final merged = _download(url, pool).whenComplete(() {
      _inflight.remove(url);
    });
    _inflight[url] = merged;
    return merged;
  }

  static Future<Uint8List> _download(
    String url,
    LruMap<String, Uint8List> pool,
  ) async {
    final client = debugImageHttpClient ?? _client;
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.refererHeader, 'https://music.163.com/');
    final resp = await req.close();
    if (resp.statusCode != HttpStatus.ok) {
      // 把 body 丢掉, 否则连接不会复用
      await resp.drain<void>();
      throw NetworkImageLoadException(
        statusCode: resp.statusCode,
        uri: Uri.parse(url),
      );
    }
    final bytes = await consolidateHttpClientResponseBytes(resp);
    pool.put(url, bytes);
    return bytes;
  }

  @override
  Future<_UaNetworkImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_UaNetworkImage>(this);

  @override
  ImageStreamCompleter loadImage(
    _UaNetworkImage key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: scale,
    );
  }

  Future<ui.Codec> _loadAsync(
    _UaNetworkImage key,
    ImageDecoderCallback decode,
  ) async {
    try {
      final bytes = await _fetch(key.url);
      // await decode: 解码失败也要走下面的 catch 去作废 ImageCache 里的坏 completer
      // (lint unawaited_return_in_try_block 同样指向这一点)
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (e) {
      // 与 NetworkImage 同口径: 失败的 completer 不能留在 ImageCache 里,
      // 否则重试(下面的 _retryTransient)只会拿到同一次失败的缓存,
      // 瞬时错误就永远好不了(C10, 2026-11-28 缓存审计)。
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _UaNetworkImage && other.url == url;

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => '_UaNetworkImage("$url", scale: $scale)';
}

/// 取一张图的**原始字节**(带正确的 UA/Referer, 走同一个 HttpClient 与 LRU 缓存).
/// 给"看大图 -> 保存原图"用: 保存的必须是 CDN 原图, 不是屏幕上的缩略图.
///
/// 缓存池按 URL 自动分(2026-11-28 缓存审计 C9): 原图(不带 `param=`)进 4MB 小池,
/// 带 `param=` 的缩略图进 16MB 主池 —— 调用方不用关心, 也不会互相挤掉。
Future<Uint8List> fetchImageBytes(String url) =>
    _UaNetworkImage._fetch(httpsImageUrl(url));

/// 测试用: 主字节池(缩略图)的 key 列表, 从最久未用到最新。
@visibleForTesting
List<String> debugByteCacheKeys() =>
    _UaNetworkImage._bytes.keys.toList(growable: false);

/// 测试用: 原图字节池的 key 列表, 从最久未用到最新。
@visibleForTesting
List<String> debugBigByteCacheKeys() =>
    _UaNetworkImage._bigBytes.keys.toList(growable: false);

/// 测试用: 清空两层字节缓存(static, 会跨同一测试文件内的用例泄漏)。
@visibleForTesting
void debugResetImageByteCaches() {
  _UaNetworkImage._bytes.clear();
  _UaNetworkImage._bigBytes.clear();
}

/// 带降级的网络图片: 候选依次尝试, 全失败才显示占位.
class _FallbackImage extends StatefulWidget {
  const _FallbackImage({
    required this.candidates,
    required this.placeholder,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
  });

  final List<String> candidates;
  final Widget placeholder;
  final double? width;
  final double? height;
  final BoxFit fit;

  @override
  State<_FallbackImage> createState() => _FallbackImageState();
}

class _FallbackImageState extends State<_FallbackImage> {
  int _index = 0;

  /// 瞬时错误(非 HTTP 状态码)的重试计数: 同一个 State 最多重试
  /// [kTransientImageRetries] 次, 防止网络断开时无限重试。
  int _transientRetries = 0;

  /// 每次重试 +1: 拼进 Image 的 [Key], 值变了才会新建 Image 重新 resolve
  /// (同一个 provider 的 stream 已经失败, 不换 key 不会重发请求)。
  int _attempt = 0;

  /// 瞬时错误的重试定时器: 必须自己持有并在 dispose 里取消 ——
  /// 否则 widget 销毁后还留一个 pending timer(widget test 会直接判红:
  /// "A Timer is still pending even after the widget tree was disposed")。
  Timer? _retryTimer;

  /// 会话级记忆:
  /// - `_resolved`: 这组候选里哪个 url 确认能出图(重建时直接用它, 不再从头试错)
  /// - `_dead`: 确认拿不到的 url(403/空 body), 之后直接跳过, 免得每次都重试一遍
  ///   从而在占位符和图片之间来回闪
  ///
  /// 都**有上限**(2026-11-28 缓存审计 P2-9): 以前 `_resolved` 是个裸 Map,
  /// 浏览几千张封面后只增不减; `_dead` 只在超过 512 时整体清空(会把还活着的信息一起丢)。
  /// 现在统一走 [LruMap]: 按最久未用淘汰, 内存随浏览规模收敛。
  static final LruMap<String, String> _resolved = LruMap<String, String>(
    maxEntries: 512,
  );
  static final LruMap<String, String> _dead = LruMap<String, String>(
    maxEntries: 512,
  );

  static String _cacheKey(List<String> candidates) => candidates.join('\u0000');

  @override
  void didUpdateWidget(covariant _FallbackImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // url 换了(列表复用)就从头再来
    if (!_sameList(oldWidget.candidates, widget.candidates)) {
      _index = 0;
      _transientRetries = 0;
      _attempt = 0;
    }
  }

  /// 从 `_index` 开始挑第一个候选:
  /// 上次成功过的那个优先, 已知失败的(403/空 body)直接跳过.
  /// 返回 null 表示这组候选都试过了 → 显示占位符, 不再反复重试.
  int? _pickCandidate() {
    final all = widget.candidates;
    final known = _resolved[_cacheKey(all)];
    final knownIdx = known == null ? -1 : all.indexOf(known);
    if (known != null &&
        knownIdx >= 0 &&
        knownIdx >= _index &&
        _dead[known] == null) {
      return knownIdx;
    }
    for (var i = _index; i < all.length; i++) {
      if (_dead[all[i]] == null) return i;
    }
    return null;
  }

  void _markOk(String url) {
    final key = _cacheKey(widget.candidates);
    if (_resolved[key] == url) return;
    _resolved.put(key, url);
  }

  /// 这个 url 确认拿不到(HTTP 状态码错误, 如 403/404): 拉黑 + 忘掉"它上次成功过",
  /// 然后试下一个。**只有这类错误才拉黑** —— 瞬时网络异常(DNS 抖动/超时/切网)
  /// 不是"这张图不存在", 拉黑会让整个会话都只剩占位符(2026-11-28 缓存审计 C10)。
  void _markDead(String url, int idx) {
    _dead.put(url, url);
    final key = _cacheKey(widget.candidates);
    if (_resolved[key] == url) _resolved.remove(key);
    _nextFrom(idx);
  }

  /// 瞬时网络异常: 不拉黑候选, 短延迟后换 key 重发一次(有限次, 防断网时刷请求)。
  void _retryTransient() {
    if (_transientRetries >= kTransientImageRetries) return;
    _transientRetries += 1;
    if (!mounted) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(kTransientImageRetryDelay, () {
      if (!mounted) return;
      setState(() => _attempt += 1);
    });
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _nextFrom(int idx) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _index = idx + 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.candidates.isEmpty) return widget.placeholder;
    final idx = _pickCandidate();
    if (idx == null) return widget.placeholder;
    final url = widget.candidates[idx];
    return Image(
      image: _UaNetworkImage(url),
      // attempt 进 key: 瞬时错误重试时换 key 逼 Image 重新 resolve
      key: ValueKey('$_attempt#$url#$idx'),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      // 同一 State 换了 url 时保留上一帧, 不留白(不闪)
      gaplessPlayback: true,
      errorBuilder: (_, error, _) {
        // 临时诊断: 打开 IMG_DEBUG 看具体失败原因
        debugPrint('IMGFAIL idx=$idx url=$url error=$error');
        if (error is NetworkImageLoadException) {
          // 带 statusCode 的才是"CDN 明确拒绝/没有这张图"(C10): 拉黑换下一个候选。
          _markDead(url, idx);
        } else {
          // SocketException/超时这类瞬时异常: 不拉黑, 有限次重试同一个候选。
          _retryTransient();
        }
        return widget.placeholder;
      },
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (frame != null) {
          _markOk(url);
          _transientRetries = 0;
        }
        return child;
      },
      loadingBuilder: (context, child, progress) =>
          progress == null ? child : widget.placeholder,
    );
  }
}

/// 测试用: 清空 _FallbackImage 的会话级"确认拿不到"记忆。
///
/// 为什么需要: _dead/_resolved 是 static, 会跨同一测试文件内的用例泄漏 ——
/// 一条用例手动调 errorBuilder 拉黑某个 URL 后, 后面断言该 URL 的用例就会跳过它
/// 取下一个候选(2026-11-19 T11 摸底复现: profile_banner_test 随机顺序必红)。
@visibleForTesting
void debugResetImageFailureMemory() {
  _FallbackImageState._dead.clear();
  _FallbackImageState._resolved.clear();
}

/// 通用网络图片: 封面/动态配图/头像/背景图都走这里.
/// 统一升级 https、圆角裁剪、失败占位(不抛异常)。
class NetImage extends StatelessWidget {
  const NetImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.radius = 0,
    this.placeholder,
    this.icon = Icons.music_note,
    this.useQualityTier = false,
  });

  final String? url;
  final double? width;
  final double? height;
  final BoxFit fit;
  final double radius;
  final Widget? placeholder;
  final IconData icon;

  /// 是否按设置的清晰度档位(省流 0.75 / 标准 1.0 / 超清 2.0)x 设备像素比
  /// 取 **矩形** 尺寸的图(见 [bannerRequestPx])。
  ///
  /// 默认 false: 其余几十个调用点(封面/头像/小图)的行为保持不变 —— 它们本来就该
  /// 按逻辑尺寸取小图, 走 [imageCandidates] 的方图缩略就够。
  final bool useQualityTier;

  @override
  Widget build(BuildContext context) {
    if (!useQualityTier) return _buildWith(context, null);
    // 档位可调 ⇒ 监听设置: 用户改完清晰度立刻按新尺寸重取(URL 变了 provider 也变了)
    return AnimatedBuilder(
      animation: AppSettings.instance.coverQualityListenable,
      builder: (context, _) => _buildWith(
        context,
        bannerRequestPx(
          context,
          logicalWidth: (width?.isFinite ?? false)
              ? width!
              : MediaQuery.sizeOf(context).width,
          logicalHeight: (height?.isFinite ?? false) ? height! : 220,
        ),
      ),
    );
  }

  Widget _buildWith(BuildContext context, ({int widthPx, int heightPx})? px) {
    final scheme = Theme.of(context).colorScheme;
    // width 可能是 double.infinity(整宽横幅), 不能拿去算图标尺寸(Infinity*0.42 = NaN)
    final size = (width?.isFinite ?? false)
        ? width!
        : ((height?.isFinite ?? false) ? height! : 48);
    final fallback =
        placeholder ??
        Container(
          width: width,
          height: height,
          color: scheme.surfaceContainerHighest,
          alignment: Alignment.center,
          child: Icon(icon, size: size * 0.42, color: scheme.outline),
        );
    final candidates = px == null
        ? imageCandidates(url, width: width, height: height)
        : sizedImageCandidates(url, widthPx: px.widthPx, heightPx: px.heightPx);
    if (candidates.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: _FallbackImage(
        candidates: candidates,
        placeholder: fallback,
        width: width,
        height: height,
        fit: fit,
      ),
    );
  }
}

/// 圆形头像(艺人/评论/动态共用)
class CircleCover extends StatelessWidget {
  const CircleCover({
    super.key,
    required this.url,
    this.size = 40,
    this.icon = Icons.person,
  });

  final String? url;
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        shape: BoxShape.circle,
      ),
      child: Icon(icon, size: size * 0.5, color: scheme.outline),
    );
    final candidates = imageCandidates(url, width: size, height: size);
    if (candidates.isEmpty) return fallback;
    return ClipOval(
      child: _FallbackImage(
        candidates: candidates,
        placeholder: fallback,
        width: size,
        height: size,
      ),
    );
  }
}

/// 全屏看大图(动态配图 / 专辑封面): 左右滑动切换, 点任意处关闭.
Future<void> showImageViewer(
  BuildContext context, {
  required List<String> urls,
  int initialIndex = 0,

  /// 保存实现可注入(测试用假实现, 不落盘)。
  ///
  /// 签名与 [saveImageBytes] 严格一致(命名参数 filename): 以前这里写成位置参数,
  /// 与默认实现合用 `??` 时两侧签名不同 ⇒ LUB 退化成裸 `Function`, 静态检查失明,
  /// 运行期按位置参数调用命名参数实现 ⇒ `NoSuchMethodError`(线上"保存原图"必崩)。
  Future<String> Function(Uint8List bytes, {required String filename})?
  saveOverride,

  /// 取图字节实现可注入(测试断言"保存的是原图字节"用, 免联网)
  Future<Uint8List> Function(String url)? fetchOverride,
}) {
  final images = [
    for (final u in urls)
      if (httpsImageUrl(u).isNotEmpty) httpsImageUrl(u),
  ];
  if (images.isEmpty) return Future.value();
  final start = initialIndex.clamp(0, images.length - 1);
  return showAppDialog<void>(
    context,
    barrierColor: Colors.black,
    builder: (dialogContext) => _ImageViewer(
      images: images,
      initialIndex: start,
      saveOverride: saveOverride,
      fetchOverride: fetchOverride,
    ),
  );
}

/// 全屏看图: 左右滑动切换 / 双指缩放 / 点图关闭 / 右上角「保存原图」.
///
/// 页面里显示的是 **CDN 原图**(不带 `?param=NxN`), 保存的也是原图字节 —— 不是屏幕上
/// 那份缩略图, 避免"存下来的还没截图清楚"。
class _ImageViewer extends StatefulWidget {
  const _ImageViewer({
    required this.images,
    required this.initialIndex,
    this.saveOverride,
    this.fetchOverride,
  });

  final List<String> images;
  final int initialIndex;
  final Future<String> Function(Uint8List bytes, {required String filename})?
  saveOverride;
  final Future<Uint8List> Function(String url)? fetchOverride;

  @override
  State<_ImageViewer> createState() => _ImageViewerState();
}

class _ImageViewerState extends State<_ImageViewer> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _currentUrl => widget.images[_index];

  /// 保存实现的统一入口(两侧签名相同; 显式约束返回类型防止 LUB 再次退化)
  Future<String> Function(Uint8List bytes, {required String filename})
  get _saveBytes => widget.saveOverride ?? saveImageBytes;

  /// 从 URL 猜扩展名(网易云 CDN 基本都是 .jpg; 少数 png/无后缀)
  String get _filename {
    final path = Uri.tryParse(_currentUrl)?.path ?? '';
    final m = RegExp(
      r'\.(jpe?g|png|webp|gif)$',
      caseSensitive: false,
    ).firstMatch(path);
    final ext = (m?.group(1) ?? 'jpg').toLowerCase();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return 'MiniNCM_$stamp.$ext';
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final bytes = await (widget.fetchOverride ?? fetchImageBytes)(
        _currentUrl,
      );
      final save = _saveBytes;
      final where = await save(bytes, filename: _filename);
      if (!mounted) return;
      showToast(context, trArgs('原图已保存: {0}', <Object?>[where]));
    } catch (e) {
      if (!mounted || (e is FileActionException && e.cancelled)) return;
      showToast(context, trArgs('保存失败: {0}', <Object?>[describeError(e)]));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: PageView.builder(
              controller: _controller,
              itemCount: widget.images.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (context, i) => InteractiveViewer(
                child: Center(
                  child: _FallbackImage(
                    candidates: imageCandidates(widget.images[i]),
                    placeholder: const Icon(
                      Icons.broken_image,
                      color: Colors.white54,
                      size: 48,
                    ),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                tooltip: tr('关闭图片'),
                onPressed: () => Navigator.of(context).pop(),
              ),
              const Spacer(),
              if (widget.images.length > 1)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${_index + 1}/${widget.images.length}',
                    style: const TextStyle(color: Colors.white70),
                  ),
                ),
              // 保存原图: 下载中禁用并转圈, 避免重复点
              IconButton(
                icon: _saving
                    ? const LoadingView.inline(size: 18, color: Colors.white)
                    : const Icon(Icons.download, color: Colors.white),
                tooltip: tr('保存原图'),
                onPressed: _saving ? null : _save,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 专辑封面(列表/播放条/歌单/播客通用).
/// 加载失败/无地址时退化成音符占位, 不抛异常也不占位空白。
class CoverArt extends StatelessWidget {
  const CoverArt({
    super.key,
    required this.url,
    this.size = 44,
    this.radius = 6,
    this.quality,
    this.requestPx,
  });

  final String? url;
  final double size;
  final double radius;

  /// 只为设置页的"档位预览"用: 临时按指定档位取图, 不改全局设置.
  /// 生产调用点一律留空(跟随 [AppSettings.coverQuality]).
  final CoverQuality? quality;

  /// 直接指定请求像素边长(而不是按 [size] x DPR x 档位算).
  ///
  /// 只为详情页封面面的"先出小图再换大图"用: 控件显示得很大(整块画面),
  /// 但底层那张图要的作品是**播放条同一档位**(40dp)的缩略图, 才能命中同一份
  /// 字节缓存/ImageCache ⇒ 切面第一帧就有图。其余调用点保持 null(按 size 算)。
  final double? requestPx;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(Icons.music_note, size: size * 0.5, color: scheme.outline),
    );
    // 档位可调 ⇒ 监听设置: 用户改完清晰度立刻按新尺寸重取(URL 变了, provider 也就变了)
    return AnimatedBuilder(
      animation: AppSettings.instance.coverQualityListenable,
      builder: (context, _) {
        final px = requestPx ?? coverRequestPx(context, size, quality: quality);
        final candidates = imageCandidates(url, width: px, height: px);
        if (candidates.isEmpty) return placeholder;
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: _FallbackImage(
            candidates: candidates,
            placeholder: placeholder,
            width: size,
            height: size,
          ),
        );
      },
    );
  }
}
