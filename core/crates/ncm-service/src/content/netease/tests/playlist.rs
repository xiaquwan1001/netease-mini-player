//! 歌单读写/分类/详情/最近播放相关单测.

use crate::content::netease::*;
use ncm_provider::ProviderErrorKind;
use serde_json::json;

/// ---- 歌单写接口 parse(2026-11-10 实测样例, 见 docs/archive/api-notes-full-20261119.md) ----
#[test]
fn created_playlist_from_top_level_id() {
    let body = json!({"code":200,"id":18580697682u64,"playlist":{"adType":0,"anonimous":false,
            "id":18580697682u64,"name":"B7抓包临时歌单 20261110-023344","privacy":0,
            "trackCount":0,"userId":1822714196u64,"subscribedCount":0,"tags":[]}});
    let p = parse_created_playlist(&body).expect("应能解析");
    assert_eq!(p.id, 18580697682);
    assert_eq!(p.name, "B7抓包临时歌单 20261110-023344");
}

#[test]
fn created_playlist_falls_back_to_playlist_id() {
    // 防御老形态: 顶层缺 id 时回退 playlist.id
    let p =
        parse_created_playlist(&json!({"code":200,"playlist":{"id":12345678901u64,"name":"X"}}))
            .expect("应能解析");
    assert_eq!(p.id, 12345678901);
    assert_eq!(p.name, "X");
}

#[test]
fn created_playlist_none_when_no_id() {
    assert!(parse_created_playlist(&json!({"code":500,"msg":"请求异常"})).is_none());
    assert!(parse_created_playlist(&json!({"code":200,"id":0})).is_none());
}

#[test]
fn playlist_edit_add_ok_track_ids_is_string_not_array() {
    // 实测原文: trackIds 是数组 JSON 文本(字符串), count=2; 成功无 message
    let body = json!({"cloudCount":0,"code":200,"count":2,
            "coverImgId":"109951167894836691",
            "coverImgUrl":"http://p3.music.126.net/Pz4sEpA7nsiyIdIrswTx9A==/109951167894836691.jpg",
            "trackIds":"[186016,26305527]"});
    let r = parse_playlist_edit_result(&body);
    assert!(r.ok);
    assert_eq!(r.code, 200);
    assert_eq!(r.count, Some(2));
    assert_eq!(r.message, None);
}

#[test]
fn playlist_edit_delete_ok_without_message() {
    let r = parse_playlist_edit_result(&json!({"code":200,"data":null,"message":null,"msg":null}));
    assert!(r.ok);
    assert_eq!(r.code, 200);
    assert_eq!(r.count, None);
    assert_eq!(r.message, None);
}

#[test]
fn playlist_edit_failure_extracts_msg() {
    // 实测: UA/身份形态不配套时服务端回 500「请求异常」
    let r = parse_playlist_edit_result(&json!({"code":500,"msg":"请求异常，请稍后重试"}));
    assert!(!r.ok);
    assert_eq!(r.code, 500);
    assert_eq!(r.message.as_deref(), Some("请求异常，请稍后重试"));
}

#[test]
fn search_seed_only_reuses_tracks_with_privileges() {
    let body = json!({
        "playlist": {"tracks": [
            {"id":1,"name":"A","ar":[{"name":"Singer"}],"privilege":null},
            {"id":2,"name":"B","ar":[{"name":"Singer"}]},
            {"id":3,"name":"C","ar":[{"name":"Singer"}],"privilege":{"st":0}}
        ]},
        "privileges": [{"id":1,"st":-200}]
    });
    let songs = parse_playlist_seed(&body);
    assert_eq!(
        songs
            .iter()
            .map(|s| (s.id.0, s.playable))
            .collect::<Vec<_>>(),
        vec![(1, false), (3, true)]
    );
}

