//! 凭据存储: 抽象后端 + 策略门(2026-11-11, 基于 docs/archive/credential-storage-options.md §3 的地基).
//!
//! 目标: 登录凭据(MUSIC_U 等登录键)不再进明文 JSON; 设备指纹 cookie 仍留在
//! identity.json(指纹不是凭据, 且按风控纪律必须持久化).
//!
//! 分阶段(本 lane 只做地基 + P0):
//! - P0 Windows: DPAPI([DpapiStore], 绑定 Windows 账户, 近零依赖)
//! - P1 Android Keystore / P2 Linux secret-service: 只需实现 [CredentialStore]
//!   trait + 在 [open_backend] 里按 target_os 分派, 不用动 identity.rs/FFI.
//! - 所有平台统一同意门(见 .pi/plans/credential-storage-policy.md): 系统后端
//!   (DPAPI / Keystore / secret-service / Apple Keychain)不可用、被拒绝或锁定时,
//!   上报可见状态并默认拒绝写入登录凭据; 只有用户明确同意
//!   (credential_policy.json 的 plaintextConsent=true)才允许退回 0600 明文
//!   ([FileStore], 状态 PlaintextConsented). Apple 不再单独加码为"一律禁止回退"。
//!
//! 与调研报告 §3 草案的差异(有意微调):
//! - 保留草案的 [CredentialError], 额外给 into_io(): IdentityStore 现有方法签名
//!   全是 io::Result, 需要无损转换.
//! - FileStore 的 available() 落实为"读同意标记": "每次写前检查同意"是门禁不是约定.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;

/// 凭据的逻辑键. Account 按 uid 隔离, 换账号不互相覆盖.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CredentialKey {
    /// 当前会话的登录凭据(登录键 cookie 串)
    Session,
    /// 账号簿里记住的某账号凭据
    Account(u64),
}

impl CredentialKey {
    /// 落盘/内存索引用的稳定字符串形式
    pub fn id(&self) -> String {
        match self {
            CredentialKey::Session => "session".to_string(),
            CredentialKey::Account(uid) => format!("account:{uid}"),
        }
    }
}

/// 凭据后端错误.
/// - Unavailable: 后端本身不可用(无 DPAPI/无 keyring/解不开密文如换机器), 语义=当未登录
/// - AccessDenied: 后端在, 但策略不允许访问(如明文未获同意、缺少系统授权)
/// - Backend: 后端内部 IO/加解密失败
#[derive(Debug, Clone)]
pub enum CredentialError {
    Unavailable(String),
    AccessDenied(String),
    Backend(String),
}

impl CredentialError {
    pub fn message(&self) -> &str {
        match self {
            CredentialError::Unavailable(s)
            | CredentialError::AccessDenied(s)
            | CredentialError::Backend(s) => s,
        }
    }

    /// IdentityStore 的现有方法签名都是 io::Result, 提供无损转换.
    pub fn into_io(self) -> io::Error {
        io::Error::other(self.message().to_string())
    }
}

impl std::fmt::Display for CredentialError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let kind = match self {
            CredentialError::Unavailable(_) => "unavailable",
            CredentialError::AccessDenied(_) => "access-denied",
            CredentialError::Backend(_) => "backend",
        };
        write!(f, "{kind}: {}", self.message())
    }
}

/// 钥匙串抽象. P1(Android Keystore)/P2(Linux secret-service) 各实现一份即可接入.
pub trait CredentialStore: Send + Sync {
    fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError>;
    /// None = 没存过; 解不开(换机器/换账户)应返回 Err(Unavailable), 不要 panic
    fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError>;
    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError>;
    /// 后端是否可用; 由启动逻辑据此决定降级策略, store 不自行降级
    fn available(&self) -> Result<(), CredentialError>;
}

/// 后端名(写进策略文件, 便于以后换后端时识别旧数据是谁写的)
pub const BACKEND_FILE: &str = "file";
pub const BACKEND_DPAPI: &str = "dpapi";
/// Android Keystore 经 Dart 通道桥接(旧 credential_channel::ChannelStore, 降级路径)
pub const BACKEND_KEYSTORE: &str = "android-keystore";
/// Android 主密钥 + Rust 单文件加密后端(credential_android::AndroidFileStore)
pub const BACKEND_KEYSTORE_FILE: &str = "android-keystore-file";
pub const BACKEND_SECRET_SERVICE: &str = "secret-service";
/// Apple Security.framework Keychain backend.
pub const BACKEND_APPLE_KEYCHAIN: &str = "apple-keychain";

// ---------------- 策略文件(同意标记 + 迁移标记) ----------------

/// `<dataDir>/credential_policy.json` —— 不进 identity.json, 便于以后换后端.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CredentialPolicy {
    /// 用户是否明确同意"无钥匙串时退回 0600 明文". 默认 false = 未同意.
    #[serde(default)]
    pub plaintext_consent: bool,
    /// 当前/上次使用的后端: file | dpapi | (未来) keystore | secret-service
    #[serde(default)]
    pub backend: String,
    /// 旧明文 → CredentialStore 的一次性迁移是否已完成
    #[serde(default)]
    pub migrated: bool,
    /// 用户明确注销但 Keychain 删除失败时的持久化 tombstone。它阻止下次启动
    /// 从仍残留的安全后端自动恢复登录，直到一次新的登录成功清除它。
    #[serde(default)]
    pub session_logout_pending: bool,
}

