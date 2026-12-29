import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/platform.dart';
import 'package:minincm/src/platform_capabilities.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/web_cookie.dart';

class _Session implements RustLibApi {
  String kind = 'secure';
  String backend = 'apple-keychain';
  int commits = 0;
  int reads = 0;
  BigInt epoch = BigInt.one;
  bool changeDuringRead = false;

  @override
  Future<rust.CredentialStatusDto> crateApiAccountCredentialStatus() async =>
      rust.CredentialStatusDto(
        kind: kind,
        backend: backend,
        migrated: false,
        note: 'private',
      );

  @override
  Future<List<rust.AccountDto>> crateApiAccountAccounts() async => const [];

  @override
  Future<BigInt> crateApiAccountAuthEpoch() async => epoch;

  @override
  Future<String?> crateApiAccountSessionWebCookie() async {
    reads++;
    if (changeDuringRead) epoch += BigInt.one;
    return 'synthetic';
  }

  @override
  Future<bool> crateApiAccountLoginWithCookie({required String cookie}) async {
    commits++;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('unexpected FFI operation');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const authChannel = MethodChannel('ncm/auth');
  const openChannel = MethodChannel('ncm/open');
  final session = _Session();
  final errors = <String>[];
  setUpAll(() => RustLib.initMock(api: session));
  setUp(() {
    errors.clear();
    session.commits = 0;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(authChannel, null);
    messenger.setMockMethodCallHandler(openChannel, null);
  });

  AccountActions actionsFor(Auth auth, {BuildContext Function()? contextOf}) {
    final actions = AccountActions(
      contextOf: contextOf ?? () => fail('must not show desktop login sheet'),
      isMounted: () => true,
      auth: auth,
      infoOf: () => null,
      setInfo: (_) {},
      dataDirOf: () async => null,
      toast: (_) => fail('unexpected success toast'),
      toastError: errors.add,
      likedOf: () => {},
      markLiked: (_, _) {},
      setLiked: (_) {},
      clearLiked: () {},
      rebuildActionsHost: () {},
      setSearchBusy: (_) {},
      currentTrackIdOf: () => null,
      touchInteraction: (_, _) {},
    );
    addTearDown(actions.dispose);
    return actions;
  }

  for (final (platform, showGuide) in [
    (TargetPlatform.linux, true),
    (TargetPlatform.windows, true),
    (TargetPlatform.android, false),
    (TargetPlatform.iOS, false),
    (TargetPlatform.macOS, false),
  ]) {
    testWidgets('$platform 账号页只引导实际可用的扫码和导入方式', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final actions = actionsFor(
        Auth(capabilities: accountCapabilitiesFor(platform)),
        contextOf: () => tester.element(find.byType(Scaffold)),
      );
      final closed = actions.openAccountPage();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
      final guide = showGuide ? findsOneWidget : findsNothing;
      expect(find.text('桌面端用官方扫码登录'), guide);
      expect(find.textContaining('导入浏览器里的 MUSIC_U'), guide);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await closed;
    });
  }

