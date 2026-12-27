//! Android 凭据单文件 AES-256-GCM 后端(问题 1 根治方案).
//!
//! 与旧 [credential_channel::ChannelStore] 的"内存权威 + Dart 异步 drain 落
//! Keystore 每键文件"不同: 主密钥(32 字节)由 Android Keystore 包住、启动时
//! 一次性交给 Rust 留在内存; Rust 每次 `persist_session`/`save_accounts` 都把
//! 全部凭据(AES-GCM, 随机 nonce)同步写到 `<dataDir>/credentials.android`
//! (临时文件 + fsync + rename, 走 `fsutil::write_atomic_private`).
//!
//! 没有 pending 队列、不经过 Dart, 因此登录/切号/登出返回时凭据已经落盘,
//! 进程被杀也不会退回旧账号.
//!
//! 旧 `filesDir/cred/*.bin`(每键一个 Keystore 密文文件)由 Kotlin 解密后在启动
//! 时随主密钥一起交给 [`activate`], 这里只做一次性合并; 成功后 Dart 侧再让
//! Kotlin 删除旧文件(删文件必须等新文件确实落盘, 所以由调用方按返回值执行).

use super::credential_store::{
    CredentialError, CredentialKey, CredentialPolicy, CredentialStore, BACKEND_KEYSTORE_FILE,
};
use crate::lock_ignore_poison;
use aes_gcm::aead::{Aead, AeadCore, KeyInit, OsRng};
use aes_gcm::{Aes256Gcm, Nonce};
use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};

/// 单文件凭据密文(位于 `<dataDir>` 下, 0600).
pub const CREDS_FILE: &str = "credentials.android";
const MAGIC: &[u8] = b"NCMANDR1\n";
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;

pub struct AndroidFileStore {
    dir: PathBuf,
    cipher: Aes256Gcm,
}

impl AndroidFileStore {
    pub fn new(dir: &Path, master_key: &[u8; 32]) -> Result<Self, CredentialError> {
        let cipher = Aes256Gcm::new_from_slice(master_key)
            .map_err(|_| CredentialError::Backend("AES-256-GCM 密钥初始化失败".into()))?;
        Ok(Self {
            dir: dir.to_path_buf(),
            cipher,
        })
    }

    fn path(&self) -> PathBuf {
        self.dir.join(CREDS_FILE)
    }

    fn encrypt(&self, plain: &[u8]) -> Result<Vec<u8>, CredentialError> {
        let nonce = Aes256Gcm::generate_nonce(&mut OsRng);
        let ciphertext = self
            .cipher
            .encrypt(&nonce, plain)
            .map_err(|_| CredentialError::Backend("凭据加密失败".into()))?;
        let mut out = Vec::with_capacity(MAGIC.len() + NONCE_LEN + ciphertext.len());
        out.extend_from_slice(MAGIC);
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&ciphertext);
        Ok(out)
    }

    fn decrypt(&self, raw: &[u8]) -> Result<Vec<u8>, CredentialError> {
        if raw.len() < MAGIC.len() + NONCE_LEN + TAG_LEN || &raw[..MAGIC.len()] != MAGIC {
            return Err(CredentialError::Unavailable(
                "凭据文件格式损坏(魔数/长度不符)".into(),
            ));
        }
        let nonce = Nonce::from_slice(&raw[MAGIC.len()..MAGIC.len() + NONCE_LEN]);
        self.cipher
            .decrypt(nonce, &raw[MAGIC.len() + NONCE_LEN..])
            .map_err(|_| {
                CredentialError::Unavailable("凭据文件解密失败(主密钥变化或文件损坏)".into())
            })
    }

    fn read_map(&self) -> Result<BTreeMap<String, String>, CredentialError> {
        let raw = match fs::read(self.path()) {
            Ok(raw) => raw,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(BTreeMap::new()),
            Err(e) => return Err(CredentialError::Backend(e.to_string())),
        };
        let plain = self.decrypt(&raw)?;
        serde_json::from_slice(&plain)
            .map_err(|_| CredentialError::Unavailable("凭据明文不是合法 JSON".into()))
    }

    fn write_map(&self, map: &BTreeMap<String, String>) -> Result<(), CredentialError> {
        let plain = serde_json::to_vec(map).map_err(|e| CredentialError::Backend(e.to_string()))?;
        let blob = self.encrypt(&plain)?;
        crate::fsutil::write_atomic_private(&self.dir, CREDS_FILE, &blob)
            .map_err(|e| CredentialError::Backend(e.to_string()))
    }

    /// 旧 Keystore 每键文件迁移: 已存在的新值优先, 缺的键从旧条目补; 写成功后返回 true.
    pub fn migrate_legacy(&self, entries: &[(String, String)]) -> Result<bool, CredentialError> {
        if entries.is_empty() {
            return Ok(false);
        }
        let mut map = match self.read_map() {
            Ok(map) => map,
            // 旧文件存在但已损坏: 用旧条目重建可读的新文件(损坏的密文本来就取不回).
            Err(CredentialError::Unavailable(_)) => BTreeMap::new(),
            Err(e) => return Err(e),
        };
        for (key, value) in entries {
            map.entry(key.clone()).or_insert_with(|| value.clone());
        }
        self.write_map(&map)?;
        Ok(true)
    }
}

