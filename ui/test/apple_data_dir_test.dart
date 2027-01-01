// Apple 沙盒目录 S1 回归:
//
// 1. 首帧读设置(main)与 bootstrap 的 `rust.init` 必须用同一个目录;
// 2. 重启(两次启动)拿到同一稳定目录;
// 3. 原生目录桥拒绝/缺宿主/空或相对路径必须显式失败, 绝不回落桌面默认目录或当前目录;
// 4. 非 Apple(Android 私有目录、桌面 Rust 默认目录)行为不变。
//
// 这些用例注入目录解析器的平台/通道, 不访问真实设备/账号/FFI; 真实重启复用由 R1/R2 验。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/home/startup.dart' show initCoreForStartup;
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

const String _appleDir =
    '/Library/Containers/io.github.xiaquwan1001.minincm.macos/Data/Library/'
    'Application Support/io.github.xiaquwan1001.minincm.macos';
const String _androidDir =
    '/data/user/0/io.github.xiaquwan1001.minincm/files/ncm';
const String _desktopDefault =
    '/home/tester/.local/share/io.github.xiaquwan1001.MiniNCM';

class _FakeApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'apple_data_dir_test 未覆盖 ${invocation.memberName}',
  );

  @override
  Future<String> crateApiDataDirDefault() async => _desktopDefault;
}