pub const POLICY_FILE: &str = "credential_policy.json";

impl CredentialPolicy {
    pub fn path(dir: &Path) -> PathBuf {
        dir.join(POLICY_FILE)
    }

    pub fn load(dir: &Path) -> Self {
        match fs::read(Self::path(dir)) {
            Ok(bytes) => serde_json::from_slice(&bytes).unwrap_or_default(),
            Err(_) => Self::default(),
        }
    }

    pub fn save(&self, dir: &Path) -> io::Result<()> {
        let data = serde_json::to_vec_pretty(self)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        crate::fsutil::write_atomic_private(dir, POLICY_FILE, &data)
    }
}

// ---------------- FileStore: 0600 明文(需同意) ----------------

pub const CREDS_FILE: &str = "credentials.json";

/// 0600 明文后端. **只有**用户明确同意(策略标记)后才允许写; 每次写前重读标记.
pub struct FileStore {
    dir: PathBuf,
}

impl FileStore {
    pub fn new(dir: &Path) -> Self {
        Self {
            dir: dir.to_path_buf(),
        }
    }

    fn path(&self) -> PathBuf {
        self.dir.join(CREDS_FILE)
    }

    /// BTreeMap: 落盘内容稳定可 diff, 也避免 HashMap 迭代序噪声.
    fn load_map(&self) -> io::Result<BTreeMap<String, String>> {
        match fs::read(self.path()) {
            Ok(bytes) => serde_json::from_slice(&bytes)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(BTreeMap::new()),
            Err(e) => Err(e),
        }
    }

    fn save_map(&self, map: &BTreeMap<String, String>) -> Result<(), CredentialError> {
        let data =
            serde_json::to_vec_pretty(map).map_err(|e| CredentialError::Backend(e.to_string()))?;
        crate::fsutil::write_atomic_private(&self.dir, CREDS_FILE, &data)
            .map_err(|e| CredentialError::Backend(e.to_string()))
    }

    /// 同意门: 未同意 = AccessDenied, 上层走旧明文兼容路径并上报.
    fn consent(&self) -> Result<(), CredentialError> {
        if CredentialPolicy::load(&self.dir).plaintext_consent {
            Ok(())
        } else {
            Err(CredentialError::AccessDenied(
                "0600 明文回退未获用户同意(credential_policy.json:plaintextConsent)".into(),
            ))
        }
    }
}

impl CredentialStore for FileStore {
    fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
        self.consent()?;
        let mut map = self
            .load_map()
            .map_err(|e| CredentialError::Backend(e.to_string()))?;
        map.insert(key.id(), secret.to_string());
        self.save_map(&map)
    }

    fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
        self.consent()?;
        let map = self
            .load_map()
            .map_err(|e| CredentialError::Backend(e.to_string()))?;
        Ok(map.get(&key.id()).cloned())
    }

    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
        self.consent()?;
        let mut map = self
            .load_map()
            .map_err(|e| CredentialError::Backend(e.to_string()))?;
        map.remove(&key.id());
        self.save_map(&map)
    }

    fn available(&self) -> Result<(), CredentialError> {
        self.consent()
    }
}

// ---------------- 启动时的后端选择与状态上报 ----------------

/// 启动时给上层(Dart 提示用)的状态, 不阻塞启动.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CredentialStatus {
    /// 安全后端就绪, 凭据不入明文
    Secure {
        backend: &'static str,
        migrated: bool,
    },
    /// 无法打开/被拒绝/锁定的 Apple Keychain。默认拒绝写入登录凭据且绝不静默落
    /// 明文; 用户显式同意 plaintextConsent 后可退回 0600 [FileStore]。
    AppleKeychainUnavailable { reason: String },
    /// 用户已同意, 0600 明文后端在用
    PlaintextConsented { migrated: bool },
    /// 无安全后端且未同意: 旧明文原样保留 / 新凭据走旧明文兼容路径, 可上报提示
    PlaintextFallback { reason: String },
}

impl CredentialStatus {
    pub fn backend_name(&self) -> &str {
        match self {
            CredentialStatus::Secure { backend, .. } => backend,
            CredentialStatus::AppleKeychainUnavailable { .. } => BACKEND_APPLE_KEYCHAIN,
            CredentialStatus::PlaintextConsented { .. } => BACKEND_FILE,
            CredentialStatus::PlaintextFallback { .. } => "none",
        }
    }

    pub fn migrated(&self) -> bool {
        match self {
            CredentialStatus::Secure { migrated, .. }
            | CredentialStatus::PlaintextConsented { migrated } => *migrated,
            CredentialStatus::AppleKeychainUnavailable { .. }
            | CredentialStatus::PlaintextFallback { .. } => false,
        }
    }

    /// 凭据是否处于"写失败/被拒时不得退回 identity.json 明文兼容路径"的
    /// fail-closed 口径:
    /// - Apple Keychain 可用([BACKEND_APPLE_KEYCHAIN])或被拒绝/锁定/不可用
    ///   (`AppleKeychainUnavailable`): 上抛错误并脱敏, 绝不静默落明文;
    /// - 用户显式同意的 0600 FileStore(`PlaintextConsented`)与其它无后端旧兼容态
    ///   (`PlaintextFallback`)不算: 同意门自身在每次写前重检 `plaintextConsent`,
    ///   撤回后 FileStore 拒绝写入(见 account.rs 的同意门拒绝分支)。
    ///
    /// Apple 不再享有"一律 true"的额外加码; 后端名检查也让注入测试在 Linux 上
    /// 验证同一口径。
    pub fn requires_secure_backend(&self) -> bool {
        match self {
            CredentialStatus::AppleKeychainUnavailable { .. } => true,
            CredentialStatus::Secure { backend, .. } => *backend == BACKEND_APPLE_KEYCHAIN,
            CredentialStatus::PlaintextConsented { .. }
            | CredentialStatus::PlaintextFallback { .. } => false,
        }
    }

