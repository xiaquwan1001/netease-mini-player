use std::future::Future;
use std::sync::{Arc, RwLock};

use ncm_api_rs::{ApiClient, CryptoType, NcmError, Query, RequestOption};
use ncm_domain::{
    Album, AlbumBrief, AlbumDetail, AlbumItem, Artist, ArtistAlbumPage, ArtistDetail, ArtistMv,
    ArtistMvPage, ArtistSongPage, ChartSummary, CloudPage, CloudSong, CloudUploadResult,
    CommentPage, CommentStats, DefaultSearch, DigitalAlbumDetail, DigitalAlbumPurchased,
    DigitalAlbumPurchasedEntry, DigitalAlbumSalesEntry, FeedEvent, FeedPage, FollowCount,
    ForwardItem, HotArtist, HotSearchDetailItem, HotSearchTerm, InboxItem, Lyric, MedalWall,
    MessageCounts, MvDetail, MvItem, MvUrl, PhoneLoginOutcome, PhoneLoginResult, PlayRankEntry,
    Playlist, PlaylistCategory, PlaylistDetail, PodcastProgram, PodcastRadio, PrivateMessage,
    PrivateSession, ProfileDetail, PurchasedSongEntry, QrLoginCheck, QrLoginKey, QrLoginOutcome,
    QrLoginState, RadioCategory, RadioExploreHome, RadioPick, RadioRankedDj, RadioRankedProgram,
    RadioRankedRadio, RadioSubscriber, RadioSubscriberPage, RadioToplist, RecentContact,
    SearchAlbum, SearchArtist, SearchBundle, SearchExact, SearchPage, SearchPlaylistItem,
    SearchPodcast, Session, SigninDay, SigninStatus, SmsCodeSent, Song, SongLikeState,
    SongPurchasedPage, StreamUrl, StyleTag, SuggestItem, ToplistCatalogGroup, ToplistCatalogItem,
    TrackId, UserItem, UserLevel, UserMedal, VipGrowth, VipMembership, VipOverview, VipTask,
    WikiFact, WordLyric,
};
use ncm_provider::{
    AccountProvider, BoxFuture, Capability, Provider, ProviderError, ProviderErrorKind,
    ProviderResult, RankingPeriod, SearchQuery, SongUrlRequest,
};
use serde_json::Value;
pub(crate) const CAPABILITIES: &[Capability] = &[
    Capability::Search,
    Capability::SongUrl,
    Capability::SongLike,
    Capability::Lyric,
    Capability::Login,
    Capability::Profile,
    Capability::Playlist,
    Capability::DailyRecommend,
    Capability::PersonalFm,
    Capability::Album,
    Capability::Podcast,
    Capability::SearchSuggest,
    Capability::Recent,
    Capability::SearchHot,
    Capability::Feed,
    Capability::PlaylistDetail,
    Capability::Comment,
    Capability::Share,
    Capability::PodcastDetail,
    Capability::SearchAll,
    Capability::Artist,
    Capability::ProfileDetail,
    Capability::PlaylistEdit,
    Capability::ListeningRank,
    Capability::StyleRecommend,
    Capability::Chart,
    Capability::AlbumSub,
    Capability::Follow,
    Capability::NewRelease,
    Capability::Similar,
    Capability::Signin,
    Capability::Wiki,
    Capability::Message,
    Capability::Vip,
    Capability::DigitalAlbum,
    Capability::RadioExplore,
    Capability::Cloud,
];
/// 内置网易云直连 provider.
/// 协议与加解密全部委托给 vendor/ncm-api (api-enhanced 的 Rust 移植).
pub struct NeteaseProvider {
    inner: RwLock<Inner>,
    /// 只读接口的进程内响应缓存(TTL 300s / 200 条 LRU / 同 key 单飞).
    /// 白名单与纪律见 crate::cache::read_cache: 只放与账号无关的只读接口.
    cache: crate::cache::read_cache::ReadCache,
    /// 关注艺人 id 的进程内缓存(见 search::search_suggest).
    ///
    /// 输入联想要用「我关注的人」排序, 但联想是每按键一次请求, 不能每次都打
    /// artist_sublist(那也是风控敏感接口). 这里按 TTL 缓存一次列表, 登录/切号
    /// 时会随 update_session 一起清空.
    followed_artists: RwLock<Option<(std::time::Instant, Vec<u64>)>>,
    /// 联想单曲封面缓存(歌曲 id → 封面 URL).
    ///
    /// 建议接口的歌曲只回 album.picId(纯数字), 不回 picUrl, 所以 UI 上联想列表的
    /// 单曲只能显示占位图标(用户反馈「图片没有真正加载」). 这里按 id 缓存一次
    /// song_detail 里查到的专辑封面, 只补真正缺图的那几条.
    /// 联想补图用的「歌曲 id → 专辑封面」正向缓存.
    ///
    /// `Arc` 是为了让补图预热能 `tokio::spawn` 到后台(R4: 一次联想 = 恒定 1 次上游,
    /// 补图不再占用户的按键路径).
    suggest_covers: Arc<RwLock<std::collections::HashMap<u64, String>>>,
    /// 「我喜欢的音乐」曲目详情层的**账号键**缓存(查看 [`crate::cache::liked_cache`]).
    ///
    /// 为什么不进 `read_cache`: `song/detail` 的 body 带按账号算的 `privileges`,
    /// 而那份缓存的 key 里没有 uid. 这里的 key 带 uid, 切号/登出清全表,
    /// 红心成功作废该账号条目.
    liked_tracks: crate::cache::liked_cache::LikedTrackCache,
}

