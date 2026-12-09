//! 兼容层(PLAN R2): 旧路径 `ncm_service::credential_keyring`; 实现在
//! `identity::credential_keyring`(仅 linux)。

pub use crate::identity::credential_keyring::*;
