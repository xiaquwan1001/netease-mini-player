/// 封面取色(node-vibrant 思路, 纯 Dart 实现, 无新依赖)。
///
/// 流程: 图片降采样到 ≤64x64 → 5-bit/通道 直方图聚类 → 按 node-vibrant 口径
/// 打分选主色(Vibrant 优先, 其次 DarkVibrant/Muted, 最后最高频色)。
/// 纯灰/纯黑/纯白封面(饱和度 < 0.15)返回 isFallback=true, 调用方回退主题色。
///
/// 【之后如何接到歌曲详情页(歌词页)】编排者接线说明:
/// 歌曲详情页(State)里保存 `CoverPalette? _palette;`, 在拿到当前曲目后:
///   _palette = await paletteFromUrl(track.coverUrl);
///   if (mounted) setState(() {});
/// 然后用 `CoverBackdrop(palette: _palette, child: ...)` 包住歌词页背景容器
/// (或 Scaffold body 的最外层)。切换/长按换曲时对新的 coverUrl 重算一次即可,
/// 同一 url 有 LRU 缓存, 重复调用不会重复计算; palette 为 null 时
/// CoverBackdrop 完全透明直通, 不影响现有主题。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'cover_art.dart' show fetchImageBytes, neteaseThumbUrl;
import 'lru.dart';

/// 量化位数: 5-bit/通道 → 最多 32768 个桶
const int kQuantBits = 5;

/// Vibrant 判定阈值(node-vibrant 口径)
const double kVibrantMinSaturation = 0.35;
const double kVibrantMinValue = 0.25;
const double kVibrantMaxValue = 0.95;

/// 低于该饱和度视为「无彩」(灰/黑/白封面) → 回退主题
const double kFallbackMaxSaturation = 0.15;

/// 渐变颜色的亮度上限(避免刺眼)。
///
/// 上限本身是硬约束: 深色主题的歌词文字是 onSurface(#E6E6E6) 一类的浅色,
/// 背景越亮对比越低。
/// 2026-12 由 0.30 提到 0.34: 用户仍觉得背景「整体偏暗」—— 0.30 在 OLED 纯黑底上
/// 和导航栏几乎糊成一块, 封面的色调只在宽容的屏幕上勉强看得出。0.34 仍远低于
/// 中间灰(0.5); 最亮的情况(暖黄色相, WCAG 相对亮度置最高)下与 #E6E6E6 的
/// 对比度仍有 ≈4.6:1, 不牺牲歌词可读性。
const double kMaxGradientLightness = 0.34;

/// 渐变颜色的亮度下限。
///
/// 选色结果常落在 DarkVibrant 一类很暗的色上(l 能低到 0.1): 原样压到背景里,
/// 背景就和纯黑底色糊成一片 —— 用户的「偏暗」感知里有一半来自这里。
/// 只把下限抬到 0.16(「从看不见变成看得见」), 上限仍由 [kMaxGradientLightness] 管。
const double kMinGradientLightness = 0.16;

/// 背景混合比例: primary 参与背景的比例。
///
/// 2026-11-23 从 0.18 提到 0.42: 用户反馈「歌曲详情的背景板颜色发灰」—— 实测取色后
/// 的背景是 `rgb(74,71,62)`(饱和度只有 ~0.09), 肉眼就是一块灰橄榄, 封面是什么颜色
/// 完全看不出来。
/// 2026-12 再提到 0.58: 0.42 下高饱和封面(黄昏黄/荧光绿)出来的背景依然只剩一层
/// 灰调, 看不出是谁的封面。0.58 让色相真正透出来, 但饱和度仍被 [buildGradient]
/// 的 0.6 上限与亮度上限一起压住, 不是原色直接刷上屏。
const double kBackdropPrimaryMix = 0.58;

