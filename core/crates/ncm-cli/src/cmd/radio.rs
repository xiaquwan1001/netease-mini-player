//! 电台/播客域命令: radio-* 与 podcast-radio.

use super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn radio_cats(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    let p = provider(core, Capability::RadioExplore)?;
    announce(core);
    let home = p.radio_explore_home().await?;
    println!("categories = {}", home.categories.len());
    for c in home.categories.iter().take(40) {
        println!("  [{}] {}", c.id, c.name);
    }
    println!("picks = {} 组", home.picks.len());
    for g in &home.picks {
        println!("  -- {} [{}]", g.category_name, g.category_id);
        for r in g.radios.iter().take(3) {
            println!(
                "     [{}] {} — {} ({} 集, {} 播放)",
                r.id, r.name, r.dj_name, r.program_count, r.play_count
            );
        }
    }
    Ok(())
}

pub(crate) async fn radio_rec(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let cate: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm radio-rec <cateId>")?
        .parse()?;
    let p = provider(core, Capability::RadioExplore)?;
    announce(core);
    let list = p.radio_recommend(cate).await?;
    println!("count = {}", list.len());
    for (i, r) in list.iter().take(30).enumerate() {
        println!(
            "{:>3}. [{}] {} — {} ({} 集) {}",
            i + 1,
            r.id,
            r.name,
            r.dj_name,
            r.program_count,
            r.cover_url.clone().unwrap_or_default()
        );
    }
    Ok(())
}

pub(crate) async fn radio_top(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kind = args
        .positional
        .first()
        .ok_or("usage: ncm radio-top <hot|new|pay|hours|newcomer|popular|program>")?
        .clone();
    let p = provider(core, Capability::RadioExplore)?;
    announce(core);
    let t = p.radio_toplist(&kind).await?;
    if !t.radios.is_empty() {
        println!("电台榜 {} ({} 条)", kind, t.radios.len());
        for r in t.radios.iter().take(20) {
            println!(
                "{:>3}. [{}] {} — {} 得分={} 播放={} (上期 {})",
                r.rank, r.radio_id, r.name, r.dj_name, r.score, r.play_count, r.last_rank
            );
        }
    }
    if !t.djs.is_empty() {
        println!("主播榜 {} ({} 条)", kind, t.djs.len());
        for d in t.djs.iter().take(20) {
            println!(
                "{:>3}. [{}] {} 得分={} 粉丝={} (上期 {})",
                d.rank, d.user_id, d.nickname, d.score, d.followed_count, d.last_rank
            );
        }
    }
    if !t.programs.is_empty() {
        println!("节目榜 {} ({} 条)", kind, t.programs.len());
        for e in t.programs.iter().take(20) {
            println!(
                "{:>3}. [{}] {} — {} ({}ms)",
                e.rank, e.program.id, e.program.name, e.program.dj_name, e.program.duration_ms
            );
        }
    }
    if t.radios.is_empty() && t.djs.is_empty() && t.programs.is_empty() {
        println!("榜单 {} 为空", kind);
    }
    Ok(())
}

pub(crate) async fn radio_sub(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm radio-sub <radioId> [limit]")?
        .parse()?;
    let limit: u32 = args
        .positional
        .get(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(10);
    let p = provider(core, Capability::RadioExplore)?;
    announce(core);
    let page = p.radio_subscribers(id, limit, None).await?;
    println!(
        "has_more = {}  count = {}",
        page.has_more,
        page.subscribers.len()
    );
    for s in &page.subscribers {
        println!("  [{}] {} {}", s.user_id, s.nickname, s.signature);
    }
    Ok(())
}

pub(crate) async fn podcast_radio(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm podcast-radio <id>")?
        .parse()?;
    let p = provider(core, Capability::PodcastDetail)?;
    announce(core);
    let r = p.podcast_radio(id).await?;
    println!("[{}] {}", r.id, r.name);
    println!("dj          = {}", r.dj_name);
    println!(
        "programs    = {}  plays = {}",
        r.program_count, r.play_count
    );
    if !r.description.is_empty() {
        println!(
            "desc        = {}",
            r.description.lines().next().unwrap_or("")
        );
    }
    Ok(())
}
