//! 电台/播客相关单测.

use crate::content::netease::*;
use ncm_provider::ProviderErrorKind;
use serde_json::json;

// ---- B10 电台补充(只读) ----

/// dj_catelist: 顶层直接是 categories, 没有 code; 缺字段要兜底
#[test]
fn radio_categories_parses_real_shape() {
    let body = json!({"categories": [
        {"id": 3, "name": "情感", "pic56x56Url": "https://p4.music.126.net/x.jpg",
         "picWebUrl": "https://p3.music.126.net/y.jpg"},
        {"id": 2, "name": "音乐播客"}
    ]});
    let cats = parse_radio_categories(&body);
    assert_eq!(cats.len(), 2);
    assert_eq!(cats[0].id, 3);
    assert_eq!(cats[0].name, "情感");
    assert!(cats[0].cover_url.starts_with("https://"));
    assert!(cats[1].cover_url.is_empty());
    // 空/缺 categories → 空列表不报错
    assert!(parse_radio_categories(&json!({})).is_empty());
}

/// dj_category_recommend: data 是数组, radios 元素与 DjRadio 同形状(icon 可 null)
#[test]
fn radio_picks_parses_real_shape() {
    let body = json!({"code": 200, "data": [
        {"categoryId": 3, "categoryName": "情感", "radios": [
            {"id": 526564706, "name": "伴听FM", "picUrl": "https://x.jpg",
             "playCount": 6555956u64, "programCount": 18, "subCount": 0,
             "lastProgramName": "想和你把生活过成一首诗", "radioFeeType": 0, "icon": null,
             "dj": {"nickname": "小北"}}
        ]}
    ]});
    let picks = parse_radio_picks(&body);
    assert_eq!(picks.len(), 1);
    assert_eq!(picks[0].category_id, 3);
    assert_eq!(picks[0].radios.len(), 1);
    assert_eq!(picks[0].radios[0].name, "伴听FM");
    assert_eq!(picks[0].radios[0].dj_name, "小北");
    // data 缺失 → 空
    assert!(parse_radio_picks(&json!({"code": 200})).is_empty());
}

/// dj_toplist: 顶层 toplist, 元素带 rank/score/lastRank, rcmdtext 全小写
#[test]
fn radio_toplist_radios_parses_real_shape() {
    let body = json!({"code": 200, "toplist": [
        {"rank": 1, "lastRank": 3, "score": 116563u64, "category": "创作翻唱", "categoryId": 2001,
         "id": 792868378u64, "name": "一条小团团OvO的翻唱合集", "picUrl": "http://p2.music.126.net/x.jpg",
         "playCount": 131838544u64, "programCount": 56, "subCount": 456521u64,
         "creatorName": "一条小团团OvO", "dj": {"nickname": "一条小团团OvO"},
         "rcmdtext": "可神经可温柔的宝藏女声"}
    ]});
    let t = parse_radio_toplist_radios(&body);
    assert_eq!(t.radios.len(), 1);
    let r = &t.radios[0];
    assert_eq!(r.rank, 1);
    assert_eq!(r.last_rank, 3);
    assert_eq!(r.radio_id, 792868378);
    assert_eq!(r.dj_name, "一条小团团OvO");
    assert_eq!(r.rcmd_text, "可神经可温柔的宝藏女声");
    assert_eq!(r.play_count, 131838544);
    // pay 榜形状(在 data.list 下) + 缺 dj 用 creatorName 兜底 + lastRank=-1
    let pay = json!({"code": 200, "data": {"list": [
        {"rank": 1, "lastRank": -1, "id": 988499285u64, "name": "猫小九历险记",
         "picUrl": "https://p3.music.126.net/y.jpg", "creatorName": "奇喵君故事", "score": 11104632u64}
    ]}});
    let t = parse_radio_toplist_radios(&pay);
    assert_eq!(t.radios.len(), 1);
    assert_eq!(t.radios[0].dj_name, "奇喵君故事");
    assert_eq!(t.radios[0].last_rank, -1);
    assert_eq!(t.radios[0].program_count, 0);
    // 缺 toplist → 空
    assert!(parse_radio_toplist_radios(&json!({"code": 200}))
        .radios
        .is_empty());
}

