//! 搜索查询命令: search / searchall / search-mv / suggestkw / exact / hotdetail.

use super::super::{announce, provider, Args, BoxErr};
use ncm_provider::{Capability, SearchQuery};
use ncm_service::Core;

pub(crate) async fn search(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm search <keywords>")?;
    let mut q = SearchQuery::new(kw.clone());
    if let Some(l) = args.value("--limit") {
        q.limit = l.parse()?;
    }
    if let Some(o) = args.value("--offset") {
        q.offset = o.parse()?;
    }
    let p = provider(core, Capability::Search)?;
    announce(core);
    let page = p.search(&q).await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&page)?);
    } else {
        println!("total={} has_more={}", page.total, page.has_more);
        for (i, s) in page.songs.iter().enumerate() {
            println!(
                "{:>3}. [{}] {} — {} ({:.0}s) fee={:?} vip={}",
                i + 1,
                s.id,
                s.name,
                s.artist_line(),
                s.duration_ms as f64 / 1000.0,
                s.fee,
                if s.is_vip() { "Y" } else { "N" }
            );
        }
    }
    Ok(())
}

pub(crate) async fn searchall(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm searchall <keywords>")?;
    let p = provider(core, Capability::SearchAll)?;
    announce(core);
    let mut q = SearchQuery::new(kw.clone());
    if let Some(l) = args.value("--limit") {
        q.limit = l.parse()?;
    }
    let b = p.search_all(&q).await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&b)?);
    } else {
        println!(
            "songs={} (total {}) artists={} albums={} playlists={} podcasts={} users={}",
            b.songs.len(),
            b.song_total,
            b.artists.len(),
            b.albums.len(),
            b.playlists.len(),
            b.podcasts.len(),
            b.users.len()
        );
        for a in b.artists.iter().take(5) {
            println!("  artist [{}] {} {}", a.id, a.name, a.alias);
        }
        for a in b.albums.iter().take(5) {
            println!(
                "  album  [{}] {} — {} ({} 首) {}",
                a.id,
                a.name,
                a.artist,
                a.track_count,
                a.cover_url.clone().unwrap_or_default()
            );
        }
        for a in b.playlists.iter().take(5) {
            println!(
                "  list   [{}] {} — {} ({} 首)",
                a.id, a.name, a.creator_name, a.track_count
            );
        }
        for a in b.podcasts.iter().take(5) {
            println!(
                "  podcast[{}] {} — {} ({} 集)",
                a.id, a.name, a.dj_name, a.program_count
            );
        }
        for u in b.users.iter().take(5) {
            println!("  user   [{}] {} {}", u.id, u.name, u.signature);
        }
    }
    Ok(())
}

pub(crate) async fn search_mv(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 排障用: 综合搜索的 MV 分区(与 UI 同一条路径: cloudsearch type=1004 →
    // 相关性过滤 → 排序)。用户反馈「搜出来的 MV 不相关且只有一条」时用它复现。
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm search-mv <keywords>")?;
    let mut q = SearchQuery::new(kw.clone());
    if let Some(l) = args.value("--limit") {
        q.limit = l.parse()?;
    }
    let p = provider(core, Capability::SearchAll)?;
    announce(core);
    let b = p.search_all(&q).await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&b.mvs)?);
    } else {
        println!("mvs={}", b.mvs.len());
        for m in b.mvs.iter() {
            println!(
                "  [{}] {} — {} (播放 {})",
                m.id, m.name, m.artist_name, m.play_count
            );
        }
    }
    Ok(())
}

pub(crate) async fn suggestkw(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // pure keyword suggestions (mobile search_suggest)
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm suggestkw <keywords>")?
        .clone();
    announce(core);
    let p = provider(core, Capability::SearchSuggest)?;
    let list = p.search_suggest_keywords(&kw).await?;
    println!("keywords = {}", list.len());
    for k in list {
        println!("  {k}");
    }
    Ok(())
}

pub(crate) async fn exact(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 精确实体命中(search_multimatch): orders 为空 = 无命中(空命中是 200, 不是错误)
    let kw = args
        .positional
        .first()
        .ok_or("usage: ncm exact <keywords>")?
        .clone();
    announce(core);
    let p = provider(core, Capability::SearchSuggest)?;
    let o = p.search_exact(&kw).await?;
    println!(
        "orders = {:?} artists = {} playlists = {} podcasts = {}",
        o.orders,
        o.artists.len(),
        o.playlists.len(),
        o.podcasts.len()
    );
    for a in &o.artists {
        println!("  [artist] {} ({})", a.name, a.id);
    }
    for pl in &o.playlists {
        println!("  [playlist] {} ({} 首)", pl.name, pl.track_count);
    }
    for r in &o.podcasts {
        println!("  [voice] {} ({} 期)", r.name, r.program_count);
    }
    Ok(())
}

pub(crate) async fn hotdetail(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // hot search detail (rank by array index; server gives no rank field)
    announce(core);
    let p = provider(core, Capability::SearchHot)?;
    let list = p.hot_search_detail().await?;
    println!("hot = {}", list.len());
    for it in list.iter().take(10) {
        println!("  #{:02} {} score={}", it.rank, it.keyword, it.score);
    }
    Ok(())
}