/// 背景渐变的最小饱和度(低于它的输出会被 [buildGradient] 抬到该值)。
///
/// 2026-12 从 0.15 提到 0.24: 0.15 是「肉眼勉强能分出不是灰」的临界值, 低于它
/// 在 OLED/低亮度屏上就是纯灰。抬到 0.24 后输出仍是深色低饱和(不刺眼), 但色调可辨。
/// 单测 `buildGradient` 盯着这条下限。
const double kBackdropMinSaturation = 0.24;

/// LRU 缓存上限
const int kPaletteCacheMax = 32;

/// 取色时向 CDN 请求的**边长**(px)。
///
/// 取色只需要色相分布(内部还会降采样到 ≤64x64), 拿原图没任何好处:
/// 2026-11-28 审计实测每首歌都拉一次无 `?param` 的原图(1286² ⇒ 解码后 ≈6.6MB)
/// 只为算出 2 个颜色。128px 在色相上与 1286px 无可见差异(色桶统计), 下载量 ≈1/100。
const int kPaletteRequestPx = 128;

// Flutter 3.27+ 的 Color 用 double 通道, 统一转回 0..255 整数便于 HSL 计算
int _ch(double channel) => (channel * 255.0).round().clamp(0, 255);
int _r(Color c) => _ch(c.r);
int _g(Color c) => _ch(c.g);
int _b(Color c) => _ch(c.b);

// ---------------------------------------------------------------- HSL/HSV

/// RGB(0..255) → HSL, h∈[0,360), s/l∈[0,1]
(double h, double s, double l) rgbToHsl(int r, int g, int b) {
  final rf = r / 255, gf = g / 255, bf = b / 255;
  final max = math.max(rf, math.max(gf, bf));
  final min = math.min(rf, math.min(gf, bf));
  final l = (max + min) / 2;
  if (max == min) return (0, 0, l);
  final d = max - min;
  final s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  double h;
  if (max == rf) {
    h = (gf - bf) / d + (gf < bf ? 6 : 0);
  } else if (max == gf) {
    h = (bf - rf) / d + 2;
  } else {
    h = (rf - gf) / d + 4;
  }
  return (h * 60, s, l);
}

/// RGB(0..255) → HSV, h∈[0,360), s/v∈[0,1]
(double h, double s, double v) rgbToHsv(int r, int g, int b) {
  final rf = r / 255, gf = g / 255, bf = b / 255;
  final max = math.max(rf, math.max(gf, bf));
  final min = math.min(rf, math.min(gf, bf));
  final d = max - min;
  if (d == 0) return (0, 0, max);
  double h;
  if (max == rf) {
    h = (gf - bf) / d + (gf < bf ? 6 : 0);
  } else if (max == gf) {
    h = (bf - rf) / d + 2;
  } else {
    h = (rf - gf) / d + 4;
  }
  return (h * 60, d / max, max);
}

/// 是否满足 Vibrant 的饱和度/亮度窗口(纯函数, 便于单测)
bool isVibrantSwatch(double saturation, double value) {
  return saturation >= kVibrantMinSaturation &&
      value >= kVibrantMinValue &&
      value <= kVibrantMaxValue;
}

/// node-vibrant 式打分: population 占比 × (饱和度接近度 × 0.6 + 亮度接近度 × 0.4)
/// 亮度峰值在 0.5, 过暗/过亮都降分。纯函数。
double swatchScore({
  required int population,
  required int maxPopulation,
  required double saturation,
  required double value,
}) {
  if (maxPopulation <= 0) return 0;
  if (saturation < kFallbackMaxSaturation * 0.5 || value < 0.08) return 0;
  final popScore = population / maxPopulation;
  final sat = (saturation / kVibrantMinSaturation).clamp(0.0, 1.0);
  final lum = (1.0 - (value - 0.5).abs() / 0.5).clamp(0.0, 1.0);
  return popScore * (sat * 0.6 + lum * 0.4);
}

/// hue 环形距离(0..180), 便于单测
double hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

// ---------------------------------------------------------------- palette

/// 取色结果。isFallback=true 时调用方应回退主题色(不要用这里的颜色做背景)。
@immutable
class CoverPalette {
  const CoverPalette({
    required this.primary,
    required this.secondary,
    required this.onPrimary,
    required this.backgroundGradient,
    required this.isFallback,
  });