/// 主播榜(hours/newcomer/popular): data.list 是用户, 字段 nickName(驼峰)
#[test]
fn radio_toplist_djs_parses_real_shape() {
    let body = json!({"code": 200, "data": {"list": [
        {"rank": 1, "lastRank": 2, "id": 287921940u64, "nickName": "开心锤锤",
         "avatarUrl": "http://p1.music.126.net/z.jpg", "score": 3581801u64,
         "userFollowedCount": 79757u64, "userType": 4, "avatarDetail": null}
    ]}});
    let t = parse_radio_toplist_djs(&body);
    assert_eq!(t.djs.len(), 1);
    let d = &t.djs[0];
    assert_eq!(d.rank, 1);
    assert_eq!(d.user_id, 287921940);
    assert_eq!(d.nickname, "开心锤锤");
    assert_eq!(d.followed_count, 79757);
    // data.list 缺失 → 空
    assert!(parse_radio_toplist_djs(&json!({"code": 200}))
        .djs
        .is_empty());
    assert!(parse_radio_toplist_djs(&json!({"code": 200, "data": {}}))
        .djs
        .is_empty());
}

/// 节目榜: toplist 元素 = {rank,lastRank,program}; program 与 dj_program 同形状
#[test]
fn radio_toplist_programs_parses_real_shape() {
    let body = json!({"code": 200, "toplist": [
        {"rank": 1, "lastRank": 3, "program": {
            "id": 3731681674u64, "name": "罗言新歌", "coverUrl": "https://p3.music.126.net/a.jpg",
            "duration": 92400, "description": "比冬天先来的是罗言的新歌",
            "dj": {"nickname": "_XXXTENTACION-_"}, "mainSong": {"id": 1, "name": "s"}}}
    ]});
    let t = parse_radio_toplist_programs(&body);
    assert_eq!(t.programs.len(), 1);
    assert_eq!(t.programs[0].rank, 1);
    assert_eq!(t.programs[0].program.name, "罗言新歌");
    assert_eq!(t.programs[0].program.duration_ms, 92400);
    // 缺 program 的条目跳过
    let partial = json!({"code": 200, "toplist": [
        {"rank": 2, "lastRank": 1},
        {"rank": 3, "lastRank": 2, "program": {"id": 9u64, "name": "p"}}
    ]});
    let t = parse_radio_toplist_programs(&partial);
    assert_eq!(t.programs.len(), 1);
    assert_eq!(t.programs[0].program.id, 9);
}

/// dj_subscriber: 顶层 hasMore + subscribers(完整 user 对象)
#[test]
fn radio_subscribers_parses_real_shape() {
    let body = json!({"code": 200, "hasMore": true, "subscribers": [
        {"userId": 1594251132u64, "nickname": "饱饭三餐何来忧", "avatarUrl": "http://x.jpg",
         "signature": "一个喜欢音乐的过客！", "subscribeTime": 1793611157940u64, "userType": 0}
    ]});
    let p = parse_radio_subscribers(&body).expect("subs");
    assert!(p.has_more);
    assert_eq!(p.subscribers.len(), 1);
    assert_eq!(p.subscribers[0].user_id, 1594251132);
    assert_eq!(p.subscribers[0].subscribe_time_ms, 1793611157940);
    // subscribers 缺失/为空 → 空页不报错
    let empty = parse_radio_subscribers(&json!({"code": 200, "hasMore": false})).expect("empty");
    assert!(!empty.has_more);
    assert!(empty.subscribers.is_empty());
}

