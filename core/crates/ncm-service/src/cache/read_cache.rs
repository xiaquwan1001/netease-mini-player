//! 只读接口的进程内响应缓存: TTL + 容量上限(LRU) + 同 key 单飞(in-flight dedupe).
//!
//! ## 为什么需要
//!
//! 反复搜索同一个词时, 服务端会回 `[internal] code=405 操作频繁, 请稍后再试` ——
//! 这是网易云的风控限流, 不是接口坏了。放大器在 provider 层:
//! 一次 `search_all` 并发 6 个 `cloudsearch`(单曲/歌手/专辑/歌单/播客/用户),
//! 再加「最长匹配」兜底最多 3 次/类型; 用户连点几次搜索就是每秒十几个请求。
//!
//! 缓存放在 **provider 的统一出口**(各能力方法拿到 body 的那一层), 而不是 UI/FFI 层:
//! 只要请求走到 provider, 就一定过这道闸, 不用每个调用方自己记得缓存。
//!
//! ## 纪律(测试守着, 别放宽)
//!
//! **只缓存与账号无关的只读接口**, 白名单见 [`ENDPOINTS`] 的 `cacheable` 列。
//! 依赖登录态/凭据的结果(user_*、每日推荐、收藏、私信、喜欢状态、VIP 等)
//! 绝对不进缓存: 缓存 key 里没有 uid, 一旦缓存就可能在账号切换后把别人的数据
//! 端给当前用户。即便在白名单内, 会话变化时也会整体清空(`ReadCache::clear`),
//! 因为少数匿名接口的 body 里仍带账号相关字段(如歌单的 `subscribed`、
//! 搜索结果的 `privileges`)。
//!
//! ## 语义
//!
//! - TTL 默认 [`DEFAULT_TTL`](300s): 搜索/详情这类数据变化慢, 5 分钟内复用足够;
//!   内容更稳定的端点(歌词 / 艺人·专辑·MV·播客详情)在 [`ENDPOINTS`] 里各自声明更长的 TTL。
//! - 容量 [`DEFAULT_CAPACITY`](400 条) + **字节上限** [`DEFAULT_MAX_BYTES`](24MB),
//!   满了按最近最少使用淘汰; 单条超过 [`DEFAULT_MAX_ENTRY_BYTES`](4MB) 的不入池。
//! - body 以 `Arc<Value>` 存放与返回: 命中只 `Arc::clone`, 不深拷贝(审计 R1)。
//! - 只缓存**成功**的结果; 错误(尤其是 405/风控)不缓存, 免得把瞬时故障钉住。
//! - 同 key 并发: 只有一个请求真打上游, 其余等它出结果后直接命中缓存
//!   (靠每 key 一把 `tokio::sync::Mutex`; 不引入额外依赖)。
//! - 同 key 并发时 leader **失败**也共享: 等待者拿到同一份错误直接返回, 不会逐个变 leader
//!   串行重打上游(那是 405 的最坏情形, 2026-11-28 Rust 审计 R6)。
//! - **白名单外**的只读端点也做单飞, 但**只合并并发在飞请求、绝不存结果**
//!   ([`ReadCache::get_or_load`] 的非白名单分支): 那些接口(body 带按账号算的
//!   `privileges`, 如 `song_detail`)一旦落池就会在切号后串号, 而「两个入口同时进页」
//!   打的双份请求是可以安全合并的 —— leader 把结论交给**同一代**等待者, 收尾即丢
//!   (2026-11-29 a9 方案 A)。所以: 并发两次 = 1 次上游, 串行两次 = 2 次上游。
//! - 写后失效: 用户自己能改的歌单类数据, 写操作**成功后**调 [`ReadCache::invalidate`]
//!   摘掉对应端点, 不等 TTL 过期(2026-11-28 缓存审计 C1)。

use std::collections::HashMap;
use std::future::Future;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use serde_json::Value;

use ncm_provider::{ProviderError, ProviderResult};

/// 默认 TTL: 300s。
///
/// **未**在 [`ENDPOINTS`] 里声明 `ttl` 的端点一律用它 —— 新增端点不用先想 TTL。
pub const DEFAULT_TTL: Duration = Duration::from_secs(300);
/// 歌词类端点的 TTL: 6h。
///
/// 歌词内容几乎不变, 却原来和热搜榜共用 300s: 跨进程重启后回听老歌、或同一进程里
/// 隔 5 分钟回听, 都要重新打 1–3 个上游请求(2026-11-28 缓存审计 C8)。
pub const LYRIC_TTL: Duration = Duration::from_secs(6 * 60 * 60);
/// 准静态详情类端点(艺人/专辑/MV/播客)的 TTL: 1h。
///
/// 这些是公开只读数据, 只有简介/曲目数这类字段会变; 榜单/新歌/分类仍然走 300s。
pub const DETAIL_TTL: Duration = Duration::from_secs(60 * 60);

/// 端点登记表的**表头**: 一个端点在这里只出现一次, 三件事一起定。
///
/// 名字进缓存 key([`cache_key`]); `cacheable` = 是否允许结果落池(白名单);
/// `ttl` = TTL 覆盖(`None` ⇒ 用 [`DEFAULT_TTL`])。三列以前是三张必须手工同步的
/// 表(32 个 `endpoint::*` 常量 → [`CACHEABLE_ENDPOINTS`] 31 条 → [`ENDPOINT_TTLS`] 6 条),
/// 新增端点要改 2–4 处、漏一处就静默走默认(2026-12-09 后端审计 D-B4)。
/// 现在唯一真相是 [`ENDPOINTS`], 另外两列只是它的**派生视图**:
/// [`cacheable_endpoints`] / [`endpoint_ttls`] / [`is_cacheable`] / [`ttl_for`]。
pub struct Endpoint {
    /// 接口名(进缓存 key, 与 `endpoint::*` 常量同源)
    name: &'static str,
    /// 是否允许结果落池(**白名单成员**; 理由见 [`ENDPOINTS`] 下方的大段注释)
    cacheable: bool,
    /// TTL 覆盖(`None` ⇒ [`DEFAULT_TTL`])。只按**端点**分档, 不看参数:
    /// 同一个端点的所有 key 共用一个 TTL, 与旧实现一致。写后失效
    /// ([`ReadCache::invalidate`]) 仍然优先于 TTL —— 用户自己刚改过的资源不靠过期时间兜。
    ttl: Option<Duration>,
}

impl Endpoint {
    const fn new(name: &'static str, cacheable: bool, ttl: Option<Duration>) -> Self {
        Self {
            name,
            cacheable,
            ttl,
        }
    }
}

/// 全部端点的登记表 —— **本文件唯一需要改的表**。
///
/// 成员与取值逐字来自三张旧表(端点集合 / 白名单 / TTL 覆盖), 一行一个端点:
/// 每行 `Endpoint::new(名字, 是否可缓存, TTL 覆盖)`。顺序不影响语义(查表按名字),
/// 这里保持"先搜索族、再详情族、再扩容族"的阅读顺序。
pub const ENDPOINTS: &[Endpoint] = &[
    // ---- 搜索族(匿名可用, 405 限流的直接来源) ----
    Endpoint::new(endpoint::CLOUDSEARCH, true, None),
    Endpoint::new(endpoint::SEARCH_SUGGEST, true, None),
    Endpoint::new(endpoint::SEARCH_MULTIMATCH, true, None),
    Endpoint::new(endpoint::SEARCH_HOT, true, None),
    Endpoint::new(endpoint::SEARCH_HOT_DETAIL, true, None),
    // ---- 歌单/专辑 ----
    Endpoint::new(endpoint::PLAYLIST_DETAIL, true, None),
    Endpoint::new(endpoint::PLAYLIST_TRACK_ALL, true, None),
    Endpoint::new(endpoint::ALBUM_DETAIL, true, Some(DETAIL_TTL)),
    // ---- 歌词(内容几乎不变, 6h) ----
    Endpoint::new(endpoint::LYRIC, true, Some(LYRIC_TTL)),
    Endpoint::new(endpoint::LYRIC_NEW, true, Some(LYRIC_TTL)),
    // ---- 曲目详情: **不在白名单**(见该常量的注释), 只借用单飞 ----
    Endpoint::new(endpoint::SONG_DETAIL, false, None),
    // ---- R5(2026-11-28): 公开只读端点扩容 ----
    Endpoint::new(endpoint::ARTIST_SONGS, true, None),
    Endpoint::new(endpoint::ARTIST_ALBUMS, true, None),
    Endpoint::new(endpoint::ARTIST_MVS, true, None),
    Endpoint::new(endpoint::ARTIST_DETAIL, true, Some(DETAIL_TTL)),
    Endpoint::new(endpoint::ARTIST_TOP_SONG, true, None),
    Endpoint::new(endpoint::HOT_ARTISTS, true, None),
    Endpoint::new(endpoint::SIMILAR_ARTISTS, true, None),
    Endpoint::new(endpoint::MV_DETAIL, true, Some(DETAIL_TTL)),
    Endpoint::new(endpoint::RADIO_DETAIL, true, Some(DETAIL_TTL)),
    Endpoint::new(endpoint::RADIO_PROGRAMS, true, None),
    Endpoint::new(endpoint::RADIO_PROGRAM_DETAIL, true, None),
    Endpoint::new(endpoint::RADIO_HOT, true, None),
    Endpoint::new(endpoint::CHARTS, true, None),
    Endpoint::new(endpoint::TOPLIST_CATALOG, true, None),
    Endpoint::new(endpoint::NEW_SONGS, true, None),
    Endpoint::new(endpoint::NEW_ALBUMS, true, None),
    Endpoint::new(endpoint::NEWEST_ALBUMS, true, None),
    Endpoint::new(endpoint::TOP_ALBUMS, true, None),
    Endpoint::new(endpoint::PLAYLIST_CATEGORIES, true, None),
    Endpoint::new(endpoint::CATEGORY_PLAYLISTS, true, None),
    Endpoint::new(endpoint::HIGH_QUALITY_PLAYLISTS, true, None),
];

