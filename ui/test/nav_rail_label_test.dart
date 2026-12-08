// 导航标签的英文排版回归(2026-12-08 真机实测)。
//
// 缺陷(两张真机截图):
//   · `.pi/plans/continue-20261208/en-ui-real-20261208.png` 1280x720 英文界面,
//     左侧 NavigationRail 第一行把 "Recommended" 从词中间折断成 "Recomme"/"nded";
//   · `.pi/plans/continue-20261208/en4-360.png` 420x800 英文界面,
//     底部 NavigationBar 同一个词折成 "Recommende"/"d"。
//
// 为什么这里要自己加载字体: flutter_test 默认的 FlutterTest 字体每个字符都是
// 1em 方块(12sp 的 "Recommended" 量出 137.5dp), 用它量换行与真机毫无关系。
// 这里加载随包的 WenQuanYiMicroHei(= arm64 Linux 的生产主字体, 见 pubspec 的
// MiniNcmCjk), 量到的还是真机那两条实测:
//   · Rail 80dp ⇒ 标签可用 64dp; 底栏 360dp ⇒ 每项可用 72dp(420dp 时 84dp);
//   · "Recommended" 在 84dp 里仍折行(与真机 1280/420 两张截图同形);
//   · "For you" 单行 44.1dp, 上面三处都有余量。
//
// 断言口径: 标签高度。labelMedium = 12sp / 行高 1.33 ⇒ **单行 16dp, 折成两行
// 32dp**。所以 `height <= 20` 就是"单行"的判据(留给不同字体 4dp 的行高浮动,
// 但离两行的 32dp 有 12dp 余量, 不会把折行误判成单行)。
// 另外用同一样式的 TextPainter 量单行内在宽度, 断言渲染宽度与它一致 ——
// 防止"靠 ellipsis 截断"冒充单行。
import 'dart:io';

import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/main.dart' show HomePage, PlayerBarHost, playerBarSlot;
import 'package:minincm/src/i18n/i18n.dart' show I18n, tr;
import 'package:minincm/src/layout.dart' show kRailWidth;
import 'package:minincm/src/theme.dart' show buildLightTheme;

/// FontLoader 注册用的家族名(与 pubspec 的 MiniNcmCjk 同一个字体文件, 但另起
/// 一个家族名, 避免与 asset 字体解析路径互相干扰)。
const String _kFontFamily = 'NavLabelProbe';

const String _kFontAsset = 'assets/fonts/WenQuanYiMicroHei.ttf';

Future<void> _loadFont() async {
  final file = File(_kFontAsset);
  expect(
    file.existsSync(),
    isTrue,
    reason: '量英文行数必须用真字体, 缺 $_kFontAsset 时这个用例没法判换行',
  );
  final bytes = await file.readAsBytes();
  final loader = FontLoader(_kFontFamily)
    ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  await loader.load();
}

/// 生产主题 + 把整套 textTheme 指到真字体(与 golden_pages_test 的做法同源:
/// 只设 MaterialApp.fontFamily 管不到 theme.textTheme 里那些显式 style)。
ThemeData _theme() {
  final base = buildLightTheme();
  return base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: _kFontFamily),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: _kFontFamily),
  );
}

/// 与 nav_rail_shell_test / desktop_nav_persist_test 同一条装配: 真 HomePage +
/// 根壳 PlayerBarHost(宽档的 Rail 由壳层挂到左侧)。
/// bootstrap 会打平台通道/Rust(测试里失败 → 错误态)并起轮询 Timer, 所以只 pump
/// 固定帧数, 退出时把树换掉停 Timer。
Future<void> _pumpApp(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(() => playerBarSlot.value = null);
  addTearDown(() async {
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    } catch (_) {}
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(),
      builder: (context, child) =>
          PlayerBarHost(content: child ?? const SizedBox.shrink()),
      home: const HomePage(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

/// 断言导航标签 ['推荐'] 在屏幕上只占一行, 且没有靠 ellipsis 截断。
void _expectSingleLine(WidgetTester tester, String navRailOrBar) {
  final label = tr('推荐');
  final finder = find.text(label);
  expect(finder, findsOneWidget, reason: '$navRailOrBar 上应只有一处推荐标签');
  final size = tester.getSize(finder);

  final style = DefaultTextStyle.of(tester.element(finder)).style
      .merge(Theme.of(tester.element(finder)).textTheme.labelMedium);
  final painter = TextPainter(
    text: TextSpan(text: label, style: style),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    textScaler: MediaQuery.textScalerOf(tester.element(finder)),
  )..layout();
  final singleLineHeight = painter.height;
  final intrinsicWidth = painter.width;

  expect(
    size.height,
    lessThanOrEqualTo(20),
    reason:
        '$navRailOrBar 的推荐标签折行了: 实测 ${size.height}dp, 单行应约 '
        '${singleLineHeight}dp(两行是 ${singleLineHeight * 2}dp)',
  );
  expect(
    size.width,
    closeTo(intrinsicWidth, 0.5),
    reason:
        '$navRailOrBar 的推荐标签被截断(ellipsis): 渲染宽 ${size.width}dp, '
        '单行内在宽 ${intrinsicWidth}dp',
  );
}

void main() {
  setUpAll(_loadFont);

  setUp(() {
    I18n.debugSetLanguage('en');
  });
  tearDown(() {
    I18n.debugSetLanguage(null);
  });

  testWidgets('宽档 1280x720 英文: 左侧 Rail 的推荐标签单行', (tester) async {
    await _pumpApp(tester, const Size(1280, 720));
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(
      tester.getSize(find.byType(NavigationRail)).width,
      kRailWidth,
      reason: '英文不能靠放宽 Rail 蒙过去: 宽度保持 kRailWidth(中文几何零变化)',
    );
    _expectSingleLine(tester, '归 NavigationRail 左侧导航栏');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄档 360x800 英文: 底部 NavigationBar 的推荐标签单行', (tester) async {
    await _pumpApp(tester, const Size(360, 800));
    expect(find.byType(NavigationBar), findsOneWidget);
    _expectSingleLine(tester, '底部 NavigationBar(360dp)');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄档 420x800 英文: 底部 NavigationBar 的推荐标签单行(真机截图口径)', (
    tester,
  ) async {
    await _pumpApp(tester, const Size(420, 800));
    expect(find.byType(NavigationBar), findsOneWidget);
    _expectSingleLine(tester, '底部 NavigationBar(420dp)');
    expect(tester.takeException(), isNull);
  });
}
