//! R5(2026-11-28): 只读缓存白名单扩容的**接线**判据.
//!
//! 为什么单独成文件: 白名单本身有 `read_cache` 的单测守着, 但"某个端点到底有没有走缓存"
//! 只能在 provider 层断言 —— 少接一行 `cached_body`, 白名单再全也白搭。
//! 判据统一是「同一 key 两次调用 = **1** 次上游」, 用计数版假 HTTP 数请求(多出来的那一个
//! 正是要抓的回归)。

use crate::cache::read_cache::endpoint;
use crate::content::netease::tests::cloud::CountingHttp;
use crate::content::netease::*;
use ncm_domain::Session;

/// 直连假服务发一个 GET: load 闭包里只需要"打一次上游"这件事本身,
/// 不需要 provider 的签名/加密路径(那部分另有端到端用例覆盖)。
fn hit(base: &str) -> ProviderResult<serde_json::Value> {
    use std::io::{Read, Write};
    let addr = base.trim_start_matches("http://");
    let mut stream = std::net::TcpStream::connect(addr)
        .map_err(|e| ProviderError::network(format!("connect {addr}: {e}")))?;
    stream
        .write_all(b"GET / HTTP/1.1\r\nHost: local\r\nConnection: close\r\n\r\n")
        .map_err(|e| ProviderError::network(e.to_string()))?;
    let mut raw = Vec::new();
    stream
        .read_to_end(&mut raw)
        .map_err(|e| ProviderError::network(e.to_string()))?;
    Ok(serde_json::json!({"code": 200, "raw_len": raw.len()}))
}

async fn once(
    p: &NeteaseProvider,
    base: &str,
    ep: &str,
    params: &[(&str, String)],
) -> ProviderResult<()> {
    let base = base.to_string();
    p.cached_body(ep, params, move || async move {
        tokio::task::spawn_blocking(move || hit(&base))
            .await
            .map_err(|e| ProviderError::internal(format!("join: {e}")))?
    })
    .await
    .map(|_| ())
}

