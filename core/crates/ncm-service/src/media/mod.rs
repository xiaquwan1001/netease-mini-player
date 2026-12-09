//! 媒体域: 音频缓存/下载加固、逐字歌词(TTML)抓取与打分、云盘分片上传.
//!
//! 旧路径兼容:`src/cache.rs` 时代的三项(`AudioCache`/`level_hint`/`remember_level`)
//! 由 `crate::cache` 继续导出, 其余旧路径见各单行兼容层(`ttml_source.rs` / `cloud_chunk.rs`).

pub(crate) mod audio_cache;
pub(crate) mod cloud_chunk;
pub(crate) mod ttml_source;
