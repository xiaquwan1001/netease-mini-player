import 'package:flutter/painting.dart';

/// 解码图缓存(ImageCache)的预算(2026-11-28 缓存审计 C3)。
///
/// Flutter 默认是 1000 条 / 100MiB, 与 `cover_art.dart` 的原始字节池(16MB 缩略图
/// + 4MB 原图小池, 见 C9)叠加, 峰值上限 ≈ 120MB, 全是"封面"。手机上单张大图按显示
/// 像素解码 ≈ 7MB(`cacheWidth` 进 key ⇒ 每首歌一张独立解码图), 100MiB 只装得下 ~14 张。
///
/// 为什么是 48 而不是 16: 解码图是 `Image` 真正要用的东西, 砍到 16MB 会让滚动时
/// 反复解码(CPU 换内存); 48 ≈ 一屏缩略图 + 当前大图 + 余量, 桌面约 80 首。
/// 条数也一起收到 400, 别只靠字节。
///
/// 只调上限, **不要 clear() 任何一层** —— 清掉只会把下载/解码一起打回原点。
const int kImageCacheMaxBytes = 48 << 20;
const int kImageCacheMaxEntries = 400;

/// 把 Flutter 的解码图缓存上限收紧到上面的预算。
///
/// 在 `main()` 紧跟 `ensureInitialized()` 调用(引擎默认值在首次用图前都来得及改);
/// 幂等, 重复调用无害。
void applyImageCacheBudget() {
  PaintingBinding.instance.imageCache
    ..maximumSizeBytes = kImageCacheMaxBytes
    ..maximumSize = kImageCacheMaxEntries;
}