/// R5 新增端点逐个过闸: 同 key 两次 ⇒ 1 次上游; 换参数 ⇒ 新 key(再来 1 次)。
#[tokio::test]
async fn every_new_readonly_endpoint_hits_upstream_once_per_key() {
    let http = CountingHttp::start(200, r#"{"code":200,"data":[]}"#);
    let base = http.base();
    let p = NeteaseProvider::with_domain_for_test(Session::default(), base.clone());
    let endpoints = [
        endpoint::ARTIST_SONGS,
        endpoint::ARTIST_ALBUMS,
        endpoint::ARTIST_MVS,
        endpoint::ARTIST_DETAIL,
        endpoint::ARTIST_TOP_SONG,
        endpoint::HOT_ARTISTS,
        endpoint::SIMILAR_ARTISTS,
        endpoint::MV_DETAIL,
        endpoint::RADIO_DETAIL,
        endpoint::RADIO_PROGRAMS,
        endpoint::RADIO_PROGRAM_DETAIL,
        endpoint::RADIO_HOT,
        endpoint::CHARTS,
        endpoint::TOPLIST_CATALOG,
        endpoint::NEW_SONGS,
        endpoint::NEW_ALBUMS,
        endpoint::NEWEST_ALBUMS,
        endpoint::TOP_ALBUMS,
        endpoint::PLAYLIST_CATEGORIES,
        endpoint::CATEGORY_PLAYLISTS,
        endpoint::HIGH_QUALITY_PLAYLISTS,
    ];
    let key = [("id", "7".to_string())];
    for ep in endpoints {
        once(&p, &base, ep, &key)
            .await
            .unwrap_or_else(|e| panic!("{ep} 第一次应成功: {e:?}"));
        once(&p, &base, ep, &key)
            .await
            .unwrap_or_else(|e| panic!("{ep} 第二次应命中缓存: {e:?}"));
        assert_eq!(
            http.hits(),
            1,
            "{ep} 的第二次调用必须命中缓存, 不能重打上游"
        );
        http.reset_hits();
        // 换参数 = 换 key ⇒ 必须真的再打一次(否则说明 key 把参数吞了, 会串数据)
        let other = [("id", "8".to_string())];
        once(&p, &base, ep, &other).await.expect("不同 key 应成功");
        assert_eq!(http.hits(), 1, "{ep} 换了参数就必须重取(不能共用一个 key)");
        http.reset_hits();
    }
    assert_eq!(
        http.finish(),
        0,
        "循环里已经逐次对过账, 收工时应无未结账请求"
    );
}

/// 端到端(真走 provider 方法 + 真解析): 歌手歌曲分页两次 = 1 次上游。
#[tokio::test]
async fn artist_songs_page_is_cached_end_to_end() {
    let http = CountingHttp::start(200, r#"{"code":200,"more":false,"songs":[]}"#);
    let base = http.base();
    let p = NeteaseProvider::with_domain_for_test(Session::default(), base);

    for i in 0..2 {
        let page = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            p.artist_songs_page(6452, 0, 50),
        )
        .await
        .expect("假服务应在超时内回包")
        .unwrap_or_else(|e| panic!("第 {i} 次应成功: {e:?}"));
        assert!(page.songs.is_empty());
        assert!(!page.has_more);
    }
    assert_eq!(http.hits(), 1, "同参两次调用只能打 1 次上游");
    assert_eq!(http.finish(), 1);
}

/// C1(2026-11-28 缓存审计)的接线判据: 写操作成功后的作废必须**真的**落到 provider 上。
///
/// 两次 `playlist_songs` 之间作废一次 ⇒ 上游从 1 次变 2 次。修复前没有作废通道:
/// 加/删歌单曲、改名、收藏之后, TTL 内再进页面还是写之前的列表。
#[tokio::test]
async fn mutation_invalidates_playlist_track_all() {
    // 假服务回的 body 里没有 `playlist.trackIds`, 所以 vendor 的第二步 song/detail
    // 不会发生 ⇒ 一次未命中的 `playlist_songs` 恰好是 1 次上游, 计数才是干净的判据。
    let http = CountingHttp::start(200, r#"{"code":200,"songs":[]}"#);
    let base = http.base();
    let p = NeteaseProvider::with_domain_for_test(Session::default(), base);

    for round in 0..2 {
        let songs = tokio::time::timeout(std::time::Duration::from_secs(10), p.playlist_songs(1))
            .await
            .expect("假服务应在超时内回包")
            .unwrap_or_else(|e| panic!("第 {round} 次应成功: {e:?}"));
        assert!(songs.is_empty());
        assert_eq!(http.hits(), 1, "同参两次调用只能打 1 次上游(第 {round} 次)");
    }

    // 模拟"用户刚改了这个歌单": add/remove/rename/desc/subscribe 成功后都会走到这一步。
    p.read_cache().invalidate(endpoint::PLAYLIST_TRACK_ALL);

    let songs = tokio::time::timeout(std::time::Duration::from_secs(10), p.playlist_songs(1))
        .await
        .expect("假服务应在超时内回包")
        .expect("作废后应重新取并成功");
    assert!(songs.is_empty());
    assert_eq!(
        http.hits(),
        2,
        "写后作废必须让下一次读重新打上游(修复前这里恒为 1)"
    );
    assert_eq!(http.finish(), 2);
}

// ---- a9(2026-11-29): **非白名单**只读端点的单飞(只合并并发, 不存结果) ----
//
// 修复前 `ReadCache::get_or_load` 对白名单外端点是纯 passthrough(不 store、也不 inflight):
// 「我的」页与「我喜欢的音乐」详情页并发时, 同一批 `song_detail` 各自打一次上游,
// 1000 首 = 4 次 / 2.72 MiB(见 `docs/archive/plans-2026-11/c5-liked-measure-20261129.md`)。
// 单飞后 = 2 次 / 1.39 MiB; 因为**不存结果**, 串行(返回再进)仍必然重打, 也不涉账号语义。

/// 8 个并发任务在同一道 Barrier 上对齐: 第一个 poll 到 `get_or_load` 的成为 leader 并
/// await 网络, 其余在单飞的 tokio Mutex 上排队 —— 判据不靠 sleep 猜先后。
async fn concurrent_songs_detail(
    p: &std::sync::Arc<NeteaseProvider>,
    ids: &str,
    n: usize,
) -> Vec<ProviderResult<Vec<ncm_domain::Song>>> {
    let barrier = std::sync::Arc::new(tokio::sync::Barrier::new(n));
    let mut handles = Vec::new();
    for _ in 0..n {
        let (p, barrier, ids) = (
            std::sync::Arc::clone(p),
            std::sync::Arc::clone(&barrier),
            ids.to_string(),
        );
        handles.push(tokio::spawn(async move {
            barrier.wait().await;
            p.songs_detail(&ids).await
        }));
    }
    let mut out = Vec::new();
    for handle in handles {
        out.push(handle.await.expect("task 不应 panic"));
    }
    out
}

/// 判据 ①: 同 ids 并发 8 次 ⇒ 上游 **1** 次(修复前 8 次)。
#[tokio::test]
async fn concurrent_song_detail_coalesces_to_one_upstream() {
    let http = CountingHttp::start(200, r#"{"code":200,"songs":[]}"#);
    let base = http.base();
    let p = std::sync::Arc::new(NeteaseProvider::with_domain_for_test(
        Session::default(),
        base,
    ));

    for result in concurrent_songs_detail(&p, "1,2,3", 8).await {
        let songs = result.expect("并发调用都应拿到成功结果");
        assert!(songs.is_empty());
    }
    assert_eq!(http.hits(), 1, "并发同 ids 只允许打一次上游(修复前是 8 次)");
    assert_eq!(http.finish(), 1);
}

/// 判据 ②: **不存结果** —— 串行两次必须打两次上游(单飞只合并"同时在飞")。
#[tokio::test]
async fn serial_song_detail_is_never_reused() {
    let http = CountingHttp::start(200, r#"{"code":200,"songs":[]}"#);
    let base = http.base();
    let p = NeteaseProvider::with_domain_for_test(Session::default(), base);

    for round in 0..2 {
        let songs = tokio::time::timeout(std::time::Duration::from_secs(10), p.songs_detail("4,5"))
            .await
            .expect("假服务应在超时内回包")
            .unwrap_or_else(|e| panic!("第 {round} 次应成功: {e:?}"));
        assert!(songs.is_empty());
        assert_eq!(
            http.hits(),
            round + 1,
            "第 {round} 次串行调用必须真的重打上游(单飞不存结果)"
        );
    }
    assert_eq!(http.finish(), 2);
}

/// 判据 ③: leader 失败(风控 code=-462)时, 同一代等待者拿**同一份错误**, 上游仍只 1 次
/// (修复前 8 次 —— 并发撞风控时把计数喂饱, 与白名单分支的 R6 同款形状)。
#[tokio::test]
async fn concurrent_song_detail_failure_is_shared_not_retried() {
    let http = CountingHttp::start(200, r#"{"code":-462,"message":"需要行为验证"}"#);
    let base = http.base();
    let p = std::sync::Arc::new(NeteaseProvider::with_domain_for_test(
        Session::default(),
        base,
    ));

    for result in concurrent_songs_detail(&p, "6,7", 8).await {
        let err = result.expect_err("风控码必须上抛");
        assert_eq!(err.kind, ProviderErrorKind::RiskControl);
        assert!(
            err.detail.contains("-462"),
            "等待者拿到的必须是 leader 那份错误: {}",
            err.detail
        );
    }
    assert_eq!(
        http.hits(),
        1,
        "并发同 ids 失败也只允许打一次上游(修复前是 8 次)"
    );
    assert_eq!(http.finish(), 1);

    // 失败只是"这一代"的结论, 不能把 key 钉死: 下一轮调用重新开一局
    let songs = tokio::time::timeout(std::time::Duration::from_secs(10), p.songs_detail("6,7"))
        .await
        .expect("假服务应在超时内回包");
    assert!(songs.is_err(), "假服务仍回风控码");
}
