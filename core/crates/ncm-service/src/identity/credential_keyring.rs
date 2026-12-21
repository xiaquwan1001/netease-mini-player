//! P2: Linux secret-service 凭据后端(2026-11-12, 基于 docs/archive/credential-storage-options.md §2a/§3).
//!
//! - `keyring` crate 3.x + `sync-secret-service`(zbus 阻塞式), service 名 `com.minincm.minincm`,
//!   account 用 `CredentialKey::id()`(与 FileStore/DpapiStore 同一套键).
//! - `available()` 轻量探测: 只构造一个不存在条目的 Entry 并读一次(D-Bus 有无/服务可达
//!   在这一步暴露), **不写探针 secret**; 探测成功永久缓存, 失败只短时缓存(默认 5s)
//!   以允许后续重试(钥匙串解锁/服务恢复后不必重启进程) (2026-12-21).
//! - 探测**必须有超时**(`PROBE_TIMEOUT`): 钥匙串 collection 处于 locked 时, zbus 的
//!   `get_password()` 会等解锁提示(无桌面会话时永远不返回, 实测 >70s 不返回 ⇒ 启动挂死);
//!   超时按 `Unavailable` 处理, 上层照旧回落 0600 明文(同意门语义不变).
//! - 所有错误映射到 `CredentialError::{Unavailable, AccessDenied, Backend}`, 绝不 panic.
//! - 无 D-Bus / 无桌面会话时 `open_backend` 回落 FileStore(同意门语义不变), 见 credential_store.rs.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::credential_store::{CredentialError, CredentialKey, CredentialStore};

/// secret-service 里的 service(collection) 标识
pub const SECRET_SERVICE: &str = "com.minincm.minincm";

/// 探测上限(秒级: 正常 unlocked 机床上探测 <50ms, 锁住时不能把启动拖过这一档).
pub const PROBE_TIMEOUT: Duration = Duration::from_secs(2);

/// 探测失败后的短重试间隔: 失败不能像成功一样永久缓存, 但也不能每次 IO 都挂 2s.
pub const PROBE_FAILURE_RETRY: Duration = Duration::from_secs(5);

type ProbeFn = Arc<dyn Fn() -> Result<(), CredentialError> + Send + Sync>;

struct ProbeState {
    result: Option<Result<(), CredentialError>>,
    checked_at: Option<Instant>,
}

pub struct SecretServiceStore {
    service: String,
    failure_retry: Duration,
    probe_fn: ProbeFn,
    probe_state: Mutex<ProbeState>,
}

impl SecretServiceStore {
    pub fn new() -> Self {
        // 测试隔离: 允许用 NCM_KEYRING_TEST_SERVICE 指定独立 service 名(各 crate 的
        // 测试跨编译单元也生效); ncm-service 自己的 #[cfg(test)] 默认再用独立名,
        // 只有显式 NCM_KEYRING_TEST_REAL=1 才碰真实 com.minincm.minincm。
        if let Ok(service) = std::env::var("NCM_KEYRING_TEST_SERVICE") {
            if !service.is_empty() {
                return Self::with_service(service);
            }
        }
        // cargo test 二进制位于 target/*/deps/; 跨 crate(ncm-ffi)测试里
        // ncm-service 不是 cfg(test), 用可执行文件路径兜底隔离。
        let cargo_test_bin = std::env::current_exe()
            .ok()
            .and_then(|p| p.parent().and_then(|d| d.file_name()).map(|n| n == "deps"))
            .unwrap_or(false);
        if (cfg!(test) || cargo_test_bin)
            && std::env::var("NCM_KEYRING_TEST_REAL").ok().as_deref() != Some("1")
        {
            return Self::with_service(format!(
                "com.minincm.minincm.test.default.{}",
                std::process::id()
            ));
        }
        Self::with_service(SECRET_SERVICE)
    }

    pub fn with_service(service: impl Into<String>) -> Self {
        let service = service.into();
        let timeout = PROBE_TIMEOUT;
        let probe_service = service.clone();
        Self {
            service,
            failure_retry: PROBE_FAILURE_RETRY,
            probe_fn: Arc::new(move || {
                let svc = probe_service.clone();
                probe_with_timeout(timeout, move || probe_secret_service_for(&svc))
            }),
            probe_state: Mutex::new(ProbeState {
                result: None,
                checked_at: None,
            }),
        }
    }