#[test]
fn playlist_detail_mapping() {
    let body = json!({
        "code": 200,
        "playlist": {
            "id": 9, "name": "歌单", "coverImgUrl": "http://p/pl.jpg",
            "description": "desc", "creator": {"nickname": "作者"},
            "trackCount": 30, "playCount": 999, "subscribed": true,
            "subscribedCount": 12, "shareCount": 3, "commentCount": 45,
            "tags": ["流行", "华语"]
        }
    });
    let d = parse_playlist_detail(&body).unwrap();
    assert_eq!(d.id, 9);
    assert_eq!(d.name, "歌单");
    assert_eq!(d.cover_url.as_deref(), Some("http://p/pl.jpg"));
    assert_eq!(d.creator_name, "作者");
    assert_eq!(d.track_count, 30);
    assert_eq!(d.play_count, 999);
    assert!(d.subscribed);
    assert_eq!(d.subscribed_count, 12);
    assert_eq!(d.comment_count, 45);
    assert_eq!(d.tags, vec!["流行".to_string(), "华语".to_string()]);
    // 缺 playlist 字段要报 NotFound 而不是 panic
    let err = parse_playlist_detail(&json!({"code": 200})).unwrap_err();
    assert_eq!(err.kind, ProviderErrorKind::NotFound);
}

#[test]
fn playlist_categories_mapping() {
    let body = json!({"code": 200,
    "categories": {"0": "语种", "1": "风格", "4": "主题"},
    "sub": [
        {"category": 1, "name": "流行"},
        {"category": 0, "name": "华语"},
        {"category": 4, "name": "综艺"},
        {"category": 0, "name": "欧美"}
    ]});
    let groups = parse_playlist_categories(&body);
    // 按 categories 的数字 key 排序: 语种 → 风格 → 主题, 空组被过滤
    assert_eq!(groups.len(), 3);
    assert_eq!(groups[0].group, "语种");
    assert_eq!(groups[0].subs, vec!["华语".to_string(), "欧美".to_string()]);
    assert_eq!(groups[1].group, "风格");
    assert_eq!(groups[1].subs, vec!["流行".to_string()]);
}

#[test]
fn playlists_and_albums_mapping() {
    let body = json!({"code": 200, "playlists": [
        {"id": 9, "name": "歌单一", "coverImgUrl": "https://p/c.jpg", "trackCount": 30}
    ]});
    let lists = parse_playlist_bucket(&body, "playlists");
    assert_eq!(lists.len(), 1);
    assert_eq!(lists[0].track_count, 30);

    let albums = json!({"code": 200, "data": [
        {"id": 5, "name": "专辑一", "picUrl": "https://p/a.jpg",
         "artist": {"id": 7, "name": "歌手"}, "size": 12},
        {"id": 6, "name": "专辑二", "picUrl": "yyimgs/rel",
         "artists": [{"name": "歌手B"}], "trackCount": 8}
    ]});
    let items = parse_album_items(&albums);
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].artist, "歌手");
    assert_eq!(items[0].track_count, 12);
    assert_eq!(items[1].artist, "歌手B");
    assert!(items[1].cover_url.is_none());
}

#[test]
fn daily_playlists_mapping() {
    let body = json!({"code": 200, "recommend": [
        {"id": 11, "name": "pl", "picUrl": "http://p/1.jpg", "trackCount": 30, "playCount": 99}
    ]});
    let lists = parse_recommend_playlists(&body);
    assert_eq!(lists.len(), 1);
    assert_eq!(lists[0].id, 11);
    assert_eq!(lists[0].cover_url.as_deref(), Some("http://p/1.jpg"));
    assert!(!lists[0].special);
}

/// 最近播放三类共用的外层形状: data.list[].data
#[test]
fn recent_bucket_unwraps_item_data() {
    let body = json!({
        "code": 200,
        "data": {
            "list": [
                {"data": {"id": 1, "name": "野泳", "artists": [{"name": "祝游会"}], "size": 7}},
                {"playCount": 3},
                {"data": {"id": 2, "name": "", "size": 1}}
            ]
        }
    });
    let items = recent_items(&body);
    assert_eq!(items.len(), 2, "没有 data 对象的条目要丢掉");
    let album = parse_album_item(&items[0]).unwrap();
    assert_eq!(album.name, "野泳");
    assert_eq!(album.artist, "祝游会");
    assert_eq!(album.track_count, 7);
    assert!(parse_album_item(&items[1]).is_none(), "空名称的专辑要跳过");
}