    pub fn note(&self) -> String {
        match self {
            CredentialStatus::Secure { backend, .. } => format!("凭据由 {backend} 保护"),
            CredentialStatus::AppleKeychainUnavailable { reason } => {
                format!("Apple Keychain 不可用，未同意 0600 明文回退前不写入登录凭据: {reason}")
            }
            CredentialStatus::PlaintextConsented { .. } => {
                "凭据以 0600 明文存放(用户已同意)".to_string()
            }
            CredentialStatus::PlaintextFallback { reason } => format!("凭据仍为明文: {reason}"),
        }
    }
}

/// 启动时选后端:
/// - Windows: DPAPI 可用即用(P0); 不可用再走同意门.
/// - 其它平台: 本 lane 没有钥匙串后端(P1 Android / P2 Linux 由后续 lane 接入),
///   走同意门 —— 同意了给 FileStore, 没同意给 None(identity.rs 走旧明文兼容路径).
pub fn open_backend(dir: &Path) -> (Option<Arc<dyn CredentialStore>>, CredentialStatus) {
    // 隔离数据目录不足以隔离进程共享的 Keychain。Debug 启动探针以及
    // ncm_ffi 的 dev-dependency（包括 release 单测）均在探测之前拦住。
    #[cfg(any(
        all(debug_assertions, any(target_vendor = "apple", test)),
        all(target_vendor = "apple", feature = "apple-test-probe")
    ))]
    if dir
        .file_name()
        .is_some_and(|name| name == "apple-smoke-probe")
    {
        return (
            None,
            CredentialStatus::AppleKeychainUnavailable {
                reason: "isolated startup probe".into(),
            },
        );
    }
    #[cfg(windows)]
    {
        let dpapi = DpapiStore::new(dir);
        match dpapi.available() {
            Ok(()) => {
                let policy = CredentialPolicy::load(dir);
                return (
                    Some(Arc::new(dpapi)),
                    CredentialStatus::Secure {
                        backend: BACKEND_DPAPI,
                        migrated: policy.migrated,
                    },
                );
            }
            Err(e) => {
                // DPAPI 不可用: 继续走同意门, 失败原因并进 fallback 提示
                let policy = CredentialPolicy::load(dir);
                if policy.plaintext_consent {
                    return (
                        Some(Arc::new(FileStore::new(dir))),
                        CredentialStatus::PlaintextConsented {
                            migrated: policy.migrated,
                        },
                    );
                }
                return (
                    None,
                    CredentialStatus::PlaintextFallback {
                        reason: format!("DPAPI 不可用({e})且未同意明文回退"),
                    },
                );
            }
        }
    }
    #[cfg(target_os = "android")]
    {
        // 问题 1 根治: Dart 启动时把 Keystore 包住的主密钥(与旧每键条目)交给
        // credential_android::activate, Rust 同步写单文件密文, 不经 Dart 异步 hop.
        if let Some(store) = super::credential_android::activated_backend() {
            let policy = CredentialPolicy::load(dir);
            return (
                Some(store),
                CredentialStatus::Secure {
                    backend: BACKEND_KEYSTORE_FILE,
                    migrated: policy.migrated,
                },
            );
        }
        // 降级路径: 主密钥不可用时仍可用旧的 Keystore 通道桥(credential_restore).
        // 未激活(Keystore 不可用/通道缺) → 与其它平台一样走同意门,
        // 绝不新增明文落盘路径.
        if let Some(store) = super::credential_channel::channel_backend() {
            let policy = CredentialPolicy::load(dir);
            return (
                Some(store),
                CredentialStatus::Secure {
                    backend: BACKEND_KEYSTORE,
                    migrated: policy.migrated,
                },
            );
        }
    }
    #[cfg(target_vendor = "apple")]
    {
        // service 单测（含 release）不探测系统钥匙串。需要凭据时由用例注入假后端。
        if cfg!(test) {
            return unavailable_or_consent(dir, "isolated service test".into());
        }
        let store = super::credential_apple::AppleKeychainStore::new();
        match store.available() {
            Ok(()) => {
                let policy = CredentialPolicy::load(dir);
                return (
                    Some(Arc::new(store)),
                    CredentialStatus::Secure {
                        backend: BACKEND_APPLE_KEYCHAIN,
                        migrated: policy.migrated,
                    },
                );
            }
            // 不可用/被拒绝/锁定 → 与其它平台一致的同意门(见 unavailable_or_consent).
            Err(e) => return unavailable_or_consent(dir, e.to_string()),
        }
    }
    #[cfg(not(target_vendor = "apple"))]
    {
        // P2 Linux: secret-service(keyring crate) 可用即用; 不可用走同意门.
        // Android 先尝试 Keystore bridges above. Windows 返回于上面的 DPAPI 分支.
        #[cfg(target_os = "linux")]
        {
            let store = crate::credential_keyring::SecretServiceStore::new();
            if store.available().is_ok() {
                let policy = CredentialPolicy::load(dir);
                return (
                    Some(Arc::new(store)),
                    CredentialStatus::Secure {
                        backend: BACKEND_SECRET_SERVICE,
                        migrated: policy.migrated,
                    },
                );
            }
        }
        let policy = CredentialPolicy::load(dir);
        if policy.plaintext_consent {
            (
                Some(Arc::new(FileStore::new(dir))),
                CredentialStatus::PlaintextConsented {
                    migrated: policy.migrated,
                },
            )
        } else {
            (
                None,
                CredentialStatus::PlaintextFallback {
                    reason: "无系统钥匙串后端(不可用)且用户未同意 0600 明文回退".into(),
                },
            )
        }
    }
}

