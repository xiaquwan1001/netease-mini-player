//! 收藏(红心)与歌单: 红心状态、我的歌单、歌单增删改、收藏到歌单.
//!
//! 拆分自原 api.rs (2026-11-20 架构审计 7.2: 单文件按域拆开),
//! 函数签名与行为与原文件逐字一致, 只是搬家。
//! 本文件里的 #[frb(mirror(..))] 就是 Dart 侧的类定义 -- 改这里 = 改 Dart API。

pub(crate) use super::*;

// ---------------- 收藏(红心)与歌单 ----------------

/// 歌单(列表项): 直接镜像 domain 类型 `Playlist`.
#[frb(mirror(Playlist))]
pub struct _Playlist {
    pub id: u64,
    pub name: String,
    pub cover_url: Option<String>,
    pub track_count: u64,
    /// 是否"我喜欢的音乐"
    pub special: bool,
    /// 是否"我收藏的"(true = 收藏, false = 创建)
    pub subscribed: bool,
}

/// "我喜欢的音乐"里的曲目 id(红心状态的唯一真相)
pub async fn liked_ids() -> Result<Vec<u64>, FfiError> {
    let ids = routed_call(Capability::Playlist, |p| {
        Box::pin(async move { p.liked_ids().await })
    })
    .await?;
    Ok(ids.into_iter().map(|t| t.0).collect())
}

/// 红心/取消红心(需登录)
pub async fn set_liked(track_id: u64, liked: bool) -> Result<bool, FfiError> {
    ffi_forward!(
        Capability::Playlist,
        provider.set_like(ncm_domain::TrackId::new(track_id), liked)
    )
}

/// 我的歌单(含"我喜欢的音乐")
pub async fn my_playlists() -> Result<Vec<Playlist>, FfiError> {
    ffi_forward!(Capability::Playlist, provider.user_playlists())
}

/// 某个歌单的曲目
pub async fn playlist_songs(playlist_id: u64) -> Result<Vec<SongDto>, FfiError> {
    ffi_forward!(
        Capability::Playlist,
        provider.playlist_songs(playlist_id),
        map_each song_dto
    )
}

/// 一页曲目(展示序): `offset`/`limit`/`descending` 都由分页 API 解释,
/// 返回的 `songs` 已是当前展示顺序(调用方不需要再反转)。
pub struct PlaylistSongPageDto {
    pub songs: Vec<SongDto>,
    /// 回显请求 offset(展示序下标)
    pub offset: u32,
    /// 可枚举曲目总数 = `trackIds.length`(不是 `trackCount`, 后者含已下架曲目)
    pub total: u32,
    /// 本页之后还有没有条目(只按 trackIds 算, 与 `missing` 无关)
    pub has_more: bool,
    /// 本页被上游丢掉的曲目数(>0 时调用方可续拉一页补满)
    pub missing: u32,
}

/// 单页上限: vendor 的 `song/detail` 一次最多吃 500 个逗号分隔 id
const MAX_SONG_PAGE: u32 = 500;

fn playlist_song_page_dto(page: ncm_provider::SongPage) -> PlaylistSongPageDto {
    PlaylistSongPageDto {
        songs: page.songs.into_iter().map(song_dto).collect(),
        offset: page.offset,
        total: page.total,
        has_more: page.has_more,
        missing: page.missing,
    }
}

/// 歌单曲目一页(展示序)。
///
/// `offset` 是**当前展示顺序**里的下标: `descending = true` 时 `offset = 0` 是最后一页,
/// 页内仍按展示序排。`limit` 夹在 1..=[`MAX_SONG_PAGE`]; `offset` 越界返回空页
/// (`has_more = false`), 不报错。
pub async fn playlist_songs_page(
    playlist_id: u64,
    offset: u32,
    limit: u32,
    descending: bool,
) -> Result<PlaylistSongPageDto, FfiError> {
    let limit = limit.clamp(1, MAX_SONG_PAGE);
    ffi_forward!(
        Capability::Playlist,
        provider.playlist_songs_page(playlist_id, offset, limit, descending),
        map playlist_song_page_dto
    )
}

