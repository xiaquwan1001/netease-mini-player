//! 落盘域: 原子写(fsync)/私有权限写 + 数据目录契约与一次性迁移.
//!
//! 旧路径 `crate::fsutil` 由 `src/fsutil.rs` 的 `pub use` 兼容层保持可用.

pub(crate) mod fsutil;
