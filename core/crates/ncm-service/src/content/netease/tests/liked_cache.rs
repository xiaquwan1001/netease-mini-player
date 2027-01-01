//! a9 方案 B 的判据: 「我喜欢的音乐」曲目详情层的**账号键**进程内缓存.
//!
//! 全部用计数版假 HTTP([`CountingHttp`]: 每个请求回同一份 body, 数请求数)——
//! 判据只关心"打了几次上游", 不需要真解析路径: 假服务回的 `songs[]` 固定两首,
//! provider 解析成 `Song` 后进缓存, 断言落在 `liked_chunk` 上(<500 首的请求在
//! `liked_songs_ordered` 里就是一次 `liked_chunk`).
//!
//! 修复前(只有方案 A 的单飞)这些用例的计数都多一倍: 串行两次 = 2 次上游.

use std::time::Duration;

use ncm_domain::{Profile, Session, TrackId};

use crate::content::netease::tests::cloud::CountingHttp;
use crate::content::netease::*;

/// `/api/v3/song/detail` 的真实形状: `songs[]` + 独立的 `privileges[]`.
/// 第二首 `st=-200` ⇒ 解析出 `playable=false`, 这是**按账号算**的字段(缓存的安全边界).
const SONG_DETAIL_BODY: &str = r#"{"code":200,"songs":[
    {"id":1001,"name":"歌一","ar":[{"id":1,"name":"歌手"}],"al":{"id":2,"name":"专辑","picUrl":"http://p/x.jpg"},"dt":1000,"fee":0},
    {"id":1002,"name":"歌二","ar":[{"id":1,"name":"歌手"}],"al":{"id":2,"name":"专辑"},"dt":1000,"fee":1}
],"privileges":[
    {"id":1001,"st":0,"pl":320000,"dl":320000},
    {"id":1002,"st":-200,"pl":0,"dl":0}]}"#;

const IDS: &str = "1001,1002";

/// 已登录且资料已同步(缓存启用的前提): cookie 带 MUSIC_U, profile 有 uid.
fn session_for(uid: u64) -> Session {
    Session {
        cookie: "MUSIC_U=token; __csrf=1".to_string(),
        device_id: "device-for-test".to_string(),
        profile: Some(Profile {
            user_id: uid,
            nickname: format!("账号{uid}"),
            avatar_url: None,
            vip: false,
        }),
    }
}

async fn chunk(p: &NeteaseProvider, uid: Option<u64>, ids: &str) -> Vec<ncm_domain::Song> {
    let songs = tokio::time::timeout(Duration::from_secs(10), p.liked_chunk(uid, ids))
        .await
        .expect("假服务应在超时内回包")
        .unwrap_or_else(|e| panic!("liked_chunk({uid:?}, {ids}) 应成功: {e:?}"));
    songs.as_ref().clone()
}

/// ① 同 uid 同 ids **串行**两次 ⇒ 上游 1 次(改前 2 次: 只有单飞, 不存结果).
#[tokio::test]
async fn liked_chunk_is_cached_for_same_uid_and_ids() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    for round in 0..2 {
        let songs = chunk(&p, Some(7), IDS).await;
        assert_eq!(songs.len(), 2, "解析结果不应变");
        assert_eq!(
            http.hits(),
            1,
            "同 uid 同 ids 的第二次调用必须命中缓存(第 {round} 轮)"
        );
    }
    assert_eq!(http.finish(), 1);
}

/// ② 不同 uid 同 ids ⇒ 2 次, 且**不串号**: 缓存里那条属于 7 的批次带着 7 的 privileges
/// (第二首 `playable=false`), 8 查不到任何条目.
#[tokio::test]
async fn liked_cache_does_not_cross_accounts() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    let songs = chunk(&p, Some(7), IDS).await;
    assert_eq!(http.hits(), 1);
    assert!(!songs[1].playable, "缓存里存的必须是按账号算过的 playable");

    let cached = p.liked_tracks.get(7, IDS).expect("7 的批次应当在缓存里");
    assert!(
        !cached[1].playable,
        "缓存条目必须原样带着该账号的 privileges 结论"
    );
    assert!(
        p.liked_tracks.get(8, IDS).is_none(),
        "另一个账号绝不能命中 7 的条目(串号比不用缓存更糟)"
    );

    chunk(&p, Some(8), IDS).await;
    assert_eq!(http.hits(), 2, "换 uid 必须重打一次上游");
    assert_eq!(p.liked_tracks.len(), 2, "两个账号各存一份");
    assert_eq!(http.finish(), 2);
}