impl CredentialStore for AndroidFileStore {
    fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
        let mut map = match self.read_map() {
            Ok(map) => map,
            // 损坏文件按空表重建, 给用户一次重新登录/覆盖恢复的机会.
            Err(CredentialError::Unavailable(_)) => BTreeMap::new(),
            Err(e) => return Err(e),
        };
        map.insert(key.id(), secret.to_string());
        self.write_map(&map)
    }

    fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
        Ok(self.read_map()?.get(&key.id()).cloned())
    }

    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
        let mut map = match self.read_map() {
            Ok(map) => map,
            // 解不开的旧密文里本来就没有可用凭据, remove 视为已完成.
            Err(CredentialError::Unavailable(_)) => return Ok(()),
            Err(e) => return Err(e),
        };
        map.remove(&key.id());
        self.write_map(&map)
    }

    fn available(&self) -> Result<(), CredentialError> {
        const PROBE: &[u8] = b"ncm-probe";
        let blob = self.encrypt(PROBE)?;
        let back = self.decrypt(&blob)?;
        if back == PROBE {
            Ok(())
        } else {
            Err(CredentialError::Unavailable(
                "AES-GCM roundtrip 内容不符".into(),
            ))
        }
    }
}

/// 解析 Kotlin 传来的 32 字节主密钥(64 位十六进制). 不进日志.
fn parse_master_key_hex(hex: &str) -> Result<[u8; 32], CredentialError> {
    let hex = hex.trim();
    if hex.len() != 64 {
        return Err(CredentialError::Unavailable(format!(
            "主密钥长度不对(需 64 位十六进制, 实际 {} 位)",
            hex.len()
        )));
    }
    let mut key = [0u8; 32];
    for (i, slot) in key.iter_mut().enumerate() {
        let byte = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16)
            .map_err(|_| CredentialError::Unavailable("主密钥不是合法十六进制".into()))?;
        *slot = byte;
    }
    Ok(key)
}

// ---------------- 进程级桥(FFI 启动触发, open_backend 消费) ----------------

static BRIDGE: OnceLock<Mutex<Option<Arc<AndroidFileStore>>>> = OnceLock::new();

fn bridge() -> &'static Mutex<Option<Arc<AndroidFileStore>>> {
    BRIDGE.get_or_init(|| Mutex::new(None))
}

/// 启动时在 `rust.init` 之前调用: 用主密钥激活单文件后端, 并把旧每键条目
/// 合并进新文件. 返回 true = 旧条目已合并落盘(调用方可以删除旧文件).
///
/// 幂等: 重复调用会用同一主密钥重建 store 并再次合并(已存在的键不覆盖).
pub fn activate(
    data_dir: &Path,
    master_key_hex: &str,
    legacy_entries: Vec<(String, String)>,
) -> Result<bool, CredentialError> {
    let key = parse_master_key_hex(master_key_hex)?;
    let store = AndroidFileStore::new(data_dir, &key)?;
    store.available()?;
    let migrated = store.migrate_legacy(&legacy_entries)?;
    let mut policy = CredentialPolicy::load(data_dir);
    let dirty = migrated || policy.backend != BACKEND_KEYSTORE_FILE;
    if dirty {
        if migrated {
            policy.migrated = true;
        }
        policy.backend = BACKEND_KEYSTORE_FILE.to_string();
        policy
            .save(data_dir)
            .map_err(|e| CredentialError::Backend(e.to_string()))?;
    }
    *lock_ignore_poison(bridge()) = Some(Arc::new(store));
    Ok(migrated)
}

/// 已激活的单文件后端(供 `open_backend` 的 android 分支接线); 未激活返回 None.
pub fn activated_backend() -> Option<Arc<dyn CredentialStore>> {
    lock_ignore_poison(bridge())
        .as_ref()
        .map(|store| store.clone() as Arc<dyn CredentialStore>)
}

/// 仅供测试: 拆桥, 保证用例互不串扰.
#[cfg(test)]
pub fn deactivate_for_test() {
    *lock_ignore_poison(bridge()) = None;
}

#[cfg(test)]
mod tests {
    use super::*;

    static BRIDGE_TEST_LOCK: Mutex<()> = Mutex::new(());