/// ---- 拆"创建 / 收藏": Playlist.subscribed(2026-11 车道 F) ----
#[test]
fn parse_playlist_reads_subscribed() {
    // 接口给的 `subscribed: true` = 我收藏的; false = 我创建的
    let sub = json!({"id": 11, "name": "收藏的", "trackCount": 3, "subscribed": true});
    assert!(parse_playlist(&sub).expect("应能解析").subscribed);
    let own = json!({"id": 12, "name": "创建的", "trackCount": 4, "subscribed": false});
    assert!(!parse_playlist(&own).expect("应能解析").subscribed);
    // 缺字段(部分端点不给)按创建侧处理, 不能当收藏
    let bare = json!({"id": 13, "name": "没给字段", "trackCount": 5});
    assert!(!parse_playlist(&bare).expect("应能解析").subscribed);
}

// ---------------------------------------------------------------------------
// P1a: 歌单曲目分页(展示序) —— offset = 当前展示顺序的下标, 倒序内部折算
// ---------------------------------------------------------------------------
//
// 窗口/取详情/缺曲计数在 `Provider::song_page_from_ids` 里, 与网络无关 ⇒ 用回放固定
// id 序列的假 provider 精确断言; "total 来自 trackIds" 那条必须真走 provider + 假 HTTP.

use crate::content::netease::tests::cloud::CountingHttp;
use ncm_domain::Song;
use ncm_provider::{LyricProvider, PlaylistReadProvider, ReadProvider, SongPage};

/// 只回放固定曲目详情的 provider: `details` 里没有的 id 就是"上游缺曲".
struct PageStub {
    details: Vec<Song>,
}

impl PageStub {
    /// `missing` 里的 id 故意不出现在详情里(模拟 song/detail 缺曲).
    fn with_ids(ids: &[u64], missing: &[u64]) -> Self {
        Self {
            details: ids
                .iter()
                .filter(|id| !missing.contains(id))
                .map(|id| Song {
                    id: TrackId::new(*id),
                    name: format!("歌{id}"),
                    artists: Vec::new(),
                    album: None,
                    duration_ms: 0,
                    fee: None,
                    playable: true,
                })
                .collect(),
        }
    }
}

impl ReadProvider for PageStub {
    fn search<'a>(
        &'a self,
        _query: &'a SearchQuery,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::SearchPage>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }

    fn song_url<'a>(
        &'a self,
        _req: &'a SongUrlRequest,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::StreamUrl>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }

    /// 故意**逆序**返回: 上游本来就不保证按请求顺序回, 分页必须自己还原成展示序.
    fn songs_detail<'a>(&'a self, ids: &'a str) -> BoxFuture<'a, ProviderResult<Vec<Song>>> {
        let wanted: Vec<u64> = ids
            .split(',')
            .filter_map(|s| s.trim().parse::<u64>().ok())
            .collect();
        Box::pin(async move {
            Ok(wanted
                .iter()
                .rev()
                .filter_map(|id| self.details.iter().find(|s| s.id.0 == *id).cloned())
                .collect())
        })
    }
}

impl Provider for PageStub {
    fn id(&self) -> &'static str {
        "page-stub"
    }
    fn name(&self) -> &str {
        "page-stub"
    }
    fn capabilities(&self) -> &'static [Capability] {
        &[Capability::Playlist]
    }
}

impl LyricProvider for PageStub {
    fn lyric<'a>(&'a self, _track: TrackId) -> BoxFuture<'a, ProviderResult<ncm_domain::Lyric>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }
}

