//! 评论域命令: comments / comment-info / reply / comment-delete.

use super::{announce, provider, Args, BoxErr};
use ncm_provider::Capability;
use ncm_service::Core;

pub(crate) async fn comments(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kind = args
        .positional
        .first()
        .ok_or("usage: ncm comments <song|playlist|album|podcast|mv|video> <id> [limit] [--sort N [--page N] [--cursor MS]|--hot]")?
        .clone();
    let id: u64 = args
        .positional
        .get(1)
        .ok_or("usage: ncm comments <song|playlist|album|podcast|mv|video> <id> [limit] [--sort N [--page N] [--cursor MS]|--hot]")?
        .parse()?;
    let limit: u32 = args
        .positional
        .get(2)
        .map(|s| s.parse())
        .transpose()?
        .unwrap_or(20);
    let p = provider(core, Capability::Comment)?;
    announce(core);
    // 排序页签的 headless 验证入口: 与 UI 的「全部/热门/时间」一一对应
    // (全部 = 老端点推荐排序, 热门 = hotcomments 端点, 时间 = 新版端点 sortType=3)
    // 时间档翻页拿 `--page N`(从 1 起) + `--cursor <上一页末条 time, ms>`。
    let (page, what) = if args.has("--hot") {
        let thread_id =
            ncm_service::thread_id_for(&kind, id).ok_or_else(|| format!("unknown kind {kind}"))?;
        (p.hot_comments(&thread_id, limit, 0).await?, "hot")
    } else if let Some(sort) = args.value("--sort") {
        let sort: u32 = sort.parse()?;
        let page_no: u32 = args
            .value("--page")
            .map(|s| s.parse())
            .transpose()?
            .unwrap_or(1);
        let cursor: u64 = args
            .value("--cursor")
            .map(|s| s.parse())
            .transpose()?
            .unwrap_or(0);
        (
            p.comments_new(&kind, id, limit, page_no, cursor, sort)
                .await?,
            "sorted",
        )
    } else {
        (p.comments(&kind, id, limit, 0).await?, "all")
    };
    println!("tab = {what}");
    println!(
        "total = {} has_more = {} shown = {}",
        page.total,
        page.has_more,
        page.comments.len()
    );
    for (i, c) in page.comments.iter().take(3).enumerate() {
        let first_line = c.content.lines().next().unwrap_or("");
        let short: String = if first_line.chars().count() > 40 {
            let mut s: String = first_line.chars().take(40).collect();
            s.push('…');
            s
        } else {
            first_line.to_string()
        };
        println!(
            "{:>2}. {}({}): {} [赞 {}{}]",
            i + 1,
            c.user_name,
            c.id,
            short,
            c.liked_count,
            if c.liked { ", 已赞" } else { "" }
        );
    }
    Ok(())
}

pub(crate) async fn comment_info(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let kind = args
        .positional
        .first()
        .ok_or("usage: ncm comment-info <song|playlist|album|podcast|mv|video> <id>")?
        .clone();
    let id: u64 = args
        .positional
        .get(1)
        .ok_or("usage: ncm comment-info <song|playlist|album|podcast|mv|video> <id>")?
        .parse()?;
    let thread_id =
        ncm_service::thread_id_for(&kind, id).ok_or_else(|| format!("unknown kind {kind}"))?;
    let p = provider(core, Capability::Comment)?;
    announce(core);
    let s = p.comment_stats(&thread_id).await?;
    println!(
        "{} 评论 {} ({}) · 分享 {} · 点赞 {} · 作者评论 {}",
        s.thread_id,
        s.comment_count,
        if s.comment_count_desc.is_empty() {
            "-"
        } else {
            &s.comment_count_desc
        },
        s.share_count,
        s.liked_count,
        s.musician_said_count
    );
    Ok(())
}

pub(crate) async fn reply(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    // 评论写操作(会真的发出去): 排障用, 打印服务端 code 与请求上下文.
    // threadId 形如 R_SO_4_<songId>(歌曲) / A_EV_2_<eventId>_<uid>(动态) / R_AL_3_<id>(专辑).
    let thread = args
        .positional
        .first()
        .ok_or("usage: ncm reply <threadId> [commentId] <content>")?
        .clone();
    let (comment_id, content) = match (args.positional.get(1), args.positional.get(2)) {
        (Some(a), Some(b)) => (
            a.parse::<u64>()
                .map_err(|_| format!("commentId 不是数字: {a}"))?,
            b.clone(),
        ),
        (Some(b), None) => (0u64, b.clone()),
        _ => return Err("usage: ncm reply <threadId> [commentId] <content>".into()),
    };
    announce(core);
    let p = provider(core, Capability::Comment)?;
    p.reply_comment(&thread, comment_id, &content).await?;
    println!("已发表(threadId={thread}, commentId={comment_id}) -> 资源页/详情页刷新可见");
    Ok(())
}

pub(crate) async fn comment_delete(core: &mut Core, args: &Args) -> Result<(), BoxErr> {
    let thread = args
        .positional
        .first()
        .ok_or("usage: ncm comment-delete <threadId> <commentId>")?
        .clone();
    let cid: u64 = args
        .positional
        .get(1)
        .ok_or("usage: ncm comment-delete <threadId> <commentId>")?
        .parse()?;
    announce(core);
    let p = provider(core, Capability::Comment)?;
    println!("deleted = {}", p.delete_comment(&thread, cid).await?);
    Ok(())
}
