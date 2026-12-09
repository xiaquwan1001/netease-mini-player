//! 缓存域: 只读响应缓存(端点白名单 + TTL)与「我喜欢的音乐」曲目层缓存.
//!
//! 名字说明(PLAN R2 裁定): `cache` 这一层是**响应缓存**域; 音频缓存已搬到
//! `media::audio_cache`, 但 `ncm_service::cache::{AudioCache, level_hint, remember_level}`
//! 对 `ncm-ffi`/`ncm-cli` 保持可用, 故在下面 `pub use` 一层(见
//! `.pi/plans/order-lazy-ia-20261209/audit/d-backend.md` §3 的目标模块表).

pub(crate) mod liked_cache;
pub(crate) mod read_cache;

pub use crate::media::audio_cache::*;