/// ③ `set_like`(收藏/取消)成功后 ⇒ 该账号的条目作废, 再取上游再打一次.
#[tokio::test]
async fn set_like_invalidates_liked_cache() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    chunk(&p, Some(7), IDS).await;
    chunk(&p, Some(7), IDS).await;
    assert_eq!(http.hits(), 1, "预热后同批应命中缓存");

    p.set_like(TrackId::new(1001), true)
        .await
        .expect("红心应成功");
    assert_eq!(http.hits(), 2, "set_like 自己打了一次上游(/api/song/like)");
    assert!(
        p.liked_tracks.is_empty(),
        "红心成功必须作废该账号的曲目缓存"
    );

    chunk(&p, Some(7), IDS).await;
    assert_eq!(
        http.hits(),
        3,
        "set_like 之后再取必须重新打上游(修复前这里恒为 2)"
    );
    assert_eq!(http.finish(), 3);
}

/// ④ `update_session`(登录/登出/切号)清全表 ⇒ 同一个 uid 也重打一次.
///
/// 为什么连同一个 uid 都要清: 切号后原账号可能被切回来(A→B→A), 而条目里带着的是
/// 上一个会话期的结论, 留着就是跨会话复用.
#[tokio::test]
async fn update_session_clears_liked_cache() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    chunk(&p, Some(7), IDS).await;
    chunk(&p, Some(7), IDS).await;
    assert_eq!(http.hits(), 1);

    p.update_session(session_for(8));
    assert!(p.liked_tracks.is_empty(), "会话变化必须清全表");

    chunk(&p, Some(7), IDS).await;
    assert_eq!(http.hits(), 2, "清表后必须重新打上游");
    assert_eq!(http.finish(), 2);
}

/// ⑤ 超过条数容量时最旧的批次被淘汰(LRU): 容量 2 下存 3 批, 第 1 批要重打.
#[tokio::test]
async fn liked_cache_evicts_oldest_entry_over_capacity() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let mut p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());
    p.liked_tracks =
        crate::cache::liked_cache::LikedTrackCache::new(Duration::from_secs(600), 2, 32 << 20);

    chunk(&p, Some(7), "1001").await;
    chunk(&p, Some(7), "1002").await;
    chunk(&p, Some(7), "1003").await;
    assert_eq!(http.hits(), 3, "三批各打一次");
    assert_eq!(p.liked_tracks.len(), 2, "容量 2 ⇒ 最旧的一批被淘汰");

    // 最近的还在: 不重打
    chunk(&p, Some(7), "1003").await;
    assert_eq!(http.hits(), 3, "最近用过的批次必须还在");

    // 最旧的(1001)已被淘汰: 必须重打
    chunk(&p, Some(7), "1001").await;
    assert_eq!(http.hits(), 4, "超容量被淘汰的最旧批次必须重打上游");
    assert_eq!(http.finish(), 4);
}

/// ⑥ 拿不到 uid(未登录 / 资料还没同步)⇒ 不走缓存, 每次都直连上游.
///
/// 这条是硬要求: 不同账号的 `privileges` 不同, 没有 uid 就没法分键, 宁可不缓存.
#[tokio::test]
async fn liked_chunk_bypasses_cache_without_uid() {
    let http = CountingHttp::start(200, SONG_DETAIL_BODY);
    let p = NeteaseProvider::with_domain_for_test(Session::default(), http.base());

    for round in 0..2 {
        let songs = chunk(&p, None, IDS).await;
        assert_eq!(songs.len(), 2);
        assert_eq!(http.hits(), round + 1, "无 uid 时不能缓存(第 {round} 轮)");
    }
    assert!(
        p.liked_tracks.is_empty(),
        "无 uid 的请求不该往缓存里写任何东西"
    );
    assert_eq!(http.finish(), 2);
}

// ---------------------------------------------------------------------------
// 接线判据: 真实入口 `liked_songs_ordered` 到底有没有用上这份缓存
// ---------------------------------------------------------------------------
//
// `CountingHttp` 只回同一份 body, 而「我喜欢的音乐」进页要三种响应
// (user/playlist → playlist/detail → song/detail), 所以这里按**路径**分派、只数
// `song/detail`(进页成本的 96%, 1000 首 = 2 请求 / 1.4MB). 少接一行 `liked_chunk` 的话
// 这两条会红 —— 与 `read_cache_wiring.rs` 同一个理由.

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;