ncm_provider::impl_default_caps!(
    PageStub,
    RecommendProvider,
    PlaylistReadProvider,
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

/// 一页(展示序): 返回 (本页 id, offset 回显, total, has_more, missing).
async fn one_page(
    stub: &PageStub,
    ids: &[u64],
    offset: u32,
    limit: u32,
    descending: bool,
) -> SongPage {
    stub.song_page_from_ids(ids.to_vec(), offset, limit, descending)
        .await
        .expect("分页不应报错")
}

/// 按 UI 的口径翻页: offset 恒前进请求的 limit(与本页实际回来几首无关).
async fn walk(
    stub: &PageStub,
    ids: &[u64],
    limit: u32,
    descending: bool,
) -> (Vec<u64>, Vec<usize>, Vec<bool>) {
    let (mut got, mut sizes, mut more) = (Vec::new(), Vec::new(), Vec::new());
    let mut offset = 0u32;
    loop {
        let page = one_page(stub, ids, offset, limit, descending).await;
        assert_eq!(page.total as usize, ids.len(), "total 恒为 trackIds.length");
        assert_eq!(page.offset, offset, "offset 必须原样回显");
        got.extend(page.songs.iter().map(|s| s.id.0));
        sizes.push(page.songs.len());
        more.push(page.has_more);
        offset = offset.saturating_add(limit);
        if !page.has_more {
            break;
        }
        assert!(sizes.len() <= 8, "翻页没有终点(has_more 不会变 false)");
    }
    (got, sizes, more)
}

/// 三页拼接(250 首 / 每页 100) == trackIds 顺序; 尾页 50 条且 has_more=false.
#[tokio::test]
async fn playlist_song_pages_concatenate_in_track_ids_order() {
    let ids: Vec<u64> = (1..=250).collect();
    let stub = PageStub::with_ids(&ids, &[]);
    let (got, sizes, more) = walk(&stub, &ids, 100, false).await;
    assert_eq!(got, ids, "三页拼接必须与 trackIds 顺序逐条相同");
    assert_eq!(sizes, vec![100, 100, 50], "尾页不足 limit");
    assert_eq!(more, vec![true, true, false]);
}

/// 倒序三页 == trackIds 逆序: 无重复、无缺项、页内也是展示序.
#[tokio::test]
async fn playlist_song_pages_descending_is_reversed_without_gap_or_dup() {
    let ids: Vec<u64> = (1..=250).collect();
    let stub = PageStub::with_ids(&ids, &[]);
    let (got, sizes, more) = walk(&stub, &ids, 100, true).await;
    let mut expect = ids.clone();
    expect.reverse();
    assert_eq!(got, expect, "倒序三页必须正好是 trackIds 的逆序");
    assert_eq!(sizes, vec![100, 100, 50]);
    assert_eq!(more, vec![true, true, false]);
    // 无重复: 长度相等 + 去重后长度不变
    let mut dedup = got.clone();
    dedup.sort_unstable();
    dedup.dedup();
    assert_eq!(dedup.len(), 250, "倒序翻页不得出现重复条目");
}

/// 倒序首页 = trackIds 最后 limit 条(页内最新在前); 末页不足 limit 仍然 has_more=false.
#[tokio::test]
async fn playlist_descending_first_page_is_the_tail() {
    let ids: Vec<u64> = (1..=250).collect();
    let stub = PageStub::with_ids(&ids, &[]);
    let first = one_page(&stub, &ids, 0, 100, true).await;
    let want: Vec<u64> = (151..=250).rev().collect();
    assert_eq!(first.songs.iter().map(|s| s.id.0).collect::<Vec<_>>(), want);
    assert!(first.has_more);

    let last = one_page(&stub, &ids, 200, 100, true).await;
    assert_eq!(last.songs.len(), 50, "末页不足 limit");
    assert!(!last.has_more);
    assert_eq!(last.songs[0].id.0, 50, "末页首条 = trackIds[49]");
}

/// `missing > 0` 时: has_more 只按 trackIds 算, 且下一页 offset 前进量 = 请求的 limit.
#[tokio::test]
async fn playlist_page_missing_does_not_stall_paging() {
    let ids: Vec<u64> = (1..=250).collect();
    // 第 1 页里 5、7 两首、第 2 页里 150 那首"上游没回详情"
    let stub = PageStub::with_ids(&ids, &[5, 7, 150]);
    let first = one_page(&stub, &ids, 0, 100, false).await;
    assert_eq!(first.songs.len(), 98);
    assert_eq!(first.missing, 2, "本页少回 2 首要如实计数");
    assert!(first.has_more, "has_more 只按 trackIds 算, 与 missing 无关");

    // UI 的下一页 offset 前进量 = 请求 limit(不是 98): 从 trackIds[100] 继续
    let second = one_page(&stub, &ids, 100, 100, false).await;
    assert_eq!(second.songs[0].id.0, 101, "第 2 页首条 = trackIds[100]");
    assert_eq!(second.missing, 1);
}

/// offset 越界: 空页 + has_more=false, 不报错.
#[tokio::test]
async fn playlist_page_offset_past_total_is_empty_not_error() {
    let ids: Vec<u64> = (1..=250).collect();
    let stub = PageStub::with_ids(&ids, &[]);
    for descending in [false, true] {
        let page = one_page(&stub, &ids, 250, 100, descending).await;
        assert!(page.songs.is_empty(), "越界页必须是空的");
        assert!(!page.has_more);
        assert_eq!(page.total, 250);
        assert_eq!(page.offset, 250);
        assert_eq!(page.missing, 0);
    }
}

/// `total` 来自 `playlist.trackIds.length`, 不是 `trackCount`; 缺曲时 `missing` 如实计数.
///
/// 夹具故意让两者不同(3 个 trackId / trackCount=999), 并让假服务的 `song/detail`
/// 也回同一份 body(没有 `songs[]`)⇒ 本页 2 首全缺, 正好把"缺曲不影响 has_more"打通。
#[tokio::test]
async fn playlist_total_comes_from_track_ids_not_track_count() {
    let http = CountingHttp::start(
        200,
        r#"{"code":200,"playlist":{"trackCount":999,"trackIds":[{"id":11},{"id":22},{"id":33}]}}"#,
    );
    let p = NeteaseProvider::with_domain_for_test(Session::default(), http.base());

    let ids = tokio::time::timeout(std::time::Duration::from_secs(10), p.playlist_track_ids(7))
        .await
        .expect("假服务应在超时内回包")
        .expect("trackIds 应成功");
    assert_eq!(ids, vec![11, 22, 33]);
    assert_eq!(http.hits(), 1, "trackIds 走 PLAYLIST_DETAIL 缓存(一次上游)");

    let page = tokio::time::timeout(
        std::time::Duration::from_secs(10),
        p.playlist_songs_page(7, 0, 2, false),
    )
    .await
    .expect("假服务应在超时内回包")
    .expect("分页应成功");
    // trackIds 复用上一条缓存(0 次上游) + 本页 song/detail 1 次
    assert_eq!(http.hits(), 2);
    assert_eq!(
        page.total, 3,
        "total 只认 trackIds.length(不是 trackCount=999)"
    );
    assert!(page.songs.is_empty(), "假服务的 song/detail 没有 songs[]");
    assert_eq!(page.missing, 2, "本页 2 个 id 全缺");
    assert!(page.has_more, "缺曲不影响 has_more(0+2 < 3)");

    let beyond = tokio::time::timeout(
        std::time::Duration::from_secs(10),
        p.playlist_songs_page(7, 3, 2, false),
    )
    .await
    .expect("假服务应在超时内回包")
    .expect("越界页不报错");
    assert!(beyond.songs.is_empty() && !beyond.has_more && beyond.total == 3);
    assert_eq!(http.hits(), 2, "越界页不该打上游");
    assert_eq!(http.finish(), 2);
}

/// 分页上限 500 的依据: `song/detail` 一次能装下 500 个逗号分隔 id(只打 1 次).
#[tokio::test]
async fn songs_detail_takes_500_ids_in_one_request() {
    let http = CountingHttp::start(200, r#"{"code":200,"songs":[]}"#);
    let p = NeteaseProvider::with_domain_for_test(Session::default(), http.base());
    let joined = (1..=500)
        .map(|i| i.to_string())
        .collect::<Vec<_>>()
        .join(",");
    let songs = tokio::time::timeout(std::time::Duration::from_secs(10), p.songs_detail(&joined))
        .await
        .expect("假服务应在超时内回包")
        .expect("应成功");
    assert!(songs.is_empty());
    assert_eq!(http.hits(), 1, "500 个 id 必须一次请求装下");
    assert_eq!(http.finish(), 1);
}

// ---------------------------------------------------------------------------
// F1/F2/F3: “我喜欢的音乐”一页的默认实现 —— 回落只有一条(空集),
// 网络错误原样上抛, 重复 id 各给一条且不记缺曲
// ---------------------------------------------------------------------------

/// “我喜欢的音乐”分页的替身: 有序 id / likelist 两个来源都由用例指定,
/// 并**各自计数** —— 断言“该调的调了、不该调的没调”比只看结果强。
struct LikedStub {
    ordered_ids: Vec<u64>,
    /// Some ⇒ 有序 id 这一步报错(模拟网络失败)
    ordered_err: Option<ProviderError>,
    likelist_ids: Vec<u64>,
    details: Vec<Song>,
    ordered_calls: std::sync::atomic::AtomicUsize,
    likelist_calls: std::sync::atomic::AtomicUsize,
}

impl LikedStub {
    fn new(ordered_ids: &[u64], likelist_ids: &[u64], detail_ids: &[u64]) -> Self {
        Self {
            ordered_ids: ordered_ids.to_vec(),
            ordered_err: None,
            likelist_ids: likelist_ids.to_vec(),
            details: detail_ids.iter().map(stub_song).collect(),
            ordered_calls: std::sync::atomic::AtomicUsize::new(0),
            likelist_calls: std::sync::atomic::AtomicUsize::new(0),
        }
    }

    fn failing(ordered_ids: &[u64], likelist_ids: &[u64], detail_ids: &[u64]) -> Self {
        let mut stub = Self::new(ordered_ids, likelist_ids, detail_ids);
        stub.ordered_err = Some(ProviderError::network("网络断了"));
        stub
    }

    fn ordered_calls(&self) -> usize {
        self.ordered_calls.load(std::sync::atomic::Ordering::SeqCst)
    }

    fn likelist_calls(&self) -> usize {
        self.likelist_calls
            .load(std::sync::atomic::Ordering::SeqCst)
    }
}

fn stub_song(id: &u64) -> Song {
    Song {
        id: TrackId::new(*id),
        name: format!("歌{id}"),
        artists: Vec::new(),
        album: None,
        duration_ms: 0,
        fee: None,
        playable: true,
    }
}

impl ReadProvider for LikedStub {
    fn search<'a>(
        &'a self,
        _query: &'a SearchQuery,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::SearchPage>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }

    fn song_url<'a>(
        &'a self,
        _req: &'a SongUrlRequest,
    ) -> BoxFuture<'a, ProviderResult<ncm_domain::StreamUrl>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
    }

    fn songs_detail<'a>(&'a self, ids: &'a str) -> BoxFuture<'a, ProviderResult<Vec<Song>>> {
        let wanted: Vec<u64> = ids
            .split(',')
            .filter_map(|s| s.trim().parse::<u64>().ok())
            .collect();
        Box::pin(async move {
            // 上游不保证顺序, 这里再故意反过来
            Ok(wanted
                .iter()
                .rev()
                .filter_map(|id| self.details.iter().find(|s| s.id.0 == *id).cloned())
                .collect())
        })
    }
}