  final Color primary;
  final Color secondary;
  final Color onPrimary;
  final List<Color> backgroundGradient;
  final bool isFallback;

  @override
  bool operator ==(Object other) =>
      other is CoverPalette &&
      other.primary == primary &&
      other.secondary == secondary &&
      other.isFallback == isFallback;

  @override
  int get hashCode => Object.hash(primary, secondary, isFallback);
}

/// 一个颜色聚类桶(量化后的平均色 + 像素占比)
@immutable
class PaletteSwatch {
  const PaletteSwatch(this.color, this.population);
  final Color color;
  final int population;
}

/// 从聚类桶里按 node-vibrant 口径选主色: Vibrant > DarkVibrant/Muted > 最高频。
/// 纯函数, 便于单测。
Color? selectPrimary(List<PaletteSwatch> swatches) {
  if (swatches.isEmpty) return null;
  final maxPop = swatches.map((s) => s.population).reduce(math.max);

  double scoreOf(PaletteSwatch s) => swatchScore(
    population: s.population,
    maxPopulation: maxPop,
    saturation: rgbToHsv(_r(s.color), _g(s.color), _b(s.color)).$2,
    value: rgbToHsv(_r(s.color), _g(s.color), _b(s.color)).$3,
  );

  PaletteSwatch? best;
  double bestScore = -1;
  for (final s in swatches) {
    final hsv = rgbToHsv(_r(s.color), _g(s.color), _b(s.color));
    if (!isVibrantSwatch(hsv.$2, hsv.$3)) continue;
    final score = scoreOf(s);
    if (score > bestScore) {
      bestScore = score;
      best = s;
    }
  }
  // 回退 1: 暗彩/柔和(放宽亮度, 保留饱和度下限)
  best ??= _bestWhere(
    swatches,
    (s) =>
        rgbToHsv(_r(s.color), _g(s.color), _b(s.color)).$2 >=
        kFallbackMaxSaturation,
  );
  // 回退 2: 任意最高频色
  best ??= swatches.reduce((a, b) => a.population >= b.population ? a : b);
  return best.color;
}

PaletteSwatch? _bestWhere(
  List<PaletteSwatch> swatches,
  bool Function(PaletteSwatch) test,
) {
  PaletteSwatch? best;
  double bestScore = -1;
  final maxPop = swatches.isEmpty
      ? 0
      : swatches.map((s) => s.population).reduce(math.max);
  for (final s in swatches) {
    if (!test(s)) continue;
    final hsv = rgbToHsv(_r(s.color), _g(s.color), _b(s.color));
    final score = swatchScore(
      population: s.population,
      maxPopulation: maxPop,
      saturation: hsv.$2,
      value: hsv.$3,
    );
    if (score > bestScore) {
      bestScore = score;
      best = s;
    }
  }
  return best;
}

/// 生成深色友好的背景渐变: primary 以 [primaryMix] 比例参与, 每个颜色亮度被夹在
/// [minLightness]~[maxLightness] 之间, 饱和度不低于 [kBackdropMinSaturation]。
///
/// 三个不变量(单测盯着):
/// 1. 输出饱和度 >= [kBackdropMinSaturation] —— 否则背景与封面毫无关系, 看起来像"发灰";
/// 2. 输出亮度 <= [maxLightness] —— 否则浅色歌词(深色主题)读不出来, 也刺眼;
/// 3. 输出亮度 >= [minLightness] —— 否则深色封面压出来的背景与纯黑底糊在一起。
/// 纯函数(不读主题、不碰 BuildContext), 便于单测。
List<Color> buildGradient(
  Color primary,
  Color secondary, {
  double maxLightness = kMaxGradientLightness,
  double minLightness = kMinGradientLightness,
  double primaryMix = kBackdropPrimaryMix,
}) {
  Color soften(Color c) {
    final (h, s, l) = rgbToHsl(_r(c), _g(c), _b(c));
    final s2 = s > 0.6 ? 0.6 : s; // 柔化: 饱和度封顶, 不让封面原色直接刷上屏
    final l2 = l.clamp(minLightness, maxLightness);
    // 混色后仍可能低于可辨下限(暗淡封面): 保留色相、把饱和度抬回下限。
    final mixedS = (s2 * primaryMix + 0.02).clamp(kBackdropMinSaturation, 0.6);
    return _hslToColor(h, mixedS, l2);
  }

  return [soften(primary), soften(secondary)];
}

