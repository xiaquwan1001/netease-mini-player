//! 云盘域命令: cloud / cloud-upload.

use super::{announce, provider, short_line, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn cloud(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let limit: u32 = args
        .positional
        .first()
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(30);
    let offset: u32 = args
        .positional
        .get(1)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(0);
    let p = provider(core, Capability::Cloud)?;
    announce(core);
    let page = p.user_cloud(limit, offset).await?;
    println!(
        "limit={limit} offset={offset} count={} used={} max={} more={}",
        page.count, page.size, page.max_size, page.more
    );
    for s in page.songs.iter().take(20) {
        println!(
            "  [{}] song={} {} - {} ({} bytes, {} bps)",
            s.id,
            s.song_id,
            short_line(&s.name, 24),
            short_line(&s.artist, 16),
            s.size,
            s.bitrate
        );
    }
    Ok(())
}

pub(crate) async fn cloud_upload(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 云盘上传(写操作!): ncm cloud-upload <本地音频路径>
    let path = args
        .positional
        .first()
        .ok_or("usage: ncm cloud-upload <path>")?
        .clone();
    let p = provider(core, Capability::Cloud)?;
    announce(core);
    let r = p.cloud_upload(path).await?;
    println!(
        "uploaded song={} name={} instant={}",
        r.song_id, r.name, r.instant
    );
    Ok(())
}
