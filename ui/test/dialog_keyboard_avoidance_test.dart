// 对话框键盘避让(审查 P1-3, 2026-11-28)。
//
// 口径: `showAppDialog` 的 builder 统一包 `AnimatedPadding(bottom: viewInsets.bottom)`
// (120ms easeOut), 长表单自己再给正文一个高度上限(`_ImportPluginDialog` 的
// ConstrainedBox)。盯的两件事:
//   1. 键盘弹出后**主按钮**还在键盘之上(「保存」/「导入」), 否则用户根本点不到;
//   2. 键盘收起后不留底部空白(padding 归零), 对话框仍完整可见。
// 全程假数据 + RustLib.initMock, 不联网。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/playlist_dialogs.dart'
    show showEditPlaylistInfoSheet;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/settings_plugins_page.dart' show PluginsPage;

/// 键盘高度: 与评论弹层/私信面板的键盘用例同一档(300dp)。
const double _keyboard = 300;
const double _screenWidth = 400;
const double _screenHeight = 800;

/// 键盘上沿(逻辑坐标): 任何"应当可点"的按钮底边都必须不超过它。
double get _keyboardTop => _screenHeight - _keyboard;

/// 摆好视口 + 键盘高度, 并把复位挂进 addTearDown。
void _useView(WidgetTester tester, {double keyboard = 0}) {
  tester.view.physicalSize = const Size(_screenWidth, _screenHeight);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

// ---------------- 插件导入对话框需要的最小 FFI 替身 ----------------

class _FakePluginHost implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('对话框键盘避让测试未覆盖 ${invocation.memberName}');

  @override
  Future<rust.PluginStatusDto> crateApiPluginPluginStatus() async =>
      rust.PluginStatusDto(
        supported: true,
        enabled: true,
        active: true,
        root: '/home/u/.local/share/minincm/plugins',
        error: null,
        loaded: const <String>[],
        failed: 0,
      );

  @override
  Future<List<rust.PluginSummaryDto>> crateApiPluginPluginSummaries() async =>
      const <rust.PluginSummaryDto>[];

  @override
  Future<List<rust.PluginFailureDto>> crateApiPluginPluginFailures() async =>
      const <rust.PluginFailureDto>[];

  @override
  Future<List<rust.PluginRejectedDto>> crateApiPluginPluginRejected() async =>
      const <rust.PluginRejectedDto>[];

  @override
  Future<rust.PluginRouteModeDto> crateApiPluginPluginRouteMode() async =>
      const rust.PluginRouteModeDto(
        supported: true,
        mode: 'auto',
        pluginId: null,
      );

  @override
  Future<rust.PluginRoutePlanDto> crateApiPluginPluginRoutePlan({
    required String cap,
  }) async => const rust.PluginRoutePlanDto(
    supported: true,
    target: 'auto',
    reason: 'selected',
    detail: '键盘避让测试不关心路由目标',
  );
}

void main() {
  setUpAll(() => RustLib.initMock(api: _FakePluginHost()));

  group('showAppDialog 键盘避让', () {
    Future<void> openEditPlaylist(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showEditPlaylistInfoSheet(
                    context,
                    name: '华语流行精选',
                    description: '每日更新',
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('无键盘: 保存按钮在屏内(基线, 不被避让逻辑挪出屏)', (tester) async {
      _useView(tester);
      await openEditPlaylist(tester);

      final save = tester.getRect(find.widgetWithText(FilledButton, '保存'));
      expect(save.top, greaterThanOrEqualTo(0));
      expect(save.bottom, lessThanOrEqualTo(_screenHeight));
    });

    testWidgets('键盘 300: 保存按钮 bottom 在键盘之上', (tester) async {
      _useView(tester, keyboard: _keyboard);
      await openEditPlaylist(tester);

      final save = tester.getRect(find.widgetWithText(FilledButton, '保存'));
      expect(
        save.bottom,
        lessThanOrEqualTo(_keyboardTop),
        reason: '键盘弹出后「保存」必须还在键盘之上(审查 P1-3)',
      );
      expect(save.top, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('键盘收起: 避让 padding 归零, 不留底部空白', (tester) async {
      _useView(tester, keyboard: _keyboard);
      await openEditPlaylist(tester);
      final withKeyboard = tester.getRect(
        find.widgetWithText(FilledButton, '保存'),
      );

      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      final without = tester.getRect(find.widgetWithText(FilledButton, '保存'));
      expect(
        without.bottom,
        greaterThan(withKeyboard.bottom),
        reason: '收起键盘后对话框要落回原来的位置, 不留在键盘上方的空档里',
      );
      expect(without.bottom, lessThanOrEqualTo(_screenHeight));
    });
  });

  group('导入插件长表单', () {
    Future<void> openImportDialog(WidgetTester tester) async {
      await tester.pumpWidget(const MaterialApp(home: PluginsPage()));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('导入'));
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      expect(find.text('导入音源插件'), findsOneWidget);
    }

    testWidgets('键盘 300: 导入按钮 bottom 在键盘之上, 正文可滚', (tester) async {
      _useView(tester);
      await openImportDialog(tester);

      // 真实顺序: 表单先展开, 用户点输入框才弹键盘 ⇒ 键盘后置
      tester.view.viewInsets = const FakeViewPadding(bottom: _keyboard);
      await tester.pumpAndSettle();

      final submit = tester.getRect(find.widgetWithText(FilledButton, '导入'));
      expect(
        submit.bottom,
        lessThanOrEqualTo(_keyboardTop),
        reason: '五格输入 + 12 行脚本正文的表单不封顶时按钮会被键盘压住(审查 P1-3)',
      );
      expect(submit.top, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);

      // 正文被封顶后必须还能滚到最后一格(脚本正文), 而不是被裁掉看不见
      final body = find.widgetWithText(TextField, '脚本正文');
      expect(body, findsOneWidget);
      await tester.ensureVisible(body);
      await tester.pumpAndSettle();
      expect(tester.getRect(body).bottom, lessThanOrEqualTo(_keyboardTop));
    });

    testWidgets('无键盘: 正文封顶在屏内, 导入按钮仍可见', (tester) async {
      _useView(tester);
      await openImportDialog(tester);

      final submit = tester.getRect(find.widgetWithText(FilledButton, '导入'));
      expect(submit.bottom, lessThanOrEqualTo(_screenHeight));
      expect(submit.top, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });
  });
}
