//! 零碎命令: toplist-v2(榜单目录).

use super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn toplist_v2(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // ncm toplist-v2  榜单 v2 目录(分组 + 榜单卡)
    announce(core);
    let p = provider(core, Capability::Chart)?;
    let groups = p.toplist_catalog().await?;
    println!("groups = {}", groups.len());
    for g in &groups {
        println!("[{}] {} 个榜单", g.code, g.items.len());
        for it in g.items.iter().take(3) {
            println!(
                "  [{:>10}] {} ({}, 可播={})",
                it.id, it.name, it.update_frequency, it.can_play
            );
        }
    }
    Ok(())
}
