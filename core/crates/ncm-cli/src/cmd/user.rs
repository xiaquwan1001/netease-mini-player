//! 用户/动态域命令: user / user-events / user-ranking / artist / feed-page / messages / medals / wiki.

use super::{announce, fmt_date, provider, short_line, Args, BoxErr};
use ncm_provider::{Capability, RankingPeriod};
use ncm_service::Core;

pub(crate) async fn user(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 他人主页(匿名可用): 资料 + 公开歌单. 用来验证 B1「听众/粉丝 -> 用户主页」的数据面.
    let uid: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm user <uid>")?
        .parse()?;
    announce(core);
    let p = provider(core, Capability::ProfileDetail)?;
    let d = p.user_profile(uid).await?;
    println!(
        "{} (uid={}) Lv.{} 关注 {} / 粉丝 {} 签名: {}",
        d.nickname,
        d.user_id,
        d.level,
        d.follows,
        d.followeds,
        short_line(&d.signature, 40)
    );
    let pl = provider(core, Capability::Playlist)?;
    let lists = pl.user_playlists_of(uid, 30).await?;
    println!("公开歌单 {} 个", lists.len());
    for l in lists.iter().take(10) {
        println!(
            "  - [{}] {} ({} 首)",
            l.id,
            short_line(&l.name, 24),
            l.track_count
        );
    }
    Ok(())
}

pub(crate) async fn user_events(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let uid: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm user-events <uid> [limit] [lasttime]")?
        .parse()?;
    let limit: u32 = args
        .positional
        .get(1)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(20);
    let last: i64 = args
        .positional
        .get(2)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(-1);
    let p = provider(core, Capability::Feed)?;
    announce(core);
    // 用带游标的 page 版: 把「单页上限 ≠ limit」变成可观测量(count/more/oldest_time),
    // 翻页只认 more 与 lasttime_out, 不再靠"条数是否满页"猜.
    let page = p.user_events_page(uid, limit, last).await?;
    let oldest = page.events.iter().map(|e| e.time_ms).min().unwrap_or(0);
    println!(
        "uid={uid} limit={limit} lasttime_in={last} count={} more={} lasttime_out={} oldest_time={oldest}",
        page.events.len(),
        page.more,
        page.last_time
    );
    for e in page.events.iter().take(10) {
        println!(
            "  [{}] kind={} user={} time={} text={}",
            e.id,
            e.kind,
            e.user_name,
            e.time_ms,
            short_line(&e.text, 30)
        );
    }
    Ok(())
}

pub(crate) async fn user_ranking(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let uid: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm user-ranking <uid> [--period week]")?
        .parse()?;
    let period = if args.value("--period").as_deref() == Some("week") {
        RankingPeriod::Week
    } else {
        RankingPeriod::All
    };
    let p = provider(core, Capability::ListeningRank)?;
    announce(core);
    let list = p.play_ranking_of(uid, period).await?;
    println!("uid={uid} period={:?} count={}", period, list.len());
    for (i, e) in list.iter().take(10).enumerate() {
        println!(
            "{:>3}. play={} score={} [{}] {}",
            i + 1,
            e.play_count,
            e.score,
            e.song.id,
            e.song.name
        );
    }
    Ok(())
}

pub(crate) async fn artist(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm artist <artistId>")?
        .parse()?;
    let p = provider(core, Capability::Artist)?;
    announce(core);
    let a = p.artist_detail(id).await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&a)?);
    } else {
        println!(
            "[{}] {} alias={:?} avatar={:?}",
            a.id, a.name, a.alias, a.avatar_url
        );
        println!(
            "  albums={} songs={} desc={} chars",
            a.album_count,
            a.music_count,
            a.brief_desc.chars().count()
        );
        for s in a.songs.iter().take(10) {
            println!("  song [{}] {} — {}", s.id, s.name, s.artist_line());
        }
        for al in a.albums.iter().take(10) {
            println!(
                "  album[{}] {} ({} 首) {}",
                al.id,
                al.name,
                al.track_count,
                al.cover_url.clone().unwrap_or_default()
            );
        }
    }
    Ok(())
}