/// 允许进缓存的接口名(**派生视图**: [`ENDPOINTS`] 里 `cacheable` 的那些, 顺序同表)。
pub fn cacheable_endpoints() -> impl Iterator<Item = &'static str> {
    ENDPOINTS.iter().filter(|e| e.cacheable).map(|e| e.name)
}

/// 声明了 TTL 覆盖的端点(**派生视图**: [`ENDPOINTS`] 里 `ttl` 非 `None` 的那些)。
pub fn endpoint_ttls() -> impl Iterator<Item = (&'static str, Duration)> {
    ENDPOINTS
        .iter()
        .filter_map(|e| e.ttl.map(|ttl| (e.name, ttl)))
}

/// 该端点的 TTL 覆盖(没有覆盖 ⇒ `None`, 调用方回落到缓存实例的默认值)。
pub fn ttl_for(endpoint: &str) -> Option<Duration> {
    ENDPOINTS
        .iter()
        .find_map(|e| (e.name == endpoint).then_some(e.ttl).flatten())
}

/// 从缓存 key 里取端点名: key 的形态是 `接口名` 或 `接口名 \x1f k=v ...`。
fn endpoint_of_key(key: &str) -> &str {
    key.split('\u{1f}').next().unwrap_or(key)
}
/// 默认容量: 400 条(key 数)。
///
/// 2026-11-28(缓存审计 S1): 一次搜索爆发会占 6–120 个 key(cloudsearch 六类 +
/// 最长匹配回退 + 热词/联想), 白名单扩容到 31 个端点后 200 条更容易被挤满, 从而把
/// 歌词/歌单详情这类**真正反复命中**的条目淘汰掉。真正的兜底仍是字节上限
/// ([`DEFAULT_MAX_BYTES`], 24MB): 条数只决定"能装几条小 body", 不会让常驻内存失控。
pub const DEFAULT_CAPACITY: usize = 400;
/// 默认**字节**上限: 24MB。
///
/// 只按条数限容在"body 大小差三个数量级"时失控: 搜索结果是几 KB, 而 1000 首歌单
/// (`playlist_track_all` / `liked` 的 `s=8` detail) 的 body 是 1–3MB, 400 条上界
/// 就是数百 MB(2026-11-28 Rust 审计 R1)。
pub const DEFAULT_MAX_BYTES: usize = 24 << 20;
/// 单条上限: 4MB。超过就不入缓存(宁可每次重取, 也不让一条大 body 把整池挤空)。
pub const DEFAULT_MAX_ENTRY_BYTES: usize = 4 << 20;

/// 接口名常量. 名字进缓存 key, 也必须在 [`ENDPOINTS`] 里登记(表里的名字取自这里)。
pub mod endpoint {
    /// 搜索通用入口(cloudsearch, type 区分单曲/歌手/专辑/歌单/播客/用户)
    pub const CLOUDSEARCH: &str = "cloudsearch";
    /// 联想建议(/api/search/suggest)
    pub const SEARCH_SUGGEST: &str = "search_suggest";
    /// 精确实体改写(/api/search/suggest/multimatch)
    pub const SEARCH_MULTIMATCH: &str = "search_multimatch";
    /// 搜索热词榜(type=1111)
    pub const SEARCH_HOT: &str = "search_hot";
    /// 热搜榜详情(/api/hotsearchlist/get)
    pub const SEARCH_HOT_DETAIL: &str = "search_hot_detail";
    /// 歌单详情(/api/v6/playlist/detail)
    pub const PLAYLIST_DETAIL: &str = "playlist_detail";
    /// 歌单全量曲目(/api/v6/playlist/track/all)
    pub const PLAYLIST_TRACK_ALL: &str = "playlist_track_all";
    /// 专辑详情(/api/v1/album/:id)
    pub const ALBUM_DETAIL: &str = "album_detail";
    /// LRC 歌词(/api/song/lyric)
    pub const LYRIC: &str = "lyric";
    /// 逐字歌词(/api/song/lyric/v1, yrc)
    pub const LYRIC_NEW: &str = "lyric_new";
    /// 曲目详情(/api/v3/song/detail).
    ///
    /// **不在白名单**里: body 带按账号算的 `privileges`, key 里没有 uid, 一缓存就会在切号后
    /// 串号。但它仍要经过 [`super::ReadCache::get_or_load`], 为的是拿到"只合并并发、不存结果"
    /// 的单飞(a9 方案 A: 两个入口同时进「我喜欢的音乐」时曲目详情只打一次上游)。
    pub const SONG_DETAIL: &str = "song_detail";
    // ---- R5(2026-11-28): 公开只读端点扩容 ----
    /// 歌手全部歌曲分页(artist_songs)
    pub const ARTIST_SONGS: &str = "artist_songs";
    /// 歌手专辑分页(artist_album)
    pub const ARTIST_ALBUMS: &str = "artist_albums";
    /// 歌手 MV 分页(artist_mv)
    pub const ARTIST_MVS: &str = "artist_mvs";
    /// 歌手头部资料(artist/head/detail)
    pub const ARTIST_DETAIL: &str = "artist_detail";
    /// 歌手热门歌曲(artist/top/song)
    pub const ARTIST_TOP_SONG: &str = "artist_top_song";
    /// 热门歌手榜(top/artists)
    pub const HOT_ARTISTS: &str = "hot_artists";
    /// 相似歌手(simi_artist)
    pub const SIMILAR_ARTISTS: &str = "similar_artists";
    /// MV 详情(mv/detail)
    pub const MV_DETAIL: &str = "mv_detail";
    /// 播客/电台详情(dj/detail)
    pub const RADIO_DETAIL: &str = "radio_detail";
    /// 播客节目列表(dj/program)
    pub const RADIO_PROGRAMS: &str = "radio_programs";
    /// 单个节目详情(dj/program/detail)
    pub const RADIO_PROGRAM_DETAIL: &str = "radio_program_detail";
    /// 热门播客/电台(dj/hot)
    pub const RADIO_HOT: &str = "radio_hot";
    /// 榜单目录 v1(toplist/detail)
    pub const CHARTS: &str = "charts";
    /// 榜单目录 v2(toplist/detail/v2)
    pub const TOPLIST_CATALOG: &str = "toplist_catalog";
    /// 新歌速递(personalized/newsong)
    pub const NEW_SONGS: &str = "new_songs";
    /// 新碟上架(album/new)
    pub const NEW_ALBUMS: &str = "new_albums";
    /// 最新专辑(album/newest)
    pub const NEWEST_ALBUMS: &str = "newest_albums";
    /// 新碟上架按地区(top/album)
    pub const TOP_ALBUMS: &str = "top_albums";
    /// 歌单分类(playlist/catlist)
    pub const PLAYLIST_CATEGORIES: &str = "playlist_categories";
    /// 分类歌单(playlist/list)
    pub const CATEGORY_PLAYLISTS: &str = "category_playlists";
    /// 精品歌单(playlist/highquality/list)
    pub const HIGH_QUALITY_PLAYLISTS: &str = "high_quality_playlists";
}