/// "我喜欢的音乐"一页(展示序): 正序 = 最新收藏在前(现状), 倒序 = 最早在前。
///
/// 取 id 顺序与回落(有序 id 空集 ⇒ likelist 顺序)**只有一份实现**:
/// `ncm_provider::Provider::liked_songs_page` 的默认实现。本层只夹 limit 与转 DTO,
/// 所以换 provider 覆盖时这里的回落也跟着换(PLAN §8 F1); 有序 id 的**错误原样上抛**,
/// 不再被静默当成空集(F3)。
pub async fn liked_songs_page(
    offset: u32,
    limit: u32,
    descending: bool,
) -> Result<PlaylistSongPageDto, FfiError> {
    let limit = limit.clamp(1, MAX_SONG_PAGE);
    ffi_forward!(
        Capability::Playlist,
        provider.liked_songs_page(offset, limit, descending),
        map playlist_song_page_dto
    )
}

/// 歌单内搜索: 正序 ID 决定成员和顺序, songs 只是已有详情, 不保证齐全。
pub struct PlaylistSearchSource {
    pub ids: Vec<u64>,
    pub songs: Vec<SongDto>,
}

pub async fn playlist_search_source(
    playlist_id: u64,
    special: bool,
) -> Result<PlaylistSearchSource, FfiError> {
    let (ids, songs) = routed_call(Capability::Playlist, |p| {
        Box::pin(async move {
            let ids = if special {
                p.liked_display_ids().await?
            } else {
                p.playlist_track_ids(playlist_id).await?
            };
            let seed = p.playlist_search_seed(playlist_id).await?;
            Ok((ids, seed))
        })
    })
    .await?;
    Ok(PlaylistSearchSource {
        ids,
        songs: songs.into_iter().map(song_dto).collect(),
    })
}

/// 只补缺失的 ID, 沿用分页的账号缓存、顺序还原和缺曲规则。
pub async fn playlist_search_batch(ids: Vec<u64>) -> Result<Vec<SongDto>, FfiError> {
    if ids.len() > MAX_SONG_PAGE as usize {
        return Err(FfiError::internal("playlist search batch exceeds 500"));
    }
    let page = routed_call(Capability::Playlist, |p| {
        let ids = ids.clone();
        Box::pin(async move { p.song_page_from_ids(ids, 0, MAX_SONG_PAGE, false).await })
    })
    .await?;
    Ok(page.songs.into_iter().map(song_dto).collect())
}

/// "我喜欢的音乐"曲目详情(按收藏时间从新到旧)
///
/// 回落语义与 [`liked_songs_page`] 对齐(`Provider::liked_songs_page` 的默认实现):
/// **只有**有序结果为空集时才回落 likelist 顺序; 有序查询的其它错误(网络/风控/鉴权)
/// 原样上抛, 不再吞成空集(否则真实错因会被 likelist 的结果或错误盖住)。
/// 老 provider 没有有序能力(`unsupported`)时仍回落 likelist 顺序。
pub async fn liked_songs() -> Result<Vec<SongDto>, FfiError> {
    // 多步拼装(有序查询 → likelist 回落 → 分块取详情), 故保留 route_target.
    let provider = route_target(Capability::Playlist)?;
    liked_songs_of(&*provider).await
}

