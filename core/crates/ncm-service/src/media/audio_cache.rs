//! 音频缓存: 直链有时效, 播完即缓存文件, 复播不再走网络.
//!
//! T2(2026-11-18) 三处加固, 都来自「香港用户卡顿」的归因矩阵(#4 #6 #7):
//! 1. **强制 https**: 明文 http 直链在校园网/运营商/跨境链路上会被中间设备换成一页
//!    HTML 重定向(本机实测). 桌面侧以前直接把上游给的 url 交给 reqwest, 这里统一
//!    升级成 https(只对网易域名族, 非网易域名不动 —— 第三方源将来可能只支持明文)。
//! 2. **下载器补全**: 以前 `reqwest::get` 没有 UA/Referer/超时, 也从不看 Content-Type;
//!    现在带官方 UA + Referer, 显式 connect/首包超时, 非 2xx 或首包是 text/html 一律
//!    判失败, 并映射成 `ProviderError{kind,retryable,detail}` 走既有错误通道。
//! 3. **失败重取一次**: 只有 `retryable` 的失败才重试, 且总共只多试一次(不无限重试)。
//!
//! a10(2026-11-29) **Range 断点续传 + 完整性门**: 取消后残留的 `.part` 不再删, 下次起播从
//! 已有长度续传(`Range: bytes=N-`)。续传最大的坑是「旧残片 + 新直链拼出静默坏文件」,
//! 所以先立一道可判定的门: 每次下载把自己的身份(声明总长 / `ETag` / `x-nos-meta-origin-md5`)
//! 写进 sidecar `<part>.meta`([`PartMeta`]), 续传前比对新响应的身份, 不一致就丢残片重下;
//! 收尾前再校一次总长与 md5([`AudioCache::verify_completed_part`])。
//! 服务端实测见 `docs/archive/plans-2026-11/c6-range-probe-20261129.md`(206 + `Content-Range` / 越界 416 /
//! **HEAD 不报 `Accept-Ranges`, 别用 HEAD 判支持**)。

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use ncm_provider::ProviderError;

/// 小于这个字节数的文件不可能是音频(直链被劫持成 HTML/空 body 时"下载成功"也只有几百字节).
///
/// 两处口径都靠它: ① 命中缓存(`cached_with_level`)与容量统计的门槛; ② 下载完判"够不够大".
const MIN_VALID_AUDIO_BYTES: u64 = 64 * 1024;

/// 命中缓存时刷新 mtime 的节流窗口: 1 小时内不重复写 inode。
///
/// 淘汰按 mtime 升序([`AudioCache::enforce_limit`]), 而 mtime 原本只有"下载完成时间"
/// 一个来源 ⇒ 实际是 FIFO: "每天听"的那几首(当初最早下载、之后只读)反而先被删。
/// 命中时把 mtime 刷成"现在"就是 LRU 的全部实现(不另存访问表——那是第二份要同步、
/// 要写、会崩的元数据, 收益一样; 2026-11-28 缓存审计 C2)。
const MTIME_REFRESH_INTERVAL: std::time::Duration = std::time::Duration::from_secs(3600);

/// 桌面下载的 Referer: 与 Android 侧 `DefaultHttpDataSource` 的默认请求头保持一致.
pub const DOWNLOAD_REFERER: &str = "https://music.163.com/";
/// 建连上限(跨境链路上 TLS 握手可能慢, 但 10s 还没连上就是真的不通).
///
/// `pub(crate)`: 插件宿主的 `plugins::ReqwestTransport` 复用同一口径(见那里头注释).
pub(crate) const CONNECT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);
/// 读间隔上限(首包与后续每次读都受它约束): 20s 完全没有字节才算 stalled.
///
/// `pub(crate)`: 同上, 插件出站不另起一套超时数字.
pub(crate) const READ_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(20);
/// 首包单独再压一道: 连上了但 CDN 迟迟不给 body(或被劫持成重定向页)时尽早失败
const FIRST_CHUNK_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(15);
/// 下载失败后重试的次数上限(总尝试 = 1 + 1).
///
/// `pub(crate)`: 插件出站的重试档位抄这一个数(`plugins::TRANSPORT_RETRIES`), 不另定.
pub(crate) const DOWNLOAD_RETRIES: u32 = 1;

/// 桌面缓存文件可能的后缀(见 [`AudioCache::ext_for`])—— 不看直链猜路径时按它枚举。
const CACHE_EXTS: &[&str] = &["flac", "m4a", "mp3"];

/// 带音质的缓存键里可能出现的全部档位(`ncm_provider::AudioLevel::as_str` 的全集).
///
/// 写入侧只会用 `AudioLevel` 的字符串打标(`ncm-ffi` 取链时 `remember_level`), 所以
/// 按这张表枚举就能覆盖所有真实存在的文件名; 新增档位时要同步这里(有单测守着)。
const LEVEL_TAGS: &[&str] = &["standard", "higher", "exhigh", "lossless", "hires"];

/// `#[cfg(test)]` 的目录扫描计数: `cached_path` 不扫目录的判据(见单测)。
#[cfg(test)]
static DIRECTORY_SCANS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

pub struct AudioCache {
    dir: PathBuf,
}

// ---------------------------------------------------------------------------
// ① 明文 http → https(只对网易域名族)
// ---------------------------------------------------------------------------

/// 网易的域名族: 直链边缘(`m7/m701/m802.music.126.net` 等)与接口域(`*.music.163.com`).
///
/// 只认这两族是有意的: 非网易域名(将来的第三方源)不能替人家假设"一定有 https",
/// 强行改 scheme 只会把能播的源改坏。
pub fn is_netease_host(host: &str) -> bool {
    let host = host.trim_end_matches('.').to_ascii_lowercase();
    host == "126.net"
        || host.ends_with(".126.net")
        || host == "163.com"
        || host.ends_with(".163.com")
}

/// 把网易域名族的明文 http 直链升级成 https(纯函数, 可注入判定便于单测).
///
/// - 已经是 https / 非 http / 解析不了 ⇒ 原样返回;
/// - host 不被 `allow_host` 接受 ⇒ 原样返回;
/// - 显式 `:80` 端口会被去掉(https 的默认端口是 443, 留着 80 只会连错).
pub fn prefer_https_with<F>(url: &str, allow_host: F) -> String
where
    F: Fn(&str) -> bool,
{
    let Ok(mut parsed) = reqwest::Url::parse(url) else {
        return url.to_string();
    };
    if parsed.scheme() != "http" {
        return url.to_string();
    }
    let host = parsed.host_str().unwrap_or_default().to_ascii_lowercase();
    if host.is_empty() || !allow_host(&host) {
        return url.to_string();
    }
    // host 是 domain(None) 时 set_scheme 不会失败; 失败就说明这个 URL 形状我们没预料到
    if parsed.set_scheme("https").is_err() {
        return url.to_string();
    }
    if parsed.port() == Some(80) {
        let _ = parsed.set_port(None);
    }
    parsed.to_string()
}

/// 生产口径的 https 升级(只动网易域名族).
pub fn prefer_https(url: &str) -> String {
    prefer_https_with(url, is_netease_host)
}

// ---------------------------------------------------------------------------
// ② 下载失败分类(纯函数, 不联网即可单测)
// ---------------------------------------------------------------------------

/// 一次 HTTP 取流在"拿到响应头"阶段的失败。
///
/// 为什么要单独建模: 桌面以前的错误只有 `"http 403"` 或一句 reqwest 的
/// `"error sending request"`, 无从判断该重试、该重新取链、还是该报给用户。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DownloadFailure {
    /// 非 2xx
    HttpStatus(u16),
    /// 2xx 但 body 是 HTML ⇒ 明文 http 被中间设备劫持/重定向页
    Hijacked {
        content_type: String,
        server: Option<String>,
    },
    /// 下完了但字节数小到不可能是音频
    TooSmall(u64),
}

impl DownloadFailure {
    /// 值不值得再试一次(重试链只认这一个判据)
    pub fn retryable(&self) -> bool {
        match self {
            // 401/403/404 是"这个直链已经不能用了", 原样重试没有意义(要重取链, 那是上层的事)
            DownloadFailure::HttpStatus(code) => !matches!(code, 401 | 403 | 404),
            DownloadFailure::Hijacked { .. } => true,
            DownloadFailure::TooSmall(_) => false,
        }
    }

    /// 收口到既有错误模型: UI 按 `kind` 决策, `detail` 是给人看的一句话。
    pub fn to_provider_error(&self) -> ProviderError {
        match self {
            DownloadFailure::HttpStatus(code) => match code {
                401 | 403 => ProviderError::forbidden(format!(
                    "CDN 拒绝下载(http {code}): 直链可能已过期, 需要重新取链"
                )),
                404 => {
                    ProviderError::not_found("CDN 上没有这个文件(http 404), 直链已失效".to_string())
                }
                other => ProviderError::network(format!("下载失败: http {other}")),
            },
            DownloadFailure::Hijacked {
                content_type,
                server,
            } => ProviderError::network(format!(
                "下载被中间设备劫持: 首包是 {content_type}{}",
                server
                    .as_deref()
                    .map(|s| format!("(Server: {s})"))
                    .unwrap_or_default()
            )),
            DownloadFailure::TooSmall(n) => {
                ProviderError::internal(format!("音频文件异常: 只有 {n} 字节"))
            }
        }
    }
}

/// 判一次响应能不能当音频用(状态码 + Content-Type).
///
/// 注意: 只认 **2xx**; 3xx 不跟随(直链被重定向基本等于被劫持), 统一按非 2xx 处理。
pub fn classify_http(
    status: u16,
    content_type: Option<&str>,
    server: Option<&str>,
) -> Result<(), DownloadFailure> {
    if !(200..300).contains(&status) {
        return Err(DownloadFailure::HttpStatus(status));
    }
    let ct = content_type.unwrap_or_default().to_ascii_lowercase();
    if ct.starts_with("text/html") || ct.starts_with("application/xhtml") {
        return Err(DownloadFailure::Hijacked {
            content_type: content_type.unwrap_or_default().to_string(),
            server: server.map(str::to_string),
        });
    }
    Ok(())
}

/// 下载被取消的收口(见 [`AudioCache::download_progressive_cancellable`]):
/// 不可重试, `kind` 用 internal —— 这不是网络故障, 用户刚切了歌而已.
fn cancelled_error() -> (ProviderError, bool) {
    (
        ProviderError::internal("下载已取消: 已经切到别的歌曲"),
        false,
    )
}

/// 下载客户端(单例): UA 与取链共用一套身份口径, 不自己编字符串。
///
/// 只缓存**成功**值: 以前是 `OnceLock<Result<Client, String>>`, 首次构建失败会被永久
/// 钉住 —— 之后每次下载都返回同一个错误, 进程重启前不可恢复。现在失败即返回、下次再试。
fn http_client() -> Result<&'static reqwest::Client, ProviderError> {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    if let Some(client) = CLIENT.get() {
        return Ok(client);
    }
    let built = reqwest::Client::builder()
        .user_agent(crate::identity::platform_profile().ua)
        .connect_timeout(CONNECT_TIMEOUT)
        .read_timeout(READ_TIMEOUT)
        .build()
        .map_err(|e| ProviderError::internal(format!("创建下载客户端失败: {e}")))?;
    // 并发首次构建: 谁先 set 谁赢, 输的那个直接丢掉(两者等价), 不需要额外锁
    let _ = CLIENT.set(built);
    CLIENT
        .get()
        .ok_or_else(|| ProviderError::internal("创建下载客户端失败: 单例未就绪"))
}

// ---------------------------------------------------------------------------
// ③ 断点续传的身份 sidecar(`<part>.meta`): 续传能不能接上的唯一判据
// ---------------------------------------------------------------------------

/// sidecar 的格式版本; 改字段语义就 +1 —— 旧版本一律读不出身份 ⇒ 丢残片重下(安全方向)。
const PART_META_VERSION: u32 = 1;

/// `.part` 旁边那份身份记录: 这份残片对应的**服务端文件**是谁。
///
/// 为什么必须有它: 直链按 `{track}.{level}` 缓存, 同一条曲目上游可能重新转码/换文件
/// (md5 变), 而续传会把「旧残片前半段」和「新直链后半段」拼成一个**能播但坏**的文件
/// (时长/码率都对, 只是中间有几个残缺帧)。没有任何判据就续传 = 静默数据损坏,
/// 所以判据先立: 身份对不上宁可重下。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct PartMeta {
    /// 服务端声明的文件总长(0 = 这次响应没给, 只有它能判"下完了没有")。
    total: u64,
    /// `ETag`(网易 CDN 上是 md5 的加了引号的形式; 换文件必变)。
    etag: Option<String>,
    /// `x-nos-meta-origin-md5`(对象存储里那份文件的 md5 —— 与取链返回的 `md5` 同一个值;
    /// 既用来判"是不是同一份字节", 也用来在收尾时校验内容)。
    md5: Option<String>,
    /// 首次写入时间(unix 秒, 只用于诊断, **不参与判定**)。
    started_unix: u64,
}