/// 允许进缓存的接口白名单 —— **本文件唯一的放行表**。
///
/// 逐个理由:
/// - cloudsearch / search_suggest / search_multimatch / search_hot / search_hot_detail:
///   搜索族匿名可用, 是 405 限流的直接来源, 参数只有关键词/分页/类型。
/// - playlist_detail: 公开歌单数据(封面/曲目/播放量), 匿名可取; 用户点开歌单再返回
///   反复触发, 缓存收益大。body 里的 `subscribed` 属账号侧字段, 由会话变更清空兜住。
/// - playlist_track_all: 歌单曲目列表(点开歌单/回到列表/「我喜欢的音乐」
///   都会重取)。曲目本身的增删走用户主动操作, 写成功后由 [`ReadCache::invalidate`]
///   立刻摘掉(不等 TTL), 所以不会出现"刚删掉的歌还在"。
/// - album_detail: 同 playlist_detail, 专辑详情是纯公开数据。
/// - lyric / lyric_new: 歌词内容几乎不变, 播放页/滚动/切歌会反复取。
/// - **R5 扩容(艺人/播客/MV/榜单/新歌/分类, 2026-11-28)**: artist_songs / artist_albums /
///   artist_mvs / artist_detail / artist_top_song / hot_artists / similar_artists /
///   mv_detail / radio_detail / radio_programs / radio_program_detail / radio_hot /
///   charts / toplist_catalog / new_songs / new_albums / newest_albums / top_albums /
///   playlist_categories / category_playlists / high_quality_playlists —— 全是公开只读数据
///   (艺人进页 3–4 个请求、回退重进就再打一轮, 是 405 的次要来源)。参数只有 id/分页/地区,
///   5 分钟 TTL 内榜单/新歌的变化用户无感; 会话变更仍整体清空。
///   注意 `similar_songs`: body 带按账号算的 `privileges`, 与 song_detail 同罪, **不进**。
///
/// **刻意不缓存**(需要账号上下文或变化太快, 缓存会串号或给过期结论):
/// user_playlist / user_detail / user_account / user_subcount / user_follows /
/// daily_recommend / personal_fm / recommend_resource / playlist_subscribe /
/// song_like_state / song_detail(body 带按账号算的 privileges) / comment* /
/// msg_* / vip* / digital_album* / default_search(登录后是「猜你想搜」个性化结果) /
/// signin* / event*。
pub fn is_cacheable(endpoint: &str) -> bool {
    ENDPOINTS.iter().any(|e| e.name == endpoint && e.cacheable)
}

/// key 是否属于该接口。
///
/// `cache_key` 的形态是 `接口名` 或 `接口名 \x1f k=v ...`: **必须**带分隔符比对, 否则
/// `lyric` 作废会把 `lyric_new` 的条目一起清掉; 反过来"无参数端点"(如 `search_hot`)
/// 的 key 就是裸接口名, 也得算命中 —— 两种形态都要覆盖。
fn key_belongs_to(key: &str, endpoint: &str) -> bool {
    key.strip_prefix(endpoint)
        .is_some_and(|rest| rest.is_empty() || rest.starts_with('\u{1f}'))
}

/// 规范化缓存 key: `接口名 \x1f k=v \x1f k=v ...`, 参数按键名排序,
/// 这样同一个请求换个拼参数顺序也能命中(同 key 单飞才不会漏)。
pub fn cache_key(endpoint: &str, params: &[(&str, String)]) -> String {
    let mut items: Vec<(&str, &str)> = params
        .iter()
        .map(|(k, v)| (*k, v.as_str()))
        .filter(|(_, v)| !v.is_empty())
        .collect();
    items.sort_unstable();
    let mut out = String::with_capacity(endpoint.len() + 24 * (items.len() + 1));
    out.push_str(endpoint);
    for (k, v) in items {
        out.push('\u{1f}');
        out.push_str(k);
        out.push('=');
        out.push_str(v);
    }
    out
}

/// body 的字节估算: 递归数标量 + 键名 + 容器开销。
///
/// 不序列化(那本身就要一次全量拷贝): 只要量级正确就能让字节淘汰生效。
fn approx_json_bytes(value: &Value) -> usize {
    match value {
        Value::Null | Value::Bool(_) => 8,
        Value::Number(n) => n.to_string().len().max(8),
        Value::String(s) => s.len() + 16,
        Value::Array(items) => 16 + items.iter().map(approx_json_bytes).sum::<usize>(),
        Value::Object(map) => {
            16 + map
                .iter()
                .map(|(k, v)| k.len() + 8 + approx_json_bytes(v))
                .sum::<usize>()
        }
    }
}

struct Entry {
    /// 命中时只是 `Arc::clone`(旧实现是 `Value::clone` —— 每次命中都深拷贝整个
    /// body, 1000 首歌单命中一次就是一次 MB 级 alloc, 2026-11-28 Rust 审计 R1)
    value: Arc<Value>,
    /// 该条占多少字节(`Arc::strong_count` 不参与, 按 body 序列化后的近似值算)
    bytes: usize,
    stored: Instant,
    used: u64,
}

struct Inner {
    entries: HashMap<String, Entry>,
    /// 当前所有条目的字节总和(淘汰按它判)
    bytes: usize,
    /// 同 key 单飞: 正在加载的 key -> 这一代"在飞"状态(串行锁 + 失败结果)。
    inflight: HashMap<String, Arc<Inflight>>,
    /// 非白名单只读端点的单飞登记, **与缓存完全独立**(这一张表只活到这次请求收尾)。
    ///
    /// 为什么另起一张而不是复用 `inflight`: 白名单的等待者靠"leader 写回缓存"取结果,
    /// 非白名单不写缓存, 等待者就得直接从这一代里拿 body —— 两种"结论在哪"不一样,
    /// 混在一张表里会让白名单的分支必须多判一次。
    passthrough: HashMap<String, Arc<Passthrough>>,
}

/// 同一个 key 的一代"在飞"状态: leader 持串行锁打上游, 其余在锁上排队。
///
/// `failure` 是审计 R6 的修正点: 旧实现 leader 失败只放锁, 等待者挨个拿到锁、锁内重查
/// 缓存仍是未命中, 于是**各自变 leader 再打一次上游** —— N 个并发同 key 撞上 405
/// 就是串行 N 次请求, 正好把风控喂饱。现在 leader 把同一份错误写进这一代, 等待者读到
/// 就直接返回同一错误; 要重试的是**下一轮**调用(条目在 leader 收尾时摘掉, 新调用重新开局)。
struct Inflight {
    /// 串行锁: leader 持锁加载, 等待者在 `lock()` 上排队。
    lock: tokio::sync::Mutex<()>,
    /// 这一代 leader 的失败结果(等待者共享); 成功时为 `None`(结果已在缓存里)。
    failure: Mutex<Option<ProviderError>>,
}

/// 非白名单端点的一代"在飞"状态: leader 在锁内打上游, 等待者排队后拿**同一份结论**。
///
/// 纪律与 [`Inflight`] 同名不同物:
/// - leader **失败**同样共享, 等待者不再各自重打上游(风控纪律);
/// - 结论只活在这一代里(没有缓存可落), leader 收尾即丢 ⇒ 串行调用必然重打上游;
/// - 建立者被取消(等待者列表还在)时条目被摘掉, 等待者醒来看到"还没有结论"就自己变 leader ——
///   与白名单分支同一套收尾语义。
struct Passthrough {
    /// 串行锁: leader 持锁加载, 等待者在 `lock()` 上排队。
    lock: tokio::sync::Mutex<()>,
    /// 这一代的结论(成功或失败); `None` = leader 还在执行, 或已被取消。
    outcome: Mutex<Option<ProviderResult<Arc<Value>>>>,
}

impl Passthrough {
    fn new() -> Self {
        Self {
            lock: tokio::sync::Mutex::new(()),
            outcome: Mutex::new(None),
        }
    }

    fn outcome(&self) -> Option<ProviderResult<Arc<Value>>> {
        self.outcome
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn record(&self, outcome: &ProviderResult<Arc<Value>>) {
        *self.outcome.lock().unwrap_or_else(|e| e.into_inner()) = Some(outcome.clone());
    }
}

impl Inflight {
    fn new() -> Self {
        Self {
            lock: tokio::sync::Mutex::new(()),
            failure: Mutex::new(None),
        }
    }

    fn failure(&self) -> Option<ProviderError> {
        self.failure
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn record_failure(&self, err: &ProviderError) {
        *self.failure.lock().unwrap_or_else(|e| e.into_inner()) = Some(err.clone());
    }
}

/// 进程内只读响应缓存(TTL + LRU + 单飞)。线程安全, 用 `&self` 即可。
pub struct ReadCache {
    ttl: Duration,
    capacity: usize,
    max_bytes: usize,
    max_entry_bytes: usize,
    clock: AtomicU64,
    inner: Mutex<Inner>,
}

impl Default for ReadCache {
    fn default() -> Self {
        Self::new(DEFAULT_TTL, DEFAULT_CAPACITY)
    }
}

impl ReadCache {
    pub fn new(ttl: Duration, capacity: usize) -> Self {
        Self::with_byte_budget(ttl, capacity, DEFAULT_MAX_BYTES, DEFAULT_MAX_ENTRY_BYTES)
    }

