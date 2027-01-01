import 'package:flutter/services.dart';

import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;

/// Apple 的安全存储由 Rust 单独管理。探针成功不代表 Keychain 可用，
/// 每次登录、切号、投影之前还须核对实际后端：只接受可用系统 Keychain，
/// 或用户显式同意后的 0600 FileStore 回退（见 credential-storage-policy）；
/// 不可用、未同意或其它后端一律拒绝，不得伪装成安全后端。
Future<PlatformResult<void>> checkLoginStorage(
  PlatformCapabilities capabilities,
) async {
  if (!capabilities.isApple) return const PlatformOk<void>(null);
  return capabilities.request<void>(
    PlatformCapability.credentialBackend,
    () async {
      final status = await rust.credentialStatus();
      final secureKeychain =
          status.kind == 'secure' && status.backend == 'apple-keychain';
      final consentedFile =
          status.kind == 'plaintext_consented' && status.backend == 'file';
      if (!secureKeychain && !consentedFile) {
        return const PlatformUnsupported(UnsupportedReason.unavailable);
      }
      return const PlatformOk<void>(null);
    },
  );
}

/// Android Keystore 凭据后端的 Dart 封装(通道层).
///
/// 原生侧见 `ui/android/app/src/main/kotlin/**/KeystoreChannel.kt`:
/// - 问题 1 主路径: `masterKey()` 返回 Keystore 包住的 32 字节主密钥(64 位 hex),
///   Rust 用它同步加解密单文件 `<dataDir>/credentials.android`;
/// - 旧数据: `list()/get()` 仍可读旧 `filesDir/cred/<key>.bin`, `clearLegacy()`
///   在 Rust 合并落盘成功后删除它们;
/// - Rust identity 侧已由 Dart CredentialSync 接线(启动主密钥激活 / 迁移,
///   主路径不再需要 drainPending 异步 hop).
///
/// 平台差异: 非 Android 上 `available()` 恒为 false, `put()` 返回 false,
/// 绝不在非 Android 平台偷偷写明文; 上层据此决定回退方案.
class KeystoreChannel {
  KeystoreChannel({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('ncm/keystore');

  final MethodChannel _channel;

  /// Keystore 是否可用(能取到/能创建密钥就 true).
  /// 非 Android 恒为 false; 通道异常按不可用处理.
  Future<bool> available() async {
    if (!isAndroidPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Keystore 包住的 32 字节主密钥(64 位十六进制); 不可用/异常返回 null.
  Future<String?> masterKey() async {
    if (!isAndroidPlatform) return null;
    try {
      return await _channel.invokeMethod<String>('masterKey');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 删除旧每键凭据文件(filesDir/cred/*.bin); 返回是否成功.
  Future<bool> clearLegacy() async {
    if (!isAndroidPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('clearLegacy') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 写入凭据 [key] -> [value](原生侧加密落盘).
  /// 返回 false 表示平台不支持或原生失败, 不抛异常, 由上层决定回退.
  Future<bool> put(String key, String value) async {
    if (!isAndroidPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('put', {
            'key': key,
            'value': value,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 读取凭据; 不存在/密钥失效(清数据、备份恢复)/通道异常一律返回 null.
  Future<String?> get(String key) async {
    if (!isAndroidPlatform) return null;
    try {
      return await _channel.invokeMethod<String>('get', {'key': key});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 现存凭据 key 列表(lane p1 restore 用); 通道异常按空表处理.
  Future<List<String>> list() async {
    if (!isAndroidPlatform) return const [];
    try {
      final keys = await _channel.invokeMethod<List<Object?>>('list');
      return keys?.cast<String>() ?? const [];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  /// 删除凭据; 返回是否确实删掉了文件. 通道异常按 false 处理.
  Future<bool> remove(String key) async {
    if (!isAndroidPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('remove', {'key': key}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// ---------------- lane p1: Rust 桥接(restore / pending drain) ----------------

/// 启动凭据后端编排(问题 1):
///
/// 主路径(Android Keystore 可用): 取主密钥 + 旧每键条目 → 调
/// `rust.credentialAndroidActivate(dataDir, masterKey, legacy)` 激活 Rust 单文件
/// AES-256-GCM 后端并合并迁移; 返回 true(旧条目已合并)时让 Kotlin 删旧 `.bin`.
/// 之后 Rust 每次 `persist_session`/`save_accounts` 都同步落盘, **不经 Dart**,
/// 没有 drainPending 丢失窗口.
///
/// 降级路径(主密钥拿不到/FFI 不可用): 保留旧 Keystore 通道桥(restore + drain),
/// 由 [usesLegacyBackend] 标记; 主要是升级失败时的兜底.
///
/// rust 调用点做成可注入, 单测不碰 FFI。
class CredentialSync {
  CredentialSync({
    KeystoreChannel? keystore,
    this.restore,
    this.fetchPending,
    this.activate,
  }) : _keystore = keystore ?? KeystoreChannel();

  final KeystoreChannel _keystore;

  /// 测试注入点: 不传则走 rust.credentialRestore / rust.credentialPendingWrites.
  final Future<void> Function(List<CredEntry> entries)? restore;
  final Future<List<CredOp>> Function()? fetchPending;

  /// 测试注入点: 不传则走 rust.credentialAndroidActivate.
  final Future<bool> Function(
    String dataDir,
    String masterKey,
    List<CredEntry> legacy,
  )?
  activate;

  bool _legacyBackend = false;

  /// 当前是否回退到旧 Keystore 通道桥(只有它为 true 时才需要 drainPending).
  bool get usesLegacyBackend => _legacyBackend;

  /// Android 启动序(主路径): masterKey → 读旧 *.bin → Rust activate/迁移 →
  /// 成功后清旧文件. 不可用/失败时回退 [ensureRestored](旧通道桥).
  Future<void> ensureBackendReady(String? dataDir) async {
    if (!isAndroidPlatform) return;
    if (dataDir != null && dataDir.isNotEmpty) {
      try {
        final key = await _keystore.masterKey();
        if (key != null && key.isNotEmpty) {
          final legacy = await _readLegacyEntries();
          final migrated = await _activateImpl(dataDir, key, legacy);
          if (migrated) {
            await _keystore.clearLegacy();
          }
          _legacyBackend = false;
          return;
        }
      } catch (_) {
        // 主路径失败: 走下面的旧桥兜底
      }
    }
    await ensureRestored();
  }

  /// Android 启动序(旧桥兜底): available → list → 逐条 get → restore(幂等).
  /// 任何一步不可用都安静跳过 —— Rust 侧会走既有同意门, 不阻塞启动.
  Future<void> ensureRestored() async {
    _legacyBackend = true;
    if (!await _keystore.available()) return;
    try {
      await _restoreImpl(await _readLegacyEntries());
    } catch (_) {
      // restore 失败 = 当未登录启动, 与"清数据"语义一致
    }
  }

  Future<List<CredEntry>> _readLegacyEntries() async {
    final entries = <CredEntry>[];
    for (final key in await _keystore.list()) {
      final value = await _keystore.get(key);
      if (value != null) entries.add(CredEntry(key, value));
    }
    return entries;
  }

  /// 拉 Rust pending 并落 Keystore(仅旧桥兜底路径); 单条失败丢弃(=该凭据下次重登).
  /// 返回成功落盘的条数(测试/排障用).
  Future<int> drainPending() async {
    List<CredOp> ops;
    try {
      ops = await _fetchImpl();
    } catch (_) {
      return 0;
    }
    var applied = 0;
    for (final op in ops) {
      final ok = op.isRemove
          ? await _keystore.remove(op.key)
          : await _keystore.put(op.key, op.value);
      if (ok) applied++;
    }
    return applied;
  }

  Future<void> _restoreImpl(List<CredEntry> entries) {
    final handler = restore;
    if (handler != null) return handler(entries);
    return rust.credentialRestore(
      entries: entries
          .map((e) => rust.CredentialEntryDto(key: e.key, value: e.value))
          .toList(),
    );
  }

  Future<bool> _activateImpl(
    String dataDir,
    String masterKey,
    List<CredEntry> legacy,
  ) {
    final handler = activate;
    if (handler != null) return handler(dataDir, masterKey, legacy);
    return rust.credentialAndroidActivate(
      dataDir: dataDir,
      masterKey: masterKey,
      legacyEntries: legacy
          .map((e) => rust.CredentialEntryDto(key: e.key, value: e.value))
          .toList(),
    );
  }

  Future<List<CredOp>> _fetchImpl() async {
    final fetch = fetchPending;
    if (fetch != null) return fetch();
    final dtos = await rust.credentialPendingWrites();
    return dtos
        .map((d) => CredOp(d.op, d.key, d.value))
        .toList(growable: false);
  }
}

/// restore 用的键值对(key 形如 "session" / "account:uid").
class CredEntry {
  const CredEntry(this.key, this.value);
  final String key;
  final String value;
}

/// drain 拉到的一条操作: op = "put" | "remove".
class CredOp {
  const CredOp(this.op, this.key, this.value);
  final String op;
  final String key;
  final String value;
  bool get isRemove => op == 'remove';
}

/// 全局单例: bootstrap 与登录链路共用, 注入点留给测试.
final CredentialSync credentialSync = CredentialSync();