Color _hslToColor(double h, double s, double l) {
  double rf, gf, bf;
  if (s == 0) {
    rf = gf = bf = l;
  } else {
    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;
    rf = _hueToRgb(p, q, h + 120);
    gf = _hueToRgb(p, q, h);
    bf = _hueToRgb(p, q, h - 120);
  }
  return Color.fromARGB(
    255,
    (rf * 255).round().clamp(0, 255),
    (gf * 255).round().clamp(0, 255),
    (bf * 255).round().clamp(0, 255),
  );
}

double _hueToRgb(double p, double q, double t) {
  var tt = t % 360 / 360;
  if (tt < 0) tt += 1;
  if (tt < 1 / 6) return p + (q - p) * 6 * tt;
  if (tt < 1 / 2) return q;
  if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
  return p;
}

Color _onPrimaryFor(Color c) {
  final lum = 0.299 * c.r * 255 + 0.587 * c.g * 255 + 0.114 * c.b * 255;
  return lum > 140 ? const Color(0xFF101010) : const Color(0xFFF5F5F5);
}

// ---------------------------------------------------------------- bytes → palette

/// 从 RGBA 字节取色(量化 + 选色), 坏数据返回 null 不抛异常。
CoverPalette? paletteFromBytes(Uint8List rgba, int width, int height) {
  try {
    if (width <= 0 || height <= 0) return null;
    if (rgba.length < width * height * 4) return null;

    // 降采样: 每边最多 ~64 个采样点
    final step = math.max(1, (math.max(width, height) / 64).ceil());
    final buckets = HashMap<int, List<int>>(); // key -> [rSum,gSum,bSum,count]
    for (var y = 0; y < height; y += step) {
      for (var x = 0; x < width; x += step) {
        final i = (y * width + x) * 4;
        if (rgba[i + 3] < 128) continue;
        final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
        final key =
            (r >> (8 - kQuantBits)) << (kQuantBits * 2) |
            (g >> (8 - kQuantBits)) << kQuantBits |
            (b >> (8 - kQuantBits));
        final acc = buckets.putIfAbsent(key, () => [0, 0, 0, 0]);
        acc[0] += r;
        acc[1] += g;
        acc[2] += b;
        acc[3]++;
      }
    }
    if (buckets.isEmpty) return null;

    final swatches = buckets.values
        .map(
          (acc) => PaletteSwatch(
            Color.fromARGB(
              255,
              acc[0] ~/ acc[3],
              acc[1] ~/ acc[3],
              acc[2] ~/ acc[3],
            ),
            acc[3],
          ),
        )
        .toList();

    final primary = selectPrimary(swatches);
    if (primary == null) return null;

    final primaryHsv = rgbToHsv(_r(primary), _g(primary), _b(primary));
    final isFallback = primaryHsv.$2 < kFallbackMaxSaturation;

    // secondary: 与 primary 色相距离最大的高分桶
    PaletteSwatch? sec;
    double bestHueDist = -1;
    for (final s in swatches) {
      if (s.color == primary) continue;
      final hsv = rgbToHsv(_r(s.color), _g(s.color), _b(s.color));
      if (hsv.$2 < kFallbackMaxSaturation) continue;
      final d = hueDistance(hsv.$1, primaryHsv.$1);
      if (d > bestHueDist) {
        bestHueDist = d;
        sec = s;
      }
    }
    final secondary = sec?.color ?? primary;

    return CoverPalette(
      primary: primary,
      secondary: secondary,
      onPrimary: _onPrimaryFor(primary),
      backgroundGradient: buildGradient(primary, secondary),
      isFallback: isFallback,
    );
  } catch (_) {
    return null;
  }
}

