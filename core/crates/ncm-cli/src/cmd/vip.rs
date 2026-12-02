//! 会员/数字专辑域命令: vip / digital / digital-purchased / digital-sales / purchased-songs.

use super::{announce, fmt_date, provider, short_line, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn vip(core: &mut Core, _args: &Args) -> Result<(), BoxErr> {
    // 黑胶会员只读总览: 等级/成长值/每日签到(云贝)/任务
    announce(core);
    let p = provider(core, Capability::Vip)?;
    let o = p.vip_overview().await?;
    if !o.logged_in {
        println!("未登录: 会员只读页会给登录入口");
        return Ok(());
    }
    match &o.membership {
        Some(m) => println!(
            "黑胶: is_vip={} level={} red_level={} 到期={}",
            m.is_vip,
            m.level,
            m.red_vip_level,
            fmt_date(m.expire_time_ms)
        ),
        None => println!("黑胶: (vip_info 拉取失败)"),
    }
    if let Some(g) = &o.growth {
        println!(
            "成长值: {} 今日 +{} 等级={} ({})",
            g.growth_point, g.today_score, g.level, g.level_name
        );
    }
    if let Some(s) = &o.daily_sign {
        println!(
            "签到: 今日已签={} 累计 {} 天 连续 {} 天 本周 {} 天",
            s.signed_today, s.total_days, s.continuous_days, s.week_days
        );
        for d in &s.recent {
            println!("  {} {}", d.day, if d.signed { "已签" } else { "-" });
        }
    }
    println!("任务: {} 项 任务分={}", o.tasks.len(), o.task_score);
    for t in &o.tasks {
        println!(
            "  [{}] {} {}",
            if t.done { "x" } else { " " },
            t.title,
            if t.target > 0 {
                format!("{}/{}", t.progress, t.target)
            } else {
                t.reward.clone()
            }
        );
    }
    Ok(())
}

pub(crate) async fn digital(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 数字专辑详情: ncm digital <albumId>
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm digital <albumId>")?
        .parse()?;
    announce(core);
    let p = provider(core, Capability::DigitalAlbum)?;
    let d = p.digital_album_detail(id).await?;
    println!(
        "{} — {}\n价格: {} 元 上架: {} 销量(product.saleNum): {}\n标签: {} 已购: {}",
        d.name,
        d.artist_name,
        d.price,
        fmt_date(d.pub_time_ms),
        d.sale_num,
        if d.tags.is_empty() {
            "-".to_string()
        } else {
            d.tags.join(" / ")
        },
        d.has_album
    );
    if !d.description.is_empty() {
        println!("简介: {}", short_line(&d.description, 120));
    }
    Ok(())
}

pub(crate) async fn digital_purchased(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 我的已购数字专辑: ncm digital-purchased [limit] [offset]
    let limit: u32 = args
        .positional
        .first()
        .and_then(|s| s.parse().ok())
        .unwrap_or(30);
    let offset: u32 = args
        .positional
        .get(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    announce(core);
    let p = provider(core, Capability::DigitalAlbum)?;
    let r = p.digital_album_purchased(limit, offset).await?;
    println!(
        "已购数字专辑: {} 张(服务端 total={})",
        r.albums.len(),
        r.total
    );
    for a in &r.albums {
        println!(
            "  {} — {} · {}x · 购于 {}",
            a.album_name,
            a.artist_name,
            a.bought_count,
            fmt_date(a.paid_time_ms)
        );
    }
    Ok(())
}

pub(crate) async fn digital_sales(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 数字专辑销量: ncm digital-sales <id[,id...]>
    let ids = args
        .positional
        .first()
        .ok_or("usage: ncm digital-sales <id[,id...]>")?;
    announce(core);
    let p = provider(core, Capability::DigitalAlbum)?;
    for e in p.digital_album_sales(ids).await? {
        println!("专辑 {}: 销量 {}", e.album_id, e.sales);
    }
    Ok(())
}

pub(crate) async fn purchased_songs(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 我的已购单曲: ncm purchased-songs [limit] [offset]
    let limit: u32 = args
        .positional
        .first()
        .and_then(|s| s.parse().ok())
        .unwrap_or(20);
    let offset: u32 = args
        .positional
        .get(1)
        .and_then(|s| s.parse().ok())
        .unwrap_or(0);
    announce(core);
    let p = provider(core, Capability::DigitalAlbum)?;
    let r = p.song_purchased(limit, offset).await?;
    println!("已购单曲: {} 首 hasMore={}", r.songs.len(), r.has_more);
    for s in &r.songs {
        println!(
            "  {} — {} ({})",
            s.name,
            s.artist_name,
            fmt_date(s.paid_time_ms)
        );
    }
    Ok(())
}