struct Inner {
    client: ApiClient,
    session: Session,
    /// 只记当前会话的特殊歌单 ID; 切号会整体替换 Inner, 旧请求只能填旧槽。
    liked_id: Arc<tokio::sync::OnceCell<u64>>,
    domain: Option<String>,
    ua: Option<String>,
}

impl Inner {
    fn new(session: Session, domain: Option<String>, ua: Option<String>) -> Self {
        let cookie = if session.cookie.is_empty() {
            None
        } else {
            Some(session.cookie.clone())
        };
        let mut client = ApiClient::new(cookie);
        if !session.device_id.is_empty() {
            client.set_device_id(session.device_id.clone());
        }
        Self {
            client,
            session,
            liked_id: Arc::default(),
            domain,
            ua,
        }
    }

    fn query(&self) -> Query {
        let mut q = Query::new();
        q.domain = self.domain.clone();
        q.ua = self.ua.clone();
        q
    }
}

impl NeteaseProvider {
    /// 默认通道. NCM_DOMAIN / NCM_UA 是给风控实验用的临时旋钮(M0 spike),
    /// 正式实现应改成配置项而不是环境变量.
    pub fn new(session: Session) -> Self {
        let domain = std::env::var("NCM_DOMAIN").ok().filter(|s| !s.is_empty());
        // UA 必须与身份 cookie 的 os 形态配套(安卓 App UA / PC 客户端 UA);
        // vendor 库对 eapi 的默认值是 iPhone UA, 与我们的 os 声明不一致, 必须显式覆盖.
        let ua = std::env::var("NCM_UA")
            .ok()
            .filter(|s| !s.is_empty())
            .or_else(|| Some(crate::identity::platform_profile().ua.to_string()));
        Self {
            inner: RwLock::new(Inner::new(session, domain, ua)),
            cache: crate::cache::read_cache::ReadCache::default(),
            followed_artists: RwLock::new(None),
            suggest_covers: Arc::new(RwLock::new(std::collections::HashMap::new())),
            liked_tracks: crate::cache::liked_cache::LikedTrackCache::default(),
        }
    }

    /// 测试专用: 固定接口域名(指向本地假 HTTP 服务), 不读 `NCM_DOMAIN` ——
    /// 环境变量是进程级的, 并行单测里会串到别的用例。
    #[cfg(test)]
    pub(crate) fn with_domain_for_test(session: Session, domain: String) -> Self {
        Self {
            inner: RwLock::new(Inner::new(session, Some(domain), None)),
            cache: crate::cache::read_cache::ReadCache::default(),
            followed_artists: RwLock::new(None),
            suggest_covers: Arc::new(RwLock::new(std::collections::HashMap::new())),
            liked_tracks: crate::cache::liked_cache::LikedTrackCache::default(),
        }
    }