rust.InitInfo _info(String dataDir) => rust.InitInfo(
  dataDir: dataDir,
  deviceId: 'test-device-id',
  loggedIn: false,
  vip: false,
  providers: const <rust.ProviderInfo>[],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  RustLib.initMock(api: _FakeApi());

  const playerChannel = MethodChannel('ncm/player');
  const appleChannel = MethodChannel(applePathsChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final playerCalls = <String>[];
  final appleCalls = <String>[];
  String? appleResult;
  Object? appleError;
  var appleMissing = false;

  setUp(() {
    playerCalls.clear();
    appleCalls.clear();
    appleResult = null;
    appleError = null;
    appleMissing = false;
    debugForceAndroid = false;
    messenger.setMockMethodCallHandler(playerChannel, (call) async {
      playerCalls.add(call.method);
      if (call.method == 'dataDir') return _androidDir;
      return null;
    });
    messenger.setMockMethodCallHandler(appleChannel, (call) async {
      appleCalls.add(call.method);
      if (appleMissing) {
        throw MissingPluginException(
          'No implementation found for $appleChannel',
        );
      }
      if (appleError != null) throw appleError!;
      return appleResult;
    });
  });

  tearDown(() {
    debugForceAndroid = false;
    messenger.setMockMethodCallHandler(playerChannel, null);
    messenger.setMockMethodCallHandler(appleChannel, null);
  });

  Playback applePlayback() =>
      Playback(isApplePlatform: () => true, applePathsChannel: appleChannel);

  Future<String> unavailableDesktopDefault() async =>
      throw StateError('Apple 不得回落桌面默认目录或当前目录');

  test('Apple: 首帧设置目录与 rust.init 目录一致(同一个 Application Support 根)', () async {
    appleResult = _appleDir;
    final playback = applePlayback();

    final firstFrame = await resolveFirstFrameSettingsDir(
      playback,
      desktopDefault: unavailableDesktopDefault,
    );

    late String? credentialDir;
    late String? initDir;
    final info = await initCoreForStartup(
      playback: playback,
      ensureCredentialBackend: (dir) async => credentialDir = dir,
      rustInit: ({String? dataDir}) async {
        initDir = dataDir;
        return _info(dataDir ?? '');
      },
    );

    expect(firstFrame, _appleDir);
    expect(initDir, firstFrame, reason: '首帧与初始化必须用同一 Apple 目录');
    expect(credentialDir, firstFrame);
    expect(info.dataDir, firstFrame);
    expect(appleCalls, ['dataDir', 'dataDir']);
    expect(playerCalls, isEmpty, reason: 'Apple 不走 Android ncm/player 通道');
  });

  test('Apple: 重启(两次启动)复用同一目录, 每次重新走原生桥', () async {
    appleResult = _appleDir;
    final resolved = <String?>[];

    for (var run = 0; run < 2; run++) {
      final playback = applePlayback();
      final firstFrame = await resolveFirstFrameSettingsDir(
        playback,
        desktopDefault: unavailableDesktopDefault,
      );
      late String? initDir;
      await initCoreForStartup(
        playback: playback,
        ensureCredentialBackend: (_) async {},
        rustInit: ({String? dataDir}) async {
          initDir = dataDir;
          return _info(dataDir ?? '');
        },
      );
      expect(initDir, firstFrame);
      resolved.add(firstFrame);
    }

    expect(resolved, [_appleDir, _appleDir]);
    expect(appleCalls.where((m) => m == 'dataDir').length, 4);
  });

  test('Apple: 原生拒绝目录时明确失败, 不回落默认目录', () async {
    appleError = PlatformException(
      code: 'data_dir_unavailable',
      message: 'Application Support 目录不可用',
    );
    final playback = applePlayback();

    await expectLater(
      resolveFirstFrameSettingsDir(
        playback,
        desktopDefault: unavailableDesktopDefault,
      ),
      throwsA(
        isA<DataDirUnavailable>().having(
          (e) => e.code,
          'code',
          'data_dir_unavailable',
        ),
      ),
    );

    var rustInitCalls = 0;
    await expectLater(
      initCoreForStartup(
        playback: playback,
        ensureCredentialBackend: (_) async {},
        rustInit: ({String? dataDir}) async {
          rustInitCalls += 1;
          return _info(dataDir ?? '');
        },
      ),
      throwsA(isA<DataDirUnavailable>()),
    );
    expect(rustInitCalls, 0, reason: '目录不可用时不得调用 rust.init');
    expect(appleCalls, ['dataDir', 'dataDir']);
  });

  test('Apple: 缺宿主通道(MissingPluginException)明确失败', () async {
    appleMissing = true;
    final playback = applePlayback();

    await expectLater(
      resolveFirstFrameSettingsDir(
        playback,
        desktopDefault: unavailableDesktopDefault,
      ),
      throwsA(
        isA<DataDirUnavailable>().having((e) => e.code, 'code', 'missing_host'),
      ),
    );
    await expectLater(
      initCoreForStartup(
        playback: playback,
        ensureCredentialBackend: (_) async {},
        rustInit: ({String? dataDir}) async => _info(dataDir ?? ''),
      ),
      throwsA(isA<DataDirUnavailable>()),
    );
  });

  test('Apple: 空/空白/相对路径均视为目录不可用(不写当前目录)', () async {
    final playback = applePlayback();

    for (final bad in <String?>[null, '', '   ', 'ncm-data', './ncm']) {
      appleResult = bad;
      await expectLater(
        resolveFirstFrameSettingsDir(
          playback,
          desktopDefault: unavailableDesktopDefault,
        ),
        throwsA(isA<DataDirUnavailable>()),
        reason: '目录值 $bad 不应被接受',
      );
    }
    expect(playerCalls, isEmpty);
  });

  test('Android: 仍用 ncm/player 私有目录, 不碰 Apple 目录桥', () async {
    debugForceAndroid = true;
    appleMissing = true; // Apple 桥若被误调会直接抛错
    final playback = Playback();

    final firstFrame = await resolveFirstFrameSettingsDir(
      playback,
      desktopDefault: unavailableDesktopDefault,
    );

    final order = <String>[];
    late String? initDir;
    await initCoreForStartup(
      playback: playback,
      ensureCredentialBackend: (dir) async => order.add('cred:$dir'),
      rustInit: ({String? dataDir}) async {
        order.add('init:$dataDir');
        initDir = dataDir;
        return _info(dataDir ?? '');
      },
    );

    expect(firstFrame, _androidDir);
    expect(initDir, firstFrame);
    expect(order, ['cred:$_androidDir', 'init:$_androidDir']);
    expect(playerCalls, ['dataDir', 'dataDir']);
    expect(appleCalls, isEmpty);
  });

  test('桌面: 首帧回落 rust.dataDirDefault, init 仍传 null(行为不变)', () async {
    // 在 macOS runner 上也必须模拟非 Apple 桌面。
    final playback = Playback(isApplePlatform: () => false);

    final firstFrame = await resolveFirstFrameSettingsDir(playback);
    late String? credentialDir;
    String? initDir = 'sentinel';
    await initCoreForStartup(
      playback: playback,
      ensureCredentialBackend: (dir) async => credentialDir = dir,
      rustInit: ({String? dataDir}) async {
        initDir = dataDir;
        return _info('');
      },
    );

    expect(firstFrame, _desktopDefault);
    expect(credentialDir, isNull);
    expect(initDir, isNull, reason: '桌面保持由 Rust 默认目录解析');
    expect(playerCalls, isEmpty);
    expect(appleCalls, isEmpty);
  });
}
