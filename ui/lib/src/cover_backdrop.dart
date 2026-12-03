/// 封面取色背景容器: 用两层渐变(深色底 → primary 低透明度柔化色)包住内容,
/// palette 切换时 300ms 平滑过渡。
///
/// - palette == null 或 palette.isFallback: 透明直通, 完全回退主题色, 不闪黑;
/// - palette 有效时两层渐变(色标来自 cover_palette.dart 的 buildGradient),
///   亮度/饱和度区间见那里的 kMinGradientLightness / kMaxGradientLightness /
///   kBackdropMinSaturation; 底部一小段渐隐到 Scaffold 底色([bottomFadeHeight]),
///   让背景与常驻播放条的交界不割裂。
library;

import 'package:material_ui/material_ui.dart';

import 'cover_palette.dart';

/// 底部过渡带的高度(dp): 背景在接近页面底边时渐隐到 Scaffold 底色。
///
/// 为什么是 96: 常驻播放条高 ~64dp, 90~120dp 的渐隐看起来像"背景自然溶进底栏",
/// 更窄(<64)会在两者之间留下一道可见的硬边, 更宽(>120)又会让歌词末行的
/// 底色明显变浅、像被洗掉。
const double kBackdropBottomFadeHeight = 96;

/// 底部过渡带的定位锚点(单测用: 确认过渡带只在任务开启时出现)。
const Key kCoverBackdropBottomFadeKey = ValueKey('cover-backdrop-bottom-fade');

/// 底部过渡的色标端点: 同色的 alpha=0 → 同色的 alpha=1。
///
/// 必须用**同一个 RGB** 做透明端: 用 `Color(0x00000000)` 会让渐变的中间段
/// 掺进黑色(Flutter 按 straight-alpha 插值), 深色主题下看不清, 浅色主题下
/// 会看到一条灰带。纯函数, 单测盯着两个端点。
List<Color> bottomFadeColors(Color scaffoldBackground) => [
  scaffoldBackground.withValues(alpha: 0),
  scaffoldBackground,
];

class CoverBackdrop extends StatelessWidget {
  const CoverBackdrop({
    super.key,
    required this.palette,
    required this.child,
    this.bottomFadeHeight = 0,
  });

  final CoverPalette? palette;
  final Widget child;

  /// 底部过渡带高度(dp); 0 = 不加过渡(默认, 普通容器里的旧行为)。
  final double bottomFadeHeight;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final usePalette = p != null && !p.isFallback;
    final Decoration? decoration = usePalette
        ? BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: p.backgroundGradient,
            ),
          )
        : null; // 透明直通, 完全回退主题
    // 过渡带画在**背景层内部**: 页面的前景内容(歌词)由上层绘制,
    // 底部不会被这层底色洗淡。
    final Widget content = bottomFadeHeight <= 0 || !usePalette
        ? child
        : Stack(
            fit: StackFit.passthrough,
            children: [
              child,
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: bottomFadeHeight,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: kCoverBackdropBottomFadeKey,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: bottomFadeColors(
                          Theme.of(context).scaffoldBackgroundColor,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      decoration: decoration,
      child: content,
    );
  }
}
