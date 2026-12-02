//! 歌曲域命令: url / play / detail / 红心/喜欢 / 新歌新专辑 / 最近播放 / 心动模式等.

mod detail;
mod library;
mod recent;
mod url;

pub(crate) use detail::{detail, hotcomments, level};
pub(crate) use library::{heart, like, liked, likedorder};
pub(crate) use recent::{album_newest, newsongs, recent};
pub(crate) use url::{play, url};

use super::{announce, provider, Args, BoxErr};
use ncm_domain::{StreamUrl, TrackId};
use ncm_provider::{AudioLevel, Capability, SongUrlRequest};
use ncm_service::Core;

/// url / play 共用的取链: `--level` 解析 + `Capability::SongUrl` provider + `song_url`.
/// 命令面(参数/输出)各自保留, 只归并「怎么拿到直链」这一层.
async fn fetch_stream(core: &Core, id: u64, args: &Args) -> Result<StreamUrl, BoxErr> {
    let level = args
        .value("--level")
        .as_deref()
        .and_then(AudioLevel::parse)
        .unwrap_or_default();
    let p = provider(core, Capability::SongUrl)?;
    announce(core);
    Ok(p.song_url(&SongUrlRequest {
        track: TrackId::new(id),
        level,
        meta: None,
    })
    .await?)
}