/// [`liked_songs`] 的 provider 侧实现(拆出来便于用 stub provider 单测错误语义)。
async fn liked_songs_of(provider: &dyn ncm_provider::Provider) -> Result<Vec<SongDto>, FfiError> {
    // 优先用歌单详情的 addTime(真实收藏时间)排序; 空集/老 provider 才回落 likelist 顺序
    match provider.liked_songs_ordered().await {
        Ok(songs) if !songs.is_empty() => return Ok(songs.into_iter().map(song_dto).collect()),
        Ok(_) => {}
        Err(e) if e.kind == ncm_provider::ProviderErrorKind::Unsupported => {}
        Err(e) => return Err(FfiError::from(e)),
    }
    let ids = provider.liked_ids().await.map_err(FfiError::from)?;
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    // 先把 id 拼成一次详情请求(vendor 的 song_detail 只认逗号分隔), 分块避免 URL 过长
    // 详情接口不保证按请求顺序返回(还可能缺曲), 用 id→Song 映射按 likelist 顺序还原
    let mut by_id: std::collections::HashMap<u64, ncm_domain::Song> =
        std::collections::HashMap::new();
    for chunk in ids.chunks(500) {
        let joined = chunk
            .iter()
            .map(|t| t.0.to_string())
            .collect::<Vec<_>>()
            .join(",");
        let detail = provider
            .songs_detail(&joined)
            .await
            .map_err(FfiError::from)?;
        for s in detail {
            by_id.insert(s.id.0, s);
        }
    }
    Ok(ids
        .iter()
        .filter_map(|t| by_id.remove(&t.0))
        .map(song_dto)
        .collect())
}

/// 新建歌单(需登录), 返回新歌单 id. privacy: 0=公开 10=私密
pub async fn create_playlist(name: String, privacy: u32) -> Result<u64, FfiError> {
    let name = name.as_str();
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.create_playlist(name, privacy as u8)
    )
}

/// 删除歌单(需登录, 且只能删自己的)
pub async fn delete_playlist(playlist_id: u64) -> Result<bool, FfiError> {
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.delete_playlist(playlist_id)
    )
}

/// 改歌单名
pub async fn rename_playlist(playlist_id: u64, name: String) -> Result<bool, FfiError> {
    let name = name.as_str();
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.rename_playlist(playlist_id, name)
    )
}

/// 改歌单简介
pub async fn update_playlist_desc(playlist_id: u64, desc: String) -> Result<bool, FfiError> {
    let desc = desc.as_str();
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.update_playlist_desc(playlist_id, desc)
    )
}

/// 把一首歌移出歌单(需登录)
pub async fn remove_from_playlist(playlist_id: u64, track_id: u64) -> Result<bool, FfiError> {
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.remove_track(playlist_id, ncm_domain::TrackId::new(track_id))
    )
}

/// 每日推荐"不感兴趣"(需登录)
pub async fn dislike_recommend_song(song_id: u64) -> Result<bool, FfiError> {
    ffi_forward!(
        Capability::DailyRecommend,
        provider.dislike_recommend_song(song_id)
    )
}

// ---------------- 单曲详情(按 id) ----------------

/// 按 id 取单曲详情. 取不到(没版权/已下架/上游缺曲) ⇒ `Ok(None)`, 不是错误.
///
/// 上游只有批量端点(`/api/v3/song/detail?ids=`), 而且**不保证按请求顺序返回**、也可能
/// 整首缺失 ⇒ 必须自己按 id 捞那一条(不能取 `[0]`).
///
/// 走 `routed_call(Capability::Search, …)` 而不是 `route_target`:
/// `ReadProvider::songs_detail` 的默认实现是 `unsupported`, 只实现 search 的插件 provider
/// 会直接报错; `routed_call` 才是仓库的统一口径(插件先试、插件侧失败回落内置).
///
/// 成本提醒: `songs_detail` 的 body 带**按账号算的 `privileges`** ⇒ 不进缓存
/// (见 `NeteaseProvider::songs_detail` 的注释), 每次点一首 = 1 次
/// `/api/v3/song/detail` + 1 次取链, 属风控敏感路径; 不要在这里加预取/批量.
pub async fn song_detail(song_id: u64) -> Result<Option<SongDto>, FfiError> {
    if song_id == 0 {
        return Ok(None);
    }
    let ids = song_id.to_string();
    let songs = routed_call(Capability::Search, |p| {
        let ids = ids.clone();
        Box::pin(async move { p.songs_detail(&ids).await })
    })
    .await?;
    Ok(pick_song_by_id(songs, song_id).map(song_dto))
}

/// 从"可乱序/可缺曲"的详情列表里按 id 取那一条(纯函数, 便于单测).
fn pick_song_by_id(mut songs: Vec<ncm_domain::Song>, song_id: u64) -> Option<ncm_domain::Song> {
    let at = songs.iter().position(|s| s.id.0 == song_id)?;
    Some(songs.swap_remove(at))
}

