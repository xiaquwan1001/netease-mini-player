import 'package:material_ui/material_ui.dart';

import 'platform_font.dart' show bundledCjkFallback, bundledCjkPrimary;
import 'i18n/i18n.dart';

/// 视觉风格(主题色): 同一个 seed 生成整套 M3 配色, 浅色/深色共用同一个 seed,
/// 只换亮度 ⇒ 两套配色语义一致(默认品牌红 seed 沿用改造前的纯红 0xFFF40000).
///
/// [id] 是持久化用的稳定名字(不要改: 改了老配置读不回来), [label] 是设置页文案。
/// 新增色板只加一项: 设置页选择器与主题构建都遍历 values, 会自动跟上。
enum AccentPalette {
  /// 品牌红 —— 默认. seed 用纯红(见 kAccentSchemeVariant 的说明):
  /// 旧的 0xFFE60026 在 fidelity 下会偏一点紫, 和「樱粉」拉不开差距(用户实测反馈)
  neteaseRed('neteaseRed', Color(0xFFF40000)),

  /// 2026-11-12 用户反馈五个色板"整体偏暗淡的棕色": 旧 seed 选的是 Material 600/700/800
  /// 深色调(2E7D32/1565C0/EF6C00), 经 M3 tonal 压缩后彼此更接近。统一换成 500 级高饱和
  /// seed, 拉开色相距离(0°红 / 36°橘 / 145°绿 / 210°蓝 / 330°粉)。
  green('green', Color(0xFF16A34A)),
  blue('blue', Color(0xFF2196F3)),
  orange('orange', Color(0xFFFF9100)),

  /// 樱粉取"洋红偏粉"一侧(0xFFE5007E): 旧的 0xFFD81B60 落在红与粉之间,
  /// 与品牌红只差一次色调压缩, 视觉上几乎分不出来
  pink('pink', Color(0xFFE5007E));

  const AccentPalette(this.id, this.seed);

  final String id;

  /// 设置页展示名(枚举值必须是 const ⇒ 文案用 switch 写字面量, 静态门才扫得到)。
  String get label => switch (this) {
    AccentPalette.neteaseRed => tr('网易云红'),
    AccentPalette.green => tr('森林绿'),
    AccentPalette.blue => tr('天空蓝'),
    AccentPalette.orange => tr('暖橘'),
    AccentPalette.pink => tr('樱粉'),
  };
  final Color seed;

  /// 读配置: 未知/缺失一律回落默认色板(配置损坏不该让界面没有主题)
  static AccentPalette fromId(String? raw) {
    for (final palette in values) {
      if (palette.id == raw) return palette;
    }
    return AccentPalette.neteaseRed;
  }
}

/// 色板的取色策略: M3 的 [DynamicSchemeVariant.fidelity] 会尽量保留 seed 的彩度,
/// 而不是像默认的 tonalSpot 那样把鲜艳色压成低饱和的灰玫瑰色 ——
/// 实测默认策略下 brandRed(#E60026) 的 primary 是 #904A46、樱粉是 #8E4958,
/// 两者几乎一样(用户反馈"红色和粉色差距不大, 只比粉色略紫");
/// 换成 fidelity 后分别是 #BC0100 / #B80064, 红色回到纯红、粉色落在洋红一侧。
const DynamicSchemeVariant kAccentSchemeVariant = DynamicSchemeVariant.fidelity;

/// 用色板 seed 生成一套 ColorScheme(浅/深各一次, 同一 seed 保证两套语义一致).
ColorScheme accentScheme(AccentPalette accent, Brightness brightness) =>
    ColorScheme.fromSeed(
      seedColor: accent.seed,
      brightness: brightness,
      dynamicSchemeVariant: kAccentSchemeVariant,
    );

/// OLED 纯黑(R6): 深色模式下用 #000000 取代 Material 默认的 #121212,
/// 在 OLED 屏上不发光的像素真正熄灭(省电 + 无灰边).
const Color kOledBlack = Color(0xFF000000);