    /// 带上字节预算的构造(测试用得到小额度)。
    pub fn with_byte_budget(
        ttl: Duration,
        capacity: usize,
        max_bytes: usize,
        max_entry_bytes: usize,
    ) -> Self {
        Self {
            ttl,
            capacity: capacity.max(1),
            max_bytes: max_bytes.max(1),
            max_entry_bytes: max_entry_bytes.max(1),
            clock: AtomicU64::new(0),
            inner: Mutex::new(Inner {
                entries: HashMap::new(),
                bytes: 0,
                inflight: HashMap::new(),
                passthrough: HashMap::new(),
            }),
        }
    }

    /// 该缓存的**默认** TTL(端点若在 [`ENDPOINTS`] 里声明了 `ttl` 就用它自己的, 见
    /// [`Self::ttl_of`])。
    pub fn ttl(&self) -> Duration {
        self.ttl
    }

    /// 该 key 实际生效的 TTL: 端点声明优先, 否则用实例默认值。
    pub fn ttl_of(&self, key: &str) -> Duration {
        ttl_for(endpoint_of_key(key)).unwrap_or(self.ttl)
    }

    pub fn capacity(&self) -> usize {
        self.capacity
    }

    /// 当前累计字节(近似: 各条目 body 的估算大小之和)。
    pub fn bytes(&self) -> usize {
        self.lock().bytes
    }