/// Apple Keychain 不可用/被拒绝/锁定后的统一同意门(与其它平台一致):
/// - `credential_policy.json:plaintext_consent=true` → 0600 [FileStore] +
///   `PlaintextConsented`(用户在设置里显式同意后的回退路径);
/// - 未同意 → 无后端 + 可见状态, 默认拒绝写入登录凭据, 绝不静默落明文。
///
/// 状态可上报; 用户随后同意会经 `IdentityStore::set_plaintext_consent` 重建后端。
#[cfg(any(target_vendor = "apple", test))]
fn unavailable_or_consent(
    dir: &Path,
    reason: String,
) -> (Option<Arc<dyn CredentialStore>>, CredentialStatus) {
    let policy = CredentialPolicy::load(dir);
    if policy.plaintext_consent {
        (
            Some(Arc::new(FileStore::new(dir))),
            CredentialStatus::PlaintextConsented {
                migrated: policy.migrated,
            },
        )
    } else {
        (None, CredentialStatus::AppleKeychainUnavailable { reason })
    }
}

// 仅 hosted RunnerTests 显式选择的 Debug 构建可调用系统后端。普通单测只用下方假后端。
// 自检不走 open_backend、Core 或任何明文回退路径。
#[cfg(any(
    test,
    all(
        minincm_apple_keychain_tests,
        debug_assertions,
        any(target_os = "macos", all(target_os = "ios", target_abi = "sim"))
    )
))]
pub mod apple_keychain_test {
    use super::{CredentialError, CredentialKey::Session, CredentialStore};

    // Hosted test ABI only (tools/apple-native.sh). Tens identify the step;
    // +1 is access denied, +2 is an unexpected value. Never expose OSStatus,
    // backend messages, service names or item contents to the test host.
    #[derive(Clone, Copy)]
    #[repr(i32)]
    enum Step {
        Probe = 10,
        Preflight = 20,
        Write = 30,
        Read = 40,
        Reopen = 50,
        Delete = 60,
        Verify = 70,
    }

    impl Step {
        fn failure(self, error: CredentialError) -> i32 {
            self as i32 + i32::from(matches!(error, CredentialError::AccessDenied(_)))
        }

        fn expect(self, store: &impl CredentialStore, expected: Option<&str>) -> Result<(), i32> {
            let actual = store.get(Session).map_err(|e| self.failure(e))?;
            if actual.as_deref() != expected {
                return Err(self as i32 + 2);
            }
            Ok(())
        }
    }

    const SENTINEL: &str = "minincm-synthetic-keychain-check";

    pub(in crate::identity) fn service_name(nonce: u128) -> String {
        format!("test.minincm.keychain.{nonce:032x}")
    }

    /// The only public operation. Never accept a service, key or value from FFI.
    #[cfg(not(test))]
    pub fn run() -> i32 {
        use crate::identity::credential_apple::AppleKeychainStore;
        use security_framework::random::SecRandom;

        let mut bytes = [0; 16];
        if SecRandom::default().copy_bytes(&mut bytes).is_err() {
            return 2; // No namespace allocated; no Keychain call attempted.
        }
        let nonce = u128::from_be_bytes(bytes);
        match check(|| AppleKeychainStore::for_runner(nonce)) {
            Ok(()) => 0,
            Err(status) => status,
        }
    }

