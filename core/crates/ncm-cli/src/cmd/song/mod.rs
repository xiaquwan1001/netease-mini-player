//! 歌曲域命令: url / play / detail / 红心/喜欢 / 新歌新专辑 / 最近播放 / 心动模式等.

mod detail;
mod library;
mod recent;
mod url;

pub(crate) use detail::{detail, hotcomments, level};
pub(crate) use library::{heart, like, liked, likedorder};
pub(crate) use recent::{album_newest, newsongs, recent};
pub(crate) use url::{play, url};