    #[cfg(test)]
    fn with_probe(
        service: impl Into<String>,
        probe_timeout: Duration,
        failure_retry: Duration,
        probe_fn: impl Fn() -> Result<(), CredentialError> + Send + Sync + 'static,
    ) -> Self {
        let inner: Arc<dyn Fn() -> Result<(), CredentialError> + Send + Sync> = Arc::new(probe_fn);
        let probe_fn = Arc::new(move || {
            let f = Arc::clone(&inner);
            probe_with_timeout(probe_timeout, move || f())
        });
        Self {
            service: service.into(),
            failure_retry,
            probe_fn,
            probe_state: Mutex::new(ProbeState {
                result: None,
                checked_at: None,
            }),
        }
    }

    /// 轻量探测(缓存成功; 失败短时缓存后允许重试): 构造 entry 并 get ——
    /// 不写任何探针 secret. 无 D-Bus 会话/服务未装/collection 被锁都在这里失败.
    fn probe_once(&self) -> Result<(), CredentialError> {
        let mut state = self.probe_state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(result) = state.result.clone() {
            if result.is_ok() {
                return Ok(());
            }
            if let Some(at) = state.checked_at {
                if at.elapsed() < self.failure_retry {
                    return result;
                }
            }
        }
        let result = (self.probe_fn)();
        state.result = Some(result.clone());
        state.checked_at = Some(Instant::now());
        result
    }

    fn entry(&self, key: &CredentialKey) -> Result<keyring::Entry, CredentialError> {
        self.probe_once()?;
        keyring::Entry::new(&self.service, &key.id())
            .map_err(|e| CredentialError::Backend(format!("keyring Entry::new 失败: {e}")))
    }
}

impl Default for SecretServiceStore {
    fn default() -> Self {
        Self::new()
    }
}

/// 真正打一次 D-Bus 的探测体(阻塞; 只在 `probe_with_timeout` 拉起的线程里跑).
fn probe_secret_service_for(service: &str) -> Result<(), CredentialError> {
    let entry = keyring::Entry::new(service, &CredentialKey::Session.id())
        .map_err(|e| CredentialError::Unavailable(format!("keyring 初始化失败: {e}")))?;
    match entry.get_password() {
        // 不存在 = 服务在, 探测通过
        Err(keyring::Error::NoEntry) => Ok(()),
        // 能读到(残留)也说明服务在
        Ok(_) => Ok(()),
        Err(e) => Err(map_err(&e, "keyring 探测")),
    }
}

/// 给阻塞探测加时间上限: 在独立线程里跑, 主线程 `recv_timeout`.
///
/// 为什么要线程: `keyring`/zbus 是同步阻塞 API, 内部没有可传的 deadline;
/// collection locked 时会一直等解锁提示(无桌面会话 = 永远)。超时后**探测线程自己烂在后台**
/// (结果丢弃), 但失败结果只短时缓存, 后续可重试。
fn probe_with_timeout<F>(timeout: Duration, probe: F) -> Result<(), CredentialError>
where
    F: FnOnce() -> Result<(), CredentialError> + Send + 'static,
{
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::Builder::new()
        .name("keyring-probe".into())
        .spawn(move || {
            let _ = tx.send(probe());
        })
        .map_err(|e| CredentialError::Unavailable(format!("探测线程启动失败: {e}")))?;
    match rx.recv_timeout(timeout) {
        Ok(result) => result,
        Err(_) => Err(CredentialError::Unavailable(format!(
            "secret-service 探测超时({}ms): 钥匙串被锁或无桌面会话可解锁, 本次运行按不可用处理",
            timeout.as_millis()
        ))),
    }
}

/// keyring 错误 → 三类 CredentialError. 绝不 panic.
fn map_err(e: &keyring::Error, ctx: &str) -> CredentialError {
    match e {
        keyring::Error::NoEntry => CredentialError::Unavailable(format!("{ctx}: 条目不存在")),
        // 会话锁/服务不可达/拒绝访问: 当后端不可用, 上层语义=未登录
        keyring::Error::NoStorageAccess(_) | keyring::Error::PlatformFailure(_) => {
            CredentialError::Unavailable(format!("{ctx}: secret-service 不可达({e})"))
        }
        // enum 是 #[non_exhaustive], 其余(BadEncoding/TooLong/Invalid/Ambiguous/未来变体)归 Backend
        _ => CredentialError::Backend(format!("{ctx}: {e}")),
    }
}