    /// 当前缓存条数(含已过期但尚未淘汰的条目)。
    pub fn len(&self) -> usize {
        self.lock().entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// 清空全部缓存。会话变化(登录/登出/切账号)时必须调用。
    ///
    /// 在飞条目一起清: 排队的等待者可能属于旧账号的那一代, 不能让它们的响应写进新会话。
    /// 非白名单的单飞登记同样清: 之后进来的请求要按新会话重新开一局(已经在排队的
    /// 那一代等待者拿到的仍是切号前发出的那一份, 与白名单分支的在飞请求同一窗口)。
    pub fn clear(&self) {
        let mut inner = self.lock();
        inner.entries.clear();
        inner.bytes = 0;
        inner.inflight.clear();
        inner.passthrough.clear();
    }

    /// 作废某个接口的**全部**条目, 返回摘掉的条数。
    ///
    /// 用途(缓存审计 C1): 用户自己刚做完的写操作(加/删歌单曲、改名、改简介、收藏歌单、
    /// 红心)成功后清掉该资源的只读缓存 —— 否则 TTL 内再进页面还是写之前的 body, 与 UI 的
    /// 乐观更新打架。**只在写成功后调**: 失败也作废等于把缓存当错误放大器。
    ///
    /// 在飞条目不动: 请求已经发出去了, 它的收尾会把"写之前"的 body 写回缓存; 这种条目
    /// 由 TTL 兜住, 强行取消会牵连在排队的等待者(见 `Inflight` 的纪律)。
    pub fn invalidate(&self, endpoint: &str) -> usize {
        let mut inner = self.lock();
        let before = inner.entries.len();
        let mut freed = 0usize;
        inner.entries.retain(|key, entry| {
            let matched = key_belongs_to(key, endpoint);
            if matched {
                freed += entry.bytes;
            }
            !matched
        });
        inner.bytes = inner.bytes.saturating_sub(freed);
        before - inner.entries.len()
    }

    /// 作废该接口下**指定参数**的那一条, 返回是否真的摘掉了。
    ///
    /// 与 [`Self::invalidate`] 同一手法, 只是范围收到单个 key; 用于"只改了一个资源"
    /// 的写操作。
    pub fn invalidate_key(&self, endpoint: &str, params: &[(&str, String)]) -> bool {
        let key = cache_key(endpoint, params);
        let mut inner = self.lock();
        match inner.entries.remove(&key) {
            Some(entry) => {
                inner.bytes = inner.bytes.saturating_sub(entry.bytes);
                true
            }
            None => false,
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn next_tick(&self) -> u64 {
        self.clock.fetch_add(1, Ordering::Relaxed)
    }

    /// 取缓存(命中会刷新 LRU 时间戳)。命中只 `Arc::clone`, **不深拷贝 body**。
    pub fn get(&self, key: &str) -> Option<Arc<Value>> {
        self.get_at(key, Instant::now())
    }

    fn get_at(&self, key: &str, now: Instant) -> Option<Arc<Value>> {
        let tick = self.next_tick();
        let mut inner = self.lock();
        let expired = {
            let entry = inner.entries.get(key)?;
            now.saturating_duration_since(entry.stored) >= self.ttl_of(key)
        };
        if expired {
            if let Some(entry) = inner.entries.remove(key) {
                inner.bytes = inner.bytes.saturating_sub(entry.bytes);
            }
            return None;
        }
        let entry = inner.entries.get_mut(key)?;
        entry.used = tick;
        Some(Arc::clone(&entry.value))
    }

    /// 写入缓存(满了先按 LRU 淘汰)。
    pub fn store(&self, key: &str, value: Arc<Value>) {
        self.store_at(key, value, Instant::now());
    }

    fn store_at(&self, key: &str, value: Arc<Value>, now: Instant) {
        let bytes = approx_json_bytes(&value);
        // 单条就超预算: 不入缓存(否则一条大 body 会把整池挤空)
        if bytes > self.max_entry_bytes {
            return;
        }
        let tick = self.next_tick();
        let mut inner = self.lock();
        if let Some(old) = inner.entries.remove(key) {
            inner.bytes = inner.bytes.saturating_sub(old.bytes);
        }
        // 条数与字节都可能有压力: 一直淘汰到"再加进去也不超"
        while !inner.entries.is_empty()
            && (inner.entries.len() >= self.capacity || inner.bytes + bytes > self.max_bytes)
        {
            let Some(victim) = inner
                .entries
                .iter()
                .min_by_key(|(_, entry)| entry.used)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            if let Some(entry) = inner.entries.remove(&victim) {
                inner.bytes = inner.bytes.saturating_sub(entry.bytes);
            }
        }
        inner.bytes += bytes;
        inner.entries.insert(
            key.to_string(),
            Entry {
                value,
                bytes,
                stored: now,
                used: tick,
            },
        );
    }

    /// 取(或新建)该 key 的 in-flight 状态。第二个返回值 = **本次是否由我建立**。
    ///
    /// 为什么需要这个 bool: 登记条目的摘除是靠守卫 `Drop` 做的, 而"等待者被取消"
    /// (Dart 侧 future 丢弃 / 组件 dispose)也会走到 `Drop` —— 只做 `Arc::ptr_eq` 的旧实现
    /// 会让一个 follower 把 **leader 仍在执行** 的条目摘掉, 后来的调用者于是新建一把锁
    /// 并**并发再打一次上游**(单飞失效, 正好放大风控; 2026-11-28 锁审计 #2)。
    /// 现在只有**建立者**的守卫会摘表。
    fn inflight_lock(&self, key: &str) -> (Arc<Inflight>, bool) {
        let mut inner = self.lock();
        if let Some(inflight) = inner.inflight.get(key) {
            return (inflight.clone(), false);
        }
        let inflight = Arc::new(Inflight::new());
        inner.inflight.insert(key.to_string(), inflight.clone());
        (inflight, true)
    }

    fn release_inflight(&self, key: &str, inflight: &Arc<Inflight>) {
        let mut inner = self.lock();
        if inner
            .inflight
            .get(key)
            .is_some_and(|current| Arc::ptr_eq(current, inflight))
        {
            inner.inflight.remove(key);
        }
    }

    /// 缓存命中就直接回; 未命中原样调 `load` 打上游, 成功的结果写回缓存。
    ///
    /// `endpoint` 不在白名单时**不入池、也不读池**(那些接口要么依赖登录态, 要么有副作用),
    /// 但**仍做单飞**: 同一 key 同时在飞的请求只打一次上游, leader 的结论(成功或失败)
    /// 直接交给这一代等待者, 出结果即丢 —— 所以"并发两次 = 1 次上游"而"串行两次 = 2 次"。
    /// 写操作仍然**不要**走这里(它会串行化并发写, 且本文件的缓存语义与写无关)。
    pub async fn get_or_load<F, Fut>(
        &self,
        endpoint: &str,
        key: &str,
        load: F,
    ) -> ProviderResult<Arc<Value>>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = ProviderResult<Value>>,
    {
        if !is_cacheable(endpoint) {
            // 不入缓存的接口: 照样要回 `Arc`(调用点只读 body), 只是不进池;
            // 但仍合并"同时在飞"的同 key 请求(a9 方案 A: 不存结果 ⇒ 不涉账号语义)
            return self.coalesce_passthrough(key, load).await;
        }
        if let Some(hit) = self.get(key) {
            return Ok(hit);
        }
        // 同 key 单飞: 拿到这把锁的才是 leader, 其余在这里排队;
        // leader 写回缓存后它们醒来直接命中(所以锁内要再查一次)。
        let (inflight, created) = self.inflight_lock(key);
        // 登记条目的摘除靠 Drop: leader 在 `load().await` 处被取消(Dart 侧 future 丢弃 /
        // 组件 dispose)时也会走到这里 —— 以前是语句式的 `release_inflight`, 取消路径直接跳过,
        // `inflight` 里留下永久条目且该 key 的单飞语义失效。
        //
        // 但**只有建立者**能摘: 等待者被取消时摘掉会让 leader 的单飞失效(锁审计 #2)。
        let _inflight = created.then(|| InflightGuard {
            cache: self,
            key,
            inflight: inflight.clone(),
        });
        let guard = inflight.lock.lock().await;
        if let Some(hit) = self.get(key) {
            return Ok(hit);
        }
        // 同一代 leader 已经失败: 等待者拿**同一份错误**直接返回, 不再自己变 leader(R6)
        if let Some(err) = inflight.failure() {
            return Err(err);
        }
        let result = load().await;
        // 失败必须在**放锁之前**写回: 否则刚醒来的等待者会看到一个"还没有结论"的条目,
        // 又各自去打一次上游(R6)。
        if let Err(err) = &result {
            inflight.record_failure(err);
        }
        // 先放锁(_inflight 随函数结束才 drop), 后来者不会拿到一把已无人等的锁去排队
        drop(guard);
        match result {
            Ok(value) => {
                // 池里与返回值共用一个 `Arc`: 一次请求只搬一份 body(旧实现先 clone 存、
                // 再 clone 返回, 命中时又一次 clone —— 三次 MB 级复制, 审计 R1)
                let value = Arc::new(value);
                self.store(key, Arc::clone(&value));
                Ok(value)
            }
            Err(err) => Err(err),
        }
    }
}

impl ReadCache {
    /// 非白名单端点的单飞: 只把**这一代在飞**的请求合成一次上游, 不写任何缓存。
    async fn coalesce_passthrough<F, Fut>(&self, key: &str, load: F) -> ProviderResult<Arc<Value>>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = ProviderResult<Value>>,
    {
        let (flight, created) = self.passthrough_lock(key);
        // 只有建立者摘表: 等待者被取消时摘掉会让 leader 的单飞失效(锁审计 #2 同款)
        let _flight = created.then(|| PassthroughGuard {
            cache: self,
            key,
            flight: flight.clone(),
        });
        let guard = flight.lock.lock().await;
        // 同一代 leader 已有结论: 直接拿它(成功也一样, 这里没有缓存可以重新命中)
        if let Some(outcome) = flight.outcome() {
            return outcome;
        }
        let result = load().await.map(Arc::new);
        // 结论必须在**放锁之前**写回: 否则刚醒来的等待者看到"还没有结论",
        // 又各自去打一次上游(R6 的最坏情形)
        flight.record(&result);
        drop(guard);
        result
    }

    /// 取(或新建)该 key 的非白名单在飞状态。第二个返回值 = **本次是否由我建立**。
    fn passthrough_lock(&self, key: &str) -> (Arc<Passthrough>, bool) {
        let mut inner = self.lock();
        if let Some(flight) = inner.passthrough.get(key) {
            return (flight.clone(), false);
        }
        let flight = Arc::new(Passthrough::new());
        inner.passthrough.insert(key.to_string(), flight.clone());
        (flight, true)
    }

    fn release_passthrough(&self, key: &str, flight: &Arc<Passthrough>) {
        let mut inner = self.lock();
        if inner
            .passthrough
            .get(key)
            .is_some_and(|current| Arc::ptr_eq(current, flight))
        {
            inner.passthrough.remove(key);
        }
    }
}

/// 非白名单单飞的 RAII 守卫: 只有建立者会摘 [`ReadCache`] 里的登记。
struct PassthroughGuard<'a> {
    cache: &'a ReadCache,
    key: &'a str,
    flight: Arc<Passthrough>,
}

impl Drop for PassthroughGuard<'_> {
    fn drop(&mut self) {
        self.cache.release_passthrough(self.key, &self.flight);
    }
}

/// 在飞登记条目的 RAII 守卫: 无论 leader 正常结束、报错还是被取消, 都摘掉 `inflight` 条目。
///
/// 对应 `ncm-plugin` 的 `CoalesceLeader`: 那个还多了"把等待者唤醒成可重试", 而本缓存
/// 的等待者只是排队拿同一把锁, 拿到锁后先看这一代的失败结果(R6), 还没有结论再自己变 leader。
struct InflightGuard<'a> {
    cache: &'a ReadCache,
    key: &'a str,
    inflight: Arc<Inflight>,
}

impl Drop for InflightGuard<'_> {
    fn drop(&mut self) {
        self.cache.release_inflight(self.key, &self.inflight);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ncm_provider::{ProviderError, ProviderErrorKind};
    use std::sync::atomic::AtomicUsize;

    /// 可计数的假 fetcher: 返回 `{"payload": ..., "n": <第几次调用>}`。
    #[derive(Default)]
    struct Fetcher {
        calls: AtomicUsize,
    }

    impl Fetcher {
        fn calls(&self) -> usize {
            self.calls.load(Ordering::SeqCst)
        }

        async fn load(&self, payload: &str) -> ProviderResult<Value> {
            let n = self.calls.fetch_add(1, Ordering::SeqCst) + 1;
            Ok(serde_json::json!({ "payload": payload, "n": n }))
        }
    }

    #[test]
    fn whitelist_covers_search_family_and_excludes_account_data() {
        for ep in [
            endpoint::CLOUDSEARCH,
            endpoint::SEARCH_SUGGEST,
            endpoint::SEARCH_MULTIMATCH,
            endpoint::SEARCH_HOT,
            endpoint::SEARCH_HOT_DETAIL,
            endpoint::PLAYLIST_DETAIL,
            endpoint::PLAYLIST_TRACK_ALL,
            endpoint::ALBUM_DETAIL,
            endpoint::LYRIC,
            endpoint::LYRIC_NEW,
            endpoint::ARTIST_SONGS,
            endpoint::ARTIST_ALBUMS,
            endpoint::ARTIST_MVS,
            endpoint::ARTIST_DETAIL,
            endpoint::ARTIST_TOP_SONG,
            endpoint::HOT_ARTISTS,
            endpoint::SIMILAR_ARTISTS,
            endpoint::MV_DETAIL,
            endpoint::RADIO_DETAIL,
            endpoint::RADIO_PROGRAMS,
            endpoint::RADIO_PROGRAM_DETAIL,
            endpoint::RADIO_HOT,
            endpoint::CHARTS,
            endpoint::TOPLIST_CATALOG,
            endpoint::NEW_SONGS,
            endpoint::NEW_ALBUMS,
            endpoint::NEWEST_ALBUMS,
            endpoint::TOP_ALBUMS,
            endpoint::PLAYLIST_CATEGORIES,
            endpoint::CATEGORY_PLAYLISTS,
            endpoint::HIGH_QUALITY_PLAYLISTS,
        ] {
            assert!(is_cacheable(ep), "{ep} 应在白名单里");
        }
        // 纪律: 依赖登录态/凭据的结果一律不缓存
        for ep in [
            "user_playlist",
            "user_detail",
            "user_account",
            "user_subcount",
            "daily_recommend",
            "personal_fm",
            "recommend_resource",
            "playlist_subscribe",
            "song_like_state",
            "song_detail",
            // R5 排除项: body 带按账号算的 privileges, 与 song_detail 同罪
            "similar_songs",
            // 直链类: 带过期时间/按账号档位, 缓存会播到 403
            "song_url",
            "mv_url",
            "song_cloud_download",
            "comment_music",
            "msg_private",
            "vip_info",
            "default_search",
            "signin_progress",
        ] {
            assert!(!is_cacheable(ep), "{ep} 绝不能进缓存");
        }
    }

    #[test]
    fn cache_key_is_canonical() {
        let a = cache_key(
            endpoint::CLOUDSEARCH,
            &[("keywords", "郑成河".into()), ("type", "1".into())],
        );
        let b = cache_key(
            endpoint::CLOUDSEARCH,
            &[("type", "1".into()), ("keywords", "郑成河".into())],
        );
        assert_eq!(a, b, "参数顺序不应影响 key");
        let c = cache_key(endpoint::SEARCH_SUGGEST, &[("keywords", "郑成河".into())]);
        assert_ne!(a, c, "不同接口不能撞 key");
    }

    #[tokio::test]
    async fn hit_and_miss() {
        let cache = ReadCache::default();
        let fetcher = Fetcher::default();
        let key = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "郑成河".into())]);

        let first = cache
            .get_or_load(endpoint::CLOUDSEARCH, &key, || fetcher.load("a"))
            .await
            .expect("load 应成功");
        assert_eq!(fetcher.calls(), 1, "首次未命中要打上游");
        assert_eq!(first["n"], 1);

