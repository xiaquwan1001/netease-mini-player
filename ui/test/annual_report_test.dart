import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/mine_view.dart';
import 'package:minincm/src/platform.dart';
import 'package:minincm/src/platform_is.dart';
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/web_cookie.dart';

class _Session implements RustLibApi {
  BigInt epoch = BigInt.one;
  String? cookie;

  @override
  Future<BigInt> crateApiAccountAuthEpoch() async => epoch;

  @override
  Future<String?> crateApiAccountSessionWebCookie() async => cookie;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final session = _Session();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const auth = MethodChannel('ncm/auth');
  const open = MethodChannel('ncm/open');
  final calls = <MethodCall>[];

  Future<void> openReport() =>
      PlatformBridge.openWebPage(url: kAnnualReportUrl);

  setUpAll(() => RustLib.initMock(api: session));
  setUp(() {
    debugForceAndroid = true;
    session.cookie = 'MUSIC_U=current';
    WebCookieProjector.resetForTest();
    calls.clear();
    for (final channel in [auth, open]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
    }
  });
  tearDown(() {
    debugForceAndroid = false;
    messenger.setMockMethodCallHandler(auth, null);
    messenger.setMockMethodCallHandler(open, null);
  });

  test('升级后已登录：即使启动时刚刚同步过，也先核对年报域再打开官方 2026 首页', () async {
    await WebCookieProjector.sync();
    await openReport();
    expect(calls.map((call) => call.method), [
      'projectCookies',
      'projectCookies',
      'openWebPage',
    ]);
    expect(calls[1].arguments, {
      'cookie': session.cookie,
      'requireLogin': true,
    });
    final args = calls.last.arguments as Map;
    final url = Uri.parse(args['url'] as String);
    expect(url.scheme, 'https');
    expect(url.host, 'sg.music.163.com');
    expect(url.path, '/ur/year2026');
    expect(url.queryParameters, isNot(contains('annualResult')));
    // Android 原生 WebPageActivity 在 WebView 创建后需再投影一次, 随 Intent 传同一份 cookie.
    expect(args['cookie'], session.cookie);
  });

  // 用现有 Android 夹具把通道结果送到「我的」；Apple 桥的映射另在
  // account_capabilities_test 中验证，避免依赖测试进程实际运行的平台。
  for (final (code, message) in [
    ('web_page_unavailable', '当前平台暂不支持查看年度听歌报告'),
    ('missing_plugin', '当前平台暂不支持查看年度听歌报告'),
    ('cancelled', null),
    ('denied', '年度听歌报告打开失败，请重试或重新登录'),
  ]) {
    testWidgets('我的 → 年度听歌报告：$code', (tester) async {
      messenger.setMockMethodCallHandler(open, (call) async {
        calls.add(call);
        if (code == 'missing_plugin') throw MissingPluginException();
        throw PlatformException(code: code, message: 'private');
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MineView(
              loggedIn: true,
              onLogin: () {},
              onOpenAccounts: () {},
              onOpenPlaylist: (_) {},
              onOpenPodcast: (_) {},
              onOpenAlbum: (_) {},
              onOpenRecent: () {},
              onOpenFollows: () async {},
              onOpenFolloweds: () async {},
              onOpenLiked: () {},
              loadProfile: () async => throw StateError('no profile'),
              loadLiked: () async => const [],
              loadPlaylists: () async => const [],
              loadPodcasts: () async => const [],
              loadAlbums: () async => const [],
              loadRecent: () async => const [],
              loadRanking: (_) async => const [],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final report = find.text('年度听歌报告');
      await tester.ensureVisible(report);
      await tester.pumpAndSettle();
      await tester.tap(report);
      await tester.pumpAndSettle();
      expect(calls.map((call) => call.method), [
        'projectCookies',
        'openWebPage',
      ]);
      if (message == null) {
        expect(find.byType(SnackBar), findsNothing);
      } else {
        expect(find.widgetWithText(SnackBar, message), findsOneWidget);
      }
    });
  }

  test('年报登录态投影失败：不加载匿名页，重试仍会投影', () async {
    messenger.setMockMethodCallHandler(auth, (call) async => false);
    await expectLater(openReport(), throwsA(isA<PlatformException>()));
    expect(calls, isEmpty);
    messenger.setMockMethodCallHandler(auth, (call) async => true);
    await openReport();
    expect(calls.single.method, 'openWebPage');
  });

  test('打开期间切号或会话缺失：不打开上一账号的报告', () async {
    messenger.setMockMethodCallHandler(auth, (call) async {
      session.epoch += BigInt.one;
      return true;
    });
    await expectLater(openReport(), throwsA(isA<PlatformException>()));
    session.cookie = null;
    messenger.setMockMethodCallHandler(auth, (call) async => true);
    await expectLater(openReport(), throwsA(isA<PlatformException>()));
    expect(calls, isEmpty);
  });
}
