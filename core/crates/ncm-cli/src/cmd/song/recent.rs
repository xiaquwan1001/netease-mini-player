//! 新歌/新专辑/最近播放: newsongs / newalbums / topartists / album-newest / recent-*.

use super::super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn newsongs(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // ncm newsongs [all|zh|ea|jp|kr] [--limit 20]
    // ncm newalbums [all|zh|ea|jp|kr] [--limit 20]
    // ncm topartists [--limit 20]
    let area = args
        .positional
        .first()
        .cloned()
        .unwrap_or_else(|| "all".into());
    let limit: u32 = args
        .value("--limit")
        .and_then(|v| v.parse().ok())
        .unwrap_or(20);
    announce(core);
    let p = provider(core, Capability::NewRelease)?;
    match args.cmd.as_str() {
        "newsongs" => {
            let list = p.new_songs_by_area(&area, limit).await?;
            println!("count = {}", list.len());
            for (i, s) in list.iter().enumerate() {
                println!(
                    "{:>3}. [{}] {} — {} ({:.0}s) vip={}",
                    i + 1,
                    s.id,
                    s.name,
                    s.artist_line(),
                    s.duration_ms as f64 / 1000.0,
                    s.is_vip()
                );
            }
        }
        "newalbums" => {
            let list = p.new_albums_by_area(&area, limit).await?;
            println!("count = {}", list.len());
            for (i, a) in list.iter().enumerate() {
                println!(
                    "{:>3}. [{}] {} — {} ({} 首)",
                    i + 1,
                    a.id,
                    a.name,
                    a.artist,
                    a.track_count
                );
            }
        }
        _ => {
            let list = p.hot_artists(limit, 0).await?;
            println!("count = {}", list.len());
            for (i, a) in list.iter().enumerate() {
                println!("{:>3}. [{}] {} 粉丝 {}", i + 1, a.id, a.name, a.fans);
            }
        }
    }
    Ok(())
}

pub(crate) async fn album_newest(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // ncm album-newest [--limit 12]  最新专辑(album_newest, 固定 12 张)
    let limit: u32 = args
        .value("--limit")
        .and_then(|v| v.parse().ok())
        .unwrap_or(12);
    announce(core);
    let p = provider(core, Capability::NewRelease)?;
    let list = p.newest_albums(limit).await?;
    println!("count = {}", list.len());
    for (i, a) in list.iter().enumerate() {
        println!(
            "{:>3}. [{}] {} — {} ({} 首)",
            i + 1,
            a.id,
            a.name,
            a.artist,
            a.track_count
        );
    }
    Ok(())
}

pub(crate) async fn recent(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let bucket = args.cmd.clone();
    // 最近播放的三个分类(服务端记录, 需登录)
    let limit: u32 = args
        .value("--limit")
        .and_then(|v| v.parse().ok())
        .unwrap_or(20);
    announce(core);
    let p = provider(core, Capability::Recent)?;
    match bucket.as_str() {
        "recent-albums" => {
            let list = p.recent_albums(limit).await?;
            println!("count = {}", list.len());
            for (i, a) in list.iter().enumerate() {
                println!(
                    "{:>3}. [{}] {} — {} ({} 首) {}",
                    i + 1,
                    a.id,
                    a.name,
                    a.artist,
                    a.track_count,
                    a.cover_url.clone().unwrap_or_default()
                );
            }
        }
        "recent-playlists" => {
            let list = p.recent_playlists(limit).await?;
            println!("count = {}", list.len());
            for (i, pl) in list.iter().enumerate() {
                println!(
                    "{:>3}. [{}] {} ({} 首) {}",
                    i + 1,
                    pl.id,
                    pl.name,
                    pl.track_count,
                    pl.cover_url.clone().unwrap_or_default()
                );
            }
        }
        _ => {
            let list = p.recent_podcasts(limit).await?;
            println!("count = {}", list.len());
            for (i, r) in list.iter().enumerate() {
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
        }
    }
    Ok(())
}