    pub(crate) fn update_session(&self, session: Session) {
        let mut guard = self.inner.write().unwrap_or_else(|e| e.into_inner());
        let domain = guard.domain.clone();
        let ua = guard.ua.clone();
        *guard = Inner::new(session, domain, ua);
        drop(guard);
        // 会话变了(登录/登出/切账号)就整体清空只读缓存: 白名单里的接口虽然匿名可用,
        // 但 body 里仍可能带账号侧字段(歌单的 subscribed、搜索结果的 privileges),
        // key 里没有 uid, 不清就可能把上一个账号的数据端给新账号.
        self.cache.clear();
        // 关注列表是账号私有的, 必须一起清; 封面缓存与账号无关, 保留.
        *self
            .followed_artists
            .write()
            .unwrap_or_else(|e| e.into_inner()) = None;
        // 曲目层缓存按 uid 分键, 但 key 命中的前提是"这个 uid 就是当前会话":
        // 切号后同一个 uid 可能再次登回来(A→B→A), 留着就跨会话复用了; 一律清全表.
        self.liked_tracks.clear();
    }

    /// 只读接口的响应缓存(各能力模块统一走这里).
    pub(crate) fn read_cache(&self) -> &crate::cache::read_cache::ReadCache {
        &self.cache
    }

    /// 只读接口的统一出口: 一次 body 取回就顺手过白名单校验 + 同 key 单飞.
    ///
    /// 存在的意义是让「新增一个可缓存端点」变成一行接线而不是一段样板 ——
    /// `endpoint` 不在 [`crate::cache::read_cache::is_cacheable`] 里时它**不缓存结果**,
    /// 但仍会合并同时在飞的同 key 请求(单飞): 所以没资格缓存的接口也能安全地少打一次上游
    /// (典型 = `song_detail`, body 带按账号算的 `privileges`)。白名单是缓存归属的唯一闸门。
    ///
    /// 纪律: `load` 里必须只包含**只读**请求(不要包写操作: 单飞会串行化并发写),
    /// 且**成功才缓存**(`check_body` 要放在 `load` 内, 错误不外溢成缓存条目, 但会按单飞
    /// 纪律共享给同一代等待者)。
    pub(crate) async fn cached_body<F, Fut>(
        &self,
        endpoint: &str,
        params: &[(&str, String)],
        load: F,
    ) -> ProviderResult<Arc<Value>>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = ProviderResult<Value>>,
    {
        let key = crate::cache::read_cache::cache_key(endpoint, params);
        self.read_cache().get_or_load(endpoint, &key, load).await
    }

    /// 传 0 表示"用当前账号"
    pub(crate) async fn resolve_uid(&self, uid: u64) -> ProviderResult<u64> {
        if uid > 0 {
            return Ok(uid);
        }
        self.uid().await
    }

    /// 当前会话**已知**的 uid: 只读 `session.profile`, **不发请求**.
    ///
    /// 给曲目层缓存当 key 用(见 [`crate::cache::liked_cache`]): 未登录 / 资料还没同步
    /// (`account_sync_active` 之前)时是 `None`, 调用方据此**关掉缓存**直连上游 ——
    /// 不同账号的 `privileges` 不同, 拿不准 uid 时复用别人那份比不用缓存更糟.
    pub(crate) fn session_uid(&self) -> Option<u64> {
        let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
        guard
            .session
            .profile
            .as_ref()
            .map(|p| p.user_id)
            .filter(|uid| *uid > 0)
    }

    /// 当前账号 uid(登录后由 profile 落盘); 没有就先拉一次资料
    pub(crate) async fn uid(&self) -> ProviderResult<u64> {
        let cached = {
            let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
            guard.session.profile.as_ref().map(|p| p.user_id)
        };
        if let Some(uid) = cached {
            return Ok(uid);
        }
        Ok(AccountProvider::profile(self).await?.user_id)
    }

    /// 同步拿已缓存的当前账号 uid(不触发网络请求)
    pub(crate) fn uid_cached(&self) -> Option<u64> {
        let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
        guard.session.profile.as_ref().map(|p| p.user_id)
    }

    /// 需要登录的端点的统一入口: snapshot → 登录检查 → make_query.
    ///
    /// `what` 是**完整的 auth 文案**(逐处原样保留, 例如「关注需要登录」「未登录不能收藏」
    /// 「未登录」)—— 它直接出现在用户看到的错误里, 所以不要在这里拼凑, 也不要在
    /// 调用点另行改写。
    pub(crate) async fn authed_query(&self, what: &str) -> ProviderResult<(ApiClient, Query)> {
        let (client, domain, ua, cookie) = self.snapshot();
        if !cookie.contains("MUSIC_U=") {
            return Err(ProviderError::auth(what));
        }
        let q = make_query(&cookie, &domain, &ua);
        Ok((client, q))
    }

