import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/eq_profile.dart';
import 'package:minincm/src/i18n/i18n.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/settings_audio_page.dart';

/// S5: 设置页「播放与音质」二级页的字段写回测试(R2/R2b/R5/R7).
void main() {
  final settings = AppSettings.instance;

  double volumeGainDb = 0;
  bool loudnessNormalize = false;
  double loudnessTargetLufs = -16;
  bool loudnessDynamic = false;
  int fadeMs = 0;
  bool hardwareDecode = true;
  bool streamCache = true;
  int cacheLimitMb = 512;
  String? eqProfileName;
  String? eqProfileText;

  setUp(() {
    volumeGainDb = settings.volumeGainDb;
    loudnessNormalize = settings.loudnessNormalize;
    loudnessTargetLufs = settings.loudnessTargetLufs;
    loudnessDynamic = settings.loudnessDynamic;
    fadeMs = settings.fadeMs;
    hardwareDecode = settings.hardwareDecode;
    streamCache = settings.streamCache;
    cacheLimitMb = settings.cacheLimitMb;
    eqProfileName = settings.eqProfileName;
    eqProfileText = settings.eqProfileText;
  });

  tearDown(() {
    settings.volumeGainDb = volumeGainDb;
    settings.loudnessNormalize = loudnessNormalize;
    settings.loudnessTargetLufs = loudnessTargetLufs;
    settings.loudnessDynamic = loudnessDynamic;
    settings.fadeMs = fadeMs;
    settings.hardwareDecode = hardwareDecode;
    settings.streamCache = streamCache;
    settings.cacheLimitMb = cacheLimitMb;
    settings.eqProfileName = eqProfileName;
    settings.eqProfileText = eqProfileText;
    settings.notifyListeners();
  });

  Future<void> pumpPage(WidgetTester tester, {TargetPlatform? platform}) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: AudioSettingsPage(platform: platform)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('iOS 说明前后台策略，不提供 Android 抢占或后台常播选项', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: AudioSettingsPage(platform: TargetPlatform.iOS)),
    );
    await tester.pumpAndSettle();
    expect(find.text('仅限前台播放'), findsOneWidget);
    expect(find.textContaining('手动继续播放'), findsOneWidget);
    expect(find.text('被其他 App 抢占时'), findsNothing);
    expect(find.textContaining('总是在后台播放'), findsNothing);
    await tester.tap(find.text('定时停止播放'));
    await tester.pumpAndSettle();
    expect(find.text('到点立刻停止播放'), findsOneWidget);
    expect(find.textContaining('退出'), findsNothing);
  });

  testWidgets('300dp + 1.25 字号不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.25)),
          child: child!,
        ),
        home: const AudioSettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 2026-11 IA 重组在本页顶部加了「播放行为 / 音质」两段: 640dp 高的视口里
    // 「精细音量」已经落到首屏之外, 先滚到它再断言(与原口径等价: 该行必须存在)。
    await tester.scrollUntilVisible(
      find.text('不变'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('不变'), findsOneWidget);
  });

  testWidgets('精细音量: 0 dB 显示不变, 拖动写回 volumeGainDb 并显示 dB', (tester) async {
    await pumpPage(tester);
    expect(find.text('不变'), findsOneWidget);
    expect(find.text('与系统音量相乘, 不影响系统音量本身。'), findsOneWidget);

    final slider = tester.widget<Slider>(
      find.byKey(const Key('volumeGainSlider')),
    );
    slider.onChanged!(-12.5);
    await tester.pump();
    expect(settings.volumeGainDb, -12.5);
    expect(find.text('-12.5 dB'), findsOneWidget);
  });

  testWidgets('响度均衡: 开关写回 loudnessNormalize 并解锁动态 AGC', (tester) async {
    await pumpPage(tester);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('loudnessDynamicSwitch')),
          )
          .onChanged,
      isNull,
    );

    await tester.tap(find.byKey(const Key('loudnessNormalizeSwitch')));
    await tester.pumpAndSettle();
    expect(settings.loudnessNormalize, isTrue);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('loudnessDynamicSwitch')),
          )
          .onChanged,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('loudnessDynamicSwitch')));
    await tester.pumpAndSettle();
    expect(settings.loudnessDynamic, isTrue);
  });

  testWidgets('目标电平下拉写回 loudnessTargetLufs', (tester) async {
    await pumpPage(tester);
    final dd = tester.widget<DropdownButton<double>>(
      find.byKey(const Key('loudnessTargetDropdown')),
    );
    dd.onChanged!(-14.0);
    await tester.pump();
    expect(settings.loudnessTargetLufs, -14.0);
  });

  testWidgets('淡入淡出下拉写回 fadeMs', (tester) async {
    await pumpPage(tester);
    final dd = tester.widget<DropdownButton<int>>(
      find.byKey(const Key('fadeDropdown')),
    );
    dd.onChanged!(500);
    await tester.pump();
    expect(settings.fadeMs, 500);
  });

  // D09: 同一个设置项两端的语义不同 —— Android 淡入(感知曲线)+ 暂停/停止淡出,
  // 桌面线性、只有从暂停恢复才淡入、暂停/停止没有淡出。标题跟功能对齐:
  // 桌面再写「淡入淡出」就是设置页说谎。
  group('D09 播放过渡文案分平台', () {
    test('fadeCardText: Android 叫淡入淡出, 桌面叫恢复淡入', () {
      final android = fadeCardText(TargetPlatform.android);
      expect(android.title, '淡入淡出');
      final desktop = fadeCardText(TargetPlatform.linux);
      expect(desktop.title, '恢复淡入');
      // 桌面必须把「不做淡出」说出来, 不能只换个标题
      expect(desktop.subtitle, contains('不做淡出'));
      expect(desktop.subtitle, contains('系统混音'));
    });

    testWidgets('未注入平台时，Android 进程使用淡入淡出和两个开关', (tester) async {
      debugForceAndroid = true;
      addTearDown(() => debugForceAndroid = false);
      await pumpPage(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('fadeTile')),
          matching: find.text('淡入淡出'),
        ),
        findsOneWidget,
      );
      expect(find.text('恢复淡入'), findsNothing);
      expect(find.byKey(const Key('hardwareDecodeSwitch')), findsOneWidget);
      expect(find.byKey(const Key('streamCacheSwitch')), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('未注入平台时，桌面进程使用恢复淡入和只读说明', (tester) async {
      expect(debugForceAndroid, isFalse, reason: '默认必须是关的');
      await pumpPage(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('fadeTile')),
          matching: find.text('恢复淡入'),
        ),
        findsOneWidget,
      );
      expect(find.text('淡入淡出'), findsNothing);
      expect(find.textContaining('不做淡出'), findsOneWidget);
      expect(find.byKey(const Key('hardwareDecodeNote')), findsOneWidget);
      expect(find.byKey(const Key('streamCacheNote')), findsOneWidget);
    });
  });

  // D08: 曲线图用的是近似系数(LS/HS 忽略 Q), 实听由三端滤波器决定 ——
  // 用户得在页面上看到这句话, 不能只写在代码注释里。
  testWidgets('D08: 自定义响度曲线旁有「近似」说明', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const Key('eqCurveApproxNote')), findsOneWidget);
    expect(find.textContaining('近似'), findsOneWidget);
  });

  // 显式注入与 Flutter 默认平台不同，防止页面各区块分别读取不同的平台。
  testWidgets('Android: 淡入淡出，硬件解码、边听边存和缓存上限可调', (tester) async {
    await pumpPage(tester, platform: TargetPlatform.android);
    expect(find.text('淡入淡出'), findsOneWidget);
    expect(find.textContaining('切歌始终不淡入'), findsOneWidget);
    expect(find.text('恢复淡入'), findsNothing);
    expect(find.byKey(const Key('hardwareDecodeNote')), findsNothing);
    expect(find.byKey(const Key('streamCacheNote')), findsNothing);
    expect(find.text('关闭后强制软解'), findsOneWidget);
    expect(find.textContaining('二次播放不重复下载'), findsOneWidget);

    await tester.tap(find.byKey(const Key('hardwareDecodeSwitch')));
    await tester.pumpAndSettle();
    expect(settings.hardwareDecode, !hardwareDecode);
    await tester.tap(find.byKey(const Key('streamCacheSwitch')));
    await tester.pumpAndSettle();
    expect(settings.streamCache, !streamCache);

    final dd = tester.widget<DropdownButton<int>>(
      find.byKey(const Key('cacheLimitDropdown')),
    );
    dd.onChanged!(2048);
    await tester.pump();
    expect(settings.cacheLimitMb, 2048);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final (platform, name) in const [
    (TargetPlatform.iOS, 'iOS'),
    (TargetPlatform.macOS, 'macOS'),
    (TargetPlatform.linux, 'Linux'),
    (TargetPlatform.windows, 'Windows'),
  ]) {
    testWidgets('$name: 恢复淡入，解码和边听边存只读，缓存上限可调', (tester) async {
      // 同时让进程平台走 Android；显式注入必须优先于这两个默认值。
      debugForceAndroid = true;
      addTearDown(() => debugForceAndroid = false);
      await pumpPage(tester, platform: platform);
      expect(find.text('恢复淡入'), findsOneWidget);
      expect(find.text('淡入淡出'), findsNothing);
      expect(find.textContaining('不做淡出'), findsOneWidget);
      if (platform == TargetPlatform.iOS) {
        expect(find.text('仅限前台播放'), findsOneWidget);
        expect(find.textContaining('桌面'), findsNothing);
        expect(find.textContaining('系统混音'), findsNothing);
      } else {
        expect(find.textContaining('桌面端切歌'), findsOneWidget);
      }

      expect(find.byKey(const Key('hardwareDecodeSwitch')), findsNothing);
      expect(find.text('优先硬件解码'), findsNothing);
      expect(find.byKey(const Key('hardwareDecodeNote')), findsOneWidget);
      expect(find.textContaining('$name 端为纯软解'), findsOneWidget);
      if (platform != TargetPlatform.linux) {
        expect(find.textContaining('Linux'), findsNothing);
      }
      expect(find.byKey(const Key('streamCacheSwitch')), findsNothing);
      expect(find.byKey(const Key('streamCacheNote')), findsOneWidget);
      final cacheNote = platform == TargetPlatform.windows
          ? '不可用(整首下载后播放)'
          : '恒开(渐进下载 + 落盘)';
      expect(find.text(cacheNote), findsOneWidget);

      final dd = tester.widget<DropdownButton<int>>(
        find.byKey(const Key('cacheLimitDropdown')),
      );
      dd.onChanged!(1024);
      await tester.pump();
      expect(settings.cacheLimitMb, 1024);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('iOS 英文说明保留前台限定，不提 Linux 或桌面混音', (tester) async {
    I18n.debugSetLanguage('en');
    addTearDown(() => I18n.debugSetLanguage(null));
    await pumpPage(tester, platform: TargetPlatform.iOS);
    expect(find.text('Foreground playback only'), findsOneWidget);
    expect(find.text('Resume fade-in'), findsOneWidget);
    expect(find.textContaining('do not fade out'), findsOneWidget);
    expect(
      find.textContaining('iOS uses pure software decoding'),
      findsOneWidget,
    );
    expect(find.textContaining('Linux'), findsNothing);
    expect(find.textContaining('desktop'), findsNothing);
  });

  testWidgets('导入非法曲线: 弹窗内报第 N 行且不写 AppSettings', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('导入曲线'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      'Filter 1: ON PK Fc 105 Hz Gain 30.0 dB Q 0.71',
    );
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();

    expect(find.textContaining('第 1 行'), findsOneWidget);
    expect(find.textContaining('±24'), findsOneWidget);
    // 进入页面已自动生成默认曲线, 非法导入不覆盖它.
    final eq = parseParametricEq(settings.eqProfileText!);
    expect(eq.filters.length, 10);
    expect(eq.filters.every((f) => f.gainDb == 0.0), isTrue);
  });

  testWidgets('导入合法曲线: 写回 eqProfileText/eqProfileName', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('导入曲线'));
    await tester.pumpAndSettle();

    const text =
        'Preamp: -6.0 dB\n'
        'Filter 1: ON PK Fc 105 Hz Gain -3.2 dB Q 0.71\n'
        'Filter 2: ON LS Fc 120 Hz Gain 2.5 dB Q 0.70';
    await tester.enterText(find.byType(TextField), text);
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();

    expect(settings.eqProfileName, '自定义曲线');
    expect(settings.eqProfileText, text);
    expect(find.text('自定义曲线'), findsOneWidget);
  });

  testWidgets('导出: 复制原文并提示行数(与导入往返一致)', (tester) async {
    settings.eqProfileName = '自定义曲线';
    settings.eqProfileText =
        'Preamp: -6.0 dB\n'
        'Filter 1: ON PK Fc 105 Hz Gain -3.2 dB Q 0.71';
    settings.notifyListeners();

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    await pumpPage(tester);
    await tester.tap(find.text('导出曲线'));
    await tester.pumpAndSettle();

    expect(copied, settings.eqProfileText);
    expect(find.text('已复制 2 行'), findsOneWidget);
  });

  testWidgets('重置为默认: 文本回 10 段全 0, 名称变为默认曲线', (tester) async {
    settings.eqProfileName = '自定义曲线';
    settings.eqProfileText =
        'Preamp: 0.0 dB\n'
        'Filter 1: ON PK Fc 100 Hz Gain -1.0 dB Q 0.7';
    settings.notifyListeners();

    await pumpPage(tester);
    expect(find.text('自定义曲线'), findsOneWidget);

    await tester.tap(find.text('重置为默认'));
    await tester.pumpAndSettle();

    expect(settings.eqProfileName, '默认曲线');
    final eq = parseParametricEq(settings.eqProfileText!);
    expect(eq.filters.length, 10);
    expect(eq.filters.every((f) => f.gainDb == 0.0), isTrue);
    expect(find.text('默认曲线(10 段, 全 0 dB)'), findsOneWidget);
  });
}
