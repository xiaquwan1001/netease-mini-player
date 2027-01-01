//! 兼容层(PLAN R2): 旧路径 `ncm_service::netease::*`.
//!
//! 实现已按域搬到 `content::netease`(内容面)与 `social`(评论域, 含 `thread_id_for`)。
//! R3 起模块本身降为 `pub(crate)`(唯一的外部消费者 `ncm-ffi` 已改走
//! `Core::builtin_account()`), 对外路径统一是 `ncm_service::NeteaseProvider` /
//! `ncm_service::thread_id_for` —— 这两条 `pub use` 就是 `lib.rs` 的显式再导出源。

pub use crate::content::netease::NeteaseProvider;
pub use crate::social::thread_id_for;