impl PartMeta {
    /// 这份残片接上**新响应**后还是同一份文件吗?
    ///
    /// 三条规则, 少一条就不给续传:
    /// 1. 两侧都必须知道总长且相等(没有总长 = 没有可判定身份);
    /// 2. `ETag` / md5 若两侧都有, 必须相等;
    /// 3. 至少一个内容指纹(ETag 或 md5)两侧都有且相等 —— 只凭"总长相同"不给续,
    ///    等长的两个不同文件足够把音频拼坏。
    fn same_entity(&self, other: &Self) -> bool {
        if self.total == 0 || other.total == 0 || self.total != other.total {
            return false;
        }
        if let (Some(a), Some(b)) = (self.etag.as_deref(), other.etag.as_deref()) {
            if a != b {
                return false;
            }
        }
        if let (Some(a), Some(b)) = (self.md5.as_deref(), other.md5.as_deref()) {
            if a != b {
                return false;
            }
        }
        let etag_eq =
            matches!((self.etag.as_deref(), other.etag.as_deref()), (Some(a), Some(b)) if a == b);
        let md5_eq =
            matches!((self.md5.as_deref(), other.md5.as_deref()), (Some(a), Some(b)) if a == b);
        etag_eq || md5_eq
    }

    /// `<part>.meta`(`{track}.{level}.mp3.part.meta`)。
    fn path_for(part: &Path) -> PathBuf {
        let name = part
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "part".to_string());
        part.with_file_name(format!("{name}.meta"))
    }

    /// 读 sidecar; 没有/读不动/版本不认识/缺总长 ⇒ `None`(= 没有可判定身份)。
    ///
    /// 故意不区分"文件不存在"与"文件坏了": 两者在续传决策里完全同路(丢残片重下)。
    fn read(part: &Path) -> Option<Self> {
        let raw = std::fs::read_to_string(Self::path_for(part)).ok()?;
        let mut meta = PartMeta::default();
        let mut version = 0u32;
        for line in raw.lines() {
            let Some((key, value)) = line.split_once('=') else {
                continue;
            };
            match key.trim() {
                "version" => version = value.trim().parse().unwrap_or(0),
                "total" => meta.total = value.trim().parse().unwrap_or(0),
                "started_unix" => meta.started_unix = value.trim().parse().unwrap_or(0),
                "etag" => meta.etag = Some(value.trim().to_string()),
                "md5" => meta.md5 = Some(value.trim().to_string()),
                _ => {}
            }
        }
        if version != PART_META_VERSION || meta.total == 0 {
            return None;
        }
        meta.etag = meta.etag.filter(|s| !s.is_empty());
        meta.md5 = meta.md5.filter(|s| !s.is_empty());
        Some(meta)
    }

    /// 落盘(小文件直接覆盖写: 写一半崩溃 ⇒ `read` 返回 `None` ⇒ 丢残片重下, 安全方向)。
    fn write(&self, part: &Path) -> std::io::Result<()> {
        let clean = |value: &str| value.replace(['\r', '\n'], "");
        let mut out = format!(
            "version={PART_META_VERSION}\ntotal={}\nstarted_unix={}\n",
            self.total, self.started_unix
        );
        if let Some(etag) = &self.etag {
            out.push_str(&format!("etag={}\n", clean(etag)));
        }
        if let Some(md5) = &self.md5 {
            out.push_str(&format!("md5={}\n", clean(md5)));
        }
        std::fs::write(Self::path_for(part), out)
    }

    fn remove(part: &Path) {
        let _ = std::fs::remove_file(Self::path_for(part));
    }
}

/// `Content-Range: bytes 1000-1889218/1889219` → `(1000, Some(1889219))`;总长可为 `*`(未知)。
fn parse_content_range(value: &str) -> Option<(u64, Option<u64>)> {
    let rest = value.trim().strip_prefix("bytes ")?;
    let (range, total) = rest.split_once('/')?;
    let (start, _end) = range.split_once('-')?;
    let total = total.trim();
    let total = if total == "*" {
        None
    } else {
        Some(total.parse().ok()?)
    };
    Some((start.trim().parse().ok()?, total))
}

/// 文件内容的 md5(十六进制小写)。在下载线程上同步跑一遍: 直链给的文件量级
/// (MP3 几 MB / 无损几十 MB)读一遍是几十毫秒, 换一道"不是坏文件"的硬判据值得。
fn file_md5_hex(path: &Path) -> std::io::Result<String> {
    use md5::Digest as _;
    use std::io::Read as _;
    let mut file = std::fs::File::open(path)?;
    let mut hasher = md5::Md5::new();
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(format!("{:x}", hasher.finalize()))
}

fn now_unix() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

// ---------------------------------------------------------------------------
// 缓存键: 最近一次取链用的音质(进程内旁路)
// ---------------------------------------------------------------------------

/// 取链音质提示: `song_url` 成功时记一条, `play_track` 用它给缓存键打标。
///
/// 为什么用旁路而不是加参数: `play_track` 是 FFI 导出, 签名变更要动 codegen
/// (另一车道正在改 FFI), 而缓存键只需要"最近一次这条曲子按什么音质取的链"。
/// 容量有上限, 超出直接清空 —— 这只是一条提示, 丢了就退回旧键, 不影响正确性。
///
/// `cache_dir` 是**音频缓存目录**(`<data_dir>/audio`): 提示按目录分开存。以前是进程级
/// `track -> 音质` 一张表, 而缓存键(`AudioCache::path_for_level`)是目录级的 —— 多实例/
/// 多用例共存时后写的那份会给别的目录的缓存键打错标。行为不变(单目录进程看到的就是
/// 同一张表), 只是多一个维度; 键就是 `AudioCache` 自己的 `dir`(`cached_path` 直接用 `self.dir` 查)。
pub fn remember_level(cache_dir: &Path, track_id: u64, level: &str) {
    let map = level_hints();
    if let Ok(mut all) = map.lock() {
        let per_dir = all.entry(cache_dir.to_path_buf()).or_default();
        if per_dir.len() >= LEVEL_HINT_CAPACITY {
            per_dir.clear();
        }
        per_dir.insert(track_id, level.to_string());
    }
}

/// 取这条曲子最近一次取链用的音质(没有记录 ⇒ None, 缓存键退回旧格式)。
///
/// `cache_dir` 同 [`remember_level`]: 只查这个音频缓存目录记下的那条。
pub fn level_hint(cache_dir: &Path, track_id: u64) -> Option<String> {
    level_hints()
        .lock()
        .ok()
        .and_then(|all| all.get(cache_dir).and_then(|m| m.get(&track_id).cloned()))
}

const LEVEL_HINT_CAPACITY: usize = 512;

fn level_hints() -> &'static Mutex<HashMap<PathBuf, HashMap<u64, String>>> {
    static HINTS: OnceLock<Mutex<HashMap<PathBuf, HashMap<u64, String>>>> = OnceLock::new();
    HINTS.get_or_init(|| Mutex::new(HashMap::new()))
}

impl AudioCache {
    pub fn open(dir: &Path) -> std::io::Result<Self> {
        std::fs::create_dir_all(dir)?;
        Ok(Self {
            dir: dir.to_path_buf(),
        })
    }