#[test]
fn podcast_mapping() {
    let hot = json!({"code": 200, "djRadios": [
        {"id": 5, "name": "电台", "picUrl": "http://p/r.jpg", "desc": "d", "dj": {"nickname": "主播"}, "programCount": 33, "playCount": 100}
    ]});
    let radios = parse_podcast_hot(&hot);
    assert_eq!(radios.len(), 1);
    assert_eq!(radios[0].dj_name, "主播");
    assert_eq!(radios[0].program_count, 33);

    let programs = json!({"code": 200, "programs": [{
        "id": 6, "name": "单集", "coverUrl": "http://p/c.jpg", "duration": 22125,
        "dj": {"nickname": "主播"}, "radio": {"id": 5, "name": "电台"}, "description": "dd",
        "mainSong": {"id": 1442398087, "name": "单集", "artists": [{"name": "主播"}], "album": {"id": 0, "name": ""}, "duration": 22125, "fee": 0}
    }]});
    let list = parse_podcast_programs(&programs);
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].radio_id, 5);
    assert_eq!(list[0].duration_ms, 22125);
    assert_eq!(list[0].song.as_ref().unwrap().id.0, 1442398087);
}

#[test]
fn podcast_radio_detail_mapping() {
    let body = json!({
        "code": 200,
        "data": {"id": 5, "name": "电台", "picUrl": "http://p/r.jpg", "desc": "d",
                 "dj": {"nickname": "主播", "userId": 9001}, "programCount": 33, "playCount": 100,
                 "subed": true, "subCount": 4567}
    });
    let r = parse_podcast_radio_detail(&body).unwrap();
    assert_eq!(r.id, 5);
    assert_eq!(r.name, "电台");
    assert_eq!(r.cover_url.as_deref(), Some("http://p/r.jpg"));
    assert_eq!(r.dj_name, "主播");
    assert_eq!(r.dj_id, 9001, "主播 uid 要取 dj.userId(F5 主播可点)");
    assert_eq!(r.program_count, 33);
    assert_eq!(r.subed, Some(true));
    assert_eq!(r.sub_count, 4567);
    let err = parse_podcast_radio_detail(&json!({"code": 200})).unwrap_err();
    assert_eq!(err.kind, ProviderErrorKind::NotFound);
}

/// 列表通道(dj_hot / dj_category_recommend)不带 subed ⇒ 必须是 None(不是 false),
/// 否则 UI 会把「没告诉你」画成「未收藏」。dj_id 同理缺字段时为 0(不可点)。
#[test]
fn podcast_radio_missing_subed_is_none_not_false() {
    let hot = json!({"code": 200, "djRadios": [
        {"id": 7, "name": "x", "dj": {"nickname": "主播"}, "programCount": 1}
    ]});
    let r = &parse_podcast_hot(&hot)[0];
    assert_eq!(r.subed, None);
    assert_eq!(r.sub_count, 0);
    assert_eq!(r.dj_id, 0);
    // 显式 false 要如实保留(已登录但未收藏)
    let off = json!({"code": 200, "data": {"id": 5, "name": "x", "subed": false, "subCount": 0}});
    assert_eq!(parse_podcast_radio_detail(&off).unwrap().subed, Some(false));
}

#[test]
fn subscribed_podcasts_and_artists() {
    let subs = json!({"code": 200, "djRadios": [
        {"id": 5, "name": "订阅电台", "picUrl": "http://p/r.jpg", "dj": {"nickname": "主播"}, "programCount": 3}
    ]});
    let radios = parse_subscribed_podcasts(&subs);
    assert_eq!(radios.len(), 1);
    assert_eq!(radios[0].name, "订阅电台");

    let artists = json!({"code": 200, "data": [
        {"id": 6452, "name": "周杰伦", "picUrl": "http://p/a.jpg"},
        {"id": 0}
    ]});
    let list = parse_subscribed_artists(&artists);
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].name, "周杰伦");
}

// ---------------------------------------------------------------------------
// P1a: 播客节目的正序/倒序 —— `asc` 必须进缓存 key, 否则倒序请求会被喂成正序
// ---------------------------------------------------------------------------