#[cfg(test)]
mod song_detail_tests {
    use super::pick_song_by_id;
    use ncm_domain::{Song, TrackId};

    fn song(id: u64, name: &str) -> Song {
        Song {
            id: TrackId::new(id),
            name: name.to_string(),
            artists: Vec::new(),
            album: None,
            duration_ms: 0,
            fee: None,
            playable: true,
        }
    }

    /// 上游批量端点不保证顺序: 按 id 捞, 不能取 `[0]`.
    #[test]
    fn picks_requested_song_regardless_of_order() {
        let songs = vec![song(11, "别的"), song(22, "要的"), song(33, "另一个")];
        let hit = pick_song_by_id(songs, 22).expect("22 在列表里");
        assert_eq!(hit.id.0, 22);
        assert_eq!(hit.name, "要的");
    }

    /// id 不存在(下架/无版权/上游缺曲) ⇒ None, 不是"回第一条".
    #[test]
    fn returns_none_when_id_absent() {
        let songs = vec![song(11, "别的")];
        assert!(pick_song_by_id(songs, 999).is_none());
        // 空列表同样 None, 不 panic
        assert!(pick_song_by_id(Vec::new(), 999).is_none());
    }
}

#[cfg(test)]
mod liked_songs_error_tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use ncm_domain::{SearchPage, Song, StreamUrl, TrackId};
    use ncm_provider::{
        BoxFuture, Capability, LyricProvider, PlaylistReadProvider, Provider, ProviderError,
        ProviderErrorKind, ProviderResult, ReadProvider, SearchQuery, SongUrlRequest,
    };

    use super::liked_songs_of;

    fn song(id: u64) -> Song {
        Song {
            id: TrackId::new(id),
            name: format!("song-{id}"),
            artists: Vec::new(),
            album: None,
            duration_ms: 0,
            fee: None,
            playable: true,
        }
    }

    /// stub provider: `liked_songs_ordered` 可配置失败/结果; `liked_ids` 记被问次数.
    struct LikedStub {
        ordered: Vec<Song>,
        ordered_err: Option<ProviderError>,
        likelist_ids: Vec<u64>,
        details: Vec<Song>,
        likelist_calls: AtomicUsize,
    }

    impl LikedStub {
        fn new(
            ordered: Vec<Song>,
            ordered_err: Option<ProviderError>,
            likelist_ids: &[u64],
            details: &[u64],
        ) -> Self {
            Self {
                ordered,
                ordered_err,
                likelist_ids: likelist_ids.to_vec(),
                details: details.iter().copied().map(song).collect(),
                likelist_calls: AtomicUsize::new(0),
            }
        }

        fn likelist_calls(&self) -> usize {
            self.likelist_calls.load(Ordering::SeqCst)
        }
    }

    impl ReadProvider for LikedStub {
        fn search<'a>(&'a self, _q: &'a SearchQuery) -> BoxFuture<'a, ProviderResult<SearchPage>> {
            Box::pin(async { Err(ProviderError::unsupported("stub")) })
        }

        fn song_url<'a>(
            &'a self,
            _r: &'a SongUrlRequest,
        ) -> BoxFuture<'a, ProviderResult<StreamUrl>> {
            Box::pin(async { Err(ProviderError::unsupported("stub")) })
        }

        fn songs_detail<'a>(&'a self, ids: &'a str) -> BoxFuture<'a, ProviderResult<Vec<Song>>> {
            let wanted: Vec<u64> = ids
                .split(',')
                .filter_map(|s| s.trim().parse::<u64>().ok())
                .collect();
            Box::pin(async move {
                Ok(wanted
                    .iter()
                    .filter_map(|id| self.details.iter().find(|s| s.id.0 == *id).cloned())
                    .collect())
            })
        }
    }

    impl PlaylistReadProvider for LikedStub {
        fn liked_ids<'a>(&'a self) -> BoxFuture<'a, ProviderResult<Vec<TrackId>>> {
            self.likelist_calls.fetch_add(1, Ordering::SeqCst);
            let ids = self.likelist_ids.clone();
            Box::pin(async move { Ok(ids.into_iter().map(TrackId::new).collect()) })
        }

        fn liked_songs_ordered(&self) -> BoxFuture<'_, ProviderResult<Vec<Song>>> {
            let ordered = self.ordered.clone();
            let err = self.ordered_err.clone();
            Box::pin(async move {
                match err {
                    Some(e) => Err(e),
                    None => Ok(ordered),
                }
            })
        }
    }

    impl LyricProvider for LikedStub {
        fn lyric<'a>(
            &'a self,
            _track: TrackId,
        ) -> BoxFuture<'a, ProviderResult<ncm_domain::Lyric>> {
            Box::pin(async { Err(ProviderError::unsupported("stub")) })
        }
    }

    impl Provider for LikedStub {
        fn id(&self) -> &'static str {
            "liked-stub"
        }
        fn name(&self) -> &str {
            "LikedStub"
        }
        fn capabilities(&self) -> &'static [Capability] {
            &[Capability::Playlist]
        }
    }

    ncm_provider::impl_default_caps!(
        LikedStub,
        RecommendProvider,
        PlaylistWriteProvider,
        CommentProvider,
        AccountProvider,
        ArtistAlbumProvider,
        RadioProvider,
        CommunityProvider,
        VipProvider,
        CloudProvider,
        MessageProvider
    );

    /// C2: 有序查询报网络错误 ⇒ 必须同 kind 上抛, 不许回落 likelist 盖住错因.
    #[tokio::test]
    async fn liked_songs_propagates_ordered_network_error() {
        let stub = LikedStub::new(
            Vec::new(),
            Some(ProviderError::network("网络断了")),
            &[9, 8],
            &[8, 9],
        );
        let err = match liked_songs_of(&stub).await {
            Ok(list) => panic!("网络错误必须上抛, 却回了 {} 条", list.len()),
            Err(e) => e,
        };
        assert_eq!(err.kind, ProviderErrorKind::Network.as_str());
        assert_eq!(err.detail, "网络断了", "错误细节原样保留");
        assert!(err.retryable);
        assert_eq!(stub.likelist_calls(), 0, "非空集错误不许回落 likelist");
    }

    /// 有序结果为空集 ⇒ 仍按原语义回落 likelist 顺序.
    #[tokio::test]
    async fn liked_songs_falls_back_to_likelist_when_ordered_is_empty() {
        let stub = LikedStub::new(Vec::new(), None, &[7, 5], &[5, 7]);
        let list = liked_songs_of(&stub).await.expect("空集回落应成功");
        assert_eq!(
            list.iter().map(|s| s.id).collect::<Vec<_>>(),
            vec![7, 5],
            "空集时顺序真相 = likelist 顺序"
        );
        assert_eq!(stub.likelist_calls(), 1);
    }

    /// 老 provider 不具备有序能力(`unsupported`) ⇒ 回落 likelist 顺序.
    #[tokio::test]
    async fn liked_songs_falls_back_on_unsupported_ordered() {
        let stub = LikedStub::new(
            Vec::new(),
            Some(ProviderError::unsupported("no liked songs")),
            &[5],
            &[5],
        );
        let list = liked_songs_of(&stub).await.expect("unsupported 回落应成功");
        assert_eq!(list.iter().map(|s| s.id).collect::<Vec<_>>(), vec![5]);
        assert_eq!(stub.likelist_calls(), 1);
    }

    /// 有序结果非空 ⇒ 直接用有序结果, 不碰 likelist.
    #[tokio::test]
    async fn liked_songs_uses_ordered_songs_when_present() {
        let stub = LikedStub::new(vec![song(3), song(2)], None, &[2, 3], &[2, 3]);
        let list = liked_songs_of(&stub).await.expect("有序结果应直接返回");
        assert_eq!(list.iter().map(|s| s.id).collect::<Vec<_>>(), vec![3, 2]);
        assert_eq!(stub.likelist_calls(), 0);
    }
}