    /// await 之前先把要用的东西克隆出来: 避免 std RwLock guard 跨 await (破坏 Send)
    pub(crate) fn snapshot(&self) -> (ApiClient, Option<String>, Option<String>, String) {
        let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
        let mut q = guard.query();
        q.cookie = None;
        (
            guard.client.clone(),
            guard.domain.clone(),
            guard.ua.clone(),
            guard.session.cookie.clone(),
        )
    }
}

// 请求前置(查询构造/错误映射/响应校验)与 `social` 域共用, 故是 `pub(crate)` 而非
// R1 时期的 `pub(super)`: 评论/动态在 `crate::social`, 不再是本模块的后代.
pub(crate) fn make_query(cookie: &str, domain: &Option<String>, ua: &Option<String>) -> Query {
    let mut q = Query::new();
    if !cookie.is_empty() {
        q = q.cookie(cookie);
    }
    q.domain = domain.clone();
    q.ua = ua.clone();
    q
}

/// reqwest 会读 HTTPS_PROXY/ALL_PROXY 等环境变量。本机常见坑: 代理进程没起或换端口,
/// 报错却是笼统的 "error sending request for url (...)", 看起来像"接口挂了/设备风控"。
/// 这里附一句提示, 省掉一次误判。
pub(crate) fn proxy_hint() -> String {
    for key in [
        "HTTPS_PROXY",
        "https_proxy",
        "ALL_PROXY",
        "all_proxy",
        "HTTP_PROXY",
        "http_proxy",
    ] {
        if let Ok(v) = std::env::var(key) {
            if !v.trim().is_empty() {
                return format!(" (提示: 检测到 {key}={v}, 若代理未运行请 unset 后再试)");
            }
        }
    }
    String::new()
}

