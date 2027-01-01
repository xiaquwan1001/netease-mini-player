// 设置二级页的视觉口径(2026-12-01 用户反馈): 「有些已经和一级一样把 icon 放前面,
// 有些则是单独一栏, 视觉很乱」。
//
// 固定成三条机检不变式(对所有不依赖 FFI 就能渲染的二级页):
// 1) 每个设置行都有**前置图标**(ListTile.leading / SwitchListTile.secondary):
//    要么每行都有, 要么就回到"都没有", 不能一半一半;
// 2) 区块标题只用 `SectionTitle`(带图标的小组标题), 不再混用更大的 `SectionHeader`;
// 3) 行留白统一走 `kSettingsTileTheme`(左右 12), 不落到 ListTile 默认 16。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/section_header.dart';
import 'package:minincm/src/settings_about_page.dart';
import 'package:minincm/src/settings_appearance_page.dart';
import 'package:minincm/src/settings_audio_page.dart';
import 'package:minincm/src/settings_diagnostics_page.dart';
import 'package:minincm/src/settings_system_page.dart';
import 'package:minincm/src/settings/settings_tiles.dart';

rust.InitInfo _info() => rust.InitInfo(
  dataDir: '/tmp/minincm-nonexistent',
  deviceId: 'dev-1',
  loggedIn: false,
  vip: false,
  providers: const [],
);

void main() {
  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    // 高视口: 让所有行都参与布局(不必先滚动)
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 播放页在桌面/安卓两条分支都要过一遍, 这里用当前平台默认即可。
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pump();
  }

  void expectVisualRules(WidgetTester tester, String pageName) {
    // ① 每个行都有前置图标
    final listTiles = find.byType(ListTile);
    for (final element in listTiles.evaluate()) {
      final tile = element.widget as ListTile;
      expect(
        tile.leading,
        isNotNull,
        reason: '$pageName: 「${_titleOf(tile.title)}」这行没有前置图标',
      );
    }
    for (final element in find.byType(SwitchListTile).evaluate()) {
      final tile = element.widget as SwitchListTile;
      expect(
        tile.secondary,
        isNotNull,
        reason: '$pageName: 开关「${_titleOf(tile.title)}」没有前置图标',
      );
    }
    // ② 只用带图标的小组标题, 不混用区块标题
    expect(
      find.byType(SectionHeader),
      findsNothing,
      reason: '$pageName: 二级页不该出现 SectionHeader(与其它页层级不一致)',
    );
    expect(find.byType(SectionTitle), findsWidgets, reason: '$pageName: 缺区块标题');
    for (final element in find.byType(SectionTitle).evaluate()) {
      final title = element.widget as SectionTitle;
      expect(
        title.icon,
        isNotNull,
        reason: '$pageName: 区块标题「${title.title}」没有图标',
      );
    }
    // ③ 统一行留白
    final themes = find.byType(ListTileTheme);
    expect(themes, findsWidgets, reason: '$pageName: 缺统一的 ListTileTheme');
    final first = tester.widget<ListTileTheme>(themes.first);
    expect(
      first.data.contentPadding,
      kSettingsTileTheme.contentPadding,
      reason: '$pageName: 行留白不是 kSettingsTileTheme',
    );
  }

  testWidgets('外观与布局', (tester) async {
    await pumpPage(tester, const AppearanceSettingsPage());
    expectVisualRules(tester, '外观与布局');
  });

  testWidgets('播放与音质', (tester) async {
    await pumpPage(tester, const AudioSettingsPage());
    expectVisualRules(tester, '播放与音质');
  });

  testWidgets('通知与系统', (tester) async {
    await pumpPage(tester, const SystemSettingsPage());
    expectVisualRules(tester, '通知与系统');
  });

  testWidgets('数据与诊断', (tester) async {
    await pumpPage(tester, DiagnosticsPage(info: _info()));
    expectVisualRules(tester, '数据与诊断');
  });

  testWidgets('关于', (tester) async {
    await pumpPage(tester, const AboutSettingsPage());
    expectVisualRules(tester, '关于');
  });
}

/// 从行标题里取一句可读文案, 让失败信息能指到具体哪一行。
String _titleOf(Widget? title) {
  if (title is Text) return title.data ?? '?';
  if (title is Row) {
    for (final child in title.children) {
      if (child is Text) return child.data ?? '?';
      if (child is Flexible && child.child is Text) {
        return (child.child as Text).data ?? '?';
      }
    }
  }
  return title.runtimeType.toString();
}
