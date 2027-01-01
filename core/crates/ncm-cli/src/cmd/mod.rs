//! ncm-cli 各命令域模块共享的小工具: 参数解析/目录解析/provider 获取/打印辅助.

use std::path::PathBuf;

use ncm_provider::{Capability, Provider};
use ncm_service::Core;

pub(crate) type BoxErr = Box<dyn std::error::Error>;

pub(crate) mod auth;
pub(crate) mod cloud;
pub(crate) mod comment;
pub(crate) mod lyric;
pub(crate) mod misc;
pub(crate) mod playlist;
pub(crate) mod radio;
pub(crate) mod search;
pub(crate) mod song;
pub(crate) mod user;
pub(crate) mod vip;

pub(crate) fn data_dir() -> PathBuf {
    if let Ok(dir) = std::env::var("NCM_DATA_DIR") {
        return PathBuf::from(dir);
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    let home = PathBuf::from(home);
    // P-18 后半(2026-11-17): 与桌面 App 共用同一份「默认目录 + 一次性迁移」解析,
    // 否则 headless 的 ncm-cli 会在旧目录 ~/.local/share/ncm 里新建 identity,
    // 与迁移后的 App 变成两套账号簿/两套缓存。
    let (dir, _) = ncm_service::fsutil::resolve_desktop_data_dir(
        &ncm_service::fsutil::default_desktop_data_dir(&home),
        &ncm_service::fsutil::legacy_desktop_data_dir(&home),
    );
    dir
}

pub(crate) struct Args {
    pub(crate) cmd: String,
    pub(crate) positional: Vec<String>,
    pub(crate) flags: Vec<String>,
}

impl Args {
    pub(crate) fn parse() -> Self {
        let mut it = std::env::args().skip(1);
        let cmd = it.next().unwrap_or_default();
        let mut positional = Vec::new();
        let mut flags = Vec::new();
        let rest: Vec<String> = it.collect();
        let mut i = 0;
        while i < rest.len() {
            let a = &rest[i];
            if let Some(name) = a.strip_prefix("--") {
                if name.contains('=') {
                    flags.push(a.clone());
                } else if let Some(next) = rest.get(i + 1).filter(|n| !n.starts_with("--")) {
                    flags.push(format!("{a}={next}"));
                    i += 1;
                } else {
                    flags.push(a.clone());
                }
            } else {
                positional.push(a.clone());
            }
            i += 1;
        }
        Self {
            cmd,
            positional,
            flags,
        }
    }

    pub(crate) fn has(&self, name: &str) -> bool {
        self.flags.iter().any(|f| f == name)
    }

    pub(crate) fn value(&self, name: &str) -> Option<String> {
        let p = format!("{name}=");
        self.flags
            .iter()
            .find_map(|f| f.strip_prefix(&p).map(str::to_string))
    }
}

pub(crate) fn provider(
    core: &Core,
    cap: Capability,
) -> Result<std::sync::Arc<dyn Provider>, BoxErr> {
    core.providers
        .first_with(cap)
        .ok_or_else(|| format!("no provider supports {}", cap.as_str()).into())
}

/// 单行摘要(去掉换行, 超长截断): CLI 打印长文本用
pub(crate) fn short_line(s: &str, max_chars: usize) -> String {
    let one_line: String = s.chars().map(|c| if c == '\n' { ' ' } else { c }).collect();
    let trimmed = one_line.trim();
    if trimmed.chars().count() <= max_chars {
        return trimmed.to_string();
    }
    let head: String = trimmed.chars().take(max_chars).collect();
    format!("{head}…")
}

pub(crate) fn announce(core: &Core) {
    let state = if core.session.is_logged_in() {
        "logged-in"
    } else {
        "anonymous"
    };
    eprintln!("[{state}] device={}", &core.session.device_id[..8]);
}

/// 毫秒时间戳 -> yyyy-MM-dd(本地时区, 简易 civil_from_days; 0 显示 "-")
pub(crate) fn fmt_date(ms: u64) -> String {
    if ms == 0 {
        return "-".to_string();
    }
    let days = (ms / 1000) as i64 / 86_400;
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{y:04}-{m:02}-{d:02}")
}

pub(crate) async fn download(url: &str, path: &str) -> Result<(), BoxErr> {
    use std::io::Write;
    let resp = reqwest::Client::builder().build()?.get(url).send().await?;
    let status = resp.status();
    if !status.is_success() {
        return Err(format!("download failed: http {status}").into());
    }
    let bytes = resp.bytes().await?;
    let mut f = std::fs::File::create(path)?;
    f.write_all(&bytes)?;
    eprintln!("downloaded {} bytes", bytes.len());
    Ok(())
}

/// 排障命令(searchraw/detail/raw)共用的 vendor 直连客户端: 注入 cookie/device_id/UA,
/// 与走 provider 的命令同身份口径.
///
/// `song::detail` / `search::searchraw` / `search::raw` 三处 `vendor_client()` 直连是
/// **故意的排障通道**: 要看 vendor 的原始 JSON 与 privilege 位(st/pl/dl/fee/cp),
/// provider 已把它们收敛成 DTO, 刻意不提供。这不是「重复实现」, 审计时不要归并。
///
/// 走 provider 的常规命令一律用上面的 `provider()`, 不要为了省字段而直连。
pub(crate) fn vendor_client(core: &Core) -> ncm_api_rs::ApiClient {
    let cookie = core.session.cookie.clone();
    let mut client = ncm_api_rs::ApiClient::new(if cookie.is_empty() {
        None
    } else {
        Some(cookie.clone())
    });
    if !core.session.device_id.is_empty() {
        client.set_device_id(core.session.device_id.clone());
    }
    client
}
