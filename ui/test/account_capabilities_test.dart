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
  bool lockDuringRead = false;
  bool signedIn = true;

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
    if (lockDuringRead) kind = 'apple_keychain_unavailable';
    return signedIn ? 'synthetic' : null;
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
      final probes = <String>[];
      final external = <String>[];
      final requireLogin = <bool>[];
      final absent = <PlatformCapability>{};
      Object? Function(String)? probeReply;
      Object? Function(MethodCall)? operation;
      String? error;
      final caps = accountCapabilitiesFor(platform);
      final auth = Auth(capabilities: caps);
      late AccountActions actions;
      Future<void> report([String url = kAnnualReportUrl]) =>
          PlatformBridge.openWebPage(url: url, capabilities: caps);
      final rejected = throwsA(isA<PlatformException>());

      Future<Object?> host(MethodCall call) async {
        if (call.method == 'probe') {
          final name = (call.arguments as Map)['capability'] as String;
          expect(call.arguments, {'capability': name});
          probes.add(name);
          if (probeReply != null) return probeReply!(name);
          return {
            'protocolVersion': 1,
            'supported': !absent.contains(
              PlatformCapability.values.byName(name),
            ),
          };
        }
        calls.add(call.method);
        if (operation != null) return operation!(call);
        if (call.method == 'projectCookies') {
          final args = call.arguments as Map;
          expect(args.keys, unorderedEquals(['cookie', 'requireLogin']));
          expect(args['cookie'] != null, session.signedIn);
          requireLogin.add(args['requireLogin'] as bool);
          return true;
        }
        if (error != null) {
          throw PlatformException(code: error!, message: 'private');
        }
        if (call.method == 'loginWeb') {
          expect(call.arguments, isNull);
          return 'synthetic';
        }
        expect(call.method, 'openWebPage');
        expect(call.arguments, {'url': kAnnualReportUrl});
        return true;
      }

      setUp(() {
        WebCookieProjector.resetForTest();
        session
          ..kind = 'secure'
          ..backend = 'apple-keychain'
          ..changeDuringRead = false
          ..lockDuringRead = false
          ..signedIn = true
          ..reads = 0;
        requireLogin.clear();
        calls.clear();
        probes.clear();
        external.clear();
        absent.clear();
        probeReply = null;
        operation = null;
        error = null;
        actions = actionsFor(auth);
        messenger.setMockMethodCallHandler(authChannel, host);
        messenger.setMockMethodCallHandler(openChannel, (call) async {
          external.add(call.method);
          return false;
        });
      });
      tearDown(() => expect(external, isEmpty));

      test('只有安全后端才可登录和投影，打开活动页不附带凭据', () async {
        final value = await auth.loginWeb();
        expect(await auth.commitCookie(value!), isTrue);
        expect(session.commits, 1);
        await report();
        expect(probes, ['loginWeb', 'webCookie', 'openWebPage', 'webCookie']);
        expect(requireLogin, [false, true]);
        expect(calls, [
          'loginWeb',
          'projectCookies',
          'projectCookies',
          'openWebPage',
        ]);
      });

      test('只开放声明的能力，不缓存成功或失败，也不要求活动页支持登录', () async {
        absent.addAll([
          PlatformCapability.webCookie,
          PlatformCapability.openWebPage,
        ]);
        expect(await auth.webViewAvailable(), isTrue);
        expect(await auth.loginWeb(), isNotNull);
        expect(await WebCookieProjector.sync(capabilities: caps), isFalse);
        await expectLater(report(), rejected);
        expect(session.reads, 0);
        expect(calls, ['loginWeb']);
        expect(probes, ['loginWeb', 'loginWeb', 'webCookie', 'openWebPage']);

        probes.clear();
        absent
          ..clear()
          ..add(PlatformCapability.loginWeb);
        expect(await auth.webViewAvailable(), isFalse);
        await report();
        expect(probes, ['loginWeb', 'openWebPage', 'webCookie']);
        expect(calls, ['loginWeb', 'projectCookies', 'openWebPage']);
      });

      test('非 v1 或回包格式错误逐项拒绝，探针取消不算用户取消', () async {
        for (final reply in [
          null,
          true,
          {'protocolVersion': 0, 'supported': true},
          {'protocolVersion': 2, 'supported': true},
          {'protocolVersion': 1.0, 'supported': true},
          {'protocolVersion': 1, 'supported': 1},
          {'supported': true},
        ]) {
          probeReply = (_) => reply;
          expect(await auth.webViewAvailable(), isFalse);
          await actions.login();
          expect(errors.removeLast(), contains('不支持内嵌网页登录'));
          await expectLater(report(), rejected);
          probeReply = (name) => name == 'webCookie'
              ? reply
              : {'protocolVersion': 1, 'supported': true};
          await expectLater(report(), rejected);
        }
        probeReply = (_) => throw PlatformException(code: 'cancelled');
        await actions.login();
        expect(errors.removeLast(), contains('未获取到登录态'));
        await expectLater(report(), rejected);
        expect(calls, isEmpty);
        expect(session.reads, 0);
        expect(session.commits, 0);
      });

      test('显式同意的 0600 回退可登录和投影', () async {
        session
          ..kind = 'plaintext_consented'
          ..backend = 'file';
        expect(await auth.webViewAvailable(), isTrue);
        probes.clear();
        final value = await auth.loginWeb();
        expect(await auth.commitCookie(value!), isTrue);
        expect(session.commits, 1);
        await report();
        expect(probes, ['loginWeb', 'webCookie', 'openWebPage', 'webCookie']);
        expect(calls, [
          'loginWeb',
          'projectCookies',
          'projectCookies',
          'openWebPage',
        ]);
      });

      test('不可用、未同意回退或错误后端均不展示登录页、不读写凭据', () async {
        for (final (kind, backend) in [
          ('apple_keychain_unavailable', 'none'),
          ('plaintext_fallback', 'none'),
          ('secure', 'file'),
        ]) {
          session.kind = kind;
          session.backend = backend;
          expect(await auth.webViewAvailable(), isFalse);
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
        messenger.setMockMethodCallHandler(authChannel, null);
        expect(auth.usesLoginSheet, isFalse);
        expect(await auth.webViewAvailable(), isFalse);
        await expectLater(auth.loginWeb(), throwsA(isA<Exception>()));
        await expectLater(
          report(),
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
        operation = (_) {
          session.epoch += BigInt.one;
          return 'synthetic';
        };
        await actions.login();
        expect(errors.removeLast(), contains('未获取到登录态'));
        operation = (_) {
          session.kind = 'apple_keychain_unavailable';
          return 'synthetic';
        };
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
        operation = (_) {
          actions.bumpAccountEpoch();
          return 'synthetic';
        };
        await actions.login();
        expect(errors, isEmpty);
        expect(session.commits, 0);
      });

      test('缺安全宿主和非法地址在读取前终止', () async {
        for (final capability in [
          PlatformCapability.openWebPage,
          PlatformCapability.webCookie,
        ]) {
          absent.add(capability);
          await expectLater(report(), rejected);
          absent.clear();
        }
        absent.add(PlatformCapability.loginWeb);
        await actions.login();
        expect(errors.removeLast(), contains('不支持内嵌网页登录'));
        absent.clear();
        final noStorage = PlatformCapabilities(
          platform: platform,
          probe: (_, capability) => (
            protocolVersion: 1,
            supported: capability != PlatformCapability.credentialBackend,
          ),
        );
        await actionsFor(Auth(capabilities: noStorage)).login();
        expect(errors.removeLast(), contains('安全存储不可用'));
        await expectLater(
          PlatformBridge.openWebPage(
            url: kAnnualReportUrl,
            capabilities: noStorage,
          ),
          rejected,
        );
        await expectLater(report('https://example.invalid/'), rejected);
        await expectLater(report('$kAnnualReportUrl&extra=value'), rejected);
        expect(calls, isEmpty);
        expect(session.reads, 0);
      });

      test('null、空白或类型错误的登录结果不是取消', () async {
        for (final reply in [null, '', '   ', false]) {
          operation = (_) => reply;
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
        messenger.setMockMethodCallHandler(authChannel, host);
        operation = (_) => false;
        await expectLater(report(), rejected);
        expect(calls, ['projectCookies']);
        operation = null;
        await report();
        expect(calls, ['projectCookies', 'projectCookies', 'openWebPage']);
      });

      test('等待探测时换号或锁定，不沿用过期授权打开登录或活动页', () async {
        for (final name in ['loginWeb', 'openWebPage', 'webCookie']) {
          for (final lock in [false, true]) {
            session.kind = 'secure';
            probeReply = (capability) {
              if (name == capability) {
                if (lock) {
                  session.kind = 'apple_keychain_unavailable';
                } else {
                  session.epoch += BigInt.one;
                }
              }
              return {'protocolVersion': 1, 'supported': true};
            };
            if (name == 'loginWeb') {
              await expectLater(auth.loginWeb(), throwsA(isA<Exception>()));
            } else {
              await expectLater(report(), rejected);
            }
          }
        }
        expect(calls, isEmpty);
        expect(session.reads, 0);
      });

      test('活动页探测迟到不能覆盖随后发起的会话投影', () async {
        probeReply = (name) async {
          if (name == 'openWebPage') {
            expect(await WebCookieProjector.sync(capabilities: caps), isTrue);
          }
          return {'protocolVersion': 1, 'supported': true};
        };
        await expectLater(report(), rejected);
        expect(probes, ['openWebPage', 'webCookie']);
        expect(calls, ['projectCookies']);
      });

      test('未登录可清除旧投影，但绝不打开匿名页', () async {
        session.signedIn = false;
        expect(await WebCookieProjector.sync(capabilities: caps), isTrue);
        await expectLater(report(), rejected);
        expect(calls, ['projectCookies']);
        expect(requireLogin, [false]);
      });

      test('读取时锁定不发送投影，投影时锁定不再打开活动页', () async {
        session.lockDuringRead = true;
        await expectLater(report(), rejected);
        expect(calls, isEmpty);
        session
          ..lockDuringRead = false
          ..kind = 'secure';
        operation = (_) {
          session.kind = 'apple_keychain_unavailable';
          return true;
        };
        await expectLater(report(), rejected);
        expect(calls, ['projectCookies']);
      });

      test('投影明确取消不继续打开，空回执也不能当作成功', () async {
        operation = (_) => throw PlatformException(code: 'cancelled');
        await report();
        operation = (_) => null;
        await expectLater(report(), rejected);
        expect(calls, ['projectCookies', 'projectCookies']);
      });

      test('读取和投影途中切号均丢弃旧活动页', () async {
        session.changeDuringRead = true;
        await expectLater(report(), rejected);
        session.changeDuringRead = false;
        operation = (_) {
          session.epoch += BigInt.one;
          return true;
        };
        await expectLater(report(), rejected);
        expect(calls, ['projectCookies']);
      });
    });
  }
}