    // Arm before put: a backend can fail after it has written the item. Also
    // retry a failed or ineffective delete, but never turn that into a pass.
    struct Cleanup<'a, S: CredentialStore> {
        open: &'a dyn Fn() -> S,
        armed: bool,
    }

    impl<S: CredentialStore> Drop for Cleanup<'_, S> {
        fn drop(&mut self) {
            if self.armed {
                let _ = (self.open)().remove(Session);
            }
        }
    }

    fn check<S: CredentialStore>(open: impl Fn() -> S) -> Result<(), i32> {
        let store = open();
        // Never overwrite or delete an existing item, even on a nonce collision.
        store.available().map_err(|e| Step::Probe.failure(e))?;
        Step::Preflight.expect(&store, None)?;
        let mut cleanup = Cleanup {
            open: &open,
            armed: true,
        };
        store
            .put(Session, SENTINEL)
            .map_err(|e| Step::Write.failure(e))?;
        Step::Read.expect(&store, Some(SENTINEL))?;
        drop(store);
        let reopened = open();
        Step::Reopen.expect(&reopened, Some(SENTINEL))?;
        reopened
            .remove(Session)
            .map_err(|e| Step::Delete.failure(e))?;
        Step::Verify.expect(&reopened, None)?;
        cleanup.armed = false;
        Ok(())
    }

    #[cfg(test)]
    mod tests {
        use super::*;
        use crate::credential_store::{CredentialError, CredentialKey};
        use crate::lock_ignore_poison as lock;
        use std::sync::Mutex;

        #[derive(Clone, Copy, Debug, PartialEq, Eq)]
        enum Fault {
            None,
            Locked,
            Denied,
            PartialWrite,
            CorruptRead,
            Reopen,
            Delete,
            IneffectiveDelete,
            CleanupDenied,
            Verify,
        }

        #[derive(Default)]
        struct State {
            value: Option<String>,
            opens: usize,
            reads: Vec<usize>,
            writes: usize,
            removes: usize,
        }

        struct Fake<'a> {
            state: &'a Mutex<State>,
            handle: usize,
            fault: Fault,
        }

        impl CredentialStore for Fake<'_> {
            fn available(&self) -> Result<(), CredentialError> {
                if self.fault == Fault::Locked {
                    return Err(CredentialError::Unavailable("locked".into()));
                }
                Ok(())
            }

            fn put(&self, key: CredentialKey, value: &str) -> Result<(), CredentialError> {
                assert_eq!(key, Session);
                assert_eq!(value, SENTINEL);
                let mut state = lock(self.state);
                state.writes += 1;
                state.value = Some(value.into());
                if self.fault == Fault::PartialWrite {
                    return Err(CredentialError::Backend("partial write".into()));
                }
                Ok(())
            }

            fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
                assert_eq!(key, Session);
                let mut state = lock(self.state);
                state.reads.push(self.handle);
                match self.fault {
                    Fault::Denied => Err(CredentialError::AccessDenied("denied".into())),
                    Fault::CorruptRead if state.writes > 0 => Ok(Some("wrong".into())),
                    Fault::Reopen if self.handle == 2 => Ok(None),
                    Fault::Verify if state.removes > 0 => {
                        Err(CredentialError::Unavailable("locked".into()))
                    }
                    _ => Ok(state.value.clone()),
                }
            }

            fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
                assert_eq!(key, Session);
                let mut state = lock(self.state);
                state.removes += 1;
                if self.fault == Fault::CleanupDenied {
                    return Err(CredentialError::AccessDenied("denied".into()));
                }
                if state.removes == 1 {
                    match self.fault {
                        Fault::Delete => {
                            return Err(CredentialError::AccessDenied("denied".into()))
                        }
                        Fault::IneffectiveDelete => return Ok(()),
                        _ => {}
                    }
                }
                state.value = None;
                Ok(())
            }
        }

        fn exercise(fault: Fault, value: Option<String>) -> (Result<(), i32>, State) {
            let state = Mutex::new(State {
                value,
                ..State::default()
            });
            let passed = check(|| {
                let mut s = lock(&state);
                s.opens += 1;
                Fake {
                    state: &state,
                    handle: s.opens,
                    fault,
                }
            });
            (passed, state.into_inner().unwrap())
        }

        #[test]
        fn isolated_names_and_fresh_handle_roundtrip() {
            assert_ne!(service_name(1), "io.github.xiaquwan1001.minincm");
            assert_ne!(service_name(1), service_name(2));
            let (passed, state) = exercise(Fault::None, None);
            assert_eq!(passed, Ok(()));
            assert_eq!(state.reads, [1, 1, 2, 2]);
            assert_eq!((state.writes, state.removes), (1, 1));
            assert!(state.value.is_none());
        }

        #[test]
        fn unavailable_denied_or_occupied_never_mutates() {
            for (fault, status) in [(Fault::Locked, 10), (Fault::Denied, 21)] {
                let (passed, state) = exercise(fault, None);
                assert_eq!(passed, Err(status));
                assert_eq!((state.writes, state.removes), (0, 0));
            }
            let (passed, state) = exercise(Fault::None, Some("occupied".into()));
            assert_eq!(passed, Err(22));
            assert_eq!((state.writes, state.removes), (0, 0));
            assert_eq!(state.value.as_deref(), Some("occupied"));
        }

        #[test]
        fn cleanup_denied_twice_is_not_a_pass() {
            let (passed, state) = exercise(Fault::CleanupDenied, None);
            assert_eq!(passed, Err(61));
            assert_eq!(state.removes, 2);
            assert!(state.value.is_some());
        }

        #[test]
        fn every_post_write_failure_cleans_up_but_still_fails() {
            for (fault, status) in [
                (Fault::PartialWrite, 30),
                (Fault::CorruptRead, 42),
                (Fault::Reopen, 52),
                (Fault::Delete, 61),
                (Fault::IneffectiveDelete, 72),
                (Fault::Verify, 70),
            ] {
                let (passed, state) = exercise(fault, None);
                assert_eq!(passed, Err(status), "{fault:?}");
                assert_eq!(state.writes, 1);
                assert!(state.removes > 0 && state.value.is_none(), "{fault:?}");
            }
        }
    }
}

// ---------------- P0: Windows DPAPI 后端 ----------------

/// DPAPI 后端(CryptProtectData, 绑定当前 Windows 账户).
///
/// 落盘格式(单文件 `<dataDir>/credentials.dpapi`, 二进制, 不用 base64 免依赖):
/// magic "NCMCRED1\\n" | u32 count LE | (u32 key_len LE | key | u32 blob_len LE | dpapi blob)*
///
/// 解密失败(换 Windows 账户/换机器) = Unavailable, 当未登录处理, 不 panic.
#[cfg(windows)]
pub mod dpapi {
    use super::{CredentialError, CredentialKey, CredentialStore, BACKEND_DPAPI};
    use std::fs;
    use std::io;
    use std::path::{Path, PathBuf};

