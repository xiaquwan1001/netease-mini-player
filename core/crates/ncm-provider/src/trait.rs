//! `Provider` trait 本体: 能力 trait 的组合面(不再是 131 方法的 god trait)。
//!
//! 方法按语义域拆到 `crate::caps` 的 13 个能力 trait 里, 本文件只留
//! 身份 + 能力声明这 4 个核心方法, 再用超 trait 组合回来:
//!
//! ```text
//! pub trait Provider: ReadProvider + LyricProvider + ... {}
//! ```
//!
//! 所以 `dyn Provider` / `P: Provider` 上的调用点、方法签名、FFI 导出**全部不变**
//! (超 trait 的方法在 trait object 与泛型约束上都可直接调用);
//! 能力声明(`Capability`)仍是路由的唯一依据, 与 trait 形状无关 —— trait 拆分只是为了让
//! 实现侧与消费侧能只依赖自己需要的那一组方法。
//!
//! 入参类型(`SearchQuery`/`SongUrlRequest`/`RankingPeriod`/`BoxFuture`)在 `params` 模块。

use crate::capability::Capability;
use crate::caps::{
    page_has_more, page_window, AccountProvider, ArtistAlbumProvider, CloudProvider,
    CommentProvider, CommunityProvider, LyricProvider, MessageProvider, PlaylistReadProvider,
    PlaylistWriteProvider, RadioProvider, ReadProvider, RecommendProvider, SongPage, VipProvider,
};
use crate::error::ProviderResult;
use crate::params::BoxFuture;
use ncm_domain::Song;
use std::collections::{HashMap, VecDeque};

