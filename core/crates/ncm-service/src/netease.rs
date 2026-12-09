//! 兼容层(PLAN R2): 旧路径 `ncm_service::netease::*`.
//!
//! 实现已按域搬到 `content::netease`(内容面)与 `social`(评论域, 含 `thread_id_for`)。
//! 这一层只为"不动 ffi/cli 的 `use ncm_service::...`"保留一期, 外部可见性等 R3 再收。

pub use crate::content::netease::NeteaseProvider;
pub use crate::social::thread_id_for;
