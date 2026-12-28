//! 身份域: 会话/设备指纹/账号簿 + 凭据后端(文件、系统钥匙串、平台通道).
//!
//! 旧路径 `crate::identity::*` 由下面的 `pub use self::account::*` 保持可用
//! (原 `src/identity.rs` 现在的内容在 [`account`](self::account)).

pub use self::account::*;

pub(crate) mod account;
pub mod credential_android;
#[cfg(target_vendor = "apple")]
pub(crate) mod credential_apple;
pub(crate) mod credential_channel;
#[cfg(target_os = "linux")]
pub(crate) mod credential_keyring;
pub(crate) mod credential_store;