  test('Android 原生返回 null 取消登录，不提示、不提交、不换代', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(authChannel, (call) async {
      calls.add(call.method);
      return null;
    });
    final actions = actionsFor(
      Auth(capabilities: accountCapabilitiesFor(TargetPlatform.android)),
    );
    await actions.login();
    expect(calls, ['loginWeb']);
    expect(errors, isEmpty);
    expect(session.commits, 0);
    expect(actions.accountEpoch, 0);
  });

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    test('$platform 网页登录窗口关闭返回 null 仍视为取消', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(authChannel, (call) async {
        calls.add(call.method);
        return call.method == 'webViewAvailable' ? true : null;
      });
      final auth = Auth(capabilities: accountCapabilitiesFor(platform));
      expect(await auth.loginWeb(), isNull);
      expect(calls, ['webViewAvailable', 'loginWeb']);
    });
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    group('$platform', () {
      final calls = <String>[];
      final absent = <PlatformCapability>{};
      int version = PlatformCapabilities.protocolVersion;
      String? error;
      final caps = PlatformCapabilities(
        platform: platform,
        probe: (_, capability) {
          return (
            protocolVersion: version,
            supported: !absent.contains(capability),
          );
        },
      );
      final auth = Auth(capabilities: caps);
      late AccountActions actions;
      Future<void> report([String url = kAnnualReportUrl]) =>
          PlatformBridge.openWebPage(url: url, capabilities: caps);
      final rejected = throwsA(isA<PlatformException>());

      setUp(() {
        WebCookieProjector.resetForTest();
        session
          ..kind = 'secure'
          ..backend = 'apple-keychain'
          ..changeDuringRead = false
          ..reads = 0;
        calls.clear();
        absent.clear();
        version = PlatformCapabilities.protocolVersion;
        error = null;
        actions = actionsFor(auth);
        for (final channel in [authChannel, openChannel]) {
          messenger.setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            if (call.method == 'projectCookies') return true;
            if (error != null) {
              throw PlatformException(code: error!, message: 'private');
            }
            if (call.method == 'loginWeb') return 'synthetic';
            expect(call.method, 'openWebPage');
            expect(call.arguments, {'url': kAnnualReportUrl});
            return true;
          });
        }
      });

      test('只有安全后端才可登录和投影，打开活动页不附带凭据', () async {
        final value = await auth.loginWeb();
        expect(await auth.commitCookie(value!), isTrue);
        expect(session.commits, 1);
        await report();
        expect(calls, [
          'loginWeb',
          'projectCookies',
          'projectCookies',
          'openWebPage',
        ]);
      });

      test('不可用、明文同意或错误后端均不展示登录页、不读写凭据', () async {
        for (final (kind, backend) in [
          ('apple_keychain_unavailable', 'none'),
          ('plaintext_consented', 'file'),
          ('plaintext_fallback', 'none'),
          ('secure', 'file'),
        ]) {
          session.kind = kind;
          session.backend = backend;
          await actions.login();
          expect(errors.removeLast(), contains('安全存储不可用'));
          await expectLater(
            auth.commitCookie('synthetic'),
            throwsA(
              isA<Exception>().having(
                (e) => e.toString(),
                'message',
                contains('安全存储不可用'),
              ),
            ),
          );
          await expectLater(report(), rejected);
        }
        expect(calls, isEmpty);
        expect(session.reads, 0);
        expect(session.commits, 0);
      });

      test('未接入 Apple 原生宿主时显式禁用，不误用桌面通道', () async {
        final defaults = accountCapabilitiesFor(platform);
        final current = Auth(capabilities: defaults);
        expect(current.usesLoginSheet, isFalse);
        expect(await current.webViewAvailable(), isFalse);
        await expectLater(current.loginWeb(), throwsA(isA<Exception>()));
        await expectLater(
          PlatformBridge.openWebPage(
            url: kAnnualReportUrl,
            capabilities: defaults,
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'web_page_unavailable',
            ),
          ),
        );
        expect(session.reads, 0);
        expect(calls, isEmpty);
      });

      test('登录页返回时会话变更、提交前存储失效或账号切换均不提交', () async {
        messenger.setMockMethodCallHandler(authChannel, (_) async {
          session.epoch += BigInt.one;
          return 'synthetic';
        });
        await actions.login();
        expect(errors.removeLast(), contains('未获取到登录态'));
        messenger.setMockMethodCallHandler(authChannel, (_) async {
          session.kind = 'apple_keychain_unavailable';
          return 'synthetic';
        });
        await actions.login();
        expect(errors.removeLast(), contains('安全存储不可用'));
        expect(
          await actions.switchAccount(
            rust.AccountDto(
              userId: BigInt.one,
              nickname: '',
              active: false,
              vip: false,
            ),
          ),
          isFalse,
        );
        expect(errors.removeLast(), contains('安全存储不可用'));
        session.kind = 'secure';
        messenger.setMockMethodCallHandler(authChannel, (_) async {
          actions.bumpAccountEpoch();
          return 'synthetic';
        });
        await actions.login();
        expect(errors, isEmpty);
        expect(session.commits, 0);
      });

      test('缺安全宿主、协议不匹配和非法地址在读取前终止', () async {
        for (final capability in [
          PlatformCapability.openWebPage,
          PlatformCapability.webCookie,
          PlatformCapability.credentialBackend,
        ]) {
          absent.add(capability);
          await expectLater(report(), rejected);
          absent.clear();
        }
        absent.add(PlatformCapability.loginWeb);
        await actions.login();
        expect(errors.removeLast(), contains('不支持内嵌网页登录'));
        absent.clear();
        version++;
        await actions.login();
        expect(errors.removeLast(), contains('安全存储不可用'));
        await expectLater(report(), rejected);
        version--;
        await expectLater(report('https://example.invalid/'), rejected);
        await expectLater(report('$kAnnualReportUrl&extra=value'), rejected);
        expect(calls, isEmpty);
        expect(session.reads, 0);
      });

      test('null、空白或类型错误的登录结果不是取消', () async {
        for (final reply in [null, '', '   ', false]) {
          messenger.setMockMethodCallHandler(authChannel, (_) async => reply);
          await actions.login();
          expect(errors.removeLast(), contains('未获取到登录态'));
        }
        expect(session.commits, 0);
      });

      test('明确取消安静返回，拒绝和失败不透传详情、不外跳', () async {
        error = 'cancelled';
        await actions.login();
        await report();
        expect(errors, isEmpty);
        for (final code in ['permission_denied', 'timeout', 'unknown']) {
          error = code;
          await actions.login();
          expect(errors.single, isNot(contains('private')));
          expect(
            errors.removeLast(),
            contains(code == 'permission_denied' ? '被拒绝' : '未获取到登录态'),
          );
          await expectLater(report(), rejected);
        }
        expect(session.commits, 0);
        expect(calls, isNot(contains('openUrl')));
      });

      test('插件消失或投影失败不打开页面，宿主恢复可重试', () async {
        messenger.setMockMethodCallHandler(authChannel, null);
        await actions.login();
        expect(errors.single, contains('不支持内嵌网页登录'));
        await expectLater(report(), rejected);
        messenger.setMockMethodCallHandler(authChannel, (_) async => false);
        await expectLater(report(), rejected);
        expect(calls, isEmpty);
        messenger.setMockMethodCallHandler(authChannel, (_) async => true);
        await report();
        expect(calls, ['openWebPage']);
      });

      test('读取和投影途中切号均丢弃旧活动页', () async {
        session.changeDuringRead = true;
        await expectLater(report(), rejected);
        session.changeDuringRead = false;
        messenger.setMockMethodCallHandler(authChannel, (_) async {
          session.epoch += BigInt.one;
          return true;
        });
        await expectLater(report(), rejected);
        expect(calls, isEmpty);
      });
    });
  }
}