impl CredentialStore for SecretServiceStore {
    fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
        let entry = self.entry(&key)?;
        // secret-service 的 set 在旧条目存在时部分版本会报错, 先删再写(幂等)
        match entry.set_password(secret) {
            Ok(()) => Ok(()),
            Err(keyring::Error::PlatformFailure(_) | keyring::Error::BadEncoding(_)) => {
                let _ = entry.delete_credential();
                entry
                    .set_password(secret)
                    .map_err(|e| map_err(&e, "keyring 写入"))
            }
            Err(e) => Err(map_err(&e, "keyring 写入")),
        }
    }

    fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
        let entry = self.entry(&key)?;
        match entry.get_password() {
            Ok(s) => Ok(Some(s)),
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(e) => Err(map_err(&e, "keyring 读取")),
        }
    }

    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
        let entry = self.entry(&key)?;
        match entry.delete_credential() {
            Ok(()) => Ok(()),
            // 没存过也算删成功(幂等, 与 FileStore 对齐)
            Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(map_err(&e, "keyring 删除")),
        }
    }

    fn available(&self) -> Result<(), CredentialError> {
        self.probe_once()
    }
}

// ---------------- 单测(无 D-Bus 的 CI 也全绿; 探测失败路径可测) ----------------

#[cfg(test)]
mod tests {
    use super::*;

    /// D-Bus 相关测试互斥(会改进程级 DBUS_SESSION_BUS_ADDRESS / 测试服务名环境变量).
    static DBUS_TEST_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

    fn lock_dbus() -> std::sync::MutexGuard<'static, ()> {
        DBUS_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 测试专用 service 名: 绝不触碰用户真实 com.minincm.minincm.
    fn test_service(tag: &str) -> String {
        format!("com.minincm.minincm.test.{}.{}", std::process::id(), tag)
    }

    #[test]
    fn test_service_never_equals_real_service() {
        let svc = test_service("isolation");
        assert_ne!(svc, SECRET_SERVICE);
        assert!(svc.starts_with("com.minincm.minincm.test."), "{svc}");
    }

    fn clean_test_entries(store: &SecretServiceStore) {
        let _ = store.remove(CredentialKey::Session);
    }

    /// 清理守卫: Drop 只删测试 service 的条目, 并恢复环境变量.
    struct CleanupOnDrop {
        service: String,
        restore_env: Option<Option<String>>,
    }
    impl CleanupOnDrop {
        fn new(service: impl Into<String>) -> Self {
            Self {
                service: service.into(),
                restore_env: None,
            }
        }

        fn with_env(service: impl Into<String>, previous: Option<String>) -> Self {
            Self {
                service: service.into(),
                restore_env: Some(previous),
            }
        }
    }
    impl Drop for CleanupOnDrop {
        fn drop(&mut self) {
            let store = SecretServiceStore::with_service(self.service.clone());
            let _ = store.remove(CredentialKey::Session);
            if let Some(prev) = &self.restore_env {
                match prev {
                    Some(v) => std::env::set_var("NCM_KEYRING_TEST_SERVICE", v),
                    None => std::env::remove_var("NCM_KEYRING_TEST_SERVICE"),
                }
            }
        }
    }

    /// 超时必须**真的**在时限内返回(探测体睡 600ms, 上限 30ms)。
    #[test]
    fn probe_with_timeout_is_bounded() {
        let t0 = std::time::Instant::now();
        let r = probe_with_timeout(Duration::from_millis(30), || {
            std::thread::sleep(Duration::from_millis(600));
            Ok(())
        });
        let elapsed = t0.elapsed();
        assert!(
            elapsed < Duration::from_millis(400),
            "超时后必须立刻返回, 实测 {elapsed:?}"
        );
        match r {
            Err(CredentialError::Unavailable(msg)) => assert!(msg.contains("探测超时"), "{msg}"),
            other => panic!("应当超时为 Unavailable, 实际 {other:?}"),
        }
    }

    #[test]
    fn probe_with_timeout_passes_result_through() {
        let ok = probe_with_timeout(Duration::from_secs(1), || Ok(()));
        assert!(ok.is_ok());
        let err = probe_with_timeout(Duration::from_secs(1), || {
            Err(CredentialError::Unavailable("no bus".into()))
        });
        match err {
            Err(CredentialError::Unavailable(msg)) => assert_eq!(msg, "no bus"),
            other => panic!("应当透传 Unavailable, 实际 {other:?}"),
        }
    }