/// 把错误链一路串起来(`外层 <- 内层 <- 根因`).
/// reqwest 的 Display 只有一句 "error sending request", 真正的原因(DNS/TCP/TLS)
/// 全在 source() 链里 —— 真机排障必须看到这一层。
pub(crate) fn error_chain(err: &(dyn std::error::Error + 'static)) -> String {
    let mut out = err.to_string();
    let mut depth = 0;
    let mut cursor = err.source();
    while let Some(source) = cursor {
        depth += 1;
        if depth > 5 {
            break;
        }
        out.push_str(" <- ");
        out.push_str(&source.to_string());
        cursor = source.source();
    }
    out
}

pub(crate) fn map_error(e: NcmError) -> ProviderError {
    match e {
        NcmError::AuthRequired(msg) => ProviderError::auth(msg),
        NcmError::RateLimited(msg) => ProviderError::risk_control(msg),
        NcmError::Api { code, msg } => map_code(code, msg),
        NcmError::Timeout(msg) => ProviderError::network(format!("timeout: {msg}")),
        NcmError::Http(err) => {
            ProviderError::network(format!("{}{}", error_chain(&err), proxy_hint()))
        }
        other => ProviderError::internal(other.to_string()),
    }
}

pub(crate) fn map_code(code: i64, msg: String) -> ProviderError {
    let detail = if msg.is_empty() {
        format!("code={code}")
    } else {
        format!("code={code}: {msg}")
    };
    match code {
        200 | 0 => ProviderError::internal(detail),
        301 | 401 => ProviderError::auth(detail),
        8821 | -462 => ProviderError::risk_control(detail),
        // -460(风控族「cheating」, 上游原话通常是「检测到您的网络环境存在风险, 请稍后再试」).
        //
        // 为什么不留在 internal: internal 在 UI 上是「服务开小差了」, 日志里也没有码的分流,
        // 于是指纹 A/B 实验(L10)根本统计不到这个因变量
        // (`docs/archive/plans-2026-11/audit-2026-11-25-fingerprint.md` §4.4)。
        // 为什么是 risk_control 而不是 auth:
        // ① 证据——`fingerprint.md` §4.1/§4.2 的四组外部实测(同账号同出口, 唯一变量 UA)
        //    把 -460 绑定到「客户端身份不一致」, 与 405/406/8821 同属风控/限流族,
        //    是风险挑战而**不是**登录态失效;
        // ② 用户可见后果——auth 会走 UI 的登录态校验链路
        //    (`ui/lib/src/home/account_actions.dart::syncAccount`: 只有 kind==auth 才 `logout()`),
        //    一次间歇风控就会把有效会话踢下线; 而 riskControl 的 `friendlyError` 文案给的
        //    正是 -460 的两条出路(换网络 / 登录后再试);
        // ③ `docs/audit/2026-11-24-error-codes.md:15` 的「-460 通常=需要登录 ⇒ 建议 Auth」
        //    是未标注来源的推断, 按它分类会牺牲可操作性(`auth` 文案是死路)。
        // detail 保留 `code=-460`: 与 -462 同 kind 时靠 detail 分码统计(fingerprint.md T3)。
        // -461 目前没有语义证据, 暂不映射(仍落 internal, 用例在 tests/account.rs)。
        -460 => ProviderError::risk_control(detail),
        -110 | 404 => ProviderError::not_found(detail),
        _ => ProviderError::internal(detail),
    }
}

/// 业务 code 校验: 网易云常在 HTTP 200 里返回 code != 200
pub(crate) fn check_body(body: &Value) -> ProviderResult<()> {
    check_body_with(body, map_code)
}

/// 同上, 但业务码到错误的映射可换(见 [`map_login_code`]).
pub(crate) fn check_body_with(
    body: &Value,
    map: fn(i64, String) -> ProviderError,
) -> ProviderResult<()> {
    match body.get("code").and_then(Value::as_i64) {
        None => Ok(()),
        Some(200) | Some(0) => Ok(()),
        Some(code) => {
            let msg = body
                .get("message")
                .or_else(|| body.get("msg"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            Err(map(code, msg))
        }
    }
}

/// 手机号登录两条接口的业务码补充.
///
/// 全局 `map_code` 把 400/503 都归成 Internal, 但登录场景这两个码是**用户能当场处理**的:
/// 400(号码/区号/验证码不合法)算输入错误(Auth), 503(发码太频繁)标成可重试.
/// 只作用于 sms/captcha/sent 与 login/cellphone, 不动全局语义.
/// 注意 400 是**精确匹配**: 登录接口回 -460(风控/身份不被接受)不能被折成 400,
/// 它落 `_ =>` 走全局口径变 riskControl(文案给「换网络/重新验证/登录后再试」)。
pub(crate) fn map_login_code(code: i64, msg: String) -> ProviderError {
    let detail = if msg.is_empty() {
        format!("code={code}")
    } else {
        format!("code={code}: {msg}")
    };
    match code {
        400 => ProviderError::new(ProviderErrorKind::Auth, false, detail),
        503 => ProviderError::new(ProviderErrorKind::Internal, true, detail),
        _ => map_code(code, msg),
    }
}

/// 并行子请求的失败容忍: 把错误收进 errs, 只返回成功的 body.
pub(crate) fn take_body(
    result: Result<ncm_api_rs::ApiResponse, NcmError>,
    errs: &mut Vec<ProviderError>,
) -> Option<Value> {
    match result {
        Ok(resp) => match check_body(&resp.body) {
            Ok(()) => Some(resp.body),
            Err(e) => {
                errs.push(e);
                None
            }
        },
        Err(e) => {
            errs.push(map_error(e));
            None
        }
    }
}

// 语义: 只有下面这批"跨文件共用"的解析函数需要摊平到这一层(crate 内可见);
// 其余一律留在各自子模块里. 评论/动态(含 `thread_id_for`)已搬到 `social` 域,
// 见 `.pi/plans/order-lazy-ia-20261209/PLAN.md` §5 的 R2.
pub(crate) use self::account::*;
pub(crate) use self::parse::*;
pub(crate) use self::radio::*;
// 下面这 8 个子模块的 `parse_*` 只被 `tests/*`(以 `use crate::content::netease::*;` 取)消费,
// lib target 里没有任何消费方 —— 收成 `#[cfg(test)]` 让"实现面不外泄"成为编译期约束.
#[cfg(test)]
pub(crate) use self::{
    album::*, artist::*, cloud::*, lyric::*, playlist::*, search::*, song::*, vip::*,
};

mod account;
mod album;
mod artist;
mod cloud;
mod lyric;
mod parse;
mod playlist;
mod provider;
mod radio;
mod search;
mod song;
mod vip;

#[cfg(test)]
mod tests;
