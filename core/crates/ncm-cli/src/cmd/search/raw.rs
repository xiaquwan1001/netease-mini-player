//! 搜索排障直连 vendor: searchraw(原始 cloudsearch) 与 raw(任意端点方法分派).

use super::super::{announce, vendor_client, Args, BoxErr};
use ncm_service::Core;

pub(crate) async fn searchraw(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 排障用: 搜索接口的原始返回(看 songs[].privilege 与 st, 判断无版权曲目被过滤/灰显)
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm searchraw <keywords> [--limit 10]")?;
    let limit = args.value("--limit").unwrap_or_else(|| "10".into());
    announce(core);
    let cookie = core.session.cookie.clone();
    let client = vendor_client(core);
    let mut q = ncm_api_rs::Query::new()
        .cookie(&cookie)
        .param("keywords", kw)
        .param("limit", &limit)
        .param("offset", "0")
        .param("type", "1");
    q.ua = Some(ncm_service::identity::platform_profile().ua.to_string());
    let resp = client.cloudsearch(&q).await?;
    let body = resp.body;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&body)?);
    } else {
        let songs = body
            .get("result")
            .and_then(|r| r.get("songs"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        for s in songs {
            let id = s.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            let name = s.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let fee = s.get("fee").and_then(|v| v.as_i64()).unwrap_or(-1);
            let artist = s
                .get("ar")
                .and_then(|v| v.as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.get("name").and_then(|n| n.as_str()))
                        .collect::<Vec<_>>()
                        .join("/")
                })
                .unwrap_or_default();
            let priv_st = s
                .get("privilege")
                .and_then(|p| p.get("st"))
                .map(|v| v.to_string())
                .unwrap_or_else(|| "-".into());
            let priv_pl = s
                .get("privilege")
                .and_then(|p| p.get("pl"))
                .map(|v| v.to_string())
                .unwrap_or_else(|| "-".into());
            println!("[{id}] {name} — {artist} fee={fee} privilege.st={priv_st} pl={priv_pl}");
        }
    }
    Ok(())
}