    /// 成功结果缓存(避免每次凭据 IO 重探); 失败结果短时缓存后可重试.
    #[test]
    fn probe_result_is_cached() {
        let store = SecretServiceStore::with_probe(
            test_service("cache"),
            Duration::from_secs(1),
            Duration::from_secs(60),
            || Ok(()),
        );
        let first = store.available();
        let t0 = std::time::Instant::now();
        let second = store.available();
        assert!(t0.elapsed() < Duration::from_millis(100));
        assert!(first.is_ok() && second.is_ok());
    }

    /// 探测超时/不可用不得永久缓存: 失败后到重试窗口必须重新探测并恢复.
    #[test]
    fn probe_timeout_is_retried_and_recovers() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        let calls = Arc::new(AtomicUsize::new(0));
        let calls_probe = Arc::clone(&calls);
        let store = SecretServiceStore::with_probe(
            test_service("recover"),
            Duration::from_millis(20),
            Duration::from_millis(0),
            move || {
                let n = calls_probe.fetch_add(1, Ordering::SeqCst);
                if n == 0 {
                    std::thread::sleep(Duration::from_millis(200));
                }
                Ok(())
            },
        );
        // 第一次: 超时
        match store.available() {
            Err(CredentialError::Unavailable(msg)) => assert!(msg.contains("探测超时"), "{msg}"),
            other => panic!("首次应超时, 实际 {other:?}"),
        }
        // 第二次: 重试并恢复(不是 OnceLock 永久错误)
        assert!(store.available().is_ok(), "失败探测必须允许后续重试恢复");
        assert_eq!(calls.load(Ordering::SeqCst), 2);
    }

    /// 无 D-Bus 时: available() 返回 Unavailable(而非 panic / Backend),
    /// 且 get/put 不 panic. 有 D-Bus 时: available() 为 Ok.
    /// 只用独立测试 service 名, 绝不读写真实 com.minincm.minincm.
    #[test]
    fn available_is_cached_and_never_panics() {
        let gated = std::env::var("NCM_KEYRING_TEST").ok().as_deref() == Some("1");
        let _guard = gated.then(lock_dbus);
        let service = test_service("available");
        let _cleanup = gated.then(|| CleanupOnDrop::new(service.clone()));
        let store = SecretServiceStore::with_service(service);
        if gated {
            clean_test_entries(&store);
        }
        let first = store.available();
        let second = store.available();
        assert_eq!(format!("{first:?}"), format!("{second:?}"));
        match first {
            Ok(()) if gated => {
                let roundtrip = move || {
                    store.put(CredentialKey::Session, "MUSIC_U=probe")?;
                    assert_eq!(
                        store.get(CredentialKey::Session)?.as_deref(),
                        Some("MUSIC_U=probe")
                    );
                    store.remove(CredentialKey::Session)?;
                    assert_eq!(store.get(CredentialKey::Session)?, None);
                    Ok::<(), CredentialError>(())
                };
                probe_with_timeout(Duration::from_secs(10), roundtrip)
                    .expect("真 keyring roundtrip 失败(或解锁超时)");
            }
            Ok(()) => {
                assert_eq!(format!("{first:?}"), format!("{second:?}"));
            }
            Err(e) => {
                assert!(
                    matches!(e, CredentialError::Unavailable(_)),
                    "无 D-Bus 应是 Unavailable: {e:?}"
                );
                assert!(matches!(
                    store.get(CredentialKey::Session),
                    Err(CredentialError::Unavailable(_))
                ));
                assert!(matches!(
                    store.put(CredentialKey::Session, "x"),
                    Err(CredentialError::Unavailable(_))
                ));
                assert!(matches!(
                    store.remove(CredentialKey::Session),
                    Err(CredentialError::Unavailable(_))
                ));
            }
        }
    }

    // 可选 spike: 仅在 dbus-run-session + gnome-keyring 下跑, 不进默认测试集.
    #[test]
    fn keyring_spike_with_dbus() {
        if std::env::var("NCM_KEYRING_TEST").ok().as_deref() != Some("1") {
            return;
        }
        let _guard = lock_dbus();
        let service = test_service("spike");
        let store = SecretServiceStore::with_service(service.clone());
        clean_test_entries(&store);
        let _cleanup = CleanupOnDrop::new(service);
        store.available().expect("secret-service 应可用");
        store.put(CredentialKey::Session, "MUSIC_U=spike").unwrap();
        assert_eq!(
            store.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=spike")
        );
        store.remove(CredentialKey::Session).unwrap();
        assert_eq!(store.get(CredentialKey::Session).unwrap(), None);
    }

    // 真实 D-Bus 会话(本机桌面, NCM_KEYRING_TEST=1 门控): open_backend 必须报 secret-service,
    // 不能误回落 FileStore 同意门; 用独立测试 service 名做 put/get/remove.
    #[test]
    fn open_backend_reports_secret_service_when_available() {
        if std::env::var("NCM_KEYRING_TEST").ok().as_deref() != Some("1") {
            return;
        }
        let _guard = lock_dbus();
        let service = test_service("open-backend");
        let previous = std::env::var("NCM_KEYRING_TEST_SERVICE").ok();
        std::env::set_var("NCM_KEYRING_TEST_SERVICE", &service);
        let _cleanup = CleanupOnDrop::with_env(service.clone(), previous);
        let dir = std::env::temp_dir().join(format!("ncm-cred-ss-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (creds, status) = crate::credential_store::open_backend(&dir);
        assert_eq!(
            status.backend_name(),
            crate::credential_store::BACKEND_SECRET_SERVICE,
            "有 D-Bus 时应选 secret-service: {:?}",
            status.note()
        );
        assert!(matches!(
            status,
            crate::credential_store::CredentialStatus::Secure { .. }
        ));
        let creds = creds.expect("Secure 状态必须带回后端");
        creds.available().unwrap();
        creds
            .put(CredentialKey::Session, "MUSIC_U=real-bus")
            .unwrap();
        assert_eq!(
            creds.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=real-bus")
        );
        creds.remove(CredentialKey::Session).unwrap();
        assert_eq!(creds.get(CredentialKey::Session).unwrap(), None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    // 降级路径(无 D-Bus): open_backend 应回落同意门, 未同意时写入被拒(AccessDenied),
    // 且不会拿到 secret-service 后端.
    const FB_CHILD_ENV: &str = "NCM_KEYRING_FB_CHILD";
    fn fallback_child_logic() {
        let dir = std::env::temp_dir().join(format!("ncm-cred-fb-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let (creds, status) = crate::credential_store::open_backend(&dir);
        assert_eq!(
            status.backend_name(),
            "none",
            "无 D-Bus 未同意应为 none: {:?}",
            status.note()
        );
        assert!(matches!(
            status,
            crate::credential_store::CredentialStatus::PlaintextFallback { .. }
        ));
        assert!(creds.is_none());
        assert!(matches!(
            crate::credential_store::FileStore::new(&dir).put(CredentialKey::Session, "x"),
            Err(crate::credential_store::CredentialError::AccessDenied(_))
        ));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn open_backend_falls_back_when_bus_missing() {
        if std::env::var("NCM_KEYRING_TEST").ok().as_deref() != Some("1") {
            return;
        }
        if std::env::var(FB_CHILD_ENV).ok().as_deref() == Some("1") {
            fallback_child_logic();
            return;
        }
        let _guard = lock_dbus();
        let exe = std::env::current_exe().expect("current_exe");
        let out = std::process::Command::new(exe)
            .args([
                "keyring",
                "--exact",
                "open_backend_falls_back_when_bus_missing",
                "--nocapture",
            ])
            .env(FB_CHILD_ENV, "1")
            .env(
                "DBUS_SESSION_BUS_ADDRESS",
                "unix:path=/nonexistent-ncm-test-bus",
            )
            .output()
            .expect("重执行测试子进程");
        assert!(
            out.status.success(),
            "降级子进程应通过(无 D-Bus 时 open_backend 必须回落):\n{}",
            String::from_utf8_lossy(&out.stdout)
        );
    }

    #[test]
    fn map_err_classifies_no_entry() {
        assert!(matches!(
            map_err(&keyring::Error::NoEntry, "t"),
            CredentialError::Unavailable(_)
        ));
        assert!(matches!(
            map_err(&keyring::Error::TooLong("k".into(), 1), "t"),
            CredentialError::Backend(_)
        ));
    }
}
