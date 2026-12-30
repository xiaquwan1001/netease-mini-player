//! Apple Keychain credential backend for iOS and macOS.
//!
//! This module is compiled only for Apple targets.  Login cookies are stored as
//! generic-password items in Security.framework; there is deliberately no file
//! fallback here.  A locked keychain is reported as unavailable so the caller
//! can fail closed instead of persisting a cookie in identity.json.

use crate::credential_store::{CredentialError, CredentialKey, CredentialStore};
use security_framework::access_control::{ProtectionMode, SecAccessControl};
use security_framework::passwords::PasswordOptions;
use std::borrow::Cow;

/// Stable service name shared by the iOS and macOS targets.
const KEYCHAIN_SERVICE: &str = "io.github.xiaquwan1001.minincm";

/// The caller has no entitlement to access the requested Keychain item.
const ERR_SEC_MISSING_ENTITLEMENT: i32 = -34_018;
/// Security.framework status for a missing item.
const ERR_SEC_ITEM_NOT_FOUND: i32 = -25_300;
/// Security.framework status returned while the keychain is locked or user
/// interaction is unavailable.
const ERR_SEC_INTERACTION_NOT_ALLOWED: i32 = -25_308;
/// Security.framework status for an unavailable keychain.
const ERR_SEC_NOT_AVAILABLE: i32 = -25_291;
/// Security.framework status for authentication failure.
const ERR_SEC_AUTH_FAILED: i32 = -25_293;
/// Do not let a locked keychain stall application startup indefinitely.
const PROBE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(2);

/// Rust wrapper around Security.framework's generic-password APIs.
#[derive(Debug)]
pub(super) struct AppleKeychainStore {
    service: Cow<'static, str>,
}

impl AppleKeychainStore {
    pub(super) fn new() -> Self {
        Self {
            service: Cow::Borrowed(KEYCHAIN_SERVICE),
        }
    }

    #[cfg(any(
        test,
        all(
            minincm_apple_keychain_tests,
            debug_assertions,
            any(target_os = "macos", all(target_os = "ios", target_abi = "sim"))
        )
    ))]
    pub(super) fn for_runner(nonce: u128) -> Self {
        let service = super::credential_store::apple_keychain_test::service_name(nonce);
        Self {
            service: Cow::Owned(service),
        }
    }

    fn account(key: &CredentialKey) -> String {
        key.id()
    }

    fn unavailable(context: &str, error: security_framework::base::Error) -> CredentialError {
        let code = error.code();
        if code == ERR_SEC_MISSING_ENTITLEMENT {
            return CredentialError::AccessDenied(format!(
                "Apple Keychain {context}: 缺少访问授权 (OSStatus {code})"
            ));
        }
        let state = match code {
            ERR_SEC_INTERACTION_NOT_ALLOWED => "钥匙串被锁定或当前不允许交互",
            ERR_SEC_NOT_AVAILABLE => "钥匙串不可用",
            ERR_SEC_AUTH_FAILED => "钥匙串认证失败",
            _ => "Security.framework 操作失败",
        };
        CredentialError::Unavailable(format!(
            "Apple Keychain {context}: {state} (OSStatus {code})"
        ))
    }

    fn get_bytes(&self, key: &CredentialKey) -> Result<Option<Vec<u8>>, CredentialError> {
        match security_framework::passwords::get_generic_password(
            &self.service,
            &Self::account(key),
        ) {
            Ok(bytes) => Ok(Some(bytes)),
            Err(error) if error.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(None),
            Err(error) => Err(Self::unavailable("读取", error)),
        }
    }

    fn put_bytes(&self, key: &CredentialKey, secret: &[u8]) -> Result<(), CredentialError> {
        // Keep the item available after the first unlock, but never migrate it
        // through iCloud or to another device.  No biometric prompt is used:
        // callers already treat a locked/unavailable Keychain as a hard error.
        let access = SecAccessControl::create_with_protection(
            Some(ProtectionMode::AccessibleAfterFirstUnlockThisDeviceOnly),
            0,
        )
        .map_err(|error| Self::unavailable("配置访问策略", error))?;
        let mut options = PasswordOptions::new_generic_password(&self.service, &Self::account(key));
        options.set_access_control(access);
        security_framework::passwords::set_generic_password_options(secret, options)
            .map_err(|error| Self::unavailable("写入", error))
    }
}

impl CredentialStore for AppleKeychainStore {
    fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
        self.put_bytes(&key, secret.as_bytes())
    }

    fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
        let Some(bytes) = self.get_bytes(&key)? else {
            return Ok(None);
        };
        String::from_utf8(bytes)
            .map(Some)
            .map_err(|_| CredentialError::Unavailable("Apple Keychain 条目不是合法 UTF-8".into()))
    }

    fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
        match security_framework::passwords::delete_generic_password(
            &self.service,
            &Self::account(&key),
        ) {
            Ok(()) => Ok(()),
            Err(error) if error.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(()),
            Err(error) => Err(Self::unavailable("删除", error)),
        }
    }

    /// A read probe distinguishes an unlocked, usable keychain from a locked
    /// or unavailable one without creating a probe secret. Security.framework
    /// can wait for user interaction on some OS versions, so the probe has a
    /// hard upper bound.
    fn available(&self) -> Result<(), CredentialError> {
        let service = self.service.clone();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::Builder::new()
            .name("apple-keychain-probe".into())
            .spawn(move || {
                let result = match security_framework::passwords::get_generic_password(
                    &service, "session",
                ) {
                    Ok(_) => Ok(()),
                    Err(error) if error.code() == ERR_SEC_ITEM_NOT_FOUND => Ok(()),
                    Err(error) => Err(AppleKeychainStore::unavailable("探测", error)),
                };
                let _ = tx.send(result);
            })
            .map_err(|error| {
                CredentialError::Unavailable(format!("Apple Keychain 探测线程启动失败: {error}"))
            })?;
        rx.recv_timeout(PROBE_TIMEOUT).unwrap_or_else(|_| {
            Err(CredentialError::Unavailable(format!(
                "Apple Keychain 探测超时({}ms): 钥匙串可能被锁定",
                PROBE_TIMEOUT.as_millis()
            )))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_entitlement_is_not_a_locked_or_missing_item() {
        let classify = |code| {
            AppleKeychainStore::unavailable(
                "test",
                security_framework::base::Error::from_code(code),
            )
        };
        assert!(matches!(
            classify(ERR_SEC_MISSING_ENTITLEMENT),
            CredentialError::AccessDenied(_)
        ));
        assert!(matches!(
            classify(ERR_SEC_INTERACTION_NOT_ALLOWED),
            CredentialError::Unavailable(_)
        ));
    }

    #[test]
    fn key_names_are_stable_and_scoped() {
        assert_eq!(
            AppleKeychainStore::account(&CredentialKey::Session),
            "session"
        );
        assert_eq!(
            AppleKeychainStore::account(&CredentialKey::Account(42)),
            "account:42"
        );
        assert_eq!(KEYCHAIN_SERVICE, "io.github.xiaquwan1001.minincm");
        assert_eq!(AppleKeychainStore::new().service, KEYCHAIN_SERVICE);
        let isolated = AppleKeychainStore::for_runner(1);
        assert_ne!(isolated.service, KEYCHAIN_SERVICE);
        assert_eq!(isolated.service, AppleKeychainStore::for_runner(1).service);
        assert_ne!(isolated.service, AppleKeychainStore::for_runner(2).service);
    }
}