pub(crate) async fn raw(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 排障/建模用: 直接打任意 vendor 端点并打印原始 JSON.
    // 用法: ncm raw <method> [key=value ...]
    // methods: recommend_songs | recommend_resource | playmode | search_suggest |
    //          recent | dj_detail | dj_program | dj_program_detail | album | fm |
    //          search_hot | search_default | dj_sublist | artist_sublist | event
    let method = args
        .positional
        .first()
        .ok_or("usage: ncm raw <method> [key=value ...]")?
        .clone();
    announce(core);
    let cookie = core.session.cookie.clone();
    let client = vendor_client(core);
    let mut q = ncm_api_rs::Query::new().cookie(&cookie);
    q.ua = Some(ncm_service::identity::platform_profile().ua.to_string());
    for p in args.positional.iter().skip(1) {
        if let Some((k, v)) = p.split_once('=') {
            q = q.param(k, v);
        }
    }
    let resp = match method.as_str() {
        "mv_detail" => client.mv_detail(&q).await?,
        "mv_url" => client.mv_url(&q).await?,
        "cloudsearch" => client.cloudsearch(&q).await?,
        "artist_detail" => client.artist_detail(&q).await?,
        "artist_album" => client.artist_album(&q).await?,
        "artist_top_song" => client.artist_top_song(&q).await?,
        "recommend_songs" => client.recommend_songs(&q).await?,
        "recommend_resource" => client.recommend_resource(&q).await?,
        "playmode" => client.playmode_intelligence_list(&q).await?,
        "search_suggest" => client.search_suggest(&q).await?,
        "recent" => client.record_recent_song(&q).await?,
        "dj_detail" => client.dj_detail(&q).await?,
        "dj_program" => client.dj_program(&q).await?,
        "dj_program_detail" => client.dj_program_detail(&q).await?,
        "album" => client.album(&q).await?,
        "fm" => client.personal_fm(&q).await?,
        "search_hot" => client.search_hot(&q).await?,
        "search_default" => client.search_default(&q).await?,
        "dj_sublist" => client.dj_sublist(&q).await?,
        "artist_sublist" => client.artist_sublist(&q).await?,
        "event" => client.event(&q).await?,
        "user_event" => client.user_event(&q).await?,
        "dj_hot" => client.dj_hot(&q).await?,
        "style_preference" => client.style_preference(&q).await?,
        "style_song" => client.style_song(&q).await?,
        "style_playlist" => client.style_playlist(&q).await?,
        "style_list" => client.style_list(&q).await?,
        "user_record" => client.user_record(&q).await?,
        "history_recommend_songs" => client.history_recommend_songs(&q).await?,
        "history_recommend_songs_detail" => client.history_recommend_songs_detail(&q).await?,
        "personalized_newsong" => client.personalized_newsong(&q).await?,
        "album_new" => client.album_new(&q).await?,
        "top_album" => client.top_album(&q).await?,
        "simi_song" => client.simi_song(&q).await?,
        "simi_playlist" => client.simi_playlist(&q).await?,
        "simi_artist" => client.simi_artist(&q).await?,
        "toplist_detail" => client.toplist_detail(&q).await?,
        "toplist_detail_v2" => client.toplist_detail_v2(&q).await?,
        "playlist_catlist" => client.playlist_catlist(&q).await?,
        "top_playlist" => client.top_playlist(&q).await?,
        "top_playlist_highquality" => client.top_playlist_highquality(&q).await?,
        "album_sublist" => client.album_sublist(&q).await?,
        "record_recent_album" => client.record_recent_album(&q).await?,
        "record_recent_playlist" => client.record_recent_playlist(&q).await?,
        "record_recent_dj" => client.record_recent_dj(&q).await?,
        "daily_signin" => client.daily_signin(&q).await?,
        "signin_progress" => client.signin_progress(&q).await?,
        "comment_delete" => client.comment_delete(&q).await?,
        "song_wiki_summary" => client.song_wiki_summary(&q).await?,
        "user_level" => client.user_level(&q).await?,
        "user_medal" => client.user_medal(&q).await?,
        "top_song" => client.top_song(&q).await?,
        "top_artists" => client.top_artists(&q).await?,
        "album_newest" => client.album_newest(&q).await?,
        "search_multimatch" => client.search_multimatch(&q).await?,
        "pl_count" => client.pl_count(&q).await?,
        "comment_hot" => client.comment_hot(&q).await?,
        // 老评论端点(weapi R_SO_4_/R_MV_5_/R_AL_3_/A_PL_0_/A_DJ_1_): 排障用
        "comment_music" => client.comment_music(&q).await?,
        "comment_album" => client.comment_album(&q).await?,
        "comment_playlist" => client.comment_playlist(&q).await?,
        "comment_dj" => client.comment_dj(&q).await?,
        // 新版评论端点(eapi): sortType 1 推荐 / 2 热度 / 3 时间 —— 排序排障入口
        "comment_new" => client.comment_new(&q).await?,
        "comment_info_list" => client.comment_info_list(&q).await?,
        "comment_mv" => client.comment_mv(&q).await?,
        "comment_video" => client.comment_video(&q).await?,
        "lyric_new" => client.lyric_new(&q).await?,
        "vip_sign_info" => client.vip_sign_info(&q).await?,
        "vip_info_v2" => client.vip_info_v2(&q).await?,
        "digital_album_detail" => client.digital_album_detail(&q).await?,
        "digital_album_purchased" => client.digital_album_purchased(&q).await?,
        "digital_album_sales" => client.digital_album_sales(&q).await?,
        "song_purchased" => client.song_purchased(&q).await?,
        "vip_tasks" => client.vip_tasks(&q).await?,
        "vip_growthpoint" => client.vip_growthpoint(&q).await?,
        "msg_private" => client.msg_private(&q).await?,
        "msg_private_history" => client.msg_private_history(&q).await?,
        "msg_notices" => client.msg_notices(&q).await?,
        "msg_comments" => client.msg_comments(&q).await?,
        "msg_forwards" => client.msg_forwards(&q).await?,
        "msg_recentcontact" => client.msg_recentcontact(&q).await?,
        "search_hot_detail" => client.search_hot_detail(&q).await?,
        "dj_catelist" => client.dj_catelist(&q).await?,
        "dj_category_recommend" => client.dj_category_recommend(&q).await?,
        "dj_recommend_type" => client.dj_recommend_type(&q).await?,
        "dj_toplist" => client.dj_toplist(&q).await?,
        "dj_toplist_hours" => client.dj_toplist_hours(&q).await?,
        "dj_toplist_newcomer" => client.dj_toplist_newcomer(&q).await?,
        "dj_toplist_pay" => client.dj_toplist_pay(&q).await?,
        "dj_toplist_popular" => client.dj_toplist_popular(&q).await?,
        "dj_program_toplist" => client.dj_program_toplist(&q).await?,
        "dj_subscriber" => client.dj_subscriber(&q).await?,
        other => return Err(format!("unknown raw method: {other}").into()),
    };
    println!("{}", serde_json::to_string_pretty(&resp.body)?);
    Ok(())
}