pub(crate) async fn feed_page(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let limit: u32 = args
        .positional
        .first()
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(20);
    let last: i64 = args
        .positional
        .get(1)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(-1);
    let p = provider(core, Capability::Feed)?;
    announce(core);
    let page = p.feed_page(limit, last).await?;
    println!(
        "limit={limit} lasttime_in={last} count={} lasttime_out={} more={}",
        page.events.len(),
        page.last_time,
        page.more
    );
    for e in page.events.iter().take(10) {
        println!(
            "  [{}] kind={} user={} time={} text={}",
            e.id,
            e.kind,
            e.user_name,
            e.time_ms,
            short_line(&e.text, 30)
        );
    }
    Ok(())
}

pub(crate) async fn messages(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 未读数 / 私信会话 / 通知 / 评论消息
    //   ncm messages            未读数
    //   ncm messages dm         私信会话列表
    //   ncm messages dm <uid>   与某人的私信历史
    //   ncm messages notice     通知
    //   ncm messages comment    评论/回复
    announce(core);
    let p = provider(core, Capability::Message)?;
    match args.positional.first().map(String::as_str) {
        None => {
            let c = p.message_counts().await?;
            println!(
                "private={} notice={} comment={} forward={} total={}",
                c.private,
                c.notices,
                c.comments,
                c.forwards,
                c.total()
            );
        }
        Some("dm") => match args.positional.get(1) {
            Some(uid) => {
                let uid: u64 = uid.parse()?;
                let limit: u32 = args
                    .value("--limit")
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(30);
                let list = p.private_history(uid, limit, 0).await?;
                println!("count = {}", list.len());
                for m in list.iter() {
                    println!(
                        "[{}] {}: {}",
                        if m.from_me {
                            "我"
                        } else {
                            m.nickname.as_str()
                        },
                        m.time_ms,
                        m.content
                    );
                }
            }
            None => {
                let limit: u32 = args
                    .value("--limit")
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(20);
                let list = p.private_sessions(limit, 0).await?;
                println!("count = {}", list.len());
                for s in list.iter() {
                    println!(
                        "[{}] {} (未读 {}) {} <- {}",
                        s.user_id,
                        s.nickname,
                        s.unread,
                        s.last_time_ms,
                        short_line(&s.last_message, 60)
                    );
                }
            }
        },
        Some("notice") => {
            let limit: u32 = args
                .value("--limit")
                .and_then(|v| v.parse().ok())
                .unwrap_or(20);
            let list = p.message_notices(limit, 0).await?;
            println!("count = {}", list.len());
            for i in list.iter() {
                println!(
                    "[{}] {} {} {}",
                    i.time_ms,
                    i.actor,
                    i.text,
                    short_line(&i.detail, 40)
                );
            }
        }
        Some("comment") => {
            let limit: u32 = args
                .value("--limit")
                .and_then(|v| v.parse().ok())
                .unwrap_or(20);
            let list = p.comment_messages(limit).await?;
            println!("count = {}", list.len());
            for i in list.iter() {
                println!(
                    "[{}] {}: {} ({})",
                    i.time_ms,
                    i.actor,
                    short_line(&i.text, 50),
                    short_line(&i.detail, 30)
                );
            }
        }
        Some(other) => return Err(format!("unknown messages kind: {other}").into()),
    }
    Ok(())
}

pub(crate) async fn medals(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // 勋章墙(user_medal): 已获得/进行中/未开始/即将获得
    announce(core);
    let p = provider(core, Capability::ProfileDetail)?;
    let wall = p.user_medals().await?;
    let got = wall.medals.iter().filter(|m| m.obtained).count();
    println!(
        "勋章: 已获得 {}/{}(接口 medalNum={})",
        got,
        wall.medals.len(),
        wall.medal_num
    );
    for m in wall.medals.iter().filter(|m| !m.obtained).take(10) {
        println!(
            "  [{}] {} {}",
            m.status,
            m.name,
            m.progress_text.clone().unwrap_or_default()
        );
    }
    for m in wall.medals.iter().filter(|m| m.obtained).take(5) {
        println!(
            "  [取得] {} {} {}",
            m.name,
            m.level_title.clone().unwrap_or_default(),
            fmt_date(m.obtain_time_ms.unwrap_or(0))
        );
    }
    Ok(())
}

pub(crate) async fn wiki(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm wiki <songId>")?
        .parse()?;
    announce(core);
    let p = provider(core, Capability::Wiki)?;
    let facts = p.song_wiki(id).await?;
    println!("facts = {}", facts.len());
    for f in facts {
        println!("  {}: {}", f.label, f.value);
    }
    Ok(())
}