    /// 直链的容器后缀(`.flac`/`.m4a`/`.mp3`), 只用来选扩展名.
    fn ext_for(url: &str) -> &'static str {
        if url.contains(".flac") {
            "flac"
        } else if url.contains(".m4a") {
            "m4a"
        } else {
            "mp3"
        }
    }

    /// 旧键(全局唯一, 不含音质): `{track_id}.{ext}`。
    ///
    /// 仍保留是因为**旧缓存文件必须能被命中**(不做一次性清缓存)。新写入一律走
    /// [`Self::path_for_level`], 旧文件随着淘汰/重下自然消失。
    pub fn legacy_path_for(&self, track_id: u64, url: &str) -> PathBuf {
        self.dir.join(format!("{track_id}.{}", Self::ext_for(url)))
    }

    /// 带音质的缓存键: `{track_id}.{level}.{ext}`。
    ///
    /// 为什么必须带音质: 旧键下换档(标准 → 极高 → 无损)会命中**别的码率**的文件,
    /// 表现是"改音质没变化"或"卡"(文件大小/位率与当前解码假设不符)。
    /// `level` 为 None(进程内没记录取链音质 / 旧调用点)时退回旧键。
    ///
    /// 注: 暂不含 `source`(目前只有网易一个 provider, 路由 `first_with` 取第一个);
    /// 真接入第二来源时把 source_tag 追加进这个函数即可。
    pub fn path_for_level(&self, track_id: u64, url: &str, level: Option<&str>) -> PathBuf {
        match level.map(str::trim).filter(|l| !l.is_empty()) {
            Some(level) => self
                .dir
                .join(format!("{track_id}.{level}.{}", Self::ext_for(url))),
            None => self.legacy_path_for(track_id, url),
        }
    }

    /// 旧接口: 不带音质(等价于 `path_for_level(.., None)`)
    pub fn path_for(&self, track_id: u64, url: &str) -> PathBuf {
        self.legacy_path_for(track_id, url)
    }

    /// 命中缓存: **先试新键, 再回退旧键**(向后兼容, 迁移期两者都可能存在).
    ///
    /// 回退旧键的已知代价(可接受, 写在这里避免以后当 bug 查): 旧文件不带音质,
    /// 所以迁移期**换档后第一次**仍可能命中旧的码率文件; 一旦这条曲子被淘汰/重下,
    /// 写出的就是带音质的新键, 之后就不会再串。要立刻杜绝只能一次性清缓存,
    /// 那与"不做一次性清缓存"的验收口径冲突, 所以选择兼容优先 + 打一条日志。
    pub fn cached_with_level(
        &self,
        track_id: u64,
        url: &str,
        level: Option<&str>,
    ) -> Option<PathBuf> {
        let tagged = self.path_for_level(track_id, url, level);
        let legacy = self.legacy_path_for(track_id, url);
        let tagged_hit = Self::hit_path(&tagged);
        if tagged_hit.is_some() || tagged == legacy {
            return tagged_hit;
        }
        let legacy_hit = Self::hit_path(&legacy);
        if legacy_hit.is_some() && level.is_some() {
            eprintln!(
                "[cache] hit legacy key {} (no level tag); 可能不是当前音质, 淘汰后会写成新键",
                legacy.display()
            );
        }
        legacy_hit
    }

    pub fn cached(&self, track_id: u64, url: &str) -> Option<PathBuf> {
        self.cached_with_level(track_id, url, None)
    }

    /// 命中判据(文件存在且大于 [`MIN_VALID_AUDIO_BYTES`]), 命中时顺手把 mtime 刷成
    /// "现在"(节流 [`MTIME_REFRESH_INTERVAL`]), 让淘汰真的按"最近播放"而不是"下载时间"走。
    ///
    /// 刷新失败(只读挂载/权限/写完就被删)静默忽略: 能不能命中与 mtime 无关。
    fn hit_path(path: &Path) -> Option<PathBuf> {
        let meta = std::fs::metadata(path).ok()?;
        if meta.len() < MIN_VALID_AUDIO_BYTES {
            return None;
        }
        let recently_touched = meta
            .modified()
            .ok()
            .and_then(|m| m.elapsed().ok())
            .is_some_and(|age| age <= MTIME_REFRESH_INTERVAL);
        if !recently_touched {
            let _ = std::fs::File::options()
                .write(true)
                .open(path)
                .and_then(|f| f.set_modified(std::time::SystemTime::now()));
        }
        Some(path.to_path_buf())
    }

    /// 建出(或清空)下载用的 `.part`.
    ///
    /// 为什么要单独一步: 真正写数据的那侧是 `write + truncate`(**不** `create`), 文件必须
    /// 由这里先建出来。边下边播由 [`Self::start_progressive`] 建, 前台下载 [`Self::fetch`]
    /// 以前**没人建** ⇒ 每次都在开文件那步 ENOENT(`os error 2`), Windows 桌面
    /// (下完再播)与 `ncm-cli play` 都走那条路。残片也要先清, 否则会从旧数据接着解码。
    fn prepare_part(part: &Path) -> Result<(), ProviderError> {
        let _ = std::fs::remove_file(part);
        PartMeta::remove(part);
        std::fs::File::create(part)
            .map_err(|e| ProviderError::internal(format!("创建缓存临时文件失败: {e}")))?;
        Ok(())
    }

    /// 准备**可续传**的 `.part`(只给 [`Self::start_progressive`] 用):
    /// 已有字节且 sidecar 写得清 ⇒ 原封不动保留(下次带 `Range` 接上);
    /// 否则(没有文件 / 文件空 / 没有身份记录)⇒ 截空 + 丢掉 sidecar, 从 0 重下。
    ///
    /// “没有身份记录”也算不可续: 旧版本留下的裸残片不知道对应哪份文件,
    /// 拿它拼新直链就是静默坏文件(见 [`PartMeta`])。
    fn prepare_resumable_part(part: &Path) -> Result<(), ProviderError> {
        let resumable = std::fs::metadata(part)
            .map(|m| m.len() > 0)
            .unwrap_or(false)
            && PartMeta::read(part).is_some();
        if resumable {
            return Ok(());
        }
        let _ = std::fs::remove_file(part);
        PartMeta::remove(part);
        std::fs::File::create(part)
            .map_err(|e| ProviderError::internal(format!("创建缓存临时文件失败: {e}")))?;
        Ok(())
    }

    /// `.part` 现有长度(取不到 ⇒ 0).
    fn part_len(part: &Path) -> u64 {
        std::fs::metadata(part).map(|m| m.len()).unwrap_or(0)
    }

    /// 把 `.part` 截成空文件并丢掉 sidecar。
    ///
    /// 用 `write + truncate`(不 remove/不重命名): 播放线程可能正开着这个 inode,
    /// Linux 下 remove 后它还在读旧内容, 而我们要的是"长度归零 ⇒ 从 0 重下"。
    fn reset_part(part: &Path) -> std::io::Result<()> {
        std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .open(part)?;
        PartMeta::remove(part);
        Ok(())
    }

    /// 准备"边下边播": 没有残片就建空 `.part`, 有**可信**残片就保留等下续传, 立刻返回可读路径。
    ///
    /// 真正的字节由 [`Self::download_progressive`] 在后台写入。
    /// 先创建空文件是必须的: 播放线程可能在第一个字节到达前就 open。
    /// 残片保留与否看 [`Self::prepare_resumable_part`](取消不删残片, 下次从 N 接着下)。
    /// `level` 参与键(见 [`Self::path_for_level`]).
    ///
    /// **同 key(`final_path` 相同)单飞**: 已经有在飞下载时不再 `remove`/`create` 同一个
    /// `.part`(那会把正在写、正在读的 inode 摘掉, 第二个下载再从 0 写同一个路径 ⇒
    /// 字节交错 / rename 之一 ENOENT / 听到一半变成乱码)。后到者拿到的句柄
    /// `leader == false`, 与领跑者共享**同一个** `part_path` / `done`, 只播不下载。
    pub fn start_progressive(
        &self,
        track_id: u64,
        url: &str,
        level: Option<&str>,
    ) -> Result<ProgressiveFetch, ProviderError> {
        let final_path = self.path_for_level(track_id, url, level);
        let part_path = final_path.with_extension("part");
        let mut table = inflight_progressive()
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = table.get(&final_path) {
            if !existing.done.load(Ordering::Acquire) {
                // 复用领跑者的句柄: 路径与 `done` 都是同一份, 不碰磁盘
                return Ok(ProgressiveFetch {
                    leader: false,
                    ..existing.clone()
                });
            }
            // 已收尾(成功/失败)但条目还没来得及摘 ⇒ 当没有
            table.remove(&final_path);
        }
        Self::prepare_resumable_part(&part_path)?;
        let fetch = ProgressiveFetch {
            part_path,
            final_path: final_path.clone(),
            done: Arc::new(AtomicBool::new(false)),
            leader: true,
        };
        table.insert(final_path, fetch.clone());
        Ok(fetch)
    }

    /// 流式下载到 `.part`, 完成后原子 rename 成正式缓存文件。
    ///
    /// 无论成功失败都置位 `done`(由 [`ProgressiveLeader`] 的 Drop 兑现): 失败时删掉残片,
    /// 播放线程立刻结束阻塞而不是挂死。
    pub async fn download_progressive(
        &self,
        url: &str,
        fetch: ProgressiveFetch,
    ) -> Result<PathBuf, ProviderError> {
        self.download_progressive_cancellable(url, fetch, &|| false)
            .await
    }

    /// 同 [`Self::download_progressive`], 但每写一块前问一次 `cancelled`。
    ///
    /// 取消的语义是"这次起播已经被后来的取代"(FFI 侧用下载代际实现): 立刻停下,
    /// **保留残片**(下次起播从已有长度续传)、置 `done`、返回不可重试的错误 ——
    /// 不把已取消的下载算成网络故障。真失败(网络错/内容不对/太小)仍然删残片,
    /// 两者以前同路都是删, 现在由 `finish_part` 的 `keep_part` 区分。
    /// 只有**领跑者**(`fetch.leader`)能调本函数: 复用者再下一遍会二次截断同一个 `.part`。
    pub async fn download_progressive_cancellable(
        &self,
        url: &str,
        fetch: ProgressiveFetch,
        cancelled: &(dyn Fn() -> bool + Send + Sync),
    ) -> Result<PathBuf, ProviderError> {
        if !fetch.leader {
            return Err(ProviderError::internal(
                "同一首歌的下载已在进行中, 复用者不得再下载一份",
            ));
        }
        // 无论正常结束、报错还是被取消/abort, 都要置 done + 摘单飞表
        let _leader = ProgressiveLeader {
            final_path: fetch.final_path.clone(),
            done: Arc::clone(&fetch.done),
        };
        let result = Self::stream_to_part_with_retry(url, &fetch.part_path, cancelled).await;
        // 取消(用户切歌)与真失败必须分路: 前者留残片好续传, 后者残片不可信。
        let keep_part = cancelled();
        // 注意: 此时播放线程**正开着** .part。Linux/macOS 允许 rename 打开中的文件;
        // Windows 不允许, 所以桌面 Windows 仍走"下完再播"的旧通道(见 ncm-ffi)。
        Self::finish_part(&fetch.part_path, &fetch.final_path, result, keep_part)
    }

    /// `.part` 收尾(两条下载路径共用, 口径必须一致):
    /// 够大 ⇒ rename 成正式缓存文件; 太小/真失败 ⇒ 删残片并报错;
    /// **取消**(`keep_part`) ⇒ 留残片(连带 sidecar)好让下次续传。
    ///
    /// `size` 是**文件总长**(不是本次写入字节数, 见 [`Self::stream_to_part`])。
    fn finish_part(
        part: &Path,
        final_path: &Path,
        result: Result<u64, ProviderError>,
        keep_part: bool,
    ) -> Result<PathBuf, ProviderError> {
        match result {
            Ok(size) if size >= MIN_VALID_AUDIO_BYTES => {
                let renamed = std::fs::rename(part, final_path)
                    .map(|()| final_path.to_path_buf())
                    .map_err(|e| ProviderError::internal(format!("缓存落盘失败: {e}")));
                // 正式文件就位后 sidecar 没有意义了(以后要续传的是新的 `.part`)
                if renamed.is_ok() {
                    PartMeta::remove(part);
                }
                renamed
            }
            Ok(size) => {
                let _ = std::fs::remove_file(part);
                PartMeta::remove(part);
                Err(DownloadFailure::TooSmall(size).to_provider_error())
            }
            Err(e) if keep_part => {
                // 取消: 已写的字节就是下次续传的起点(身份记录已在 stream_to_part 写进 sidecar)
                eprintln!(
                    "[cache] download cancelled, keep {} bytes of {} for resume",
                    Self::part_len(part),
                    part.display()
                );
                Err(e)
            }
            Err(e) => {
                let _ = std::fs::remove_file(part);
                PartMeta::remove(part);
                Err(e)
            }
        }
    }

    /// 收尾前的**完整性门**: 总长必须等于服务端声明的长度, 有 md5 时再校内容。
    ///
    /// 这是续传的兑价条件: 没有这一道, "续传只补了几十 KB" 会被 `MIN_VALID_AUDIO_BYTES`
    /// 判成合格(文件比声明短), 或者把两份不同文件的字节拼成一个能播的坏文件。
    fn verify_completed_part(part: &Path, meta: &PartMeta) -> Result<(), ProviderError> {
        let len = Self::part_len(part);
        if meta.total > 0 && len != meta.total {
            return Err(ProviderError::internal(format!(
                "音频文件不完整: 只有 {len} 字节, 直链声明 {} 字节",
                meta.total
            )));
        }
        if let Some(expected) = meta.md5.as_deref() {
            let actual = file_md5_hex(part)
                .map_err(|e| ProviderError::internal(format!("校验缓存临时文件失败: {e}")))?;
            if !actual.eq_ignore_ascii_case(expected) {
                return Err(ProviderError::internal(format!(
                    "音频文件 md5 不符(期望 {} , 实际 {actual}): 残片与直链不是同一份字节",
                    expected
                )));
            }
        }
        Ok(())
    }

    /// 下载失败重试一次(只重试 `retryable` 的失败).
    ///
    /// 为什么不无限重试: 直链失效(401/403/404)重试只会多打一次上游并放大风控;
    /// 真正需要"再来一次"的是被劫持(HTML 首包)/瞬时 5xx/首包超时这类抖动。
    async fn stream_to_part_with_retry(
        url: &str,
        part: &Path,
        cancelled: &(dyn Fn() -> bool + Send + Sync),
    ) -> Result<u64, ProviderError> {
        let mut last: Option<ProviderError> = None;
        for attempt in 0..=DOWNLOAD_RETRIES {
            match Self::stream_to_part(url, part, cancelled).await {
                Ok(size) => return Ok(size),
                Err((err, retryable)) => {
                    // 取消不是故障, 不重试
                    if attempt < DOWNLOAD_RETRIES && retryable && !cancelled() {
                        eprintln!(
                            "[cache] download attempt {} failed, retrying: {err}",
                            attempt + 1
                        );
                        tokio::time::sleep(std::time::Duration::from_millis(300)).await;
                        last = Some(err);
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(last.unwrap_or_else(|| ProviderError::network("下载失败: 未知原因")))
    }

    /// 按块把响应体写进本地文件(每块都 flush: 播放线程按文件长度感知"有新数据")).
    ///
    /// 返回 `(错误, 是否可重试)`: 可重试与否在 [`DownloadFailure::retryable`] 里定,
    /// 传输层错误(reqwest)一律视为可重试 —— 它们几乎都是瞬时抖动。
    /// `cancelled` 每块之前问一次(见 [`AudioCache::download_progressive_cancellable`]).
    ///
    /// **续传状态机**(a10; `.part` 已有 N 字节且 sidecar 身份可读时发 `Range: bytes=N-`):
    /// - `206` 且 `Content-Range` 起点 == N 且身份相同(`same_entity`)⇒ append 接上;
    /// - `200`(服务端忽略 Range)⇒ 截断重写(append 会让文件变成 N+总长);
    /// - `206` 但起点不符 / 身份变了 ⇒ 丢残片 + 返回可重试错(让重试链从 0 重发,
    ///   不能拿"从别处开始"的 body 写进 0 偏移);
    /// - `416`(残片比服务端文件还长; 典型来路: 取消恰好落在最后一块写完、rename 之前)⇒
    ///   同样丢残片 + 可重试, 否则这首每次起播都 416 永远播不了。
    ///
    /// 返回值是**文件总长**而不是本次写入字节数 —— 续传只补几十 KB 时用后者会被
    /// [`MIN_VALID_AUDIO_BYTES`] 误判成"太小"。
    #[allow(clippy::type_complexity)]
    async fn stream_to_part(
        url: &str,
        part: &Path,
        cancelled: &(dyn Fn() -> bool + Send + Sync),
    ) -> Result<u64, (ProviderError, bool)> {
        use futures::StreamExt;
        use std::io::Write;
        // 建连之前先看一眼: 已经过期就别握手(连点 10 首不该是 10 次 TLS)
        if cancelled() {
            return Err(cancelled_error());
        }
        let client = http_client().map_err(|e| (e, false))?;
        // 兜底再升一次 https: 调用方可能直接传了上游给的明文直链(桌面旧路径)
        let url = prefer_https(url);
        // 续传前提: 已有字节 + 可读的身份。没有身份 = 不知道残片对应哪份文件 ⇒ 从 0 下。
        let previous = PartMeta::read(part);
        let existing = Self::part_len(part);
        let mut resume_from = if previous.is_some() { existing } else { 0 };
        let mut request = client
            .get(&url)
            .header(reqwest::header::REFERER, DOWNLOAD_REFERER);
        if resume_from > 0 {
            request = request.header(reqwest::header::RANGE, format!("bytes={resume_from}-"));
        }
        let resp = request
            .send()
            .await
            .map_err(|e| (ProviderError::network(format!("下载请求失败: {e}")), true))?;
        let status = resp.status().as_u16();
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        let server = resp
            .headers()
            .get("server")
            .and_then(|v| v.to_str().ok())
            .map(str::to_string);
        // 416: 残片长度 >= 服务端文件长。先清空残片再报可重试错 —— 重试链会发一个不带
        // Range 的请求从 0 重下。
        if status == 416 && resume_from > 0 {
            let _ = Self::reset_part(part);
            return Err((
                ProviderError::network(format!(
                    "续传区间越界(http 416): 残片 {resume_from} 字节不小于服务端文件长, 已丢弃残片重下"
                )),
                true,
            ));
        }
        if let Err(failure) = classify_http(status, content_type.as_deref(), server.as_deref()) {
            return Err((failure.to_provider_error(), failure.retryable()));
        }
        let range_header = resp
            .headers()
            .get(reqwest::header::CONTENT_RANGE)
            .and_then(|v| v.to_str().ok());
        let content_range = range_header.and_then(parse_content_range);
        let content_length = resp
            .headers()
            .get(reqwest::header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.trim().parse::<u64>().ok());
        let header_text = |name: &str| {
            resp.headers()
                .get(name)
                .and_then(|v| v.to_str().ok())
                .map(|v| v.trim().trim_matches('"').to_string())
                .filter(|v| !v.is_empty())
        };
        // 总长: 206 只信 `Content-Range` 的总长(Content-Length 只是这一段的长度), 其余信 Content-Length。
        let mut total = match (status, content_range) {
            (206, Some((_, Some(total)))) => total,
            (206, _) => 0,
            _ => content_length.unwrap_or(0),
        };
        let fresh = PartMeta {
            total,
            etag: header_text("etag"),
            md5: header_text("x-nos-meta-origin-md5"),
            started_unix: now_unix(),
        };
        if resume_from > 0 {
            // 上面已经确认过 previous 存在(`resume_from > 0` 的前提)
            let previous = previous.as_ref().expect("resume_from>0 时一定有 sidecar");
            if status == 206 {
                let range_start = content_range.map(|(start, _)| start);
                if range_start != Some(resume_from) {
                    // body 从别处开始: 接不上, 丢残片让重试链从 0 重下
                    let _ = Self::reset_part(part);
                    return Err((
                        ProviderError::network(format!(
                            "续传响应起点不符(请求 {resume_from}, 响应 {range_start:?}), 已丢弃残片重下"
                        )),
                        true,
                    ));
                }
                if !previous.same_entity(&fresh) {
                    // 旧残片 + 新直链 = 静默坏文件: 已写的字节也一并丢掉
                    let _ = Self::reset_part(part);
                    return Err((
                        ProviderError::internal(format!(
                            "缓存残片与直链不是同一份文件(总长/ETag/md5 不符: {} → {}), 已丢弃残片重下",
                            previous.total, fresh.total
                        )),
                        true,
                    ));
                }
                // 总长未知则沿用残片记下的那个(收尾校验还要用)
                if total == 0 {
                    total = previous.total;
                }
            } else {
                // 200: 服务端忽略 Range, body 从 0 开始 ⇒ 截断重写
                if let Err(e) = Self::reset_part(part) {
                    return Err((
                        ProviderError::internal(format!("缓存文件写入失败: {e}")),
                        false,
                    ));
                }
                resume_from = 0;
            }
        }
        let identity = PartMeta {
            total,
            started_unix: if resume_from > 0 {
                previous
                    .as_ref()
                    .map(|p| p.started_unix)
                    .filter(|t| *t > 0)
                    .unwrap_or_else(now_unix)
            } else {
                now_unix()
            },
            ..fresh
        };
        // 身份先落盘再写字节: 中途崩了也还能用这份身份判断残片能不能续
        if let Err(e) = identity.write(part) {
            eprintln!("[cache] 写续传 sidecar 失败(本次照下, 只是下次不续传): {e}");
        }
        // 每块之前问一次取消: 响应头到手后到首包之间也可能已经过期
        if cancelled() {
            return Err(cancelled_error());
        }
        let mut file = if resume_from > 0 {
            std::fs::OpenOptions::new().append(true).open(part)
        } else {
            std::fs::OpenOptions::new()
                .write(true)
                .truncate(true)
                .open(part)
        }
        .map_err(|e| {
            (
                ProviderError::internal(format!("缓存文件写入失败: {e}")),
                false,
            )
        })?;
        let mut stream = resp.bytes_stream();
        // 首包单独限时: 连上了但 CDN 迟迟不给 body(或被劫持成"等跳转"页)时尽早失败
        let first = match tokio::time::timeout(FIRST_CHUNK_TIMEOUT, stream.next()).await {
            Err(_) => {
                return Err((
                    ProviderError::network(format!(
                        "首包超时({}s 没有收到任何音频字节): 直链无响应或被劫持",
                        FIRST_CHUNK_TIMEOUT.as_secs()
                    )),
                    true,
                ))
            }
            Ok(None) => None,
            Ok(Some(chunk)) => match chunk {
                Ok(chunk) => Some(chunk),
                Err(e) => return Err((ProviderError::network(format!("读取首包失败: {e}")), true)),
            },
        };
        if let Some(chunk) = first {
            file.write_all(&chunk).map_err(|e| {
                (
                    ProviderError::internal(format!("缓存文件写入失败: {e}")),
                    false,
                )
            })?;
            file.flush().map_err(|e| {
                (
                    ProviderError::internal(format!("缓存文件写入失败: {e}")),
                    false,
                )
            })?;
        }
        while let Some(chunk) = stream.next().await {
            if cancelled() {
                return Err(cancelled_error());
            }
            let chunk = chunk.map_err(|e| {
                (
                    ProviderError::network(format!(
                        "下载中断(超过 {READ_TIMEOUT:?} 没有新字节): {e}"
                    )),
                    true,
                )
            })?;
            file.write_all(&chunk).map_err(|e| {
                (
                    ProviderError::internal(format!("缓存文件写入失败: {e}")),
                    false,
                )
            })?;
            file.flush().map_err(|e| {
                (
                    ProviderError::internal(format!("缓存文件写入失败: {e}")),
                    false,
                )
            })?;
        }
        drop(file);
        // 完整性门: 总长/md5 不对就不"凑合当满分" —— 丢残片, 让重试链从 0 再下一遍
        if let Err(e) = Self::verify_completed_part(part, &identity) {
            let _ = Self::reset_part(part);
            return Err((e, true));
        }
        Ok(Self::part_len(part))
    }

    /// 下载到临时文件后原子改名; 已存在则直接返回.
    ///
    /// 失败原因按 `ProviderError{kind,retryable,detail}` 回传(FFI 侧直接转 `FfiError`),
    /// 不再是一句 `"http 403"`。`level` 参与缓存键(见 [`Self::path_for_level`])。
    ///
    /// 重试/收尾与边下边播走同一条链(`stream_to_part_with_retry` + `finish_part`):
    /// 以前这里是内联的重试循环, 且**失败路径不删 `.part`** ⇒ 下次播放会从一个
    /// 残缺文件接着解码(听起来是一上来就没声音/杂音), 且它会被当成缓存残片一直占着磁盘.
    pub async fn fetch(
        &self,
        track_id: u64,
        url: &str,
        level: Option<&str>,
    ) -> Result<PathBuf, ProviderError> {
        if let Some(p) = self.cached_with_level(track_id, url, level) {
            return Ok(p);
        }
        let final_path = self.path_for_level(track_id, url, level);
        let part = final_path.with_extension("part");
        // `.part` 必须先建出来: 写数据那侧是 `write + truncate`(不 create), 见 [`Self::prepare_part`]
        Self::prepare_part(&part)?;
        // 前台路径(等下载完才播)没有取消语义: Windows 侧本次播放就在等它
        let result = Self::stream_to_part_with_retry(url, &part, &|| false).await;
        Self::finish_part(&part, &final_path, result, false)
    }
}

/// 边下边播的句柄.
///
/// [`Self::part_path`] 是**会持续增长的临时文件**: 播放器一开始就 open 它,
/// 读到"暂时没有新字节"时阻塞等待; 下载结束后 [`Self::done`] 置位, 读取才返回 EOF。
/// 全部下完再原子 rename 成正式缓存文件(下次直接命中 [`AudioCache::cached_path`])。
#[derive(Clone)]
pub struct ProgressiveFetch {
    /// 播放器读取的临时文件(增长中)
    pub part_path: PathBuf,
    /// 下载完成后的正式缓存路径
    pub final_path: PathBuf,
    /// 不会再产生新字节了(成功/失败都会置位, 否则播放线程永远阻塞)
    pub done: Arc<AtomicBool>,
    /// 本次调用是否是**领跑者**: true 才由调用方送去 [`AudioCache::download_progressive`];
    /// false = 复用了同一个 `.part` 在飞下载(只播不下载, 否则会把同一个文件截断重写)
    pub leader: bool,
}

/// 同 key(同一个 `final_path`: 同 track + 同音质)在飞下载的单飞表.
///
/// 为什么必须单飞: 第二个 `play_track` 若再 `remove_file(.part)` + `create`, 就会把第一个
/// 下载正在写、播放线程正在读的 inode 摘掉, 然后两个下载各自 `truncate(true)` 同一个路径
/// 从 0 写 —— 字节交错、rename 之一 ENOENT、听感上"播到一半变成乱码"。
///
/// 条目只在**下载期间**存在: 领跑者收尾时摘掉(见 [`ProgressiveLeader`]).
fn inflight_progressive() -> &'static Mutex<HashMap<PathBuf, ProgressiveFetch>> {
    static TABLE: OnceLock<Mutex<HashMap<PathBuf, ProgressiveFetch>>> = OnceLock::new();
    TABLE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// 领跑下载的收尾守卫: 正常结束、报错、以及被取消/drop 三种路径都必须
/// ① 置位 `done`(否则播放线程会一直阻塞等新字节, 直到 stall 上限才收尾),
/// ② 摘掉单飞表里这条(否则同 key 后来的调用会复用一个已经死掉的"在飞下载").
struct ProgressiveLeader {
    final_path: PathBuf,
    done: Arc<AtomicBool>,
}

impl Drop for ProgressiveLeader {
    fn drop(&mut self) {
        self.done.store(true, Ordering::Release);
        let mut table = inflight_progressive()
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        table.remove(&self.final_path);
    }
}

/// 一次容量收敛的结果(R5: 缓存占用上限)
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CacheEviction {
    /// 删掉的文件数
    pub removed: usize,
    /// 释放的字节数
    pub freed_bytes: u64,
    /// 收敛后的总占用
    pub total_bytes: u64,
}

impl AudioCache {
    /// 缓存目录里的一次扫描: (路径, 大小, 修改时间).
    ///
    /// - `include_partial == false`(命中/统计口径): 只算已完成文件, 下载中的 `.part` 与
    ///   小于 [`MIN_VALID_AUDIO_BYTES`] 的残片不算 —— 它们不可能是能播的完整音频。
    /// - `include_partial == true`(配额口径): `.part` 也算。下载中的数据同样是磁盘占用,
    ///   以前把它们全部豁免, 连点切歌时几百 MB 在飞下载等于完全不进配额。
    fn entries(&self, include_partial: bool) -> Vec<(PathBuf, u64, std::time::SystemTime)> {
        #[cfg(test)]
        DIRECTORY_SCANS.fetch_add(1, Ordering::Relaxed);
        let mut out = Vec::new();
        let Ok(dir) = std::fs::read_dir(&self.dir) else {
            return out;
        };
        for entry in dir.flatten() {
            let path = entry.path();
            let ext = path.extension().and_then(|e| e.to_str());
            // 续传 sidecar(`<part>.meta`)不是音频, 也不算配额里的字节
            if ext == Some("meta") {
                continue;
            }
            let partial = ext == Some("part");
            if partial && !include_partial {
                continue;
            }
            let Ok(meta) = entry.metadata() else { continue };
            if !meta.is_file() || (!partial && meta.len() < MIN_VALID_AUDIO_BYTES) {
                continue;
            }
            let mtime = meta.modified().unwrap_or(std::time::UNIX_EPOCH);
            out.push((path, meta.len(), mtime));
        }
        out
    }

    /// 不看直链, 直接按曲目 id 找已缓存文件(响度测量等后台任务用).
    ///
    /// 命名规则是确定的([`Self::path_for_level`] / [`Self::legacy_path_for`]), 所以直接拼出
    /// 候选路径逐个 `stat`, **不扫目录**: 旧实现是一次 `read_dir` + 全目录逐文件 `metadata`,
    /// 而它的调用点在切歌时必调、未测到响度时每 20s 再来一次, 目录里几百个文件全是白跑
    /// (2026-11-28 缓存审计 C11)。候选顺序: 进程内记过的音质(那正是本次下载实际用的档) →
    /// 旧键(全局唯一, 不含音质) → 全部已知音质档。同一曲目有多份缓存文件时取第一个命中的。
    pub fn cached_path(&self, track_id: u64) -> Option<PathBuf> {
        if let Some(level) = level_hint(&self.dir, track_id) {
            for ext in CACHE_EXTS {
                if let Some(hit) = Self::valid_audio_file(&self.leveled_path(track_id, &level, ext))
                {
                    return Some(hit);
                }
            }
        }
        for ext in CACHE_EXTS {
            // 旧键与 `path_for_level(.., None)` 同一个命名规则
            if let Some(hit) = Self::valid_audio_file(&self.dir.join(format!("{track_id}.{ext}"))) {
                return Some(hit);
            }
        }
        for level in LEVEL_TAGS {
            for ext in CACHE_EXTS {
                if let Some(hit) = Self::valid_audio_file(&self.leveled_path(track_id, level, ext))
                {
                    return Some(hit);
                }
            }
        }
        None
    }

    /// `{track_id}.{level}.{ext}`(`path_for_level` 的命名规则, 不依赖直链).
    fn leveled_path(&self, track_id: u64, level: &str, ext: &str) -> PathBuf {
        self.dir.join(format!("{track_id}.{level}.{ext}"))
    }

    /// 该路径是不是"能播的完整缓存文件"。
    ///
    /// 与 [`Self::entries`] 的过滤口径一致: 普通文件且不小于 [`MIN_VALID_AUDIO_BYTES`]
    /// (旧 [cached_path] 就是靠这个口径滤掉残片的)。不做 mtime 刷新 —— 这里只判存在。
    fn valid_audio_file(path: &Path) -> Option<PathBuf> {
        let meta = std::fs::metadata(path).ok()?;
        if !meta.is_file() || meta.len() < MIN_VALID_AUDIO_BYTES {
            return None;
        }
        Some(path.to_path_buf())
    }

    /// 已完成缓存文件的数量(不含 .part)
    pub fn file_count(&self) -> usize {
        self.entries(false).len()
    }

    /// 当前缓存总占用(字节, 不含 .part)
    pub fn total_bytes(&self) -> u64 {
        self.entries(false).iter().map(|(_, size, _)| *size).sum()
    }

    /// 按「最久未修改优先」淘汰, 直到总占用 <= limit_bytes。
    ///
    /// - `limit_bytes == 0` 表示不限制(直接返回当前占用)。
    /// - `keep_track_id`: 正在播放的曲目对应的文件**永不删除**(R5 的验收口径)。
    /// - 统计口径含 `.part`(下载中的字节也是磁盘占用); 小于 [`MIN_VALID_AUDIO_BYTES`]
    ///   的已完成残片不参与统计/删除。
    /// - 淘汰一条正在写的 `.part` 会让那次下载最后的 rename 报 ENOENT(错误会回给调用方,
    ///   不会变成半个正式文件) —— 这是有意的: 磁盘满了优先保旧的可播文件。
    pub fn enforce_limit(
        &self,
        limit_bytes: u64,
        keep_track_id: Option<u64>,
    ) -> Result<CacheEviction, String> {
        let mut entries = self.entries(true);
        let mut total: u64 = entries.iter().map(|(_, size, _)| *size).sum();
        if limit_bytes == 0 || total <= limit_bytes {
            return Ok(CacheEviction {
                removed: 0,
                freed_bytes: 0,
                total_bytes: total,
            });
        }
        entries.sort_by_key(|(_, _, mtime)| *mtime);

        let keep_prefix = keep_track_id.map(|id| format!("{id}."));
        let mut removed = 0usize;
        let mut freed = 0u64;
        for (path, size, _) in entries {
            if total <= limit_bytes {
                break;
            }
            let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
            if let Some(prefix) = &keep_prefix {
                if name.starts_with(prefix.as_str()) {
                    continue; // 正在播放的文件不动
                }
            }
            match std::fs::remove_file(&path) {
                Ok(()) => {
                    // 残片被淘汰时连身份记录一起清(否则目录里攒一堆孤儿 `.meta`)
                    if path.extension().and_then(|e| e.to_str()) == Some("part") {
                        PartMeta::remove(&path);
                    }
                    removed += 1;
                    freed += size;
                    total = total.saturating_sub(size);
                }
                // 删不掉(被占用/权限)就跳过, 不要把整个流程打断
                Err(e) => eprintln!("[cache] evict {} failed: {e}", path.display()),
            }
        }
        Ok(CacheEviction {
            removed,
            freed_bytes: freed,
            total_bytes: total,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(tag: &str) -> Self {
            let dir = std::env::temp_dir().join(format!(
                "ncm-cache-test-{tag}-{}-{}",
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_nanos())
                    .unwrap_or(0)
            ));
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    const KIB: usize = 1024;
    /// 让文件大于 64 KiB 的门槛
    fn write_track(dir: &Path, name: &str, kib: usize) {
        std::fs::write(dir.join(name), vec![0u8; kib * KIB]).unwrap();
    }

    /// 取链音质提示按**音频缓存目录**分维度: 同一个 track 在两个目录里各自命中,
    /// 互不覆盖(以前是进程级一张 `track -> 音质` 表, 后写的会污染别的目录的缓存键)。
    #[test]
    fn level_hints_are_per_cache_dir() {
        let a = TempDir::new("hint-a");
        let b = TempDir::new("hint-b");
        // 用不同的 track id 段, 免得与并行用例的全局表互相干扰
        let (ta, tb) = (9_100_001u64, 9_100_002u64);

        remember_level(&a.0, ta, "flac");
        remember_level(&b.0, tb, "mp3");

        assert_eq!(level_hint(&a.0, ta).as_deref(), Some("flac"));
        assert_eq!(level_hint(&b.0, tb).as_deref(), Some("mp3"));
        assert_eq!(
            level_hint(&a.0, tb),
            None,
            "B 目录记的音质不能在 A 目录里读到(两 data_dir 不串)"
        );
        assert_eq!(level_hint(&b.0, ta), None);

        // 同一 track 在两个目录各记一份: 各读各的(谁也不覆盖谁)
        remember_level(&b.0, ta, "exhigh");
        assert_eq!(
            level_hint(&a.0, ta).as_deref(),
            Some("flac"),
            "B 目录后写不得覆盖 A 目录的那条"
        );
        assert_eq!(level_hint(&b.0, ta).as_deref(), Some("exhigh"));

        // `AudioCache::cached_path` 用的是它自己的目录 ⇒ 只认本目录记的音质
        write_track(&a.0, "9100001.flac", 100);
        let cache = AudioCache::open(&a.0).expect("打开缓存目录");
        assert_eq!(
            cache.cached_path(ta),
            Some(a.0.join("9100001.flac")),
            "按本目录记下的 flac 档命中"
        );
    }

    /// 逐个文件设置 mtime, 用相对顺序模拟"最久未使用"
    fn touch(dir: &Path, name: &str, secs_ago: u64) {
        let path = dir.join(name);
        let t = std::time::SystemTime::now() - std::time::Duration::from_secs(secs_ago);
        let f = std::fs::OpenOptions::new().write(true).open(path).unwrap();
        f.set_modified(t).unwrap();
    }

    #[test]
    fn total_bytes_ignores_partial_files() {
        let tmp = TempDir::new("total");
        write_track(&tmp.0, "1.mp3", 100);
        write_track(&tmp.0, "2.mp3.part", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();
        assert_eq!(cache.total_bytes(), 100 * 1024);
    }

    #[test]
    fn enforce_limit_evicts_oldest_first() {
        let tmp = TempDir::new("evict");
        write_track(&tmp.0, "1.mp3", 100);
        write_track(&tmp.0, "2.mp3", 100);
        write_track(&tmp.0, "3.mp3", 100);
        touch(&tmp.0, "1.mp3", 300);
        touch(&tmp.0, "2.mp3", 200);
        touch(&tmp.0, "3.mp3", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();

        // 上限 250 KiB: 必须删掉最老的 1.mp3, 剩 200 KiB
        let r = cache.enforce_limit(250 * 1024, None).unwrap();
        assert_eq!(r.removed, 1);
        assert_eq!(r.total_bytes, 200 * 1024);
        assert!(!tmp.0.join("1.mp3").exists());
        assert!(tmp.0.join("2.mp3").exists() && tmp.0.join("3.mp3").exists());
    }

    /// C2(2026-11-28 缓存审计): 淘汰必须按"最近播放"走, 不能按"下载时间"(FIFO)。
    ///
    /// 场景: A = 3 天前下载的常听曲, B = 2 天前下载的一次性曲。播放 A(缓存命中)之后
    /// 只装得下一个文件时, 应该留 A、删 B。修复前命中不刷 mtime ⇒ 必然先删 A(最讽刺的
    /// "最常听的先删")。
    #[test]
    fn cache_hit_refreshes_mtime_so_recent_plays_survive() {
        let tmp = TempDir::new("hit-mtime");
        write_track(&tmp.0, "1.mp3", 100);
        write_track(&tmp.0, "2.mp3", 100);
        touch(&tmp.0, "1.mp3", 3 * 24 * 3600);
        touch(&tmp.0, "2.mp3", 2 * 24 * 3600);
        let cache = AudioCache::open(&tmp.0).unwrap();

        let hit = cache.cached(1, "http://m701.music.126.net/1.mp3");
        assert_eq!(hit.as_deref(), Some(tmp.0.join("1.mp3").as_path()));

        let r = cache.enforce_limit(150 * 1024, None).unwrap();
        assert_eq!(r.removed, 1);
        assert!(
            tmp.0.join("1.mp3").exists(),
            "刚播放过的常听曲不能被当成最旧的删掉"
        );
        assert!(!tmp.0.join("2.mp3").exists(), "最久没播放的 2.mp3 该走");
    }

    /// 反向判据: 1 小时内已经刷过的 mtime 不重复写 —— 每次播放/seek 都写一次 inode 是白费。
    #[test]
    fn hit_touch_is_rate_limited() {
        let tmp = TempDir::new("hit-throttle");
        write_track(&tmp.0, "1.mp3", 100);
        touch(&tmp.0, "1.mp3", 1800); // 30 分钟前: 落在 1 小时节流窗口内
        let mtime = |p: &Path| std::fs::metadata(p).unwrap().modified().unwrap();
        let before = mtime(&tmp.0.join("1.mp3"));
        let cache = AudioCache::open(&tmp.0).unwrap();

        assert!(cache.cached(1, "http://m701.music.126.net/1.mp3").is_some());
        assert_eq!(
            mtime(&tmp.0.join("1.mp3")),
            before,
            "1 小时内已刷过就不该再写 inode"
        );
    }

    #[test]
    fn enforce_limit_never_deletes_currently_playing_track() {
        let tmp = TempDir::new("keep");
        write_track(&tmp.0, "7.mp3", 100);
        write_track(&tmp.0, "8.mp3", 100);
        touch(&tmp.0, "7.mp3", 500); // 7 最老, 但它正在播
        touch(&tmp.0, "8.mp3", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();

        let r = cache.enforce_limit(150 * 1024, Some(7)).unwrap();
        assert!(tmp.0.join("7.mp3").exists(), "正在播放的文件不能被淘汰");
        assert!(!tmp.0.join("8.mp3").exists());
        assert_eq!(r.removed, 1);
        assert_eq!(r.total_bytes, 100 * 1024);
    }

    #[test]
    fn under_limit_is_noop() {
        let tmp = TempDir::new("noop");
        write_track(&tmp.0, "1.mp3", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();
        let r = cache.enforce_limit(10 * 1024 * 1024, None).unwrap();
        assert_eq!(r.removed, 0);
        assert_eq!(r.freed_bytes, 0);
    }

    #[test]
    fn zero_limit_means_unlimited() {
        let tmp = TempDir::new("zero");
        write_track(&tmp.0, "1.mp3", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();
        let r = cache.enforce_limit(0, None).unwrap();
        assert_eq!(r.removed, 0);
        assert!(tmp.0.join("1.mp3").exists());
    }

    // ---------------- T2: 强制 https ----------------

    #[test]
    fn prefer_https_upgrades_netease_http_only() {
        // http → https, 保留 host/path/query
        assert_eq!(
            prefer_https("http://m701.music.126.net/2026/x/a.mp3?vuutv=abc+def/ghi="),
            "https://m701.music.126.net/2026/x/a.mp3?vuutv=abc+def/ghi="
        );
        // 已经是 https 不动
        let https = "https://m801.music.126.net/1/a.flac?x=1";
        assert_eq!(prefer_https(https), https);
        // 显式 :80 要去掉(https 不该连 80)
        assert_eq!(
            prefer_https("http://m7.music.126.net:80/a.mp3"),
            "https://m7.music.126.net/a.mp3"
        );
        // 非 163/126 域不强行改(第三方源可能只有明文)
        let third = "http://cdn.example.com/a.mp3";
        assert_eq!(prefer_https(third), third);
        // 不可解析/非 http 原样返回
        assert_eq!(prefer_https("not a url"), "not a url");
        assert_eq!(
            prefer_https("ftp://m7.music.126.net/a.mp3"),
            "ftp://m7.music.126.net/a.mp3"
        );
    }

    #[test]
    fn prefer_https_host_predicate_is_injectable() {
        // 注入"只认 example.com"的判定: 网易域不动, example.com 会被升级
        let allow = |h: &str| h.ends_with("example.com");
        assert_eq!(
            prefer_https_with("http://m7.music.126.net/a.mp3", allow),
            "http://m7.music.126.net/a.mp3"
        );
        let allow2 = |h: &str| h.ends_with("example.com");
        assert_eq!(
            prefer_https_with("http://cdn.example.com/a.mp3", allow2),
            "https://cdn.example.com/a.mp3"
        );
    }

    // ---------------- T2: 下载失败分类(不联网) ----------------

    #[test]
    fn classify_http_rejects_bad_status_and_html_first_packet() {
        // 正常音频
        assert!(classify_http(200, Some("audio/mpeg"), None).is_ok());
        // 明文 http 被劫持: 2xx 但首包是 HTML ⇒ 可重试(换个协议/再试一次)
        let hijack =
            classify_http(200, Some("text/html; charset=utf-8"), Some("redir_url")).unwrap_err();
        assert_eq!(
            hijack,
            DownloadFailure::Hijacked {
                content_type: "text/html; charset=utf-8".into(),
                server: Some("redir_url".into()),
            }
        );
        assert!(hijack.retryable());
        let err = hijack.to_provider_error();
        assert_eq!(err.kind, ncm_provider::ProviderErrorKind::Network);
        assert!(err.retryable, "被劫持要可重试");
        assert!(
            err.detail.contains("text/html"),
            "detail 要能指向真原因: {}",
            err.detail
        );

        // 非 2xx: 403/404 是"直链失效", 原样重试没意义
        let forbidden = classify_http(403, Some("text/html"), None).unwrap_err();
        assert_eq!(forbidden, DownloadFailure::HttpStatus(403));
        assert!(!forbidden.retryable());
        let err = forbidden.to_provider_error();
        assert_eq!(err.kind, ncm_provider::ProviderErrorKind::Forbidden);
        assert!(!err.retryable);

        let not_found = classify_http(404, None, None).unwrap_err();
        assert_eq!(
            not_found.to_provider_error().kind,
            ncm_provider::ProviderErrorKind::NotFound
        );

        // 5xx / 429 是抖动, 可重试
        let busy = classify_http(503, None, None).unwrap_err();
        assert!(busy.retryable());
        assert_eq!(
            busy.to_provider_error().kind,
            ncm_provider::ProviderErrorKind::Network
        );

        // 小到不可能是音频: 不可重试
        let tiny = DownloadFailure::TooSmall(1024);
        assert!(!tiny.retryable());
        assert_eq!(
            tiny.to_provider_error().kind,
            ncm_provider::ProviderErrorKind::Internal
        );
    }

    // ---------------- T2: 缓存键(带音质 + 旧键兼容) ----------------

    #[test]
    fn cache_key_carries_level_and_falls_back_to_legacy() {
        let tmp = TempDir::new("key");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "https://m701.music.126.net/2026/x/a.mp3?x=1";

        // 带音质的键
        assert_eq!(
            cache
                .path_for_level(42, url, Some("exhigh"))
                .file_name()
                .unwrap(),
            "42.exhigh.mp3"
        );
        // 没有音质 ⇒ 旧键
        assert_eq!(
            cache.path_for_level(42, url, None).file_name().unwrap(),
            "42.mp3"
        );
        assert_eq!(cache.path_for(42, url).file_name().unwrap(), "42.mp3");
        // 容器后缀仍然按 url 判
        assert_eq!(
            cache
                .path_for_level(42, "https://m8.music.126.net/a.flac", Some("lossless"))
                .file_name()
                .unwrap(),
            "42.lossless.flac"
        );

        // 旧键文件存在 ⇒ 新键未命中也要能命中(不做一次性清缓存)
        write_track(&tmp.0, "42.mp3", 100);
        assert_eq!(
            cache.cached_with_level(42, url, Some("exhigh")).as_deref(),
            Some(tmp.0.join("42.mp3").as_path()),
            "迁移期必须回退旧键"
        );

        // 新键文件优先
        write_track(&tmp.0, "42.exhigh.mp3", 120);
        assert_eq!(
            cache.cached_with_level(42, url, Some("exhigh")).as_deref(),
            Some(tmp.0.join("42.exhigh.mp3").as_path())
        );

        // 迁移期"换档第一次"仍可能命中旧键(旧文件没有音质信息) —— 这是兼容优先的
        // 已知代价(见 cached_with_level 的注释), 这里如实锁住行为而不是假装没有。
        assert_eq!(
            cache
                .cached_with_level(42, url, Some("lossless"))
                .as_deref(),
            Some(tmp.0.join("42.mp3").as_path()),
            "旧键文件在迁移期仍然可命中"
        );

        // "正在播放的不淘汰"前缀逻辑对新键同样有效(新键也是 {id}. 开头)
        write_track(&tmp.0, "42.lossless.mp3", 100);
        write_track(&tmp.0, "99.mp3", 100);
        touch(&tmp.0, "42.lossless.mp3", 900);
        touch(&tmp.0, "99.mp3", 1000);
        let r = cache.enforce_limit(150 * 1024, Some(42)).unwrap();
        assert_eq!(r.removed, 1, "只淘汰别的曲子");
        assert!(!tmp.0.join("99.mp3").exists());
        assert!(
            tmp.0.join("42.lossless.mp3").exists(),
            "正在播放的曲子的新键文件不能删"
        );
        assert!(tmp.0.join("42.exhigh.mp3").exists());
    }

    /// 没有历史遗留(全新目录)时, 键里的音质必须真的隔离: 换档不会命中别的码率。
    #[test]
    fn cache_key_isolates_levels_when_no_legacy_file() {
        let tmp = TempDir::new("key-iso");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "https://m701.music.126.net/2026/x/a.mp3";
        write_track(&tmp.0, "42.exhigh.mp3", 100);
        assert!(
            cache.cached_with_level(42, url, Some("lossless")).is_none(),
            "换档不能命中别的码率"
        );
        assert!(
            cache.cached_with_level(42, url, None).is_none(),
            "无音质的查询也不该乱命中新键"
        );
        assert!(cache.cached_with_level(42, url, Some("exhigh")).is_some());
    }

    // ---------------- C11: `cached_path` 不扫目录 ----------------

    /// C11(2026-11-28 缓存审计)的等价性判据: 不看直链找已缓存文件必须与旧的全目录扫描
    /// 结果一致 —— 旧键/带音质键都认得, 残片(小于门槛)与 `.part` 都不算。
    #[test]
    fn cached_path_matches_directory_scan_result() {
        let tmp = TempDir::new("cached-path");
        let cache = AudioCache::open(&tmp.0).unwrap();

        // 旧键(无音质)
        write_track(&tmp.0, "1.mp3", 100);
        assert_eq!(
            cache.cached_path(1).as_deref(),
            Some(tmp.0.join("1.mp3").as_path())
        );
        // 带音质键(后缀与档位都不看直链也能猜中)
        write_track(&tmp.0, "2.lossless.flac", 100);
        assert_eq!(
            cache.cached_path(2).as_deref(),
            Some(tmp.0.join("2.lossless.flac").as_path())
        );
        write_track(&tmp.0, "3.standard.m4a", 100);
        assert_eq!(
            cache.cached_path(3).as_deref(),
            Some(tmp.0.join("3.standard.m4a").as_path())
        );

        // 残片(小于 MIN_VALID_AUDIO_BYTES)与下载中的 `.part` 都不算命中(与 entries 口径一致)
        write_track(&tmp.0, "4.mp3", 1);
        assert!(
            cache.cached_path(4).is_none(),
            "太小 = 被劫持成 HTML 的残片"
        );
        write_track(&tmp.0, "5.exhigh.mp3.part", 100);
        assert!(
            cache.cached_path(5).is_none(),
            "下载中的 .part 不是完整缓存"
        );

        // 不同曲目的文件不能互相命中
        write_track(&tmp.0, "12.mp3", 100);
        assert!(cache.cached_path(6).is_none());
        assert_eq!(
            cache.cached_path(12).as_deref(),
            Some(tmp.0.join("12.mp3").as_path())
        );
    }

    /// C11 的主判据: `cached_path` 不再做全目录扫描(_read_dir + 每文件 metadata)。
    /// 切歌必调、未测到响度时每 20s 再来一次, 目录里有几百个文件时就是几百次白跑。
    #[test]
    fn cached_path_does_not_scan_directory() {
        let tmp = TempDir::new("cached-path-noscan");
        let cache = AudioCache::open(&tmp.0).unwrap();
        write_track(&tmp.0, "7.exhigh.mp3", 100);
        for id in 100..200 {
            write_track(&tmp.0, &format!("{id}.mp3"), 100);
        }

        let before = DIRECTORY_SCANS.load(Ordering::Relaxed);
        assert!(cache.cached_path(7).is_some(), "应该按路径直接命中");
        assert!(cache.cached_path(9999).is_none());
        assert_eq!(
            DIRECTORY_SCANS.load(Ordering::Relaxed),
            before,
            "cached_path 不能扫目录(修复前这里至少 +2)"
        );
    }

    /// 缓存键音质标签表必须覆盖 `AudioLevel` 的全部取值 —— 否则某个档位的文件会对不上。
    #[test]
    fn level_tags_cover_all_audio_levels() {
        for level in [
            ncm_provider::AudioLevel::Standard,
            ncm_provider::AudioLevel::Higher,
            ncm_provider::AudioLevel::Exhigh,
            ncm_provider::AudioLevel::Lossless,
            ncm_provider::AudioLevel::Hires,
        ] {
            assert!(
                LEVEL_TAGS.contains(&level.as_str()),
                "LEVEL_TAGS 缺少音质档 {}: 该档的缓存文件会被 cached_path 漏掉",
                level.as_str()
            );
        }
        for ext in CACHE_EXTS {
            assert!(
                matches!(*ext, "flac" | "m4a" | "mp3"),
                "未知后缀 {ext}: 新增格式时 cached_path 的候选枚举要同步"
            );
        }
    }

    // ---------------- R3/R4: 同 key 单飞 + 收尾 ----------------

    /// R3 判据: 同 track + 同音质的并发起播**只能有一个下载**。
    /// 后到者拿到的必须是领跑者的同一份 `.part` / `done`, 不能把已写的字节 remove 掉重来。
    #[test]
    fn start_progressive_reuses_inflight_download_for_same_key() {
        let tmp = TempDir::new("single-flight");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "https://m701.music.126.net/2026/x/a.mp3";

        let leader = cache.start_progressive(7, url, Some("exhigh")).unwrap();
        assert!(leader.leader, "第一个起播的是领跑者");
        // 模拟领跑者已经写进去的字节(下载进行中)
        std::fs::write(&leader.part_path, vec![7u8; 4096]).unwrap();

        let reuse = cache.start_progressive(7, url, Some("exhigh")).unwrap();
        assert!(!reuse.leader, "同 key 的后到者必须是复用者, 不得再下一次");
        assert_eq!(reuse.part_path, leader.part_path, "必须是同一个 .part");
        assert_eq!(reuse.final_path, leader.final_path);
        assert!(
            Arc::ptr_eq(&reuse.done, &leader.done),
            "done 必须是同一个, 否则播放线程看不到下载完成"
        );
        assert_eq!(
            std::fs::read(&reuse.part_path).unwrap().len(),
            4096,
            "复用者不得 remove/create 掉领跑者已经写进去的字节"
        );

        // 不同 key(换音质)是另一个下载, 互不影响
        let other = cache.start_progressive(7, url, Some("lossless")).unwrap();
        assert!(other.leader);
        assert_ne!(other.part_path, leader.part_path);
    }

    /// R3 判据(收尾): 下载失败后单飞条目要摘掉、`done` 要置位、`.part` 要删。
    /// 否则同 key 永远命中一个已经死掉的"在飞下载", 残片还会被下次起播接着解码。
    /// 用 127.0.0.1:9(本机拒绝连接)而不碰真直链, 测试不联网。
    #[tokio::test]
    async fn failed_progressive_download_cleans_up() {
        let tmp = TempDir::new("progressive-fail");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "http://127.0.0.1:9/a.mp3";
        let fetch = cache.start_progressive(11, url, None).unwrap();
        let part = fetch.part_path.clone();
        let done = Arc::clone(&fetch.done);

        assert!(cache.download_progressive(url, fetch).await.is_err());
        assert!(
            done.load(Ordering::Acquire),
            "失败也要置 done, 否则播放线程会干等到 stall 上限"
        );
        assert!(!part.exists(), "失败路径必须删掉 .part(D03)");
        // 条目已摘 ⇒ 同 key 再起播是新的领跑者(而不是复用一个死掉的下载)
        assert!(cache.start_progressive(11, url, None).unwrap().leader);
    }

    /// 复用者不允许自己再下一份(会二次截断同一个 `.part`)。
    #[tokio::test]
    async fn follower_must_not_download() {
        let tmp = TempDir::new("follower");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "https://m701.music.126.net/2026/x/a.mp3";
        let _leader = cache.start_progressive(12, url, None).unwrap();
        let follower = cache.start_progressive(12, url, None).unwrap();
        assert!(cache.download_progressive(url, follower).await.is_err());
        assert!(tmp.0.join("12.part").exists(), "领跑者的 .part 不能被卸尸");
    }

    /// `fetch` 与边下边播共用同一套 `.part` 准备: 不存在要建出来(前台下载以前缺这一步,
    /// 每次都在 `open` 那步 ENOENT), 有残片要清掉。
    #[test]
    fn prepare_part_creates_missing_file_and_clears_stale_bytes() {
        let tmp = TempDir::new("prepare-part");
        let stale = tmp.0.join("9.mp3.part");
        std::fs::write(&stale, vec![1u8; 4096]).unwrap();
        AudioCache::prepare_part(&stale).unwrap();
        assert_eq!(
            std::fs::metadata(&stale).unwrap().len(),
            0,
            "残片必须被清空"
        );
        let fresh = tmp.0.join("10.mp3.part");
        AudioCache::prepare_part(&fresh).unwrap();
        assert!(
            fresh.exists(),
            "不存在时必须建出来(否则下载在 open 那步就失败)"
        );
    }

    /// D03 判据: `fetch`(下完再播/Windows 走这条)失败后同样不留 `.part`。
    #[tokio::test]
    async fn failed_fetch_deletes_part() {
        let tmp = TempDir::new("fetch-fail");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let url = "http://127.0.0.1:9/a.mp3";
        assert!(cache.fetch(13, url, None).await.is_err());
        assert!(
            !tmp.0.join("13.part").exists(),
            "失败后残片必须删掉(以前会留下, 下次从残缺文件接着解码)"
        );
    }

    // ---------------- R4: `.part` 计入配额 ----------------

    /// 下载中的字节也是磁盘占用: 以前 `extension == "part"` 直接 continue, 配额形同虚设。
    #[test]
    fn enforce_limit_counts_partial_downloads() {
        let tmp = TempDir::new("quota-part");
        write_track(&tmp.0, "1.mp3", 100);
        write_track(&tmp.0, "2.mp3.part", 100);
        touch(&tmp.0, "1.mp3", 300);
        touch(&tmp.0, "2.mp3.part", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();

        // 只看已完成文件是 100 KiB(不超), 含 `.part` 才是 200 KiB
        let r = cache.enforce_limit(150 * 1024, None).unwrap();
        assert_eq!(r.removed, 1, "必须把下载中的占用算进去才会开始淘汰");
        assert!(!tmp.0.join("1.mp3").exists(), "最久未修改的先淘汰");
        assert_eq!(r.total_bytes, 100 * 1024);
    }

    /// 淘汰残片时连 sidecar 一起清: 否则目录里攒一堆孤儿 `.meta`(只有字节, 没人读)。
    #[test]
    fn evicting_part_drops_its_meta() {
        let tmp = TempDir::new("quota-part-meta");
        write_track(&tmp.0, "1.mp3", 100);
        write_track(&tmp.0, "2.mp3.part", 100);
        PartMeta {
            total: 100 * 1024,
            etag: Some("e".to_string()),
            md5: None,
            started_unix: 1,
        }
        .write(&tmp.0.join("2.mp3.part"))
        .unwrap();
        let cache = AudioCache::open(&tmp.0).unwrap();
        let r = cache.enforce_limit(50 * 1024, None).unwrap();
        assert_eq!(r.removed, 2, "完成文件与残片都要被淘汰");
        assert!(!tmp.0.join("2.mp3.part").exists());
        assert!(
            !PartMeta::path_for(&tmp.0.join("2.mp3.part")).exists(),
            "残片走了, 身份记录不能留下"
        );
    }

    /// 正在播放那一首的 `.part` 绝不能删: 删了就是当场没声音(keep_track_id 的验收口径).
    #[test]
    fn enforce_limit_never_evicts_playing_part() {
        let tmp = TempDir::new("quota-part-keep");
        write_track(&tmp.0, "5.mp3.part", 100);
        write_track(&tmp.0, "6.mp3", 100);
        touch(&tmp.0, "5.mp3.part", 500); // 5 最老, 但正在播
        touch(&tmp.0, "6.mp3", 100);
        let cache = AudioCache::open(&tmp.0).unwrap();

        let r = cache.enforce_limit(100 * 1024, Some(5)).unwrap();
        assert!(tmp.0.join("5.mp3.part").exists(), "正在播放的 .part 不能删");
        assert!(!tmp.0.join("6.mp3").exists());
        assert_eq!(r.removed, 1);
    }

    // ---------------- a10: Range 续传(本地假 CDN, 不联网) ----------------
    //
    // 服务端行为已实测(`docs/archive/plans-2026-11/c6-range-probe-20261129.md`): `bytes=N-` → 206 +
    // `Content-Range`, 越界 → 416, **HEAD 不报 `Accept-Ranges`(别拿 HEAD 判)**。
    // 这里用裸 `TcpListener` 手写 HTTP 把线上那几态在离线环境里重演一遍
    // (写法沿用 `plugins/transport_tests.rs` / `netease/tests/cloud.rs` 的假服务)。

    /// 假 CDN 的应答口径
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum RangeMode {
        /// 永远 200 + 全量 body(服务端/中间代理忽略 Range 的形态)
        Ignore,
        /// 对象存储的正常行为: 有 Range 就 206 + `Content-Range`, 起点越界就 416
        Honor,
    }

    /// 一次请求的请求行 + 头(键小写)
    #[derive(Debug, Clone)]
    struct ReqHead {
        request_line: String,
        headers: HashMap<String, String>,
    }

    impl ReqHead {
        fn header(&self, name: &str) -> Option<&str> {
            self.headers
                .get(&name.to_ascii_lowercase())
                .map(String::as_str)
        }

        /// `Range: bytes=N-` → N(没带/看不懂 ⇒ None)
        fn range_start(&self) -> Option<u64> {
            self.header("range")?
                .trim()
                .strip_prefix("bytes=")?
                .split_once('-')?
                .0
                .parse()
                .ok()
        }
    }

    struct CdnSpec {
        body: Vec<u8>,
        mode: RangeMode,
        etag: String,
        /// 响应里的 `x-nos-meta-origin-md5`(默认 = body 的 md5)
        md5: String,
        /// 声明给客户端的"文件总长"。None ⇒ body 长度; 更长 ⇒ 客户端必须判"不完整"
        declared_total: Option<u64>,
        /// 每次 write 的字节数(小 ⇒ 客户端拿到多块)
        chunk: usize,
        /// 每块之间歇 200µs: 取消用例靠它在下载中途插进来
        slow: bool,
    }

    impl CdnSpec {
        fn new(body: Vec<u8>, mode: RangeMode) -> Self {
            let md5 = md5_of(&body);
            Self {
                body,
                mode,
                etag: md5.clone(),
                md5,
                declared_total: None,
                chunk: 4 * 1024,
                slow: false,
            }
        }
    }

    struct FakeCdn {
        url: String,
        etag: String,
        md5: String,
        log: Arc<Mutex<Vec<ReqHead>>>,
        stop: Arc<AtomicBool>,
        handle: Option<std::thread::JoinHandle<()>>,
    }

    impl FakeCdn {
        fn requests(&self) -> Vec<ReqHead> {
            self.log.lock().unwrap().clone()
        }
    }

    impl Drop for FakeCdn {
        fn drop(&mut self) {
            self.stop.store(true, Ordering::Release);
            if let Some(handle) = self.handle.take() {
                let _ = handle.join();
            }
        }
    }

    fn spawn_cdn(spec: CdnSpec) -> FakeCdn {
        use std::io::Write as _;
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").expect("绑定本地端口");
        listener.set_nonblocking(true).expect("设非阻塞");
        let addr = listener.local_addr().expect("取本地端口");
        let log = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let etag = spec.etag.clone();
        let md5 = spec.md5.clone();
        let log_in_server = Arc::clone(&log);
        let stop_in_server = Arc::clone(&stop);
        let handle = std::thread::spawn(move || {
            while !stop_in_server.load(Ordering::Acquire) {
                let (mut stream, _) = match listener.accept() {
                    Ok(pair) => pair,
                    Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        std::thread::sleep(std::time::Duration::from_millis(2));
                        continue;
                    }
                    Err(_) => break,
                };
                stream.set_nonblocking(false).expect("设阻塞");
                stream
                    .set_read_timeout(Some(std::time::Duration::from_secs(5)))
                    .expect("设读超时");
                let head = read_request_head(&mut stream);
                let response = build_cdn_response(&spec, &head);
                for piece in response.chunks(spec.chunk.max(1)) {
                    if stream.write_all(piece).is_err() {
                        break; // 客户端可能已经取消并断开
                    }
                    if spec.slow {
                        std::thread::sleep(std::time::Duration::from_micros(200));
                    }
                }
                let _ = stream.flush();
                log_in_server.lock().unwrap().push(head);
            }
        });
        FakeCdn {
            url: format!("http://{addr}/a.mp3"),
            etag,
            md5,
            log,
            stop,
            handle: Some(handle),
        }
    }

    fn read_request_head(stream: &mut std::net::TcpStream) -> ReqHead {
        use std::io::Read as _;
        let mut raw = Vec::new();
        let mut buf = [0u8; 1024];
        while !raw.windows(4).any(|w| w == b"\r\n\r\n") {
            match stream.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => raw.extend_from_slice(&buf[..n]),
            }
        }
        let text = String::from_utf8_lossy(&raw).to_string();
        let mut lines = text.split("\r\n");
        let request_line = lines.next().unwrap_or_default().to_string();
        let headers = lines
            .filter_map(|line| line.split_once(':'))
            .map(|(k, v)| (k.trim().to_ascii_lowercase(), v.trim().to_string()))
            .collect();
        ReqHead {
            request_line,
            headers,
        }
    }

    fn build_cdn_response(spec: &CdnSpec, head: &ReqHead) -> Vec<u8> {
        let total = spec.declared_total.unwrap_or(spec.body.len() as u64);
        let asked = match spec.mode {
            RangeMode::Honor => head.range_start(),
            RangeMode::Ignore => None,
        };
        let start = asked.unwrap_or(0);
        if asked.is_some() && start >= spec.body.len() as u64 {
            // 越界(实测线上就是这个形状)
            return format!(
                "HTTP/1.1 416 Requested Range Not Satisfiable\r\nContent-Length: 0\r\n\
                 Content-Range: bytes */{total}\r\nETag: \"{}\"\r\nConnection: close\r\n\r\n",
                spec.etag
            )
            .into_bytes();
        }
        let slice = &spec.body[start as usize..];
        let partial = spec.declared_total.is_some() || asked.is_some();
        let mut head_text = if partial {
            format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nContent-Length: {}\r\n\
                 Content-Range: bytes {}-{}/{total}\r\nAccept-Ranges: bytes\r\n",
                slice.len(),
                start,
                start + slice.len() as u64 - 1
            )
        } else {
            format!(
                "HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: {}\r\n",
                slice.len()
            )
        };
        head_text.push_str(&format!("ETag: \"{}\"\r\n", spec.etag));
        if !spec.md5.is_empty() {
            head_text.push_str(&format!("x-nos-meta-origin-md5: {}\r\n", spec.md5));
        }
        head_text.push_str("Connection: close\r\n\r\n");
        let mut out = head_text.into_bytes();
        out.extend_from_slice(slice);
        out
    }

    /// 确定性伪随机音频字节(长度/内容都可复现, 便于"逐字节相同"断言)
    fn cdn_body(len: usize, salt: u8) -> Vec<u8> {
        (0..len)
            .map(|i| ((i as u64 * 31 + salt as u64 * 17 + (i as u64 >> 8)) % 251) as u8)
            .collect()
    }

    fn md5_of(bytes: &[u8]) -> String {
        use md5::Digest as _;
        let mut hasher = md5::Md5::new();
        hasher.update(bytes);
        format!("{:x}", hasher.finalize())
    }

    /// 先下到一个阈值就"切歌"(取消), 返回保留下来的残片长度。
    async fn cancel_midway(
        cache: &AudioCache,
        track_id: u64,
        url: &str,
        threshold: u64,
    ) -> (PathBuf, u64) {
        let fetch = cache
            .start_progressive(track_id, url, Some("exhigh"))
            .unwrap();
        let part = fetch.part_path.clone();
        let probe = part.clone();
        let cancelled = move || AudioCache::part_len(&probe) >= threshold;
        let err = cache
            .download_progressive_cancellable(url, fetch, &cancelled)
            .await
            .expect_err("取消必须报错");
        assert_eq!(err.kind, ncm_provider::ProviderErrorKind::Internal);
        let kept = AudioCache::part_len(&part);
        (part, kept)
    }

    /// a10 主判据: 取消保留残片, 下次起播带 `Range: bytes=N-` 续传, 拼出来的文件与
    /// 一次性下载**逐字节相同**(收尾的 md5 门顺带证明这一点)。
    #[tokio::test]
    async fn resume_after_cancel_sends_range_and_matches_full_download() {
        let body = cdn_body(512 * 1024, 1);
        let mut spec = CdnSpec::new(body.clone(), RangeMode::Honor);
        spec.slow = true;
        let cdn = spawn_cdn(spec);
        let tmp = TempDir::new("a10-resume");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let threshold = 128 * 1024;
        let (part, kept) = cancel_midway(&cache, 21, &cdn.url, threshold).await;
        assert!(
            (threshold..body.len() as u64).contains(&kept),
            "取消后残片必须原样保留(128KiB..总长), 实际 {kept}"
        );
        assert!(
            std::fs::metadata(PartMeta::path_for(&part)).is_ok(),
            "取消后要留下身份 sidecar, 否则下次没法判能不能续"
        );

        let second = cache
            .start_progressive(21, &cdn.url, Some("exhigh"))
            .unwrap();
        assert_eq!(second.part_path, part, "续传必须用同一个 .part");
        assert_eq!(
            AudioCache::part_len(&part),
            kept,
            "start_progressive 不能清空已有残片"
        );
        let final_path = cache.download_progressive(&cdn.url, second).await.unwrap();

        assert_eq!(
            std::fs::read(&final_path).unwrap(),
            body,
            "续传结果必须与一次性下载逐字节相同"
        );
        let log = cdn.requests();
        assert_eq!(log.len(), 2, "只有一次取消 + 一次续传");
        assert!(
            log[0].request_line.starts_with("GET /a.mp3"),
            "{}",
            log[0].request_line
        );
        assert!(
            log[0].range_start().is_none(),
            "第一次是全新下载, 不该带 Range"
        );
        assert_eq!(
            log[1].range_start(),
            Some(kept),
            "第二次必须从残片末尾接着下"
        );
        assert!(!part.exists(), "成功后 .part 改名成正式缓存");
        assert!(
            std::fs::metadata(PartMeta::path_for(&part)).is_err(),
            "成功收尾后 sidecar 要清掉"
        );
    }

    /// 服务端忽略 Range 回 200 ⇒ 必须截断重写(append 会得到 N+总长 的坏文件)。
    #[tokio::test]
    async fn server_ignoring_range_restarts_from_zero() {
        let body = cdn_body(256 * 1024, 2);
        let mut source_spec = CdnSpec::new(body.clone(), RangeMode::Honor);
        source_spec.slow = true;
        let source = spawn_cdn(source_spec);
        let tmp = TempDir::new("a10-ignore-range");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let (_, kept) = cancel_midway(&cache, 22, &source.url, 128 * 1024).await;
        assert!(kept > 0);

        // 换一个"不认 Range"的 node 续传(缓存键只看 track+level, 换端口仍命中同一个 .part)
        let stubborn = spawn_cdn(CdnSpec::new(body.clone(), RangeMode::Ignore));
        let fetch = cache
            .start_progressive(22, &stubborn.url, Some("exhigh"))
            .unwrap();
        let final_path = cache
            .download_progressive(&stubborn.url, fetch)
            .await
            .unwrap();

        let got = std::fs::read(&final_path).unwrap();
        assert_eq!(
            got.len(),
            body.len(),
            "200 必须截断重写, 不能把全量 body 追在残片后面变成 2 倍长"
        );
        assert_eq!(got, body);
        let log = stubborn.requests();
        assert_eq!(
            log[0].range_start(),
            Some(kept),
            "客户端会先试续传(它没法知道对面不认 Range, HEAD 也看不出来)"
        );
        assert_eq!(
            log.len(),
            1,
            "200 的 body 从 0 开始, 截断后直接用掉即可, 不该再丢残片重试一次"
        );
    }

    /// 416(残片比服务端文件还长; 取消恰好落在最后一块写完、rename 之前)⇒ 清空残片重下。
    #[tokio::test]
    async fn out_of_range_416_clears_part_then_redownloads() {
        let body = cdn_body(128 * 1024, 3);
        let cdn = spawn_cdn(CdnSpec::new(body.clone(), RangeMode::Honor));
        let tmp = TempDir::new("a10-416");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let part = cache
            .path_for_level(23, &cdn.url, Some("exhigh"))
            .with_extension("part");
        std::fs::write(&part, vec![0xAA; 200 * 1024]).unwrap();
        PartMeta {
            total: body.len() as u64,
            etag: Some(cdn.etag.clone()),
            md5: Some(cdn.md5.clone()),
            started_unix: 1,
        }
        .write(&part)
        .unwrap();

        let fetch = cache
            .start_progressive(23, &cdn.url, Some("exhigh"))
            .unwrap();
        assert_eq!(fetch.part_path, part, "有残片时必须保留");
        assert_eq!(
            AudioCache::part_len(&part),
            200 * 1024,
            "start_progressive 不得清空已有残片"
        );
        let final_path = cache.download_progressive(&cdn.url, fetch).await.unwrap();

        assert_eq!(std::fs::read(&final_path).unwrap(), body);
        let log = cdn.requests();
        assert_eq!(log.len(), 2, "416 之后必须重试一次");
        assert_eq!(log[0].range_start(), Some(200 * 1024));
        assert!(
            log[1].range_start().is_none(),
            "清空残片后的重试不得再带 Range(否则又是 416)"
        );
    }

    /// 直链换了文件(md5/ETag 变、长度相同)⇒ 残片被丢、完整重下, 不能新旧拼接。
    #[tokio::test]
    async fn changed_identity_discards_part_and_redownloads() {
        let body_a = cdn_body(256 * 1024, 4);
        // 同长度的另一份文件: 只有身份(md5/ETag)能发现, 总长相同骗不过去
        let mut body_b = body_a.clone();
        for byte in &mut body_b[..64 * 1024] {
            *byte ^= 0xFF;
        }
        assert_eq!(body_a.len(), body_b.len());

        let mut spec_a = CdnSpec::new(body_a.clone(), RangeMode::Honor);
        spec_a.slow = true;
        let old_node = spawn_cdn(spec_a);
        let tmp = TempDir::new("a10-identity");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let (_, kept) = cancel_midway(&cache, 24, &old_node.url, 128 * 1024).await;
        assert!(kept > 0);

        // 新 node 不下发 `x-nos-meta-origin-md5`(只有 ETag): 收尾的 md5 门这次帮不上忙,
        // 能发现"换文件了"的只有续传前的身份比对
        let mut spec_b = CdnSpec::new(body_b.clone(), RangeMode::Honor);
        spec_b.md5 = String::new();
        let new_node = spawn_cdn(spec_b);
        let fetch = cache
            .start_progressive(24, &new_node.url, Some("exhigh"))
            .unwrap();
        let final_path = cache
            .download_progressive(&new_node.url, fetch)
            .await
            .unwrap();

        assert_eq!(
            std::fs::read(&final_path).unwrap(),
            body_b,
            "换文件后必须是完整的新文件, 不能拿旧残片头部拼新直链尾部"
        );
        let log = new_node.requests();
        assert_eq!(
            log.len(),
            2,
            "身份不符 ⇒ 丢残片 + 重发一个不带 Range 的请求"
        );
        assert_eq!(log[0].range_start(), Some(kept));
        assert!(log[1].range_start().is_none());
    }

    /// 没有身份记录的裸残片(旧版本留下的)一律丢: 不知道它对应哪份文件就不能拼。
    #[tokio::test]
    async fn part_without_sidecar_is_redownloaded_from_zero() {
        let body = cdn_body(128 * 1024, 5);
        let cdn = spawn_cdn(CdnSpec::new(body.clone(), RangeMode::Honor));
        let tmp = TempDir::new("a10-no-sidecar");
        let cache = AudioCache::open(&tmp.0).unwrap();
        let part = cache
            .path_for_level(25, &cdn.url, Some("exhigh"))
            .with_extension("part");
        std::fs::write(&part, vec![0x5A; 100 * 1024]).unwrap();

        let fetch = cache
            .start_progressive(25, &cdn.url, Some("exhigh"))
            .unwrap();
        let final_path = cache.download_progressive(&cdn.url, fetch).await.unwrap();

        assert_eq!(std::fs::read(&final_path).unwrap(), body);
        assert!(
            cdn.requests()[0].range_start().is_none(),
            "无身份残片必须丢掉从 0 下, 不许续传"
        );
    }

    /// 总长不符不冒充满分: 直链声明 192KiB 却只给 128KiB ⇒ 判不完整, 残片删掉。
    #[tokio::test]
    async fn short_body_against_declared_total_is_rejected() {
        let body = cdn_body(128 * 1024, 6);
        let mut spec = CdnSpec::new(body.clone(), RangeMode::Honor);
        spec.declared_total = Some(body.len() as u64 + 64 * 1024);
        let cdn = spawn_cdn(spec);
        let tmp = TempDir::new("a10-short");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let fetch = cache
            .start_progressive(26, &cdn.url, Some("exhigh"))
            .unwrap();
        let part = fetch.part_path.clone();
        let err = cache
            .download_progressive(&cdn.url, fetch)
            .await
            .expect_err("总长不符必须失败");
        assert!(
            err.detail.contains("不完整"),
            "错误要说清是总长不符: {}",
            err.detail
        );
        assert!(!part.exists(), "总长不符的残片不能留着冒充缓存");
    }

    /// md5 不符(长度相同)⇒ 判坏文件、不落盘 —— 这是"残片与新直链拼错"的最后一道网。
    #[tokio::test]
    async fn md5_mismatch_is_rejected_not_cached() {
        let body = cdn_body(128 * 1024, 7);
        let mut spec = CdnSpec::new(body.clone(), RangeMode::Honor);
        // 同长度、内容不同的文件: 只有 md5 能发现
        spec.md5 = md5_of(&cdn_body(128 * 1024, 8));
        let cdn = spawn_cdn(spec);
        let tmp = TempDir::new("a10-md5");
        let cache = AudioCache::open(&tmp.0).unwrap();

        let fetch = cache
            .start_progressive(27, &cdn.url, Some("exhigh"))
            .unwrap();
        let part = fetch.part_path.clone();
        let err = cache
            .download_progressive(&cdn.url, fetch)
            .await
            .expect_err("md5 不符必须失败");
        assert!(err.detail.contains("md5"), "{}", err.detail);
        assert!(!part.exists(), "坏文件不能留在缓存目录里");
        assert!(cache
            .cached_with_level(27, &cdn.url, Some("exhigh"))
            .is_none());
    }

    /// sidecar 的读写与身份判定规则(纯函数, 不联网)。
    #[test]
    fn part_meta_roundtrip_and_identity_rules() {
        let tmp = TempDir::new("part-meta");
        let part = tmp.0.join("1.exhigh.mp3.part");
        std::fs::write(&part, vec![0u8; 10]).unwrap();
        let meta = PartMeta {
            total: 1234,
            etag: Some("abc".to_string()),
            md5: Some("abc".to_string()),
            started_unix: 42,
        };
        meta.write(&part).unwrap();
        assert_eq!(PartMeta::read(&part), Some(meta.clone()));
        assert!(meta.same_entity(&meta));

        // 总长变 ⇒ 换了文件
        assert!(!meta.same_entity(&PartMeta {
            total: 1235,
            ..meta.clone()
        }));
        // 只有 etag 也能判(两侧都有且相等)
        assert!(meta.same_entity(&PartMeta {
            md5: None,
            ..meta.clone()
        }));
        // 总长相同但指纹不同 ⇒ 换了文件(等长的不同文件足够把音频拼坏)
        assert!(!meta.same_entity(&PartMeta {
            etag: Some("def".to_string()),
            md5: Some("def".to_string()),
            ..meta.clone()
        }));
        // 只剩总长(两侧都没指纹)⇒ 不给续
        let bare = PartMeta {
            total: 1234,
            etag: None,
            md5: None,
            started_unix: 0,
        };
        assert!(!bare.same_entity(&bare));

        // 没有总长 / 版本不认识 ⇒ 当"没有身份"
        PartMeta {
            total: 0,
            ..meta.clone()
        }
        .write(&part)
        .unwrap();
        assert_eq!(PartMeta::read(&part), None);
        assert!(!meta.same_entity(&PartMeta {
            total: 0,
            ..meta.clone()
        }));
        std::fs::write(PartMeta::path_for(&part), "version=99\ntotal=1\n").unwrap();
        assert_eq!(PartMeta::read(&part), None);
        // sidecar 与 `.part` 同目录同前缀(淘汰/清理时能一起看到)
        assert_eq!(
            PartMeta::path_for(&part).file_name().unwrap(),
            "1.exhigh.mp3.part.meta"
        );

        // Content-Range 解析
        assert_eq!(
            parse_content_range("bytes 1000-1889218/1889219"),
            Some((1000, Some(1889219)))
        );
        assert_eq!(parse_content_range("bytes 0-9/*"), Some((0, None)));
        assert_eq!(parse_content_range("items 0-9/10"), None);
        assert_eq!(parse_content_range("bytes 0-9"), None);
    }
}
