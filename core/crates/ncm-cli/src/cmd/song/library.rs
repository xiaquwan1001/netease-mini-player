//! 红心与喜欢列表/心动模式: like / liked / likedorder / heart.

use super::super::{announce, provider, Args, BoxErr};
use ncm_domain::TrackId;
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn like(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm like <id> [--off]")?
        .parse()?;
    let liked = !args.has("--off");
    let p = provider(core, Capability::Playlist)?;
    announce(core);
    let ok = p.set_like(TrackId::new(id), liked).await?;
    println!("set_like id={id} liked={liked} ok={ok}");
    let ids = p.liked_ids().await?;
    println!("now_in_likelist = {}", ids.iter().any(|t| t.0 == id));
    Ok(())
}

pub(crate) async fn liked(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let p = provider(core, Capability::Playlist)?;
    announce(core);
    let ids = p.liked_ids().await?;
    println!("liked_count = {}", ids.len());
    if args.has("--ids") {
        println!(
            "{}",
            ids.iter()
                .map(|t| t.0.to_string())
                .collect::<Vec<_>>()
                .join(",")
        );
    }
    if !args.has("--quiet") {
        let mut printed = 0;
        for chunk in ids.chunks(50) {
            if printed >= 50 {
                break;
            }
            let ids: Vec<String> = chunk.iter().map(|t| t.0.to_string()).collect();
            let joined = ids.join(",");
            for s in p.songs_detail(&joined).await? {
                println!(
                    "  [{}] {} — {} (fee={:?} vip={})",
                    s.id,
                    s.name,
                    s.artist_line(),
                    s.fee,
                    s.is_vip()
                );
                printed += 1;
            }
        }
    }
    Ok(())
}

pub(crate) async fn likedorder(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    let p = provider(core, Capability::Playlist)?;
    announce(core);
    let songs = p.liked_songs_ordered().await?;
    println!("count = {}", songs.len());
    for (i, s) in songs.iter().take(20).enumerate() {
        println!("{:>3}. [{}] {} — {}", i + 1, s.id, s.name, s.artist_line());
    }
    Ok(())
}

pub(crate) async fn heart(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 心动模式: 默认歌单 = 我喜欢的音乐(pid=0 时由 provider 自动回落)
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm heart <songId> [--pid <playlistId>] [--count 30]")?
        .parse()?;
    let pid: u64 = args
        .value("--pid")
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(0);
    let count: u32 = args
        .value("--count")
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(30);
    let p = provider(core, Capability::DailyRecommend)?;
    announce(core);
    let songs = p.intelligence_songs(id, pid, count).await?;
    println!("count = {}", songs.len());
    for (i, s) in songs.iter().take(30).enumerate() {
        println!(
            "{:>3}. [{}] {} — {} (fee={:?} playable={})",
            i + 1,
            s.id,
            s.name,
            s.artist_line(),
            s.fee,
            s.playable
        );
    }
    Ok(())
}