/// 歌单列表(`specialType=5` = 「我喜欢的音乐」).
const USER_PLAYLIST_BODY: &str = r#"{"code":200,"more":false,"playlist":[
    {"id":459882431,"name":"我喜欢的音乐","specialType":5,"trackCount":2}]}"#;
/// trackIds 的 `at` = 收藏时间(ms): 1001 更晚收藏 ⇒ 排在前面.
const PLAYLIST_DETAIL_BODY: &str = r#"{"code":200,"playlist":{"trackIds":[{"id":1001,"at":2000,"v":1},{"id":1002,"at":1000,"v":1}]}}"#;

/// 按路径分派并分别统计列表、歌单详情、曲目详情。
struct LikedPageHttp {
    base: String,
    user_hits: Arc<AtomicUsize>,
    detail_hits: Arc<AtomicUsize>,
    song_detail_hits: Arc<AtomicUsize>,
    stop: Arc<AtomicBool>,
    handle: Option<std::thread::JoinHandle<()>>,
}

impl LikedPageHttp {
    fn start() -> Self {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("绑定本地端口");
        let addr = listener.local_addr().expect("取本地端口");
        listener.set_nonblocking(true).expect("设非阻塞");
        let user_hits = Arc::new(AtomicUsize::new(0));
        let detail_hits = Arc::new(AtomicUsize::new(0));
        let users = Arc::clone(&user_hits);
        let details = Arc::clone(&detail_hits);
        let song_detail_hits = Arc::new(AtomicUsize::new(0));
        let stop = Arc::new(AtomicBool::new(false));
        let (hits_t, stop_t) = (Arc::clone(&song_detail_hits), Arc::clone(&stop));
        let handle = std::thread::spawn(move || {
            while !stop_t.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        // Darwin 接受的连接会继承监听端的非阻塞模式，读请求前恢复阻塞。
                        stream.set_nonblocking(false).expect("设阻塞");
                        let path = read_request_path(&mut stream);
                        let body = if path.contains("/user/playlist") {
                            users.fetch_add(1, Ordering::AcqRel);
                            USER_PLAYLIST_BODY
                        } else if path.contains("playlist/detail") {
                            details.fetch_add(1, Ordering::AcqRel);
                            PLAYLIST_DETAIL_BODY
                        } else if path.contains("song/detail") {
                            hits_t.fetch_add(1, Ordering::AcqRel);
                            SONG_DETAIL_BODY
                        } else {
                            r#"{"code":200}"#
                        };
                        write_response(&mut stream, body);
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        std::thread::sleep(Duration::from_millis(2));
                    }
                    Err(_) => return,
                }
            }
        });
        Self {
            base: format!("http://{addr}"),
            user_hits,
            detail_hits,
            song_detail_hits,
            stop,
            handle: Some(handle),
        }
    }

    fn base(&self) -> String {
        self.base.clone()
    }

    fn song_detail_hits(&self) -> usize {
        self.song_detail_hits.load(Ordering::Acquire)
    }
}

impl Drop for LikedPageHttp {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}

/// 读到请求头 + body 再回包(只提前回会撞客户端 RST), 返回请求行里的路径.
fn read_request_path(stream: &mut std::net::TcpStream) -> String {
    use std::io::Read;
    stream.set_read_timeout(Some(Duration::from_secs(10))).ok();
    let mut raw = Vec::new();
    let mut buf = [0u8; 8192];
    let header_end = loop {
        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
            break pos + 4;
        }
        let n = stream.read(&mut buf).expect("读请求头");
        assert!(n > 0, "客户端在请求头读完前断开");
        raw.extend_from_slice(&buf[..n]);
    };
    let head = String::from_utf8_lossy(&raw[..header_end]).to_string();
    let content_length: usize = head
        .split("\r\n")
        .filter_map(|line| line.split_once(':'))
        .find(|(k, _)| k.eq_ignore_ascii_case("content-length"))
        .and_then(|(_, v)| v.trim().parse().ok())
        .unwrap_or(0);
    let mut body_len = raw.len() - header_end;
    while body_len < content_length {
        let n = stream.read(&mut buf).expect("读 body");
        assert!(n > 0, "客户端在 body 读完前断开");
        body_len += n;
    }
    head.split("\r\n")
        .next()
        .unwrap_or_default()
        .split(' ')
        .nth(1)
        .unwrap_or_default()
        .to_string()
}