/// 桌面(Linux/Windows)的页转场: Material 3 的 FadeForwards, 时长收到 220ms.
///
/// 为什么不用框架默认(ZoomPageTransitionsBuilder):
/// 桌面默认表给 linux/windows 的是 Zoom —— 推入新页时旧页**原地滞留并缩放**,
/// 全程不淡出, 逐帧看就是「一级页没有过渡消失到二级, 闪一下」;
/// FadeForwards 才是「旧页 0~25% 淡出 + 左移 25%, 新页淡入 + 右移」的接力式转场。
///
/// 为什么 220ms: 框架默认的 450ms 是照着 Pixel 9 / Android 16 手感估出来的移动端节奏;
/// 桌面是鼠标点击, 用户 50~100ms 就会再点下一处, 450ms 的转场会一直追着手势跑,
/// 220ms 既保留「旧页确实淡出」的可读性, 又不拖点击节奏。
class DesktopFadeForwardsTransitionsBuilder
    extends FadeForwardsPageTransitionsBuilder {
  const DesktopFadeForwardsTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);
}

/// 全平台页转场表: 只覆盖桌面两项, 其余(android/iOS/macOS)保持框架默认表,
/// 不手抄默认值 —— 框架升级换默认 builder 时这里会自动跟上。
PageTransitionsTheme buildPageTransitionsTheme() => PageTransitionsTheme(
  builders: <TargetPlatform, PageTransitionsBuilder>{
    ...const PageTransitionsTheme().builders,
    TargetPlatform.linux: const DesktopFadeForwardsTransitionsBuilder(),
    TargetPlatform.windows: const DesktopFadeForwardsTransitionsBuilder(),
  },
);

/// 浅色主题(与改造前 ThemeData(colorSchemeSeed: 0xFFF40000, useMaterial3: true) 等价;
/// 换主题色只是换 seed, 其余语义不变)
ThemeData buildLightTheme({AccentPalette accent = AccentPalette.neteaseRed}) =>
    ThemeData(
      colorScheme: accentScheme(accent, Brightness.light),
      useMaterial3: true,
      // arm64 Linux 的引擎没有 fontconfig ⇒ 默认字体解析不出来(CJK 全空、
      // 拉丁变豆腐块), 直接用随包的拉丁+CJK 字体当主字体
      // (其它平台为 null/空表, 行为与排版完全不变; 见 platform_font.dart)
      fontFamily: bundledCjkPrimary,
      fontFamilyFallback: bundledCjkFallback,
      pageTransitionsTheme: buildPageTransitionsTheme(),
    );

/// 深色主题. [oled] = true 时切到纯黑基底(R6), false 时保持 Material 默认深色.
///
/// 只改"底色/表面/导航栏/播放条(Material canvas)"这几层, 不动 M3 的 tonal 语义:
/// - colorScheme 的 surface 系列全部压成 #000000, 于是 Card/播放条/Dialog 底都是纯黑;
/// - onSurface 保持高对比(0xFFE6E6E6), 满足 M3 深色对比度要求;
/// - NavigationBar 用 navigationBarTheme.backgroundColor 覆盖(它不吃 surface 别名).
ThemeData buildDarkTheme({
  bool oled = false,
  AccentPalette accent = AccentPalette.neteaseRed,
}) {
  final base = ThemeData(
    colorScheme: accentScheme(accent, Brightness.dark),
    useMaterial3: true,
    // 同 buildLightTheme: 只在 arm64 Linux 用随包的拉丁+CJK 字体
    fontFamily: bundledCjkPrimary,
    fontFamilyFallback: bundledCjkFallback,
    pageTransitionsTheme: buildPageTransitionsTheme(),
  );
  if (!oled) return base;

  const onSurface = Color(0xFFE6E6E6);
  final scheme = base.colorScheme.copyWith(
    surface: kOledBlack,
    onSurface: onSurface,
    surfaceContainerLowest: kOledBlack,
    surfaceContainerLow: kOledBlack,
    surfaceContainer: kOledBlack,
    surfaceContainerHigh: const Color(0xFF0C0C0C),
    surfaceContainerHighest: const Color(0xFF141414),
  );
  return base.copyWith(
    colorScheme: scheme,
    // Material(type: canvas) 的缺省底色(播放条外壳走这条)
    canvasColor: kOledBlack,
    scaffoldBackgroundColor: kOledBlack,
    dialogTheme: base.dialogTheme.copyWith(
      backgroundColor: scheme.surfaceContainerHigh,
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
    ),
    navigationBarTheme: base.navigationBarTheme.copyWith(
      backgroundColor: kOledBlack,
      surfaceTintColor: Colors.transparent,
    ),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: kOledBlack,
      surfaceTintColor: Colors.transparent,
    ),
  );
}
