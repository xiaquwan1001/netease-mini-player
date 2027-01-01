//! 歌单域命令: playlists / playlist / playlist-detail.

use super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn playlists(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    let p = provider(core, Capability::Playlist)?;
    announce(core);
    let list = p.user_playlists().await?;
    println!("playlist_count = {}", list.len());
    for pl in &list {
        println!(
            "  [{}] {} ({} 首){}",
            pl.id,
            pl.name,
            pl.track_count,
            if pl.special {
                "  <= 我喜欢的音乐"
            } else {
                ""
            }
        );
    }
    Ok(())
}

pub(crate) async fn playlist(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm playlist <id>")?
        .parse()?;
    let p = provider(core, Capability::Playlist)?;
    announce(core);
    let songs = p.playlist_songs(id).await?;
    println!("song_count = {}", songs.len());
    for (i, s) in songs.iter().take(30).enumerate() {
        println!(
            "{:>3}. [{}] {} — {} (fee={:?} vip={})",
            i + 1,
            s.id,
            s.name,
            s.artist_line(),
            s.fee,
            s.is_vip()
        );
    }
    Ok(())
}

pub(crate) async fn playlist_detail(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm playlist-detail <id>")?
        .parse()?;
    let p = provider(core, Capability::PlaylistDetail)?;
    announce(core);
    let d = p.playlist_detail(id).await?;
    println!("[{}] {}", d.id, d.name);
    println!("creator     = {}", d.creator_name);
    println!("tracks      = {}  plays = {}", d.track_count, d.play_count);
    println!(
        "subscribed  = {} ({} 人收藏, {} 分享, {} 评论)",
        d.subscribed, d.subscribed_count, d.share_count, d.comment_count
    );
    if !d.tags.is_empty() {
        println!("tags        = {}", d.tags.join(", "));
    }
    if !d.description.is_empty() {
        println!(
            "desc        = {}",
            d.description.lines().next().unwrap_or("")
        );
    }
    Ok(())
}