impl PlaylistReadProvider for LikedStub {
    fn liked_ids<'a>(&'a self) -> BoxFuture<'a, ProviderResult<Vec<TrackId>>> {
        self.likelist_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let ids = self.likelist_ids.clone();
        Box::pin(async move { Ok(ids.into_iter().map(TrackId::new).collect()) })
    }

    fn liked_song_ids_ordered(&self) -> BoxFuture<'_, ProviderResult<Vec<u64>>> {
        self.ordered_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let ids = self.ordered_ids.clone();
        let err = self.ordered_err.as_ref().map(|e| ProviderError {
            kind: e.kind,
            retryable: e.retryable,
            detail: e.detail.clone(),
        });
        Box::pin(async move {
            if let Some(e) = err {
                return Err(e);
            }
            Ok(ids)
        })
    }
}

impl Provider for LikedStub {
    fn id(&self) -> &'static str {
        "liked-stub"
    }
    fn name(&self) -> &str {
        "liked-stub"
    }
    fn capabilities(&self) -> &'static [Capability] {
        &[Capability::Playlist]
    }
}

impl LyricProvider for LikedStub {
    fn lyric<'a>(&'a self, _track: TrackId) -> BoxFuture<'a, ProviderResult<ncm_domain::Lyric>> {
        Box::pin(async { Err(ProviderError::unsupported("stub")) })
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