/// 音源 provider: 身份 + 能力声明 + 13 个能力域(`caps`)的超 trait 组合。
pub trait Provider:
    Send
    + Sync
    + ReadProvider
    + LyricProvider
    + RecommendProvider
    + PlaylistReadProvider
    + PlaylistWriteProvider
    + CommentProvider
    + AccountProvider
    + ArtistAlbumProvider
    + RadioProvider
    + CommunityProvider
    + VipProvider
    + CloudProvider
    + MessageProvider
{
    fn id(&self) -> &'static str;
    fn name(&self) -> &str;
    fn capabilities(&self) -> &'static [Capability];

    fn supports(&self, cap: Capability) -> bool {
        self.capabilities().contains(&cap)
    }

    /// provider 自己声明的"我支持哪些平台代号"(插件脚本的 `send('inited', {sources})`)。
    ///
    /// 内置 provider 恒为空; 插件按脚本握手给 `wy/kw/tx/...`。**只用于展示与诊断** ——
    /// 路由判定不看它(能力面由 [`Self::capabilities`] 决定), 免得脚本乱声明就改路由。
    fn declared_sources(&self) -> Vec<String> {
        Vec::new()
    }

    /// 取走 provider 侧累计的诊断日志(插件脚本的 `lx.log` / `console.*`)。
    ///
    /// 缺省是空(内置 provider 不攒日志); 有日志通道的实现自己覆盖。
    /// **取走语义**: 同一批日志不会交付两次 —— 调用方是「按需拉取」而不是后台轮询。
    fn take_logs(&self) -> Vec<String> {
        Vec::new()
    }

    /// 把一串**有序 id** 切成"展示序的一页"并补本页详情 ——
    /// [`Self::playlist_songs_page`] / [`Self::liked_songs_page`] 的共同实现。
    ///
    /// 顺序真相(正序/倒序的原始序列)在外面: 这里只管窗口、批量取详情、缺曲计数。
    /// `offset` 是当前展示顺序里的下标, 页内顺序也是展示顺序。
    fn song_page_from_ids<'a>(
        &'a self,
        ids: Vec<u64>,
        offset: u32,
        limit: u32,
        descending: bool,
    ) -> BoxFuture<'a, ProviderResult<SongPage>> {
        Box::pin(async move {
            let total = ids.len();
            let total32 = u32::try_from(total).unwrap_or(u32::MAX);
            let (start, end, reversed) = page_window(total, offset, limit, descending);
            let has_more = page_has_more(total, offset, limit);
            let mut wanted = ids[start..end].to_vec();
            if reversed {
                wanted.reverse();
            }
            if wanted.is_empty() {
                return Ok(SongPage {
                    songs: Vec::new(),
                    offset,
                    total: total32,
                    has_more,
                    missing: 0,
                });
            }
            let joined = wanted
                .iter()
                .map(u64::to_string)
                .collect::<Vec<_>>()
                .join(",");
            let details = self.song_page_details(&joined).await?;
            // 详情接口不保证按请求顺序返回(还可能缺曲): 按 wanted 的顺序还原,
            // 对不上的条数就是本页的 `missing`.
            //
            // 同一 id 在 id 序列里出现多次时(脏 trackIds, 现网几乎不可能)**每处都要给一条** ——
            // 旧的全量路径会回重复曲。一张 `id -> Song` 表办不到(第二次取值时表里已经空了,
            // 第二条会被错记成缺曲), 所以按 id 存一个队列, 每次 `pop_front` 一条。
            let mut by_id: HashMap<u64, VecDeque<Song>> = HashMap::new();
            for s in details {
                by_id.entry(s.id.0).or_default().push_back(s);
            }
            let songs: Vec<Song> = wanted
                .iter()
                .filter_map(|id| by_id.get_mut(id).and_then(VecDeque::pop_front))
                .collect();
            let missing = u32::try_from(wanted.len() - songs.len()).unwrap_or(u32::MAX);
            Ok(SongPage {
                songs,
                offset,
                total: total32,
                has_more,
                missing,
            })
        })
    }

    /// 歌单曲目的一页(展示序二分页 API)。
    ///
    /// 默认实现 = [`PlaylistReadProvider::playlist_track_ids`] 定序 + [`ReadProvider::songs_detail`]
    /// 取本页详情; 换实现若另有更省的取法可自己覆盖。
    fn playlist_songs_page<'a>(
        &'a self,
        playlist_id: u64,
        offset: u32,
        limit: u32,
        descending: bool,
    ) -> BoxFuture<'a, ProviderResult<SongPage>> {
        Box::pin(async move {
            let ids = self.playlist_track_ids(playlist_id).await?;
            self.song_page_from_ids(ids, offset, limit, descending)
                .await
        })
    }

    /// 搜索索引和分页共用同一份正序 ID, 回落不能各写一份。
    fn liked_display_ids(&self) -> BoxFuture<'_, ProviderResult<Vec<u64>>> {
        Box::pin(async move {
            let ids = self.liked_song_ids_ordered().await?;
            if ids.is_empty() {
                Ok(self.liked_ids().await?.into_iter().map(|t| t.0).collect())
            } else {
                Ok(ids)
            }
        })
    }

    /// "我喜欢的音乐"的一页(展示序); 顺序真相来自
    /// [`PlaylistReadProvider::liked_song_ids_ordered`](最新收藏在前)。
    ///
    /// 回落规则只有一条: 有序 id 是**空集**时退回 [`PlaylistReadProvider::liked_ids`]
    /// 的 likelist 顺序(老 provider / 匿名会话给不出 `trackIds[].at`)。有序序列的
    /// **错误原样上抛** —— 以前 FFI 自己重写这段时把网络错误也当空集吞掉, 真实错因会被
    /// likelist 的结果或它的错误盖住(PLAN §8 F1/F3)。
    fn liked_songs_page(
        &self,
        offset: u32,
        limit: u32,
        descending: bool,
    ) -> BoxFuture<'_, ProviderResult<SongPage>> {
        Box::pin(async move {
            let ids = self.liked_display_ids().await?;
            self.song_page_from_ids(ids, offset, limit, descending)
                .await
        })
    }
}