    pub const CREDS_FILE: &str = "credentials.dpapi";
    const MAGIC: &[u8] = b"NCMCRED1\\n";

    pub struct DpapiStore {
        dir: PathBuf,
    }

    impl DpapiStore {
        pub fn new(dir: &Path) -> Self {
            Self {
                dir: dir.to_path_buf(),
            }
        }

        fn path(&self) -> PathBuf {
            self.dir.join(CREDS_FILE)
        }

        fn read_entries(&self) -> io::Result<Vec<(String, Vec<u8>)>> {
            let raw = match fs::read(self.path()) {
                Ok(b) => b,
                Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
                Err(e) => return Err(e),
            };
            if raw.len() < MAGIC.len() || &raw[..MAGIC.len()] != MAGIC {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "bad dpapi magic",
                ));
            }
            // 用结构体而不是两个互相捕获的闭包: 闭包版在 Windows 上 borrow 冲突(E0499,
            // 2026-11-12 首次真正在 windows-latest 编译时暴露)。
            struct Reader<'a> {
                raw: &'a [u8],
                cur: usize,
            }
            impl<'a> Reader<'a> {
                fn take(&mut self, n: usize) -> Option<&'a [u8]> {
                    if self.cur + n > self.raw.len() {
                        return None;
                    }
                    let out = &self.raw[self.cur..self.cur + n];
                    self.cur += n;
                    Some(out)
                }
                fn u32le(&mut self) -> Option<usize> {
                    let b = self.take(4)?;
                    Some(u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize)
                }
            }
            let mut rd = Reader {
                raw: &raw,
                cur: MAGIC.len(),
            };
            let truncated = || io::Error::new(io::ErrorKind::InvalidData, "truncated");
            let count = rd.u32le().ok_or_else(truncated)?;
            let mut out = Vec::with_capacity(count);
            for _ in 0..count {
                let klen = rd.u32le().ok_or_else(truncated)?;
                let key = String::from_utf8(rd.take(klen).ok_or_else(truncated)?.to_vec())
                    .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "bad key"))?;
                let blen = rd.u32le().ok_or_else(truncated)?;
                let blob = rd.take(blen).ok_or_else(truncated)?.to_vec();
                out.push((key, blob));
            }
            Ok(out)
        }

        fn write_entries(&self, entries: &[(String, Vec<u8>)]) -> Result<(), CredentialError> {
            let mut out = MAGIC.to_vec();
            out.extend_from_slice(&(entries.len() as u32).to_le_bytes());
            for (key, blob) in entries {
                out.extend_from_slice(&(key.len() as u32).to_le_bytes());
                out.extend_from_slice(key.as_bytes());
                out.extend_from_slice(&(blob.len() as u32).to_le_bytes());
                out.extend_from_slice(blob);
            }
            crate::fsutil::write_atomic(&self.dir, CREDS_FILE, &out)
                .map_err(|e| CredentialError::Backend(e.to_string()))
        }

        fn upsert(&self, key: &str, blob: Vec<u8>) -> Result<(), CredentialError> {
            let mut entries = self
                .read_entries()
                .map_err(|e| CredentialError::Backend(e.to_string()))?;
            match entries.iter_mut().find(|(k, _)| k == key) {
                Some(slot) => slot.1 = blob,
                None => entries.push((key.to_string(), blob)),
            }
            self.write_entries(&entries)
        }
    }

    impl CredentialStore for DpapiStore {
        fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
            let blob = protect(secret.as_bytes())?;
            self.upsert(&key.id(), blob)
        }

        fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
            let entries = self
                .read_entries()
                .map_err(|e| CredentialError::Backend(e.to_string()))?;
            let Some((_, blob)) = entries.iter().find(|(k, _)| k == &key.id()) else {
                return Ok(None);
            };
            let plain = unprotect(blob)?;
            String::from_utf8(plain)
                .map(Some)
                .map_err(|_| CredentialError::Unavailable("DPAPI 解密结果不是合法 UTF-8".into()))
        }

        fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
            let mut entries = self
                .read_entries()
                .map_err(|e| CredentialError::Backend(e.to_string()))?;
            entries.retain(|(k, _)| k != &key.id());
            self.write_entries(&entries)
        }

        /// DPAPI 在 Windows 上始终存在; 做一次微型 roundtrip 兜底(组策略禁用等极端
        /// 场景会在这里暴露).
        fn available(&self) -> Result<(), CredentialError> {
            const PROBE: &[u8] = b"ncm-probe";
            let blob = protect(PROBE)?;
            let back = unprotect(&blob)?;
            if back.as_slice() == PROBE {
                Ok(())
            } else {
                Err(CredentialError::Unavailable(
                    "DPAPI roundtrip 内容不符".into(),
                ))
            }
        }
    }

    fn protect(plain: &[u8]) -> Result<Vec<u8>, CredentialError> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };
        unsafe {
            let input = CRYPT_INTEGER_BLOB {
                cbData: plain.len() as u32,
                pbData: plain.as_ptr() as *mut u8,
            };
            let mut output = CRYPT_INTEGER_BLOB {
                cbData: 0,
                pbData: std::ptr::null_mut(),
            };
            let ok = CryptProtectData(
                &input,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            );
            if ok == 0 {
                return Err(CredentialError::Backend("CryptProtectData 失败".into()));
            }
            let out = std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec();
            LocalFree(output.pbData as *mut _);
            Ok(out)
        }
    }

    fn unprotect(blob: &[u8]) -> Result<Vec<u8>, CredentialError> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };
        unsafe {
            let input = CRYPT_INTEGER_BLOB {
                cbData: blob.len() as u32,
                pbData: blob.as_ptr() as *mut u8,
            };
            let mut output = CRYPT_INTEGER_BLOB {
                cbData: 0,
                pbData: std::ptr::null_mut(),
            };
            let ok = CryptUnprotectData(
                &input,
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            );
            if ok == 0 {
                // 换 Windows 账户 / 换机器 / 文件损坏都走到这里: 当后端不可用
                return Err(CredentialError::Unavailable(
                    "CryptUnprotectData 失败(换账户/换机器/密文损坏?)".into(),
                ));
            }
            let out = std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec();
            LocalFree(output.pbData as *mut _);
            Ok(out)
        }
    }

    // windows-only 单测(随 windows.yml 跑): roundtrip + 密文非明文
    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn protect_roundtrip_and_not_plaintext() {
            let secret = b"MUSIC_U=deadbeef; __csrf=x";
            let blob = protect(secret).unwrap();
            assert_ne!(&blob[..], &secret[..], "密文不能等于明文");
            assert_eq!(unprotect(&blob).unwrap(), secret);
        }

        #[test]
        fn unprotect_garbage_is_unavailable_not_panic() {
            let err = unprotect(b"garbage-not-a-blob").unwrap_err();
            assert!(matches!(err, CredentialError::Unavailable(_)));
        }
    }
}