        let second = cache
            .get_or_load(endpoint::CLOUDSEARCH, &key, || fetcher.load("a"))
            .await
            .expect("命中应成功");
        assert_eq!(fetcher.calls(), 1, "第二次必须命中缓存, 不打上游");
        assert_eq!(second, first);
        assert_eq!(cache.len(), 1);
    }

    #[test]
    fn ttl_expiry() {
        let cache = ReadCache::new(Duration::from_secs(300), 8);
        let now = Instant::now();
        cache.store_at("k", Arc::new(serde_json::json!({ "v": 1 })), now);
        assert!(cache.get_at("k", now + Duration::from_secs(299)).is_some());
        assert!(
            cache.get_at("k", now + Duration::from_secs(300)).is_none(),
            "满 TTL 必须过期"
        );
        assert_eq!(cache.len(), 0, "过期条目取用时顺手清掉");
    }

    /// C8(2026-11-28 缓存审计): TTL 分档 —— 歌词/详情的条目在 300s 之后仍命中,
    /// 热搜类端点仍然 300s 过期, 未声明的端点行为不变(用实例默认值)。
    #[test]
    fn ttl_is_per_endpoint() {
        let cache = ReadCache::default();
        let now = Instant::now();
        let lyric = cache_key(endpoint::LYRIC, &[("id", "1".into())]);
        let lyric_new = cache_key(endpoint::LYRIC_NEW, &[("id", "1".into())]);
        let album = cache_key(endpoint::ALBUM_DETAIL, &[("id", "1".into())]);
        let hot = cache_key(endpoint::SEARCH_HOT, &[]);
        for key in [&lyric, &lyric_new, &album, &hot] {
            cache.store_at(key, Arc::new(serde_json::json!({ "v": 1 })), now);
        }

        // 300s(= 旧全局 TTL)之后: 歌词/详情类必须还在, 热搜必须已过期
        let after_default = now + DEFAULT_TTL + Duration::from_secs(1);
        assert!(
            cache.get_at(&lyric, after_default).is_some(),
            "歌词 300s 后还得命中(修复前这里恒为 None)"
        );
        assert!(cache.get_at(&lyric_new, after_default).is_some());
        assert!(cache.get_at(&album, after_default).is_some());
        assert!(
            cache.get_at(&hot, after_default).is_none(),
            "热搜榜仍按默认 300s 过期"
        );

        // 各自的 TTL 满了以后仍然过期(不是永不过期)
        assert!(
            cache
                .get_at(&album, now + DETAIL_TTL + Duration::from_secs(1))
                .is_none(),
            "1h 之后专辑详情要过期"
        );
        assert!(
            cache
                .get_at(&lyric, now + LYRIC_TTL + Duration::from_secs(1))
                .is_none(),
            "6h 之后歌词要过期"
        );
    }

    /// 声明 TTL 的端点必须是可缓存端点: 否则那条声明是死代码(永远走不到)。
    #[test]
    fn endpoint_ttls_only_declare_cacheable_endpoints() {
        for e in ENDPOINTS {
            if e.ttl.is_some() {
                assert!(e.cacheable, "{} 不在白名单, TTL 声明无效", e.name);
            }
        }
        for (name, _) in endpoint_ttls() {
            assert!(is_cacheable(name), "{name} 不在白名单, TTL 声明无效");
        }
        assert_eq!(ttl_for(endpoint::LYRIC), Some(LYRIC_TTL));
        assert_eq!(ttl_for(endpoint::SEARCH_HOT), None, "未声明 ⇒ 用默认 TTL");
        assert_eq!(ttl_for("no-such-endpoint"), None);
        // key 去参数后仍能认回端点(缓存 key 带 \x1f 参数时也一样)
        let cache = ReadCache::default();
        let key = cache_key(endpoint::LYRIC, &[("id", "7".into())]);
        assert_eq!(cache.ttl_of(&key), LYRIC_TTL);
        assert_eq!(cache.ttl_of(endpoint::CHARTS), DEFAULT_TTL);
    }

    /// 一张表说清三件事: 派生视图(白名单/TTL 覆盖)与表本身必须一致, 且没有重复端点。
    ///
    /// 数字是**契约**(D-B4 要求成员与 TTL 逐字不变): 32 个端点 / 31 条白名单 / 6 条 TTL 覆盖。
    /// 加端点时改表 + 改这里的数字, 不许只改一处。
    #[test]
    fn endpoint_table_is_the_single_truth() {
        assert_eq!(ENDPOINTS.len(), 32, "端点总数变了 ⇒ 记得同步断言");
        assert_eq!(cacheable_endpoints().count(), 31, "白名单成员数不得变化");
        assert_eq!(endpoint_ttls().count(), 6, "TTL 覆盖条数不得变化");
        // 没有重复端点名(重复会让 is_cacheable/ttl_for 的语义取决于表顺序)
        let mut names: Vec<&str> = ENDPOINTS.iter().map(|e| e.name).collect();
        let total = names.len();
        names.sort_unstable();
        names.dedup();
        assert_eq!(names.len(), total, "端点名不得在表里重复");
        // 两个派生视图与表逐条对得上
        for e in ENDPOINTS {
            assert_eq!(
                is_cacheable(e.name),
                e.cacheable,
                "{} 白名单列不一致",
                e.name
            );
            assert_eq!(ttl_for(e.name), e.ttl, "{} TTL 列不一致", e.name);
        }
        // 刻意不缓存的对照项: 曲目详情只借单飞, 不落池
        assert!(!is_cacheable(endpoint::SONG_DETAIL));
    }

    #[test]
    fn lru_eviction() {
        let cache = ReadCache::new(Duration::from_secs(300), 2);
        cache.store("a", Arc::new(serde_json::json!(1)));
        cache.store("b", Arc::new(serde_json::json!(2)));
        // 摸一下 a: a 变成最近使用, 淘汰时该走 b
        assert!(cache.get("a").is_some());
        cache.store("c", Arc::new(serde_json::json!(3)));
        assert_eq!(cache.len(), 2, "容量上限必须守住");
        assert!(cache.get("a").is_some(), "刚用过的 a 不该被淘汰");
        assert!(cache.get("b").is_none(), "最久未用的 b 应被淘汰");
        assert!(cache.get("c").is_some());
    }

    #[tokio::test]
    async fn concurrent_same_key_hits_upstream_once() {
        let cache = Arc::new(ReadCache::default());
        let fetcher = Arc::new(Fetcher::default());
        let key = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "郑成河".into())]);

        let mut handles = Vec::new();
        for _ in 0..8 {
            let cache = cache.clone();
            let fetcher = fetcher.clone();
            let key = key.clone();
            handles.push(tokio::spawn(async move {
                cache
                    .get_or_load(endpoint::CLOUDSEARCH, &key, || async {
                        // 让出执行权, 保证其它任务有机会排队
                        tokio::time::sleep(Duration::from_millis(10)).await;
                        fetcher.load("a").await
                    })
                    .await
            }));
        }
        for handle in handles {
            handle.await.expect("task 不应 panic").expect("结果应成功");
        }
        assert_eq!(fetcher.calls(), 1, "并发同 key 只允许打一次上游");
    }

    /// 审计 R6 判据: 同 key 并发**失败**时, 等待者共享 leader 的那份错误直接返回,
    /// 不逐个变 leader 串行重试.
    ///
    /// 修复前: leader 失败只放锁, 8 个等待者挨个拿到锁、锁内重查缓存仍空, 于是各自打一次
    /// 上游(calls == 8) —— 正是撞 405 时把风控喂饱的那种形状.
    #[tokio::test]
    async fn concurrent_same_key_failure_hits_upstream_once() {
        let cache = Arc::new(ReadCache::default());
        let calls = Arc::new(AtomicUsize::new(0));
        let key = cache_key(endpoint::SEARCH_HOT, &[]);

        let mut handles = Vec::new();
        for _ in 0..8 {
            let cache = cache.clone();
            let calls = calls.clone();
            let key = key.clone();
            handles.push(tokio::spawn(async move {
                cache
                    .get_or_load(endpoint::SEARCH_HOT, &key, || async {
                        calls.fetch_add(1, Ordering::SeqCst);
                        // 让出执行权, 保证其它 7 个任务都排在这一代里
                        tokio::time::sleep(Duration::from_millis(10)).await;
                        Err(ProviderError::risk_control("code=405 操作频繁"))
                    })
                    .await
            }));
        }
        for handle in handles {
            let err = handle
                .await
                .expect("task 不应 panic")
                .expect_err("上游失败必须上抛");
            assert_eq!(err.kind, ProviderErrorKind::RiskControl);
            assert_eq!(
                err.detail, "code=405 操作频繁",
                "等待者拿到的必须是 leader 那份错误"
            );
        }
        assert_eq!(
            calls.load(Ordering::SeqCst),
            1,
            "并发同 key 失败只允许打一次上游(修复前是 8 次)"
        );
        assert!(cache.is_empty(), "失败不进缓存");
        assert!(
            cache.lock().inflight.is_empty(),
            "失败收尾后不留 in-flight 条目"
        );

        // 失败只是"这一代"的结论, 不能把 key 钉死: 下一轮调用重新开一局, 正常打上游
        let ok = cache
            .get_or_load(endpoint::SEARCH_HOT, &key, || async {
                Ok(serde_json::json!({ "code": 200 }))
            })
            .await
            .expect("失败之后下一轮仍应正常打上游");
        assert_eq!(ok["code"], 200);
        assert_eq!(cache.len(), 1);
    }

    #[tokio::test]
    async fn different_keys_are_not_deduped() {
        let cache = ReadCache::default();
        let fetcher = Fetcher::default();
        let k1 = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "郑成河".into())]);
        let k2 = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "晴天".into())]);
        cache
            .get_or_load(endpoint::CLOUDSEARCH, &k1, || fetcher.load("a"))
            .await
            .unwrap();
        cache
            .get_or_load(endpoint::CLOUDSEARCH, &k2, || fetcher.load("b"))
            .await
            .unwrap();
        assert_eq!(fetcher.calls(), 2);
        assert_eq!(cache.len(), 2);
    }

    #[tokio::test]
    async fn non_whitelisted_endpoint_bypasses_cache() {
        let cache = ReadCache::default();
        let fetcher = Fetcher::default();
        let key = cache_key("user_playlist", &[("uid", "42".into())]);
        for _ in 0..2 {
            cache
                .get_or_load("user_playlist", &key, || fetcher.load("u"))
                .await
                .expect("应成功");
        }
        assert_eq!(fetcher.calls(), 2, "白名单外必须每次打上游");
        assert_eq!(cache.len(), 0, "白名单外不许写缓存");
    }

    #[tokio::test]
    async fn errors_are_not_cached() {
        let cache = ReadCache::default();
        let key = cache_key(endpoint::SEARCH_HOT, &[]);
        let bad = cache
            .get_or_load(endpoint::SEARCH_HOT, &key, || async {
                Err(ProviderError::risk_control("code=405 操作频繁"))
            })
            .await;
        assert!(bad.is_err());
        assert!(cache.is_empty(), "风控/错误结果不能缓存");
        let ok = cache
            .get_or_load(endpoint::SEARCH_HOT, &key, || async {
                Ok(serde_json::json!({ "code": 200 }))
            })
            .await;
        assert!(ok.is_ok(), "错误之后下一次仍应正常打上游");
        assert_eq!(cache.len(), 1);
    }

    /// 复现用户报的「反复搜索同一关键词 → 405」: 一次 `search_all` 并发 6 个
    /// cloudsearch(type 1/100/10/1000/1009/1002), 连搜 5 次。
    /// 缓存生效后上游总量必须是 6(每 type 一次), 而不是 6x5=30。
    #[tokio::test]
    async fn repeated_search_bundle_hits_upstream_once_per_type() {
        const TYPES: [u32; 6] = [1, 100, 10, 1000, 1009, 1002];
        let cache = Arc::new(ReadCache::default());
        let fetcher = Arc::new(Fetcher::default());

        for _round in 0..5 {
            let mut batch = Vec::new();
            for kind in TYPES {
                let cache = cache.clone();
                let fetcher = fetcher.clone();
                batch.push(tokio::spawn(async move {
                    let key = cache_key(
                        endpoint::CLOUDSEARCH,
                        &[
                            ("keywords", "郑成河".to_string()),
                            ("type", kind.to_string()),
                            ("limit", "30".to_string()),
                            ("offset", "0".to_string()),
                        ],
                    );
                    cache
                        .get_or_load(endpoint::CLOUDSEARCH, &key, || async {
                            tokio::time::sleep(Duration::from_millis(5)).await;
                            fetcher.load("kw").await
                        })
                        .await
                }));
            }
            for handle in batch {
                handle.await.expect("task 不应 panic").expect("结果应成功");
            }
        }

        assert_eq!(fetcher.calls(), 6, "5 轮搜索只允许 6 次上游请求");
        assert_eq!(cache.len(), 6);
    }

    #[test]
    fn clear_drops_everything() {
        let cache = ReadCache::default();
        cache.store("a", Arc::new(serde_json::json!(1)));
        cache.store("b", Arc::new(serde_json::json!(2)));
        cache.clear();
        assert!(cache.is_empty());
    }

    /// C1(2026-11-28 缓存审计): 写操作成功后的作废只能摘该接口的条目, 且同步减 `bytes`。
    ///
    /// 两个坑都有用例枷住:
    /// - 接口名是前缀关系(`lyric` / `lyric_new`)⇒ 必须按 `\x1f` 分隔符判归属;
    /// - 无参数端点的 key 是裸接口名(`search_hot`)⇒ 也要被 `invalidate` 命中。
    #[test]
    fn invalidate_drops_only_that_endpoint() {
        let cache = ReadCache::default();
        let track_all = cache_key(endpoint::PLAYLIST_TRACK_ALL, &[("id", "1".into())]);
        let detail = cache_key(endpoint::PLAYLIST_DETAIL, &[("id", "1".into())]);
        let detail_liked = cache_key(
            endpoint::PLAYLIST_DETAIL,
            &[("id", "1".into()), ("s", "8".into())],
        );
        let lyric = cache_key(endpoint::LYRIC, &[("id", "1".into())]);
        let lyric_new = cache_key(endpoint::LYRIC_NEW, &[("id", "1".into())]);
        let hot = cache_key(endpoint::SEARCH_HOT, &[]);
        for key in [&track_all, &detail, &detail_liked, &lyric, &lyric_new, &hot] {
            cache.store(
                key,
                Arc::new(serde_json::json!({"code": 200, "payload": key})),
            );
        }
        let bytes_before = cache.bytes();
        assert!(bytes_before > 0, "字节账要真的记");

        assert_eq!(
            cache.invalidate(endpoint::PLAYLIST_TRACK_ALL),
            1,
            "只摘该接口的那一条"
        );
        assert!(cache.get(&track_all).is_none());
        assert!(cache.get(&detail).is_some(), "其它接口必须原封不动");
        assert!(cache.bytes() < bytes_before, "作废必须同步减 bytes");

        // 红心/收藏只作废 `playlist_detail`: 普通详情与「我喜欢的音乐」的 `s=8` 那份一起走
        assert_eq!(cache.invalidate(endpoint::PLAYLIST_DETAIL), 2);
        assert!(cache.get(&detail).is_none());
        assert!(cache.get(&detail_liked).is_none());

        // 前缀关系不能被误伤: 摘 `lyric` 只掉 1 条, `lyric_new` 还在
        assert_eq!(cache.invalidate(endpoint::LYRIC), 1);
        assert!(cache.get(&lyric_new).is_some());

        // 无参数端点(裸接口名作 key)也要能作废
        assert_eq!(cache.invalidate(endpoint::SEARCH_HOT), 1);
        assert!(cache.get(&hot).is_none());

        // 单个 key 粒度: 只摘指定参数那一条
        cache.store(&detail, Arc::new(serde_json::json!({"code": 200})));
        assert!(
            cache.invalidate_key(endpoint::PLAYLIST_DETAIL, &[("id", "1".into())]),
            "key 对得上就该摘掉"
        );
        assert!(cache.get(&detail).is_none());
        assert!(
            !cache.invalidate_key(endpoint::PLAYLIST_DETAIL, &[("id", "1".into())]),
            "已经不在了就该返回 false"
        );

        // 全摘光后字节账必须归零(否则 bytes 只增不减, 字节预算及其淘汰跟着失灵)
        cache.invalidate(endpoint::LYRIC_NEW);
        assert!(cache.is_empty());
        assert_eq!(cache.bytes(), 0, "作废必须把 bytes 减干净");
    }

    /// R6 判据: leader 的 future 被取消(超时/drop)时, `inflight` 里的登记必须一起消失。
    /// 修复前是语句式清理(`release_inflight` 在 `load().await` 之后), 取消路径直接跳过。
    #[tokio::test]
    async fn cancelled_leader_releases_inflight_entry() {
        let cache = ReadCache::default();
        let key = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "郑成河".into())]);
        let fut = cache.get_or_load(endpoint::CLOUDSEARCH, &key, || async {
            // 永不返回: 只能靠外部取消结束
            std::future::pending::<()>().await;
            Ok(serde_json::json!({}))
        });
        let timed_out = tokio::time::timeout(Duration::from_millis(50), fut).await;
        assert!(timed_out.is_err(), "load 不该在 50ms 内返回");
        assert!(
            cache.lock().inflight.is_empty(),
            "leader 被取消后 in-flight 登记必须摘掉(否则这个 key 的单飞永久失效)"
        );

        // 取消之后同 key 仍能正常走完(没被写坏的条目卡住)
        let ok = cache
            .get_or_load(endpoint::CLOUDSEARCH, &key, || async {
                Ok(serde_json::json!({ "n": 1 }))
            })
            .await
            .expect("取消后该 key 仍应可用");
        assert_eq!(ok["n"], 1);
        assert!(cache.lock().inflight.is_empty(), "正常结束后同样不留条目");
    }

    #[tokio::test]
    async fn hit_shares_the_body_arc_instead_of_deep_copying() {
        // 1000 首歌单的 body 是 1–3MB: 每次命中深拷贝一次是白白的 MB 级 alloc(审计 R1)
        let cache = ReadCache::default();
        let fetcher = Fetcher::default();
        let key = cache_key(endpoint::PLAYLIST_TRACK_ALL, &[("id", "1".into())]);
        let first = cache
            .get_or_load(endpoint::PLAYLIST_TRACK_ALL, &key, || fetcher.load("big"))
            .await
            .expect("load 应成功");
        let second = cache
            .get_or_load(endpoint::PLAYLIST_TRACK_ALL, &key, || fetcher.load("big"))
            .await
            .expect("命中应成功");
        assert_eq!(fetcher.calls(), 1);
        assert!(
            Arc::ptr_eq(&first, &second),
            "命中必须复用同一个 Arc, 不能深拷贝 body"
        );
    }

    #[test]
    fn byte_budget_evicts_lru_and_skips_oversized_entry() {
        let cache = ReadCache::with_byte_budget(Duration::from_secs(300), 100, 200, 150);
        let small = || Arc::new(serde_json::json!({ "k": "0123456789abcdef" }));
        cache.store("a", small());
        cache.store("b", small());
        let used = cache.bytes();
        assert!(used > 0, "字节账要真的记");

        // 继续塞, 直到超预算: 淘汰最久未用的 a
        for i in 0..40 {
            cache.store(&format!("n{i}"), small());
        }
        assert!(
            cache.bytes() <= 200,
            "总字节必须守住预算, 实际 {}",
            cache.bytes()
        );
        assert!(cache.get("a").is_none() || cache.len() < 40);

        // 单条超上限(>150 字节)不入池
        let huge = Arc::new(serde_json::json!({ "k": "x".repeat(400) }));
        let before = cache.len();
        cache.store("huge", huge);
        assert_eq!(cache.len(), before, "超大单条不该进缓存");
        assert!(cache.get("huge").is_none());
    }

    /// 等待者(follower)被取消**不能**摘掉 leader 仍在用的 in-flight 条目 ——
    /// 摘了会让后来的调用者新建一把锁并发再打一次上游(锁审计 #2)。
    #[tokio::test]
    async fn cancelled_follower_keeps_the_leader_inflight_entry() {
        let cache = Arc::new(ReadCache::default());
        let fetcher = Arc::new(Fetcher::default());
        let key = cache_key(endpoint::CLOUDSEARCH, &[("keywords", "follower".into())]);

        // leader: load 永远挂着, 只有外部取消才结束
        let leader_cache = Arc::clone(&cache);
        let leader_key = key.clone();
        let leader = tokio::spawn(async move {
            leader_cache
                .get_or_load(endpoint::CLOUDSEARCH, &leader_key, || async {
                    std::future::pending::<()>().await;
                    Ok(serde_json::json!({}))
                })
                .await
        });
        // 等 leader 真的登记好(轮询, 不靠 sleep 猜时间)
        for _ in 0..200 {
            if !cache.lock().inflight.is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        assert_eq!(cache.lock().inflight.len(), 1, "leader 已登记");

        // follower 进来排队后立刻被取消(drop future)
        let follower_cache = Arc::clone(&cache);
        let follower_key = key.clone();
        let follower_fetcher = Arc::clone(&fetcher);
        let follower = tokio::spawn(async move {
            follower_cache
                .get_or_load(endpoint::CLOUDSEARCH, &follower_key, || async {
                    follower_fetcher.load("follower").await
                })
                .await
        });
        tokio::time::sleep(Duration::from_millis(50)).await;
        follower.abort();
        let _ = follower.await;

        assert_eq!(
            cache.lock().inflight.len(),
            1,
            "follower 被取消不能摘掉 leader 的条目(否则单飞失效)"
        );
        assert_eq!(fetcher.calls(), 0, "follower 取消前不该打上游");

        // leader 收尾后条目照样清干净
        leader.abort();
        let _ = leader.await;
        assert!(
            cache.lock().inflight.is_empty(),
            "创建者取消仍要摘表(不会留死条目)"
        );
    }

    /// a9(2026-11-29): 非白名单分支的单飞照抄白名单的取消纪律——follower 被取消
    /// **不能**摘掉 leader 仍在用的登记(摘了会让后来的调用者并发再打一次上游)。
    #[tokio::test]
    async fn cancelled_follower_keeps_the_passthrough_leader_entry() {
        let cache = Arc::new(ReadCache::default());
        let fetcher = Arc::new(Fetcher::default());
        // `song_detail` 恰是白名单外的那个端点(body 带按账号算的 privileges)
        let key = cache_key("song_detail", &[("ids", "1,2,3".into())]);

        let leader_cache = Arc::clone(&cache);
        let leader_key = key.clone();
        let leader = tokio::spawn(async move {
            leader_cache
                .get_or_load("song_detail", &leader_key, || async {
                    std::future::pending::<()>().await;
                    Ok(serde_json::json!({}))
                })
                .await
        });
        for _ in 0..200 {
            if !cache.lock().passthrough.is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        assert_eq!(cache.lock().passthrough.len(), 1, "leader 已登记");

        let follower_cache = Arc::clone(&cache);
        let follower_key = key.clone();
        let follower_fetcher = Arc::clone(&fetcher);
        let follower = tokio::spawn(async move {
            follower_cache
                .get_or_load("song_detail", &follower_key, || async {
                    follower_fetcher.load("follower").await
                })
                .await
        });
        tokio::time::sleep(Duration::from_millis(50)).await;
        follower.abort();
        let _ = follower.await;

        assert_eq!(
            cache.lock().passthrough.len(),
            1,
            "follower 被取消不能摘掉 leader 的登记(否则单飞失效)"
        );
        assert_eq!(fetcher.calls(), 0, "follower 取消前不该打上游");

        leader.abort();
        let _ = leader.await;
        assert!(
            cache.lock().passthrough.is_empty(),
            "建立者取消仍要摘表(不会留死条目)"
        );
    }

    /// a9: leader 被取消时等待者不能卡死/拿到空结论 —— 它看到"还没有结论"就自己变 leader,
    /// 该 key 下一轮照常打上游(与白名单分支同一套收尾语义)。
    #[tokio::test]
    async fn cancelled_passthrough_leader_leaves_key_usable() {
        let cache = ReadCache::default();
        let key = cache_key("song_detail", &[("ids", "4,5".into())]);
        let fut = cache.get_or_load("song_detail", &key, || async {
            std::future::pending::<()>().await;
            Ok(serde_json::json!({}))
        });
        let timed_out = tokio::time::timeout(Duration::from_millis(50), fut).await;
        assert!(timed_out.is_err(), "load 不该在 50ms 内返回");
        assert!(
            cache.lock().passthrough.is_empty(),
            "leader 被取消后登记必须摘掉(否则这个 key 的单飞永久失效)"
        );

        let fetcher = Fetcher::default();
        let ok = cache
            .get_or_load("song_detail", &key, || fetcher.load("after-cancel"))
            .await
            .expect("取消后该 key 仍应可用");
        assert_eq!(ok["payload"], "after-cancel");
        assert_eq!(fetcher.calls(), 1);
        assert!(cache.is_empty(), "非白名单入不了池(单飞不存结果)");
        assert!(
            cache.lock().passthrough.is_empty(),
            "正常结束后同样不留条目"
        );
    }

    /// S1(2026-11-28 缓存审计): 一次搜索爆发(<=120 个 key)不能把歌词挤出去。
    ///
    /// 这里直接盯住"容量 + LRU 顺序"这两件事: 先放一条歌词, 再灌 120 个搜索 key,
    /// 歌词必须还在(它是播放页/滚动会反复命中的那一条, 被挤掉 = 每句歌词都重打上游)。
    #[tokio::test]
    async fn search_burst_does_not_evict_lyric_entry() {
        let cache = ReadCache::default();
        let lyric_key = cache_key(endpoint::LYRIC, &[("id", "1".into())]);
        cache
            .get_or_load(endpoint::LYRIC, &lyric_key, || async {
                Ok(serde_json::json!({"code": 200, "lrc": {"lyric": "[00:00]hi"}}))
            })
            .await
            .unwrap();
        for i in 0..120 {
            let key = cache_key(endpoint::CLOUDSEARCH, &[("keywords", format!("k{i}"))]);
            cache
                .get_or_load(endpoint::CLOUDSEARCH, &key, || async {
                    Ok(serde_json::json!({"code": 200, "result": {}}))
                })
                .await
                .unwrap();
        }
        assert!(
            cache.get(&lyric_key).is_some(),
            "120 个搜索 key 之后歌词还在(容量 {DEFAULT_CAPACITY})"
        );
        assert_eq!(cache.len(), 121);
    }
}