use crate::content::netease::tests::cloud::CountingHttp;

/// dj_program 的真实形状: 顶层 programs[], 元素带 mainSong.
const PROGRAMS_BODY: &str = r#"{"code":200,"more":false,"programs":[
    {"id":6,"name":"单集","coverUrl":"http://p/c.jpg","duration":22125,
     "dj":{"nickname":"主播"},"radio":{"id":5,"name":"电台"},"description":"dd",
     "mainSong":{"id":1442398087,"name":"单集","artists":[{"name":"主播"}],
                 "album":{"id":0,"name":""},"duration":22125,"fee":0}}]}"#;

async fn programs_ordered(p: &NeteaseProvider, ascending: bool) -> Vec<ncm_domain::PodcastProgram> {
    tokio::time::timeout(
        std::time::Duration::from_secs(10),
        p.podcast_programs_ordered(5, 30, 0, ascending),
    )
    .await
    .expect("假服务应在超时内回包")
    .unwrap_or_else(|e| panic!("podcast_programs_ordered(asc={ascending}) 应成功: {e:?}"))
}

/// 同一 rid 的正/倒序**不能互相命中**: `asc` 没进 key 时"第二次 0 次上游"会变成
/// "第二次拿到的是另一个顺序的结果". 同时验证同参重取命中缓存(不重复请求).
#[tokio::test]
async fn podcast_programs_asc_is_part_of_the_cache_key() {
    let http = CountingHttp::start(200, PROGRAMS_BODY);
    let p = NeteaseProvider::with_domain_for_test(Session::default(), http.base());

    let desc = programs_ordered(&p, false).await;
    assert_eq!(http.hits(), 1, "正序首次必须打上游");
    let asc = programs_ordered(&p, true).await;
    assert_eq!(
        http.hits(),
        2,
        "换 asc 必须是一次新的上游请求(同一 key 会把倒序喂成正序)"
    );
    assert_eq!(desc.len(), asc.len());
    assert_eq!(desc[0].id, asc[0].id, "假服务两边回同一份 body");

    programs_ordered(&p, false).await;
    programs_ordered(&p, true).await;
    assert_eq!(http.hits(), 2, "同参重取必须命中各自那条缓存");
    assert_eq!(http.finish(), 2);
}

/// 老入口 `podcast_programs`(不带 asc)行为逐字不变: 解析结果与 `ascending=false` 相同,
/// 且它自己的缓存 key 没被改动(仍是 rid/limit/offset 三项).
#[tokio::test]
async fn podcast_programs_legacy_entry_unchanged() {
    let http = CountingHttp::start(200, PROGRAMS_BODY);
    let p = NeteaseProvider::with_domain_for_test(Session::default(), http.base());

    let legacy = tokio::time::timeout(
        std::time::Duration::from_secs(10),
        p.podcast_programs(5, 30, 0),
    )
    .await
    .expect("假服务应在超时内回包")
    .expect("老入口应成功");
    assert_eq!(http.hits(), 1);
    assert_eq!(legacy.len(), 1);
    assert_eq!(legacy[0].radio_id, 5);

    // 老入口自己再取一次: 命中缓存(不是借道新入口的 key)
    tokio::time::timeout(
        std::time::Duration::from_secs(10),
        p.podcast_programs(5, 30, 0),
    )
    .await
    .expect("假服务应在超时内回包")
    .expect("老入口第二次应成功");
    assert_eq!(http.hits(), 1, "老入口的 key 口径不变(同参命中缓存)");

    let ordered = programs_ordered(&p, false).await;
    assert_eq!(
        http.hits(),
        2,
        "新入口的 key 多了 asc 一项(与老入口不共用条目)"
    );
    assert_eq!(
        ordered.iter().map(|p| p.id).collect::<Vec<_>>(),
        legacy.iter().map(|p| p.id).collect::<Vec<_>>(),
        "asc=false 的解析结果必须与老入口逐字一致"
    );
    assert_eq!(http.finish(), 2);
}
