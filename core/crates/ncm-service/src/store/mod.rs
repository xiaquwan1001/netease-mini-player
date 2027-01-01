//! 本地状态域: 搜索/播放历史 + 逐曲响度(LUFS)快照.
//!
//! 旧路径 `crate::history` / `crate::loudness_store` 由同名单行兼容层保持可用.

pub(crate) mod history;
pub(crate) mod loudness_store;
