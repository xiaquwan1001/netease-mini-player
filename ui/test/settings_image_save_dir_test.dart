import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/image_io.dart';
import 'package:minincm/src/platform_is.dart';
import 'package:minincm/src/settings/settings_system_page.dart';

void main() {
  tearDown(() {
    AppSettings.instance.imageSaveDir = '';
    debugForceAndroid = false;
  });

  testWidgets('系统设置页展示图片默认保存目录, 自定义路径与恢复默认', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppSettings.instance.imageSaveDir = '';

    await tester.pumpWidget(const MaterialApp(home: SystemSettingsPage()));
    await tester.pumpAndSettle();

    expect(find.text('图片保存'), findsOneWidget);
    expect(find.text('图片默认保存目录'), findsOneWidget);
    expect(find.textContaining(defaultImageSaveDir()), findsOneWidget);
    expect(find.byKey(const ValueKey('imageSaveDirPick')), findsOneWidget);
    expect(find.byKey(const ValueKey('imageSaveDirReset')), findsOneWidget);

    // 设置自定义路径后页面跟着刷新, 恢复默认按钮变为可用
    AppSettings.instance.imageSaveDir = '/tmp/my-pics';
    await tester.pumpAndSettle();
    expect(find.text('/tmp/my-pics'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('imageSaveDirReset')));
    await tester.pumpAndSettle();
    expect(AppSettings.instance.imageSaveDir, '');
    expect(find.textContaining(defaultImageSaveDir()), findsOneWidget);
  });

  testWidgets('Android: 图片目录为只读说明, 不给假的选择/恢复按钮', (tester) async {
    debugForceAndroid = true;
    AppSettings.instance.imageSaveDir = '';
    await tester.pumpWidget(const MaterialApp(home: SystemSettingsPage()));
    await tester.pumpAndSettle();

    expect(find.text('图片默认保存目录'), findsOneWidget);
    expect(find.text('Android 上图片始终保存到系统图库, 不支持自定义目录'), findsOneWidget);
    expect(find.byKey(const ValueKey('imageSaveDirPick')), findsNothing);
    expect(find.byKey(const ValueKey('imageSaveDirReset')), findsNothing);
  });
}
