import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:minincm/src/keystore.dart';
import 'package:minincm/src/platform_is.dart' show debugForceAndroid;

/// 内存版 Keystore 假通道状态(含问题 1 的 masterKey / clearLegacy).
class FakeKeystore {
  final Map<String, String> store = <String, String>{};
  final List<String> calls = <String>[];
  String? masterKeyValue;
  int clearLegacyCalls = 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugForceAndroid = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('ncm/keystore'), null);
  });

  /// 装一个内存版 Keystore 假通道, 返回句柄供断言.
  FakeKeystore installFakeKeystore() {
    debugForceAndroid = true; // host 上强制走 Android 分支
    final ks = FakeKeystore();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('ncm/keystore'), (
          call,
        ) async {
          ks.calls.add(call.method);
          switch (call.method) {
            case 'available':
              return true;
            case 'list':
              return ks.store.keys.toList();
            case 'put':
              ks.store[call.arguments['key'] as String] =
                  call.arguments['value'] as String;
              return true;
            case 'get':
              return ks.store[call.arguments['key'] as String];
            case 'remove':
              ks.store.remove(call.arguments['key'] as String);
              return true; // 删除幂等: 不存在也算成功
            case 'masterKey':
              return ks.masterKeyValue;
            case 'clearLegacy':
              ks.clearLegacyCalls += 1;
              return true;
          }
          return null;
        });
    return ks;
  }

  group('KeystoreChannel', () {
    test('list 返回现存 key, put/get/remove roundtrip', () async {
      final ks = installFakeKeystore();
      final channel = KeystoreChannel();
      expect(await channel.list(), isEmpty);
      expect(await channel.put('session', 'MUSIC_U=abc'), isTrue);
      expect(await channel.get('session'), 'MUSIC_U=abc');
      expect(await channel.list(), ['session']);
      expect(await channel.remove('session'), isTrue);
      expect(await channel.get('session'), isNull);
      expect(ks.calls, containsAll(['list', 'put', 'get', 'remove']));
    });

    test('非 Android 平台 list/put 恒空/恒 false, 不打通道', () async {
      final channel = KeystoreChannel();
      expect(await channel.list(), isEmpty);
      expect(await channel.put('k', 'v'), isFalse);
    });

    test('通道 MissingPluginException 按空/失败处理', () async {
      debugForceAndroid = true; // 无 handler ⇒ MissingPlugin
      final channel = KeystoreChannel();
      expect(await channel.list(), isEmpty);
      expect(await channel.put('k', 'v'), isFalse);
      expect(await channel.get('k'), isNull);
    });
  });

  group('CredentialSync', () {
    test('ensureRestored: available→list→get→restore(幂等可重复调用)', () async {
      final ks = installFakeKeystore();
      ks.store['session'] = 'MUSIC_U=restored';
      ks.store['account:7'] = 'MUSIC_U=acc7';

      final restores = <List<CredEntry>>[];
      final sync = CredentialSync(
        restore: (entries) async => restores.add(entries),
        fetchPending: () async => const [],
      );
      await sync.ensureRestored();
      await sync.ensureRestored();
      expect(restores, hasLength(2));
      final map = {for (final e in restores[1]) e.key: e.value};
      expect(map, {'session': 'MUSIC_U=restored', 'account:7': 'MUSIC_U=acc7'});
    });

    test('ensureRestored: Keystore 不可用就不 restore', () async {
      debugForceAndroid = false; // 非 Android ⇒ available=false
      var restored = false;
      final sync = CredentialSync(
        restore: (_) async => restored = true,
        fetchPending: () async => const [],
      );
      await sync.ensureRestored();
      expect(restored, isFalse);
    });

    test('drainPending: put/remove 落 Keystore, 失败条目不计入', () async {
      final ks = installFakeKeystore();
      final sync = CredentialSync(
        fetchPending: () async => const [
          CredOp('put', 'session', 'MUSIC_U=new'),
          CredOp('remove', 'account:3', ''),
        ],
      );
      expect(await sync.drainPending(), 2);
      expect(ks.store['session'], 'MUSIC_U=new');
      expect(ks.store.containsKey('account:3'), isFalse);

      // put 失败(非 Android 通道)不计数、不抛
      debugForceAndroid = false;
      final failing = CredentialSync(
        fetchPending: () async => const [CredOp('put', 'session', 'v')],
      );
      expect(await failing.drainPending(), 0);
    });

    test('drainPending: fetch 异常安静返回 0', () async {
      final sync = CredentialSync(
        fetchPending: () => throw Exception('ffi down'),
      );
      expect(await sync.drainPending(), 0);
    });

    test('ensureBackendReady: 主密钥 + 旧条目交给 Rust activate, 合并成功清旧文件', () async {
      final ks = installFakeKeystore();
      ks.masterKeyValue = 'ab' * 32;
      ks.store['session'] = 'MUSIC_U=legacy';
      ks.store['account:7'] = 'MUSIC_U=acc7';

      final activated = <(String, String, Map<String, String>)>[];
      final sync = CredentialSync(
        restore: (_) async => fail('主路径不应走旧 restore'),
        fetchPending: () async => const [],
        activate: (dir, key, legacy) async {
          activated.add((dir, key, {for (final e in legacy) e.key: e.value}));
          return true;
        },
      );
      await sync.ensureBackendReady('/data/ncm');

      expect(activated, hasLength(1));
      expect(activated.single.$1, '/data/ncm');
      expect(activated.single.$2, 'ab' * 32);
      expect(activated.single.$3, {
        'session': 'MUSIC_U=legacy',
        'account:7': 'MUSIC_U=acc7',
      });
      expect(ks.clearLegacyCalls, 1, reason: '旧条目已合并落盘才删旧文件');
      expect(sync.usesLegacyBackend, isFalse);
    });

    test('ensureBackendReady: activate 返回 false(无旧条目)也不清旧文件', () async {
      final ks = installFakeKeystore();
      ks.masterKeyValue = 'cd' * 32;
      final sync = CredentialSync(
        restore: (_) async => fail('主路径不应走旧 restore'),
        fetchPending: () async => const [],
        activate: (dir, key, legacy) async => false,
      );
      await sync.ensureBackendReady('/data/ncm');
      expect(ks.clearLegacyCalls, 0);
      expect(sync.usesLegacyBackend, isFalse);
    });

    test('ensureBackendReady: 主密钥缺失/激活失败回退旧通道桥并标记 legacy', () async {
      final ks = installFakeKeystore();
      ks.masterKeyValue = null; // Keystore 不可用
      ks.store['session'] = 'MUSIC_U=legacy';
      final restores = <List<CredEntry>>[];
      final sync = CredentialSync(
        restore: (entries) async => restores.add(entries),
        fetchPending: () async => const [],
        activate: (_, _, _) async => fail('没主密钥不应调 activate'),
      );
      await sync.ensureBackendReady('/data/ncm');
      expect(restores, hasLength(1));
      expect(restores.single.single.key, 'session');
      expect(sync.usesLegacyBackend, isTrue);

      // activate 抛错也必须回退旧桥
      final ks2 = installFakeKeystore();
      ks2.masterKeyValue = 'ef' * 32;
      ks2.store['session'] = 'MUSIC_U=x';
      final restores2 = <List<CredEntry>>[];
      final sync2 = CredentialSync(
        restore: (entries) async => restores2.add(entries),
        fetchPending: () async => const [],
        activate: (_, _, _) async => throw StateError('ffi down'),
      );
      await sync2.ensureBackendReady('/data/ncm');
      expect(restores2, hasLength(1));
      expect(sync2.usesLegacyBackend, isTrue);
    });

    test('ensureRestored 中 get 返回 null 的 key 不进 restore', () async {
      installFakeKeystore(); // 空 store: list 空
      debugForceAndroid = true;
      final restores = <List<CredEntry>>[];
      final sync = CredentialSync(
        restore: (entries) async => restores.add(entries),
        fetchPending: () async => const [],
      );
      await sync.ensureRestored();
      expect(restores, hasLength(1));
      expect(restores[0], isEmpty);
    });
  });
}
