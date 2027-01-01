//! 歌词域命令: lyric / yrc(逐字歌词).

use super::{announce, provider, Args, BoxErr};
use ncm_domain::TrackId;
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn lyric(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm lyric <id>")?
        .parse()?;
    let p = provider(core, Capability::Lyric)?;
    let lyric = p.lyric(TrackId::new(id)).await?;
    if args.has("--json") {
        println!("{}", serde_json::to_string_pretty(&lyric)?);
    } else {
        println!("{}", lyric.lrc.unwrap_or_else(|| "(no lyric)".into()));
    }
    Ok(())
}

pub(crate) async fn yrc(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 逐字歌词: 前 10 行(行时间 + 每词时间/文本) + 统计
    let id: u64 = args
        .positional
        .first()
        .ok_or("usage: ncm yrc <songId>")?
        .parse()?;
    announce(core);
    let p = provider(core, Capability::Lyric)?;
    let wl = p.word_lyric(TrackId::new(id)).await?;
    if wl.is_empty() {
        println!("(no yrc: 该曲无逐字歌词, 请用 ncm lyric)");
        return Ok(());
    }
    let word_count: usize = wl.lines.iter().map(|l| l.words.len()).sum();
    for line in wl.lines.iter().take(10) {
        println!(
            "[{:>6} -> {:>6}] {}",
            line.start_ms,
            line.end_ms,
            line.words
                .iter()
                .map(|w| format!("({},{}){}", w.start_ms, w.end_ms, w.text))
                .collect::<Vec<_>>()
                .join(" "),
        );
    }
    println!(
        "-- 统计: 行数 {} / 词数 {} / 逐字 {} / 翻译行 {}",
        wl.lines.len(),
        word_count,
        if wl.has_word_timing {
            "有"
        } else {
            "无(已退化)"
        },
        wl.translation_lines.iter().filter(|t| t.is_some()).count(),
    );
    Ok(())
}
