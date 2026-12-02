//! 歌曲详情/等级/热评: detail / level / hotcomments(排障直连 vendor).

use super::super::{announce, provider, vendor_client, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn detail(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 排障用: 直接看 vendor 的原始 privileges(st/pl/dl/fee/cp), 判断曲目是否无版权
    let ids = args
        .positional
        .first()
        .ok_or("usage: ncm detail <id[,id...]>")?;
    announce(core);
    let cookie = core.session.cookie.clone();
    let client = vendor_client(core);
    let mut q = ncm_api_rs::Query::new().cookie(&cookie).param("ids", ids);
    q.ua = Some(ncm_service::identity::platform_profile().ua.to_string());
    let resp = client.song_detail(&q).await?;
    let body = resp.body;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&body)?);
    } else {
        let privileges = body
            .get("privileges")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        for s in body
            .get("songs")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
        {
            let id = s.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            let name = s.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let fee = s.get("fee").and_then(|v| v.as_i64()).unwrap_or(-1);
            let st = s.get("st").and_then(|v| v.as_i64());
            let p = privileges
                .iter()
                .find(|p| p.get("id").and_then(|v| v.as_i64()) == Some(id));
            println!("[{id}] {name} fee={fee} st={st:?}");
            if let Some(p) = p {
                println!(
                    "     privilege: st={:?} pl={:?} dl={:?} fl={:?} fee={:?} cp={:?} maxbr={:?}",
                    p.get("st"),
                    p.get("pl"),
                    p.get("dl"),
                    p.get("fl"),
                    p.get("fee"),
                    p.get("cp"),
                    p.get("maxBr")
                );
            }
        }
    }
    Ok(())
}

pub(crate) async fn level(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // 账号听歌等级(user_level): 等级/听歌数进度/登录天数/权益
    announce(core);
    let p = provider(core, Capability::ProfileDetail)?;
    let l = p.user_level().await?;
    println!(
        "等级 Lv.{} 听歌 {}/{} 登录 {}/{} 进度 {:.2}%",
        l.level,
        l.now_play_count,
        l.next_play_count,
        l.now_login_count,
        l.next_login_count,
        l.progress * 100.0
    );
    for line in l.privileges.split('$').filter(|s| !s.trim().is_empty()) {
        println!("  权益: {line}");
    }
    Ok(())
}

pub(crate) async fn hotcomments(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kind = args
        .positional
        .first()
        .ok_or("usage: ncm hotcomments <song|playlist|album|podcast> <id> [limit]")?
        .clone();
    let id: u64 = args
        .positional
        .get(1)
        .ok_or("usage: ncm hotcomments <song|playlist|album|podcast> <id> [limit]")?
        .parse()?;
    let limit: u32 = args
        .positional
        .get(2)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(20);
    let thread_id =
        ncm_service::thread_id_for(&kind, id).ok_or_else(|| format!("unknown kind {kind}"))?;
    let p = provider(core, Capability::Comment)?;
    announce(core);
    let page = p.hot_comments(&thread_id, limit, 0).await?;
    println!(
        "hot total = {} has_more = {} shown = {}",
        page.total,
        page.has_more,
        page.comments.len()
    );
    for (i, c) in page.comments.iter().take(5).enumerate() {
        let first_line = c.content.lines().next().unwrap_or("");
        let short: String = first_line.chars().take(40).collect();
        println!(
            "{:>2}. {}({}) @{}: {} [赞 {}]",
            i + 1,
            c.user_name,
            c.id,
            if c.ip_location.is_empty() {
                "-"
            } else {
                &c.ip_location
            },
            short,
            c.liked_count
        );
    }
    Ok(())
}