/// 从已解码的 [ui.Image] 取色。失败返回 null(调用方回退主题色)。
///
/// 说明: 计算只发生在 ≤64x64 的降采样像素(≤4096 px)上, 主线程开销可忽略,
/// 因此没有引入 isolate/compute(纯 Dart 同步函数无法跨 isolate 传 ui.Image)。
Future<CoverPalette?> paletteFromImage(ui.Image image) async {
  try {
    final bd = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (bd == null) return null;
    return paletteFromBytes(bd.buffer.asUint8List(), image.width, image.height);
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------- url 解析 + LRU 缓存

final LruMap<String, Future<CoverPalette?>> _paletteCache =
    LruMap<String, Future<CoverPalette?>>(maxEntries: kPaletteCacheMax);

/// 清空调色缓存(测试用)
@visibleForTesting
void clearCoverPaletteCache() => _paletteCache.clear();

/// 按 url 取色, 带 LRU 缓存(上限 [kPaletteCacheMax]);
/// 同一 url 只 resolve/计算一次(缓存的是 Future, 并发调用也复用)。
/// 网络失败返回 null, 调用方回退主题色。
///
/// [provider] 只留给测试注入; 不传时走 `cover_art.dart` 的 UA 加载器 ——
/// 裸 `NetworkImage` 发 `Dart/3.x` 默认 UA 会被网易 CDN 403(2026-11-06 实测),
/// 于是"封面能显示、取色永远回退主题色"(D13)。
Future<CoverPalette?> paletteFromUrl(
  String? url, {
  ImageProvider<Object>? provider,
}) async {
  if (url == null || url.isEmpty) return null;
  final cached = _paletteCache[url]; // 命中即触碰 LRU
  if (cached != null) return cached;
  final future = _computeForUrl(url, provider);
  _paletteCache.put(url, future);
  return future;
}

/// 取色时真正请求的 URL(缩略图档位)。单独抽出来是为了能被测试直接断言:
/// 曾经这里传的是**原图**, 换一首歌就多下+解一次 MB 级图片(2026-11-28 缓存审计 P1-1)。
String paletteRequestUrl(String url) =>
    neteaseThumbUrl(url, width: kPaletteRequestPx, height: kPaletteRequestPx);

Future<CoverPalette?> _computeForUrl(
  String url,
  ImageProvider<Object>? provider,
) async {
  try {
    final image = provider == null
        // 只取色 ⇒ 只要缩略图(见 [kPaletteRequestPx]): 缓存键仍是原 url, 并发
        // 调用照样合并; 下载的字节也随之缩小两个数量级。
        ? await _decodeWithImageHeaders(paletteRequestUrl(url))
        : await _resolveImage(provider);
    return await paletteFromImage(image);
  } catch (_) {
    return null;
  }
}

/// 用封面加载器(换 UA + Referer)取字节再自己解码。
///
/// 为什么不用 [ImageProvider]: cover_art 的 UA provider 是私有实现, 对外只给了
/// `fetchImageBytes`(D13 报告里记了这条 —— 要么这里就这么用, 要么等它导出)。
Future<ui.Image> _decodeWithImageHeaders(String url) async {
  final bytes = await fetchImageBytes(url);
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
  }
}

Future<ui.Image> _resolveImage(ImageProvider<Object> provider) {
  final completer = Completer<ui.Image>();
  final stream = provider.resolve(const ImageConfiguration(size: Size(64, 64)));
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!completer.isCompleted) {
        stream.removeListener(listener);
        completer.complete(info.image);
      }
    },
    onError: (Object error, StackTrace? stack) {
      if (!completer.isCompleted) completer.completeError(error);
    },
  );
  stream.addListener(listener);
  return completer.future;
}