/// 有序 id 非空 ⇒ 用它, likelist 一次都不碰。
#[tokio::test]
async fn liked_page_uses_ordered_ids_when_present() {
    let stub = LikedStub::new(&[3, 2, 1], &[9, 9], &[1, 2, 3]);
    let page = stub
        .liked_songs_page(0, 10, false)
        .await
        .expect("有序 id 有值 ⇒ 直接用");
    assert_eq!(
        page.songs.iter().map(|s| s.id.0).collect::<Vec<_>>(),
        vec![3, 2, 1],
        "顺序真相 = 有序 id(最新在前)"
    );
    assert_eq!(page.total, 3);
    assert_eq!(page.missing, 0);
    assert_eq!(stub.ordered_calls(), 1);
    assert_eq!(stub.likelist_calls(), 0, "有序 id 有值就不该再问 likelist");
}

/// 有序 id 是**空集** ⇒ 回落 likelist 顺序(老 provider / 匿名会话)。
#[tokio::test]
async fn liked_page_falls_back_to_likelist_when_ordered_is_empty() {
    let stub = LikedStub::new(&[], &[9, 8], &[8, 9]);
    let page = stub.liked_songs_page(0, 10, false).await.expect("空集回落");
    assert_eq!(
        page.songs.iter().map(|s| s.id.0).collect::<Vec<_>>(),
        vec![9, 8],
        "空集时顺序真相 = likelist 顺序"
    );
    assert_eq!(page.total, 2);
    assert_eq!(stub.ordered_calls(), 1);
    assert_eq!(
        stub.likelist_calls(),
        1,
        "空集才回落: likelist 必须被问一次"
    );
}

