//! `PlaylistReadProvider` — 歌单/喜欢列表/听歌排行 只读。
//!
//! 归类口径与拆分理由见 `docs/remaining-batches.md` §12.2;
//! 组合面仍是 `crate::r#trait::Provider`(超 trait), 调用点不变.

use crate::error::{ProviderError, ProviderResult};
use crate::params::{BoxFuture, RankingPeriod};
use ncm_domain::{PlayRankEntry, Playlist, PlaylistCategory, PlaylistDetail, Song, TrackId};

/// 歌单 / "我喜欢的音乐"的**一页曲目**, 顺序 = 当前展示顺序(调用方不需要再反转).
pub struct SongPage {
    pub songs: Vec<Song>,
    /// 回显请求的 `offset`(展示序下标), 供调用方校验页码漂移
    pub offset: u32,
    /// 可枚举曲目总数 = `trackIds.length`(**不是** `trackCount`: 后者含已下架曲目)
    pub total: u32,
    /// 本页之后还有没有条目 —— 只按 `trackIds` 算, 与本页实际回来几首无关
    pub has_more: bool,
    /// 本页被上游丢掉的曲目数(`songs` 比本页消费的 id 少几条)
    pub missing: u32,
}

/// 展示序窗口 → `trackIds` 上的半开区间 `[start, end)` + 页内要不要反转.
///
/// `offset` 是**当前展示顺序**里的下标: 倒序时 `offset = 0` 对应 `trackIds` 的最后一页,
/// 页内仍按展示序排(最新的那条在前), 所以调用方翻页恒为 0, 1, 2… 且不用自己反转.
pub(crate) fn page_window(
    total: usize,
    offset: u32,
    limit: u32,
    descending: bool,
) -> (usize, usize, bool) {
    let offset = offset as usize;
    if offset >= total {
        return (0, 0, descending);
    }
    // 尾页可能不足 limit: 先按"展示序还剩几条"截断, 再折算成 trackIds 上的起点
    let take = (total - offset).min(limit as usize);
    let start = if descending {
        total - offset - take
    } else {
        offset
    };
    (start, start + take, descending)
}

/// `offset` 之后还有没有条目: 只按 `trackIds` 总数算 —— 本页少回几首(`missing`)不影响
/// 下一页的 `offset` 前进量(前进量恒为请求的 `limit`).
pub(crate) fn page_has_more(total: usize, offset: u32, limit: u32) -> bool {
    (offset as usize).saturating_add(limit as usize) < total
}

pub trait PlaylistReadProvider: Send + Sync {
    /// 当前账号的歌单列表(含"我喜欢的音乐")
    fn user_playlists<'a>(&'a self) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async { Err(ProviderError::unsupported("no playlists")) })
    }

    /// 任意用户的公开歌单(不需要登录).
    fn user_playlists_of<'a>(
        &'a self,
        _uid: u64,
        _limit: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async { Err(ProviderError::unsupported("no user playlists")) })
    }

    /// 某个歌单的曲目
    fn playlist_songs<'a>(&'a self, _playlist_id: u64) -> BoxFuture<'a, ProviderResult<Vec<Song>>> {
        Box::pin(async { Err(ProviderError::unsupported("no playlist songs")) })
    }

    /// 某个歌单的曲目 **id 序列**(服务端顺序, 即歌单顺序).
    ///
    /// 分页 API 的定序依据: 一次取全 id(`>1000` 首也不截断), 再按页取详情.
    fn playlist_track_ids<'a>(
        &'a self,
        _playlist_id: u64,
    ) -> BoxFuture<'a, ProviderResult<Vec<u64>>> {
        Box::pin(async { Err(ProviderError::unsupported("no playlist track ids")) })
    }

    /// 已随歌单响应返回的曲目详情(可不完整)。不支持的 provider 不额外拉详情。
    fn playlist_search_seed(&self, _playlist_id: u64) -> BoxFuture<'_, ProviderResult<Vec<Song>>> {
        Box::pin(async { Ok(Vec::new()) })
    }

    /// 歌单详情(歌单页头部信息)
    fn playlist_detail(&self, _playlist_id: u64) -> BoxFuture<'_, ProviderResult<PlaylistDetail>> {
        Box::pin(async { Err(ProviderError::unsupported("no playlist detail")) })
    }

    /// 歌单分类(语种/风格/场景/情感/主题)
    fn playlist_categories(&self) -> BoxFuture<'_, ProviderResult<Vec<PlaylistCategory>>> {
        Box::pin(async { Err(ProviderError::unsupported("no playlist categories")) })
    }

    /// 某个分类下的歌单(按热度/最新排序, 支持 offset 翻页)
    fn playlists_by_category<'a>(
        &'a self,
        _cat: &'a str,
        _limit: u32,
        _offset: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async { Err(ProviderError::unsupported("no category playlists")) })
    }

    /// 精品歌单(编辑精选)
    fn high_quality_playlists<'a>(
        &'a self,
        _cat: &'a str,
        _limit: u32,
    ) -> BoxFuture<'a, ProviderResult<Vec<Playlist>>> {
        Box::pin(async { Err(ProviderError::unsupported("no high quality playlists")) })
    }

    /// "我喜欢的音乐"里的曲目 id(用于红心状态)
    fn liked_ids<'a>(&'a self) -> BoxFuture<'a, ProviderResult<Vec<TrackId>>> {
        Box::pin(async { Err(ProviderError::unsupported("no liked ids")) })
    }

    /// "我喜欢的音乐"曲目, 按收藏时间从新到旧(服务端 addTime 排序).
    fn liked_songs_ordered(&self) -> BoxFuture<'_, ProviderResult<Vec<Song>>> {
        Box::pin(async { Err(ProviderError::unsupported("no liked songs")) })
    }

    /// "我喜欢的音乐"曲目 **id 序列**, 最新收藏在前 —— 与 [`Self::liked_songs_ordered`]
    /// 同一套 `trackIds[].at` 排序, 只是不取详情.
    fn liked_song_ids_ordered(&self) -> BoxFuture<'_, ProviderResult<Vec<u64>>> {
        Box::pin(async { Err(ProviderError::unsupported("no liked song ids")) })
    }

    /// 听歌排行(需要登录): 全部时间 / 最近一周. 顺序即名次.
    fn play_ranking(
        &self,
        _period: RankingPeriod,
    ) -> BoxFuture<'_, ProviderResult<Vec<PlayRankEntry>>> {
        Box::pin(async { Err(ProviderError::unsupported("no play ranking")) })
    }

    /// 他人常听排行: 与 [`play_ranking`](Self::play_ranking) 同一端点, 但 uid 由调用方给.
    /// 对方没公开/没有记录时返回**空列表**(不报错), 让 UI 显示"暂无数据".
    fn play_ranking_of(
        &self,
        _uid: u64,
        _period: RankingPeriod,
    ) -> BoxFuture<'_, ProviderResult<Vec<PlayRankEntry>>> {
        Box::pin(async { Err(ProviderError::unsupported("no user play ranking")) })
    }
}
