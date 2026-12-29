// 桌面 WebView 宿主(Dart 侧)回归:
// - 登录弹层「网页登录」页签: 可用时走原生通道拿 cookie → commitCookie → 关闭;
// - 缺 WebView 依赖时明示降级文案, 不出现可点的登录按钮;
// - Auth.webViewAvailable 在通道缺失/异常时返回 false(降级不崩);
// - 年度报告 H5: 桌面端打开前把 Rust 当前会话 cookie 交给 ncm/open#openWebPage。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/web_cookie.dart' show accountCapabilitiesFor;
import 'package:minincm/src/login_sheet.dart';
import 'package:minincm/src/platform.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

class _FakeRustApi implements RustLibApi {
  String? sessionCookie = 'MUSIC_U=abc123; deviceId=dev';

  @override
  Future<String?> crateApiAccountSessionWebCookie() async => sessionCookie;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

rust.QrLoginKey _key() => rust.QrLoginKey(
  key: 'k-1',
  url: 'https://music.163.com/login?codekey=k-1',
  expiresIn: BigInt.from(180),
);

rust.QrLoginCheck _pending() => rust.QrLoginCheck(
  state: rust.QrLoginState.pending,
  code: 801,
  loggedIn: false,
  nickname: '',
  avatarUrl: null,
);

Widget _host(void Function(BuildContext ctx) onOpen) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (ctx) =>
          TextButton(onPressed: () => onOpen(ctx), child: const Text('open')),
    ),
  ),
);

Future<void> _openSheet(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(900, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    RustLib.initMock(api: _FakeRustApi());
  });

  testWidgets('网页登录可用: 拿到 cookie → commitCookie → 关闭弹层', (tester) async {
    var committed = '';
    var loggedIn = 0;
    bool? result;
    await tester.pumpWidget(
      _host((ctx) async {
        result = await showLoginSheet(
          ctx,
          createQr: () async => _key(),
          checkQr: (_, _) async => _pending(),
          commitCookie: (cookie) async {
            committed = cookie;
            return true;
          },
          onLoggedIn: () async => loggedIn++,
          webLogin: () async => 'MUSIC_U=web; __csrf=1',
          webLoginAvailable: true,
          pollInterval: const Duration(milliseconds: 100),
        );
      }),
    );
    await _openSheet(tester);

    await tester.tap(find.text('网页登录'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('打开官方登录页'), findsOneWidget);
    await tester.tap(find.text('打开官方登录页'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(committed, 'MUSIC_U=web; __csrf=1');
    expect(loggedIn, 1);
    expect(result, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('关闭网页登录子窗仅取消本次授权，登录弹层仍可再次打开网页', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      _host((ctx) {
        showLoginSheet(
          ctx,
          createQr: () async => _key(),
          checkQr: (_, _) async => _pending(),
          webLogin: () async {
            attempts++;
            return null;
          },
          commitCookie: (_) async => fail('取消不应提交登录态'),
        );
      }),
    );
    await _openSheet(tester);
    await tester.tap(find.text('网页登录'));
    await tester.pump(const Duration(milliseconds: 120));
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('打开官方登录页'));
      await tester.pump();
      expect(find.text('登录网易云账号'), findsOneWidget);
    }
    expect(attempts, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('缺 WebView 依赖: 网页登录页签明示降级文案且不给登录按钮', (tester) async {
    await tester.pumpWidget(
      _host((ctx) {
        showLoginSheet(
          ctx,
          createQr: () async => _key(),
          checkQr: (_, _) async => _pending(),
          webLogin: () async => null,
          webLoginAvailable: false,
          pollInterval: const Duration(milliseconds: 100),
        );
      }),
    );
    await _openSheet(tester);
    await tester.tap(find.text('网页登录'));
    await tester.pump(const Duration(milliseconds: 120));

    expect(
      find.textContaining('当前系统缺少 WebView 组件(WebKitGTK / WebView2)'),
      findsOneWidget,
    );
    expect(find.text('打开官方登录页'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  test('Auth.webViewAvailable: 通道有/无时分别返回 true/false', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('ncm/auth'), (
      call,
    ) async {
      if (call.method == 'webViewAvailable') return true;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('ncm/auth'),
        null,
      ),
    );
    final auth = Auth(
      capabilities: accountCapabilitiesFor(TargetPlatform.linux),
    );
    expect(await auth.webViewAvailable(), isTrue);

    messenger.setMockMethodCallHandler(const MethodChannel('ncm/auth'), null);
    expect(await auth.webViewAvailable(), isFalse);
  });

  test('年度报告 H5: 桌面打开前把 Rust 当前会话 cookie 传给原生 WebView', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(const MethodChannel('ncm/open'), (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'openWebPage') return true;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('ncm/open'),
        null,
      ),
    );

    await PlatformBridge.openWebPage(
      url: kAnnualReportUrl,
      capabilities: accountCapabilitiesFor(TargetPlatform.linux),
    );
    expect(calls, hasLength(1));
    expect(calls.single.method, 'openWebPage');
    final args = (calls.single.arguments as Map).cast<String, Object?>();
    expect(args['url'], kAnnualReportUrl);
    expect(args['cookie'], 'MUSIC_U=abc123; deviceId=dev');
  });
}