fn write_response(stream: &mut std::net::TcpStream, body: &str) {
    use std::io::Write;
    let response = format!(
        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    stream.write_all(response.as_bytes()).expect("回包");
    stream.flush().ok();
}

async fn liked_page(p: &NeteaseProvider) -> Vec<ncm_domain::Song> {
    tokio::time::timeout(Duration::from_secs(10), p.liked_songs_ordered())
        .await
        .expect("假服务应在超时内回包")
        .unwrap_or_else(|e| panic!("liked_songs_ordered 应成功: {e:?}"))
}

/// 真实入口: 同账号**顺序**重进页(「我的」→ 返回 →「我喜欢的音乐」) ⇒ `song/detail` 只打 1 次.
///
/// 改前(只有方案 A 的单飞)是 2 次 —— 单飞只合并"同时在飞", 不跨调用留结果.
#[tokio::test]
async fn liked_page_serial_reentry_hits_song_detail_once() {
    let http = LikedPageHttp::start();
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    for round in 0..2 {
        let songs = liked_page(&p).await;
        assert_eq!(
            songs.iter().map(|s| s.id.0).collect::<Vec<_>>(),
            vec![1001, 1002],
            "at 大 = 更晚收藏, 结果从新到旧(第 {round} 轮)"
        );
        assert_eq!(
            http.song_detail_hits(),
            1,
            "顺序重进页不能再打 song/detail(第 {round} 轮)"
        );
    }
}

/// 真实入口: 切号后重进页 ⇒ `song/detail` 再打一次(缓存不许跨账号复用).
#[tokio::test]
async fn liked_page_refetches_after_account_switch() {
    let http = LikedPageHttp::start();
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    liked_page(&p).await;
    assert_eq!(http.song_detail_hits(), 1);

    p.update_session(session_for(8));
    liked_page(&p).await;
    assert_eq!(http.user_hits.load(Ordering::Acquire), 2);
    assert_eq!(
        http.song_detail_hits(),
        2,
        "切号后必须重新取曲目详情(否则会把上一个账号的 privileges 端给新账号)"
    );
}

#[tokio::test]
async fn preview_header_and_pages_share_playlist_requests() {
    let http = LikedPageHttp::start();
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());
    let playlists = p.user_playlists().await.expect("列表");
    let id = playlists[0].id;
    let (header, preview) = tokio::join!(p.playlist_detail(id), p.liked_songs_page(0, 100, false));
    header.expect("头部");
    assert_eq!(preview.expect("预览").songs.len(), 2);
    p.liked_songs_page(0, 100, false).await.expect("第一页");
    p.liked_songs_page(1, 1, true).await.expect("翻页");
    assert_eq!(http.user_hits.load(Ordering::Acquire), 1);
    assert_eq!(http.detail_hits.load(Ordering::Acquire), 1);
    assert_eq!(
        http.song_detail_hits(),
        2,
        "预览和首屏只打一次, 换序再打一批"
    );
}

/// 分页入口(2026-12-09 起的详情页主路径): 同账号**顺序**重进页 ⇒ `song/detail` 只打 1 次.
///
/// 这条用例锁的是用户真机反馈(「我喜欢」第一次加载 100 首后退出重进仍转几秒):
/// 分页 API 曾直接走 `songs_detail`(不缓存), 绕过了这里的 uid 键曲目缓存.
#[tokio::test]
async fn liked_page_page_entry_hits_song_cache() {
    use ncm_provider::Provider;

    let http = LikedPageHttp::start();
    let p = NeteaseProvider::with_domain_for_test(session_for(7), http.base());

    for round in 0..2 {
        let page = tokio::time::timeout(Duration::from_secs(10), p.liked_songs_page(0, 100, false))
            .await
            .expect("假服务应在超时内回包")
            .unwrap_or_else(|e| panic!("liked_songs_page 应成功: {e:?}"));
        assert_eq!(page.songs.len(), 2, "第 {round} 轮");
        assert_eq!(
            http.song_detail_hits(),
            1,
            "分页入口顺序重进页不能再打 song/detail(第 {round} 轮)"
        );
    }
}
