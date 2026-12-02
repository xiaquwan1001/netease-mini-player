//! ncm — headless 命令行: 没有 UI 也能验证协议/身份/取链全链路.
//!
//! 用法:
//!   ncm whoami
//!   ncm search "晴天" [--limit 10] [--offset 0] [--json]
//!   ncm searchall "晴天" [--limit 10] [--mv]   综合搜索; --mv 只打印 MV 分区
//!   ncm url <id> [--level exhigh] [--download out.flac] [--json]
//!   ncm lyric <id> [--json]
//!   ncm yrc <songId>               逐字歌词(前 10 行 + 统计)
//!   ncm detail <id[,id...]>        打印曲目详情 + privilege(版权/可播性), 排障用
//!   ncm playlist-detail <id>       歌单详情(标题/创建者/曲目数/评论数)
//!   ncm comments <song|playlist|album|podcast|mv|video> <id> [limit]   评论列表(展示前 3 条)
//!   ncm album-newest [--limit 12]  最新专辑(album_newest, 固定 12 张)
//!   ncm toplist-v2                 榜单 v2 目录(按 categoryCode 分组)
//!   ncm comment-info <song|playlist|album|podcast|mv|video> <id>  评论统计(评论数/分享数/点赞数)
//!   ncm podcast-radio <id>         播客/电台详情(标题/主播/节目数)
//!   ncm login-cookie "MUSIC_U=...; __csrf=..."
//!   ncm login-qr                    官方网页扫码登录(打印二维码链接并等待扫码确认)
//!   ncm login-sms <手机号> [验证码] [--country 86]   手机号+短信验证码登录(不带验证码会先发送然后等待输入)
//!   ncm reply <threadId> [commentId] <content>   发评论(commentId 省略/0 = 顶层评论; 写操作!)
//!   ncm digital <albumId>            数字专辑详情(价格/标签/是否已购)
//!   ncm digital-purchased [limit] [offset]   我的已购数字专辑(需登录)
//!   ncm purchased-songs [limit] [offset]     我的已购单曲(需登录)
//!   ncm digital-sales <id[,id...]>   数字专辑销量
//!   ncm radio-cats                 电台分类 + 各分类精选(匿名可用)
//!   ncm radio-rec <cateId>         某分类推荐电台
//!   ncm radio-top <hot|new|pay|hours|newcomer|popular|program>  电台榜单
//!   ncm radio-sub <radioId> [limit]  电台订阅者列表(只读)
//!   ncm user-ranking <uid> [--period week]   他人常听排行(对方没公开则空)
//!   ncm user-events <uid> [limit] [lasttime] 指定用户的动态(需登录)
//!
//! 数据目录: $NCM_DATA_DIR 或 $HOME/.local/share/io.github.xiaquwan1001.MiniNCM
//! (旧目录 $HOME/.local/share/ncm 由 ncm_service::fsutil 一次性迁移, 与桌面 App 同口径)

mod cmd;

use std::process::ExitCode;

use cmd::{auth, cloud, comment, lyric, misc, playlist, radio, search, song, user, vip, Args};
use ncm_service::Core;

type BoxErr = Box<dyn std::error::Error>;

#[tokio::main]
async fn main() -> ExitCode {
    match run().await {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

async fn run() -> Result<(), BoxErr> {
    let args = Args::parse();
    let mut core = Core::open(&cmd::data_dir())?;

    match args.cmd.as_str() {
        "whoami" => auth::whoami(&core),
        "login-cookie" => auth::login_cookie(&mut core, &args).await,
        "login-qr" => auth::login_qr(&mut core, &args).await,
        "login-sms" => auth::login_sms(&mut core, &args).await,
        "profile" => auth::profile(&mut core, &args).await,
        "signin" => auth::signin(&mut core, &args).await,
        "reply" => comment::reply(&mut core, &args).await,
        "comments" => comment::comments(&mut core, &args).await,
        "comment-info" => comment::comment_info(&mut core, &args).await,
        "comment-delete" => comment::comment_delete(&mut core, &args).await,
        "user" => user::user(&mut core, &args).await,
        "user-ranking" => user::user_ranking(&mut core, &args).await,
        "user-events" => user::user_events(&mut core, &args).await,
        "feed-page" => user::feed_page(&mut core, &args).await,
        "artist" => user::artist(&mut core, &args).await,
        "messages" => user::messages(&mut core, &args).await,
        "medals" => user::medals(&mut core, &args).await,
        "wiki" => user::wiki(&mut core, &args).await,
        "cloud" => cloud::cloud(&mut core, &args).await,
        "cloud-upload" => cloud::cloud_upload(&mut core, &args).await,
        "search" => search::search(&mut core, &args).await,
        "searchall" => search::searchall(&mut core, &args).await,
        "searchraw" => search::searchraw(&mut core, &args).await,
        "suggestkw" => search::suggestkw(&mut core, &args).await,
        "exact" => search::exact(&mut core, &args).await,
        "hotdetail" => search::hotdetail(&mut core, &args).await,
        "raw" => search::raw(&mut core, &args).await,
        "url" => song::url(&mut core, &args).await,
        "play" => song::play(&mut core, &args).await,
        "detail" => song::detail(&mut core, &args).await,
        "level" => song::level(&mut core, &args).await,
        "like" => song::like(&mut core, &args).await,
        "liked" => song::liked(&mut core, &args).await,
        "likedorder" => song::likedorder(&mut core, &args).await,
        "album-newest" => song::album_newest(&mut core, &args).await,
        "hotcomments" => song::hotcomments(&mut core, &args).await,
        "heart" => song::heart(&mut core, &args).await,
        "newsongs" | "newalbums" | "topartists" => song::newsongs(&mut core, &args).await,
        "recent-albums" | "recent-playlists" | "recent-podcasts" => {
            song::recent(&mut core, &args).await
        }
        "lyric" => lyric::lyric(&mut core, &args).await,
        "yrc" => lyric::yrc(&mut core, &args).await,
        "playlists" => playlist::playlists(&mut core, &args).await,
        "playlist" => playlist::playlist(&mut core, &args).await,
        "playlist-detail" => playlist::playlist_detail(&mut core, &args).await,
        "podcast-radio" => radio::podcast_radio(&mut core, &args).await,
        "radio-cats" => radio::radio_cats(&mut core, &args).await,
        "radio-rec" => radio::radio_rec(&mut core, &args).await,
        "radio-top" => radio::radio_top(&mut core, &args).await,
        "radio-sub" => radio::radio_sub(&mut core, &args).await,
        "vip" => vip::vip(&mut core, &args).await,
        "digital" => vip::digital(&mut core, &args).await,
        "digital-purchased" => vip::digital_purchased(&mut core, &args).await,
        "purchased-songs" => vip::purchased_songs(&mut core, &args).await,
        "digital-sales" => vip::digital_sales(&mut core, &args).await,
        "toplist-v2" => misc::toplist_v2(&mut core, &args).await,
        other => Err(format!(
            "unknown command: {other}\ncommands: whoami | login-cookie | search | searchall | url | play | lyric | liked | like | playlists | playlist | playlist-detail | comments | podcast-radio | detail | vip | exact | suggestkw | hotdetail | raw"
        )
        .into()),
    }
}