/// **网络错误不被吞**: 有序 id 报错 ⇒ 错误原样上抛, 且不拿 likelist 去盖住它。
///
/// 改造前 FFI 把任何 Err 都当空集处理, 于是“网络断了”会变成 likelist 的结果
/// (或 likelist 的错), 真实错因丢失(PLAN §8 F3)。
#[tokio::test]
async fn liked_page_propagates_ordered_network_error() {
    let stub = LikedStub::failing(&[], &[9, 8], &[8, 9]);
    let err = match stub.liked_songs_page(0, 10, false).await {
        Ok(page) => panic!("网络错误必须上抛, 却回了 {} 条", page.songs.len()),
        Err(e) => e,
    };
    assert_eq!(err.kind, ProviderErrorKind::Network);
    assert_eq!(err.detail, "网络断了", "错误细节原样保留");
    assert_eq!(
        stub.likelist_calls(),
        0,
        "错误不是空集: 不许回落到 likelist(那会把错因盖掉)"
    );
}

/// 重复 id: 每处都给一条(**条数不少**), 且不算缺曲。
///
/// 改造前按 `id -> Song` 建表再逐个 remove, 第二次取值时表里已空 ⇒ 第二条被记进
/// `missing` 且少一条(PLAN §8 F2)。
#[tokio::test]
async fn song_page_keeps_duplicate_ids_and_does_not_count_them_missing() {
    let stub = LikedStub::new(&[], &[], &[5, 7]);
    let page = stub
        .song_page_from_ids(vec![5, 5, 7], 0, 10, false)
        .await
        .expect("分页不应报错");
    assert_eq!(
        page.songs.iter().map(|s| s.id.0).collect::<Vec<_>>(),
        vec![5, 5, 7],
        "重复 id 各给一条, 顺序不变"
    );
    assert_eq!(page.total, 3, "total 是 id 序列长度(含重复)");
    assert_eq!(page.missing, 0, "重复 id 不是缺曲");
}
