//! 歌曲域命令: url / play / detail / 红心/喜欢 / 新歌新专辑 / 最近播放 / 心动模式等.

use super::{announce, data_dir, download, provider, vendor_client, Args, BoxErr};
use ncm_domain::TrackId;
use ncm_provider::{AudioLevel, Capability, SongUrlRequest};
use ncm_service::Core;

pub(crate) async fn url(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm url <id>")?
        .parse()?;
    let level = args
        .value("--level")
        .as_deref()
        .and_then(AudioLevel::parse)
        .unwrap_or_default();
    let p = provider(core, Capability::SongUrl)?;
    announce(core);
    let stream = p
        .song_url(&SongUrlRequest {
            track: TrackId::new(id),
            level,
            meta: None,
        })
        .await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&stream)?);
    } else {
        println!(
            "playable={} quality={} actual={} br={:?}",
            stream.is_playable(),
            stream.quality,
            stream.effective_level(),
            stream.br
        );
        // 信息无损(方案 A): 试听片段/降级/完整性字段都在这一行里看得见,
        // 否则「能播」的 45s 片段与整曲在 CLI 输出上完全一样。
        println!(
            "trial={} trial_ms={:?} type={:?} md5={:?} duration_ms={:?}",
            stream.is_trial,
            stream.trial_len_ms(),
            stream.format,
            stream.md5,
            stream.duration_ms
        );
        if stream.is_degraded() == Some(true) {
            println!(
                "degraded: 请求 {} ⇒ 实际 {}",
                stream.quality,
                stream.effective_level()
            );
        }
        println!("url={:?}", stream.url);
    }
    if let Some(path) = args.value("--download") {
        let url = stream.url.ok_or("no url to download")?;
        download(&url, &path).await?;
        println!("saved -> {path}");
    }
    Ok(())
}

pub(crate) async fn play(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm play <id> [--level exhigh] [--seconds 8]")?
        .parse()?;
    let level = args
        .value("--level")
        .as_deref()
        .and_then(AudioLevel::parse)
        .unwrap_or_default();
    let seconds: u64 = args.value("--seconds").as_deref().unwrap_or("8").parse()?;
    let p = provider(core, Capability::SongUrl)?;
    announce(core);
    let stream = p
        .song_url(&SongUrlRequest {
            track: TrackId::new(id),
            level,
            meta: None,
        })
        .await?;
    // 缓存键带实际档位(与桌面/FFI 同口径: cache.rs 的 level 参数).
    // 先取字符串再 move url(否则 stream 被部分 move 后不能再借用).
    let cache_level = stream.effective_level().to_string();
    let url = stream.url.ok_or("no url (VIP 曲目需要登录 cookie)")?;
    let cache = ncm_service::cache::AudioCache::open(&data_dir().join("audio"))?;
    let path = cache.fetch(id, &url, Some(&cache_level)).await?;
    eprintln!("cached -> {}", path.display());
    let player = ncm_playback::Player::new();
    player.play_file(id, path.to_string_lossy().to_string());
    std::thread::sleep(std::time::Duration::from_millis(600));
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(seconds);
    while std::time::Instant::now() < deadline {
        let s = player.state();
        println!(
            "playing={} pos={}ms dur={}ms volume={}",
            s.playing, s.position_ms, s.duration_ms, s.volume
        );
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
    player.stop();
    Ok(())
}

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