#[cfg(windows)]
pub use dpapi::DpapiStore;

// ---------------- 单测(不联网, Linux 可跑) ----------------

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lock_ignore_poison;

    #[cfg(debug_assertions)]
    #[test]
    fn apple_smoke_anonymous_restart_never_opens_credentials() {
        let root = tmpdir("apple-smoke");
        let dir = root.join("apple-smoke-probe");
        let (backend, status) = open_backend(&dir);
        assert!(backend.is_none());
        assert!(status.requires_secure_backend());
        let restart = || {
            let core = crate::Core::open(&dir).unwrap();
            assert!(!core.session.is_logged_in());
            core.session.device_id.clone()
        };
        let first = restart();
        assert!(!first.is_empty());
        assert!(first == restart());
        fs::remove_dir_all(root).unwrap();
    }

    fn tmpdir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("ncm-cred-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    /// Apple Keychain 不可用/被拒绝/锁定后走统一同意门:
    /// 未同意 → 可见状态 + 无后端(拒绝写明文); 显式同意 → FileStore + PlaintextConsented。
    #[test]
    fn apple_keychain_unavailable_is_visible_and_consent_gated() {
        let dir = tmpdir("apple-gate");
        let (backend, status) = unavailable_or_consent(&dir, "locked(-25293)".into());
        assert!(backend.is_none(), "未同意时不得提供任何明文后端");
        assert!(matches!(
            &status,
            CredentialStatus::AppleKeychainUnavailable { reason } if reason == "locked(-25293)"
        ));
        assert!(status.requires_secure_backend(), "未同意时必须 fail-closed");
        assert!(!status.migrated());
        assert_eq!(status.backend_name(), BACKEND_APPLE_KEYCHAIN);
        let note = status.note();
        assert!(note.contains("Keychain"), "{note}");
        assert!(note.contains("同意"), "note 必须提示可经同意门回退: {note}");
        assert!(!note.contains("已禁止"), "note 不得绝对禁止回退: {note}");

        let mut policy = CredentialPolicy::load(&dir);
        policy.plaintext_consent = true;
        policy.migrated = true;
        policy.save(&dir).unwrap();
        let (backend, status) = unavailable_or_consent(&dir, "locked(-25293)".into());
        assert!(backend.is_some(), "显式同意后应给出 0600 FileStore");
        assert_eq!(
            status,
            CredentialStatus::PlaintextConsented { migrated: true }
        );
        assert!(
            !status.requires_secure_backend(),
            "同意门文件后端由写前重检自己把关, 不靠 fail-closed 拦截"
        );
        assert_eq!(status.backend_name(), BACKEND_FILE);
        assert!(status.note().contains("同意"));

        // 证：同意后后端确实就是 FileStore, 写读删全部走同意门。
        let store = backend.unwrap();
        store.put(CredentialKey::Session, "MUSIC_U=x").unwrap();
        assert_eq!(
            store.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=x")
        );
        store.remove(CredentialKey::Session).unwrap();
        assert_eq!(store.get(CredentialKey::Session).unwrap(), None);
        // 撤回同意后写前重检直接拒绝(不会静默落明文)。
        policy.plaintext_consent = false;
        policy.save(&dir).unwrap();
        assert!(matches!(
            store.put(CredentialKey::Session, "MUSIC_U=y"),
            Err(CredentialError::AccessDenied(_))
        ));
    }

    /// requires_secure_backend 只看真正 fail-closed 的状态, 没有 Apple 一律 true 的加码。
    #[test]
    fn requires_secure_backend_is_scoped_to_fail_closed_states() {
        let secure_apple = CredentialStatus::Secure {
            backend: BACKEND_APPLE_KEYCHAIN,
            migrated: false,
        };
        assert!(secure_apple.requires_secure_backend());
        // 其它平台的系统后端沿用各平台既有旧兼容语义(不在本卡范围)。
        assert!(!CredentialStatus::Secure {
            backend: BACKEND_DPAPI,
            migrated: false,
        }
        .requires_secure_backend());
        assert!(!CredentialStatus::PlaintextConsented { migrated: false }
            .requires_secure_backend());
        assert!(!CredentialStatus::PlaintextFallback {
            reason: "x".into()
        }
        .requires_secure_backend());
        assert!(
            CredentialStatus::AppleKeychainUnavailable {
                reason: "denied".into()
            }
            .requires_secure_backend()
        );
    }

    #[test]
    fn file_store_rejects_writes_without_consent() {
        let dir = tmpdir("no-consent");
        let store = FileStore::new(&dir);
        // 未同意: available 拒绝, put/get/remove 都被门禁挡住
        assert!(matches!(
            store.available(),
            Err(CredentialError::AccessDenied(_))
        ));
        assert!(matches!(
            store.put(CredentialKey::Session, "MUSIC_U=x"),
            Err(CredentialError::AccessDenied(_))
        ));
        assert!(matches!(
            store.get(CredentialKey::Session),
            Err(CredentialError::AccessDenied(_))
        ));
        // credentials.json 不应被创建
        assert!(!dir.join(CREDS_FILE).exists());
    }

    #[test]
    fn file_store_roundtrip_after_consent_and_rechecks_each_write() {
        let dir = tmpdir("consent");
        let store = FileStore::new(&dir);
        let mut policy = CredentialPolicy::load(&dir);
        assert!(!policy.plaintext_consent, "默认未同意");
        policy.plaintext_consent = true;
        policy.backend = BACKEND_FILE.to_string();
        policy.save(&dir).unwrap();

        store.put(CredentialKey::Session, "MUSIC_U=a").unwrap();
        store.put(CredentialKey::Account(42), "MUSIC_U=b").unwrap();
        assert_eq!(
            store.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=a")
        );
        assert_eq!(
            store.get(CredentialKey::Account(42)).unwrap().as_deref(),
            Some("MUSIC_U=b")
        );
        // key 互不覆盖
        assert_eq!(store.get(CredentialKey::Account(43)).unwrap(), None);

        store.remove(CredentialKey::Session).unwrap();
        assert_eq!(store.get(CredentialKey::Session).unwrap(), None);
        assert_eq!(
            store.get(CredentialKey::Account(42)).unwrap().as_deref(),
            Some("MUSIC_U=b")
        );

        // 撤销同意后写入再次被拒(每次写前重读标记)
        policy.plaintext_consent = false;
        policy.save(&dir).unwrap();
        assert!(matches!(
            store.put(CredentialKey::Session, "again"),
            Err(CredentialError::AccessDenied(_))
        ));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(dir.join(CREDS_FILE))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(mode, 0o600, "credentials.json 必须 0600");
            let pm = fs::metadata(CredentialPolicy::path(&dir))
                .unwrap()
                .permissions()
                .mode()
                & 0o777;
            assert_eq!(pm, 0o600, "策略文件也 0600");
        }
    }

    /// 用一个"假钥匙串"mock 验证接口语义(与后端实现解耦).
    #[test]
    fn trait_mock_roundtrip() {
        struct Mem(std::sync::Mutex<BTreeMap<String, String>>);
        impl CredentialStore for Mem {
            fn put(&self, k: CredentialKey, s: &str) -> Result<(), CredentialError> {
                lock_ignore_poison(&self.0).insert(k.id(), s.into());
                Ok(())
            }
            fn get(&self, k: CredentialKey) -> Result<Option<String>, CredentialError> {
                Ok(lock_ignore_poison(&self.0).get(&k.id()).cloned())
            }
            fn remove(&self, k: CredentialKey) -> Result<(), CredentialError> {
                lock_ignore_poison(&self.0).remove(&k.id());
                Ok(())
            }
            fn available(&self) -> Result<(), CredentialError> {
                Ok(())
            }
        }
        let m = Mem(Default::default());
        m.put(CredentialKey::Session, "s").unwrap();
        m.put(CredentialKey::Account(1), "a1").unwrap();
        assert_eq!(m.get(CredentialKey::Session).unwrap().as_deref(), Some("s"));
        m.remove(CredentialKey::Account(1)).unwrap();
        assert_eq!(m.get(CredentialKey::Account(1)).unwrap(), None);
    }

    #[test]
    fn policy_file_roundtrip_and_defaults() {
        let dir = tmpdir("policy");
        let p = CredentialPolicy::load(&dir);
        assert!(!p.plaintext_consent);
        assert!(!p.migrated);
        let p = CredentialPolicy {
            plaintext_consent: true,
            backend: "file".into(),
            migrated: true,
            session_logout_pending: false,
        };
        p.save(&dir).unwrap();
        assert_eq!(CredentialPolicy::load(&dir), p);
        // 坏内容回落默认, 不 panic
        fs::write(CredentialPolicy::path(&dir), b"not json").unwrap();
        assert_eq!(CredentialPolicy::load(&dir), CredentialPolicy::default());
    }

    #[test]
    fn key_ids_are_stable() {
        assert_eq!(CredentialKey::Session.id(), "session");
        assert_eq!(CredentialKey::Account(7).id(), "account:7");
    }

    // 迁移语义在 identity.rs 的 tests 里与 IdentityStore 一起覆盖.
}