    fn tmpdir(tag: &str) -> PathBuf {
        let p =
            std::env::temp_dir().join(format!("ncm-android-cred-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    fn key_hex(byte: u8) -> String {
        format!("{byte:02x}").repeat(32)
    }

    fn store(dir: &Path, byte: u8) -> AndroidFileStore {
        let mut key = [0u8; 32];
        key.fill(byte);
        AndroidFileStore::new(dir, &key).unwrap()
    }

    #[test]
    fn roundtrip_and_ciphertext_hides_plaintext() {
        let dir = tmpdir("roundtrip");
        let s = store(&dir, 7);
        assert!(s.available().is_ok());
        s.put(CredentialKey::Session, "MUSIC_U=secret-session")
            .unwrap();
        s.put(CredentialKey::Account(42), "MUSIC_U=secret-acct")
            .unwrap();

        let raw = fs::read(dir.join(CREDS_FILE)).unwrap();
        assert!(
            !raw.windows(b"MUSIC_U".len()).any(|w| w == b"MUSIC_U"),
            "密文文件不能出现明文凭据"
        );
        assert!(raw.starts_with(MAGIC));

        // 重开一份同主密钥的 store(等价于重启)仍能读回
        let reopened = store(&dir, 7);
        assert_eq!(
            reopened.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=secret-session")
        );
        assert_eq!(
            reopened.get(CredentialKey::Account(42)).unwrap().as_deref(),
            Some("MUSIC_U=secret-acct")
        );
        assert_eq!(reopened.get(CredentialKey::Account(43)).unwrap(), None);

        reopened.remove(CredentialKey::Session).unwrap();
        assert_eq!(reopened.get(CredentialKey::Session).unwrap(), None);
        assert_eq!(
            reopened.get(CredentialKey::Account(42)).unwrap().as_deref(),
            Some("MUSIC_U=secret-acct")
        );
    }

    #[test]
    fn writes_use_fresh_nonce() {
        let dir = tmpdir("nonce");
        let s = store(&dir, 9);
        s.put(CredentialKey::Session, "MUSIC_U=same").unwrap();
        let first = fs::read(dir.join(CREDS_FILE)).unwrap();
        s.put(CredentialKey::Session, "MUSIC_U=same").unwrap();
        let second = fs::read(dir.join(CREDS_FILE)).unwrap();
        assert_ne!(first, second, "随机 nonce 应让同一明文两次密文不同");
        assert_eq!(
            s.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=same")
        );
    }

    #[test]
    fn wrong_master_key_is_unavailable_not_panic() {
        let dir = tmpdir("wrong-key");
        store(&dir, 1)
            .put(CredentialKey::Session, "MUSIC_U=x")
            .unwrap();
        let other = store(&dir, 2);
        assert!(matches!(
            other.get(CredentialKey::Session),
            Err(CredentialError::Unavailable(_))
        ));
    }

    #[test]
    fn corrupt_file_get_is_unavailable_and_put_recovers() {
        let dir = tmpdir("corrupt");
        let s = store(&dir, 5);
        s.put(CredentialKey::Session, "MUSIC_U=x").unwrap();
        let path = dir.join(CREDS_FILE);
        fs::write(&path, b"garbage").unwrap();
        assert!(matches!(
            s.get(CredentialKey::Session),
            Err(CredentialError::Unavailable(_))
        ));
        assert!(matches!(s.remove(CredentialKey::Session), Ok(())));
        // put 覆盖损坏文件, 恢复可用
        s.put(CredentialKey::Session, "MUSIC_U=recovered").unwrap();
        assert_eq!(
            s.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=recovered")
        );
    }

    #[test]
    fn migrate_legacy_merges_without_overwriting_newer_values() {
        let dir = tmpdir("migrate");
        let s = store(&dir, 11);
        s.put(CredentialKey::Session, "MUSIC_U=new").unwrap();
        let entries = vec![
            ("session".to_string(), "MUSIC_U=old".to_string()),
            ("account:7".to_string(), "MUSIC_U=acct7".to_string()),
        ];
        assert!(s.migrate_legacy(&entries).unwrap());
        assert_eq!(
            s.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=new"),
            "新文件里已有的值优先"
        );
        assert_eq!(
            s.get(CredentialKey::Account(7)).unwrap().as_deref(),
            Some("MUSIC_U=acct7")
        );
        assert!(!s.migrate_legacy(&[]).unwrap());
    }

    #[test]
    fn activate_registers_backend_and_marks_policy_migrated() {
        let _guard = BRIDGE_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        deactivate_for_test();
        let dir = tmpdir("activate");
        let entries = vec![
            ("session".to_string(), "MUSIC_U=legacy".to_string()),
            ("account:1".to_string(), "MUSIC_U=legacy1".to_string()),
        ];
        assert!(activate(&dir, &key_hex(3), entries).unwrap());
        let backend = activated_backend().expect("激活后应有后端");
        assert!(backend.available().is_ok());
        assert_eq!(
            backend.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=legacy")
        );
        let policy = CredentialPolicy::load(&dir);
        assert!(policy.migrated);
        assert_eq!(policy.backend, BACKEND_KEYSTORE_FILE);
        // 第二次(旧文件已清理)不会标记 migrated 变化, 但后端仍激活
        assert!(!activate(&dir, &key_hex(3), Vec::new()).unwrap());
        assert!(activated_backend().is_some());
        deactivate_for_test();
        assert!(activated_backend().is_none());
    }

    #[test]
    fn bad_master_key_is_rejected() {
        assert!(parse_master_key_hex("not-hex").is_err());
        assert!(parse_master_key_hex(&"z".repeat(64)).is_err());
        assert!(parse_master_key_hex(&key_hex(0)).is_ok());
    }
}
