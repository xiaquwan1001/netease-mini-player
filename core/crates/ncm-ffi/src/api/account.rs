//! 身份与账号: 个人主页资料 / 账号簿 / 扫码与短信登录 / 凭据后端 / 登录 cookie 判据.
//!
//! 拆分自原 api.rs (2026-11-20 架构审计 7.2: 单文件按域拆开),
//! 函数签名与行为与原文件逐字一致, 只是搬家。
//! 本文件里的 #[frb(mirror(..))] 就是 Dart 侧的类定义 -- 改这里 = 改 Dart API。

pub(crate) use super::*;
use ncm_domain::Session;
use ncm_service::IdentityStore;
use std::sync::Arc;

// ---------------- 个人主页资料 ----------------

/// 个人主页资料: 直接镜像 domain 类型 `ProfileDetail`.
#[frb(mirror(ProfileDetail))]
pub struct _ProfileDetail {
    pub user_id: u64,
    /// 音乐人身份对应的艺人 id(普通用户为 None); Dart 侧据此决定头像点击落哪个主页
    pub artist_id: Option<u64>,
    pub nickname: String,
    pub avatar_url: Option<String>,
    pub background_url: Option<String>,
    pub signature: String,
    pub vip: bool,
    pub follows: u64,
    pub followeds: u64,
    pub level: u64,
}

/// 个人主页资料(背景图/头像/签名/关注数). 需要登录.
pub async fn profile_detail() -> Result<ProfileDetail, FfiError> {
    ffi_forward!(Capability::ProfileDetail, provider.profile_detail())
}

/// 云盘上传结果: 直接镜像 domain 类型.
#[frb(mirror(CloudUploadResult))]
pub struct _CloudUploadResult {
    /// 新歌 id(云盘列表/播放用它)
    pub song_id: u64,
    pub name: String,
    /// 是否命中秒传(没有真正上传字节)
    pub instant: bool,
}

/// 上传本地音频文件到音乐云盘(需登录).
///
/// 同步阻塞直到上传+转码+发布完成(最长约 1 分钟), 调用方要显示"上传中"。
/// 失败语义: 未登录 `[auth]`、文件读不到 `[unsupported]`、上传/转码失败 `[internal]`/`[network]`。
pub async fn cloud_upload(file_path: String) -> Result<CloudUploadResult, FfiError> {
    // 按值参数要两份(插件 + 内置回落), 所以在闭包里先克隆再交给 future.
    routed_call(Capability::Cloud, |p| {
        let file_path = file_path.clone();
        Box::pin(async move { p.cloud_upload(file_path).await })
    })
    .await
}

/// 修改个人简介(签名). 需要登录; 返回更新后的资料(服务端可能做敏感词折中).
///
/// 上游 `module/user_update.js` → `POST /api/user/profile/update`; 局部更新, 只改签名。
/// 失败语义: 未登录 `[auth]`、超过 132 字符 `[unsupported]`、风控 `[riskControl]`。
pub async fn update_signature(signature: String) -> Result<ProfileDetail, FfiError> {
    routed_call(Capability::ProfileDetail, |p| {
        let signature = signature.clone();
        Box::pin(async move { p.update_signature(signature).await })
    })
    .await
}

/// 任意用户的公开资料(他人主页; 不需要登录). 与 profile_detail 的区别: 那个只读当前账号.
pub async fn user_profile(user_id: u64) -> Result<ProfileDetail, FfiError> {
    ffi_forward!(Capability::ProfileDetail, provider.user_profile(user_id))
}

/// 任意用户的公开歌单(他人主页; 不需要登录).
/// 口径: 未登录时服务端只回公开歌单, 不含对方的"我喜欢的音乐".
pub async fn user_playlists_of(user_id: u64, limit: u32) -> Result<Vec<Playlist>, FfiError> {
    ffi_forward!(
        Capability::Playlist,
        provider.user_playlists_of(user_id, limit)
    )
}

/// 收藏曲目到指定歌单(需登录)
pub async fn add_to_playlist(playlist_id: u64, track_id: u64) -> Result<bool, FfiError> {
    ffi_forward!(
        Capability::PlaylistEdit,
        provider.add_to_playlist(playlist_id, ncm_domain::TrackId::new(track_id))
    )
}

/// 取播放直链: **产品取链路径**, 走插件路由(`Core::route_decision` + `route::call_routed`).
///
/// 判定(用插件还是内置)只在 `ncm_service::plugins::route` 里做, 本层不重复判断;
/// 插件侧失败(超时/脚本错/协议错)回落内置 provider, 内置自身的失败直接上抛。
pub async fn song_url(
    track_id: u64,
    level: String,
    name: Option<String>,
    singer: Option<String>,
    album_name: Option<String>,
    interval: Option<u64>,
) -> Result<StreamUrl, FfiError> {
    let level = ncm_provider::AudioLevel::parse(&level).unwrap_or_default();
    let mut req = ncm_provider::SongUrlRequest::new(ncm_domain::TrackId::new(track_id));
    req.level = level;
    // 歌曲上下文只给**插件**用(拼上游 LX 的 musicInfo): name/singer 缺了, 靠关键词中转的
    // 脚本(咪咕 oiapi / QQ keyword 系)必然取不到链。内置 provider 不看它 ⇒ 传了也不改官方链路。
    let meta = ncm_provider::SongUrlMeta {
        name: name.unwrap_or_default(),
        singer: singer.unwrap_or_default(),
        album_name: album_name.unwrap_or_default(),
        interval: interval.unwrap_or(0),
        ..Default::default()
    };
    let has_meta = !meta.name.is_empty()
        || !meta.singer.is_empty()
        || !meta.album_name.is_empty()
        || meta.interval > 0;
    if has_meta {
        req = req.with_meta(meta);
    }
    // 闭包是 Fn(可能被调两次: 插件一次、回落内置一次), SongUrlRequest 已不是 Copy,
    // 所以先影子成引用再按引用捕获。
    let req = &req;
    let stream = routed_call(Capability::SongUrl, |provider| {
        Box::pin(async move { provider.song_url(req).await })
    })
    .await?;
    // T2(2026-11-18): 记下"这条曲子这次按什么音质取的链", 供桌面缓存键
    // (`AudioCache::path_for_level`) 打标 —— 旧键不含音质, 换档会误命中别的码率文件。
    // 走进程内旁路而不是给 `play_track` 加参数: 那个签名是 FFI 导出, 改它要动 codegen。
    ncm_service::cache::remember_level(&handles()?.audio_dir(), track_id, level.as_str());
    Ok(stream)
}

pub async fn lyric(track_id: u64) -> Result<String, FfiError> {
    let lyric = routed_call(Capability::Lyric, |provider| {
        Box::pin(async move { provider.lyric(ncm_domain::TrackId::new(track_id)).await })
    })
    .await?;
    Ok(lyric.lrc.unwrap_or_default())
}

/// 退出登录: 只清登录凭据, 设备指纹(deviceId/_ntes_*/WNMCID/NMTID)保留.
/// 账号本身留在账号簿里, 下次可以一键切回(不用重新扫码).
/// 返回 true 表示现在已经不是登录态.
pub fn logout() -> Result<bool, FfiError> {
    logout_on(core()?)
}

fn logout_on(state: &impl SessionState) -> Result<bool, FfiError> {
    let _write = IDENTITY_WRITE.lock()?;
    let (store, session) = state.snapshot()?;
    let next = logout_store(&store, &session)?;
    let logged_out = !next.is_logged_in();
    state.commit(next)?;
    if logged_out {
        ncm_service::identity::bump_auth_epoch();
    }
    Ok(logged_out)
}

/// Logout's storage half, kept separate from the global Core commit so the
/// complete ordering is testable with a synthetic store:
/// clear the active account marker first, then remove the Session credential,
/// and only let [`logout`] commit the in-memory session after both writes pass.
fn logout_store(
    store: &ncm_service::IdentityStore,
    session: &ncm_domain::Session,
) -> Result<ncm_domain::Session, FfiError> {
    let next = ncm_service::identity::logout_session(session);
    if store.credential_status().requires_secure_backend() {
        // Apple logout must not read every remembered account from Keychain:
        // one locked account item must not block removal of the active Session.
        // The raw account file is scrubbed and its active marker is cleared.
        store
            .clear_active_account_for_logout()
            .map_err(FfiError::from)?;
    } else {
        let mut book = store.load_accounts().map_err(FfiError::from)?;
        book.clear_active();
        // Clear account metadata/copies before deleting the active session. If
        // account cleanup fails, keep the session intact so a failed logout
        // never leaves an active account that can resurrect on restart.
        store.save_accounts(&book).map_err(FfiError::from)?;
    }
    store.save_logout(&next).map_err(FfiError::from)?;
    Ok(next)
}

// ---------------- 多账号(账号簿) ----------------

pub struct AccountDto {
    pub user_id: u64,
    pub nickname: String,
    pub avatar_url: Option<String>,
    pub active: bool,
    pub vip: bool,
}

/// 扫码登录: 二维码会话(Dart 侧渲染 QR + 轮询)
#[frb(mirror(QrLoginKey))]
pub struct _QrLoginKey {
    pub key: String,
    /// 二维码内容(App 直接扫)
    pub url: String,
    /// 有效期(秒)
    pub expires_in: u64,
}

/// 扫码登录状态(801 待扫 / 802 已扫 / 803 成功 / 800 过期 / 8821 需易盾验证)
#[frb(mirror(QrLoginState))]
pub enum _QrLoginState {
    Pending,
    Scanned,
    Confirmed,
    Expired,
    Failed,
    Captcha,
    Unknown,
}

/// 扫码登录: 一次轮询的结果(Confirmed 时凭据已由 Rust 落盘, UI 只看 loggedIn).
///
/// 注意: **凭据不进 Dart** —— cookie 在 ncm-provider 的 QrLoginOutcome 里,
/// 由本模块落盘后丢弃, 只回元数据。
#[frb(mirror(QrLoginCheck))]
pub struct _QrLoginCheck {
    pub state: QrLoginState,
    /// 官方原始 code(801/802/803/800/8821; 未知 code 原样保留), 排障用
    pub code: i64,
    /// Confirmed 且凭据已落盘
    pub logged_in: bool,
    pub nickname: String,
    pub avatar_url: Option<String>,
    /// 易盾验证句柄(8821 场景), 下一轮轮询原样回传
    pub secure_captcha: Option<String>,
}

#[frb(mirror(SmsCodeSent))]
pub struct _SmsCodeSent {
    /// 服务端原始 code(200 已发送 / 8821 风控 / 400 号码不合法 / 503 频率限制)
    pub code: i64,
    pub message: String,
    /// 声明有效期(秒)
    pub expires_in: u32,
}

/// 手机号+验证码登录成功后的结果(凭据已落盘, 不回传 Dart)
#[frb(mirror(PhoneLoginResult))]
pub struct _PhoneLoginResult {
    /// 校验通过且凭据已落盘
    pub logged_in: bool,
    pub nickname: String,
    pub avatar_url: Option<String>,
}

/// 凭据后端状态(设置页展示用). 不含任何凭据内容.
pub struct CredentialStatusDto {
    /// secure / apple_keychain_unavailable / plaintext_consented / plaintext_fallback
    pub kind: String,
    /// dpapi / apple-keychain / file / none
    pub backend: String,
    /// 旧明文是否已迁移进后端
    pub migrated: bool,
    /// 面向用户的说明文案
    pub note: String,
}

fn accounts_of(guard: &Core) -> Result<Vec<AccountDto>, FfiError> {
    let book = guard.accounts().map_err(FfiError::from)?;
    Ok(book
        .accounts
        .into_iter()
        .map(|a| AccountDto {
            user_id: a.user_id,
            nickname: a.nickname,
            avatar_url: a.avatar_url,
            active: book.active == Some(a.user_id),
            vip: a.vip,
        })
        .collect())
}

// ---------------- 账号/登录写路径的锁纪律(锁审计 #1) ----------------
//
// 凭据落盘(`IdentityStore::save`/`save_accounts`)走钥匙串 `set_password`(zbus 阻塞,
// **无超时**) + `fsutil` 的 fsync. 持全局 `Core` 锁做这些 ⇒ 钥匙串被锁时这一条永不返回,
// 全进程所有 FFI 入口(含 init/poll) 一起挂.
//
// 所以写路径一律三段:
// ① 短锁取 [store 句柄](store_handle)/[会话快照](session_snapshot) + 算下一份快照;
// ② **锁外** `store.save`/`store.save_accounts`/后端探测;
// ③ 短锁 `commit_session` 只提交内存态(落盘失败 ⇒ 内存态不前进).
//
// 独立串行化写者: 代际复核、落盘、内存发布及代际递增之间不能插入另一次写入。
// 先取写锁再取 Core 短锁; 两者都不跨网络 await。普通读者不取写锁。
static IDENTITY_WRITE: Mutex<()> = Mutex::new(());

// 只暴露两次短锁操作。测试用临时目录和内存会话替代 Core::open，避免探测系统钥匙串。
// 仅供 Rust 内部使用, FRB 否则会把私有会话/存储句柄当作 opaque 接口。
trait SessionState {
    #[frb(ignore)]
    fn snapshot(&self) -> Result<(Arc<IdentityStore>, Session), FfiError>;
    #[frb(ignore)]
    fn commit(&self, next: Session) -> Result<(), FfiError>;
}

impl SessionState for Mutex<Core> {
    fn snapshot(&self) -> Result<(Arc<IdentityStore>, Session), FfiError> {
        let guard = self.lock()?;
        Ok((guard.store_handle(), guard.session.clone()))
    }

    fn commit(&self, next: Session) -> Result<(), FfiError> {
        self.lock()?.commit_session(next);
        Ok(())
    }
}

fn persist_login(cookie: &str) -> Result<bool, FfiError> {
    let _write = IDENTITY_WRITE.lock()?;
    let next = ncm_service::identity::login_session(&session_snapshot()?, cookie);
    let logged_in = next.is_logged_in();
    ncm_service::persist_session(core()?, next)?;
    ncm_service::identity::bump_auth_epoch();
    Ok(logged_in)
}

/// 短锁取 store 共享句柄(之后的阻塞 IO 都在锁外做).
fn store_handle() -> Result<std::sync::Arc<ncm_service::IdentityStore>, FfiError> {
    Ok(core()?.lock().map_err(FfiError::from)?.store_handle())
}

/// 短锁取会话快照(设备指纹/登录态只读一份内存拷贝).
fn session_snapshot() -> Result<ncm_domain::Session, FfiError> {
    Ok(core()?.lock().map_err(FfiError::from)?.session.clone())
}

/// 内置账号 provider(**登录域专用**): 扫码/短信/RPC 这几条链路只走内置实现,
/// 不参与插件路由(凭据必须落在我们自己的会话里), 因此不走 `route_target`.
///
/// 拿到的是 trait object(`Arc<dyn AccountProvider>`)而不是内置实现的具体类型:
/// 行为不变, 但 service 的实现类型不再钉进 FFI 的可见面(`audit/d-backend.md` §2 E1).
fn builtin_account() -> Result<std::sync::Arc<dyn ncm_provider::AccountProvider>, FfiError> {
    Ok(core()?.lock().map_err(FfiError::from)?.builtin_account())
}

/// 扫码登录 ①(桌面端官方网页登录通道): 申请二维码.
///
/// 桌面端没有 WebView, 也就无法读浏览器里 HttpOnly 的 MUSIC_U; 官方扫码通道把凭据
/// 放在轮询响应的 Set-Cookie 里, 因此 Linux/Windows 共用这一条实现, 不需要平台代码.
pub async fn login_qr_create() -> Result<QrLoginKey, FfiError> {
    let provider = builtin_account()?;
    provider.login_qr_create().await.map_err(FfiError::from)
}

/// 扫码登录 ②: 轮询一次. Confirmed(803) 时顺带把凭据合并落盘, Dart 侧再同步账号资料.
pub async fn login_qr_check(
    key: String,
    secure_captcha: Option<String>,
) -> Result<QrLoginCheck, FfiError> {
    let provider = builtin_account()?;
    let outcome = provider
        .login_qr_check(&key, secure_captcha.as_deref())
        .await
        .map_err(FfiError::from)?;
    if let Some(cookie) = outcome.cookie.as_deref() {
        persist_login(cookie)?;
    }
    // 凭据到此为止: 只把元数据交给 Dart
    Ok(outcome.check)
}

fn credential_status_dto(
    status: ncm_service::credential_store::CredentialStatus,
) -> CredentialStatusDto {
    use ncm_service::credential_store::CredentialStatus as S;
    let kind = match &status {
        S::Secure { .. } => "secure",
        S::AppleKeychainUnavailable { .. } => "apple_keychain_unavailable",
        S::PlaintextConsented { .. } => "plaintext_consented",
        S::PlaintextFallback { .. } => "plaintext_fallback",
    };
    CredentialStatusDto {
        kind: kind.to_string(),
        backend: status.backend_name().to_string(),
        migrated: status.migrated(),
        note: status.note(),
    }
}

/// 当前凭据后端状态(设置页/排障用): 是否有安全后端、旧明文是否已迁移.
pub fn credential_status() -> Result<CredentialStatusDto, FfiError> {
    let guard = core()?.lock().map_err(FfiError::from)?;
    Ok(credential_status_dto(guard.credential_status()))
}

/// 用户明确同意/撤销"0600 明文回退". 同意后立刻重建后端并补跑迁移.
///
/// 只在没有系统钥匙串的平台(Android/Linux 的 P1/P2 未落地前)才有意义;
/// Windows 走 DPAPI, 不需要这个开关。
// UI 未用(2026-11-20 审计 7.2) ⇒ `#[frb(ignore)]` 观察期已过, **结论: 待产品决策**
// (2026-11-22 审计 C 收口, 分类见 docs/api-coverage.md「待产品决策(2)」): 凭据明文回退的
// 「同意门」在 UI 侧还没落地, 落地时去掉 `#[frb(ignore)]` 复用本函数, 不要重写一遍。
#[frb(ignore)]
pub fn consent_plaintext_storage(consent: bool) -> Result<CredentialStatusDto, FfiError> {
    // 策略落盘 + 后端探测(2s 上限) + 迁移全在锁外: 见本文件「锁纪律」注释
    let _write = IDENTITY_WRITE.lock()?;
    let store = store_handle()?;
    store
        .set_plaintext_consent(consent)
        .map_err(FfiError::from)?;
    Ok(credential_status_dto(store.credential_status()))
}

/// Android Keystore 桥(lane p1, 方案 B): Keystore 里的一条凭据.
/// key 为 CredentialKey::id() 形式("session" / "account:uid").
#[derive(Debug, Clone)]
pub struct CredentialEntryDto {
    pub key: String,
    pub value: String,
}

/// 一条待 Dart 落 Keystore 的操作: op = "put"(带 value) | "remove".
#[derive(Debug, Clone)]
pub struct CredentialOpDto {
    pub op: String,
    pub key: String,
    pub value: String,
}

/// Android 启动时、rust.init 之前调用: 用 Keystore 现存条目激活凭据桥.
/// 幂等(重复调用合并); 未激活时 open_backend 的 android 分支走既有同意门.
/// 见 docs/android-keystore-wiring-design.md.
pub fn credential_restore(entries: Vec<CredentialEntryDto>) -> Result<(), FfiError> {
    let converted: Vec<(String, String)> = entries.into_iter().map(|e| (e.key, e.value)).collect();
    ncm_service::credential_channel::activate(converted);
    Ok(())
}

/// Android 启动时、rust.init 之前调用(问题 1 根治): 把 Android Keystore 包住的
/// 32 字节主密钥(64 位十六进制)与旧 `filesDir/cred/*.bin` 解密出来的条目交给
/// Rust, 激活单文件 AES-256-GCM 后端并完成一次性合并.
///
/// 返回 true = 旧条目已合并落盘, Dart 可让 Kotlin 删除旧 `.bin` 文件.
/// 失败时 Dart 回退旧的 `credential_restore` 通道桥(见 keystore.dart).
pub fn credential_android_activate(
    data_dir: String,
    master_key: String,
    legacy_entries: Vec<CredentialEntryDto>,
) -> Result<bool, FfiError> {
    let legacy: Vec<(String, String)> = legacy_entries
        .into_iter()
        .map(|e| (e.key, e.value))
        .collect();
    ncm_service::identity::credential_android::activate(
        std::path::Path::new(&data_dir),
        &master_key,
        legacy,
    )
    .map_err(|e| FfiError::internal(e.to_string()))
}

/// Dart drain: 拉走(并清空)待落 Keystore 的操作. 同 key 只剩最终态.
/// 拉取失败 = 丢该条凭据(下次启动重登), 不影响本会话内存态.
pub fn credential_pending_writes() -> Result<Vec<CredentialOpDto>, FfiError> {
    use ncm_service::credential_channel::CredOp;
    Ok(ncm_service::credential_channel::take_pending()
        .into_iter()
        .map(|op| match op {
            CredOp::Put { key, value } => CredentialOpDto {
                op: "put".into(),
                key,
                value,
            },
            CredOp::Remove { key } => CredentialOpDto {
                op: "remove".into(),
                key,
                value: String::new(),
            },
        })
        .collect())
}

/// 手机号+验证码登录 ①(网页登录通道 weapi): 发短信验证码.
///
/// 与扫码同一族(网页登录), 不走 App 原生登录族; 命中交互式风控时错误带
/// `[riskControl]` 前缀(官方 code 8821), UI 应引导改用扫码.
pub async fn login_sms_send(phone: String, country_code: String) -> Result<SmsCodeSent, FfiError> {
    let provider = builtin_account()?;
    provider
        .login_sms_send(&phone, &country_code)
        .await
        .map_err(FfiError::from)
}

/// 手机号+验证码登录 ②: 校验验证码. 成功时顺带把凭据合并落盘, Dart 侧再同步账号资料.
pub async fn login_sms_verify(
    phone: String,
    code: String,
    country_code: String,
) -> Result<PhoneLoginResult, FfiError> {
    let provider = builtin_account()?;
    let outcome = provider
        .login_sms_verify(&phone, &code, &country_code)
        .await
        .map_err(FfiError::from)?;
    persist_login(&outcome.cookie)?;
    Ok(outcome.result)
}

/// 当前会话是否已登录(装了 MUSIC_U)。
///
/// 给「上游对未登录和空数据都回 200 + 空列表」的场景用(如他人常听排行:
/// 匿名请求 play/record 只回 `{"code":200,"allData":[]}`), UI 靠它把
/// 「登录后可见」与「对方真的没有记录」分开, 而不是都画成空列表。
/// 纯内存判据(不联网), 因此标 sync: UI 可以在 initState/首帧直接读,
/// 不必为"要不要显示登录后可见"先转一圈异步。
#[frb(sync)]
pub fn logged_in() -> Result<bool, FfiError> {
    let guard = core()?.lock().map_err(FfiError::from)?;
    Ok(guard.session.is_logged_in())
}

/// 当前会话投影到 music.163.com WebView 的 cookie 串(合并了设备指纹).
///
/// 未登录返回 None. 只包含 music.163.com 网页适用的键(eapi 专属的
/// `os/appver/osver/channel/deviceId` 已剔除). WebView 只是它的投影.
pub fn session_web_cookie() -> Result<Option<String>, FfiError> {
    let session = session_snapshot()?;
    Ok(ncm_service::identity::web_cookie_for_session(&session))
}

/// 当前登录态代际: 登录/登出/切号/导入 cookie 时单调 +1.
pub fn auth_epoch() -> Result<u64, FfiError> {
    Ok(ncm_service::identity::auth_epoch())
}

/// 已记住的账号列表(只含凭据, 指纹共享)
pub fn accounts() -> Result<Vec<AccountDto>, FfiError> {
    let guard = core()?.lock().map_err(FfiError::from)?;
    accounts_of(&guard)
}

/// 登录后/启动时调用: 拉一次账号资料并记进账号簿.
/// 失败(离线/风控)不影响已登录状态, UI 只当作"没有昵称"。
pub async fn account_sync_active() -> Result<AccountDto, FfiError> {
    let profile = routed_call(Capability::Profile, |provider| {
        Box::pin(async move { provider.profile().await })
    });
    sync_active_on(core()?, profile).await
}

async fn sync_active_on(
    state: &impl SessionState,
    fetch_profile: impl std::future::Future<Output = Result<ncm_domain::Profile, FfiError>>,
) -> Result<AccountDto, FfiError> {
    // 代际和会话必须来自同一份快照，请求期间不持有任何锁。
    let (epoch, store, session) = {
        let _write = IDENTITY_WRITE.lock()?;
        let (store, session) = state.snapshot()?;
        (ncm_service::identity::auth_epoch(), store, session)
    };
    if !session.is_logged_in() {
        return Err(FfiError::auth("未登录"));
    }
    let result = fetch_profile.await;
    let _write = IDENTITY_WRITE.lock()?;
    if epoch != ncm_service::identity::auth_epoch() {
        // 旧请求的 auth 错误也不能交给 UI 触发新会话登出。
        return Err(FfiError::internal("会话已变更，已忽略旧账号资料"));
    }
    let profile = result?;
    let book = store.load_accounts()?;
    let (book, next) = ncm_service::identity::prepare_remember(&session, book, &profile);
    store.save_accounts(&book).map_err(FfiError::from)?;
    store.save(&next).map_err(FfiError::from)?;
    state.commit(next)?;
    Ok(AccountDto {
        user_id: profile.user_id,
        nickname: profile.nickname,
        avatar_url: profile.avatar_url,
        active: true,
        vip: profile.vip,
    })
}

/// 切换到账号簿里的某个账号(不重新登录)
pub async fn account_switch(user_id: u64) -> Result<bool, FfiError> {
    if !switch_on(core()?, user_id)? {
        return Ok(false);
    }
    // 切完顺手同步一次昵称/头像(失败不影响切换)，此时已释放写锁。
    let _ = account_sync_active().await;
    Ok(true)
}

fn switch_on(state: &impl SessionState, user_id: u64) -> Result<bool, FfiError> {
    let _write = IDENTITY_WRITE.lock()?;
    let (store, session) = state.snapshot()?;
    let Some(next) = store.switch_account(&session, user_id)? else {
        return Ok(false);
    };
    state.commit(next)?;
    ncm_service::identity::bump_auth_epoch();
    Ok(true)
}

/// 从账号簿移除某个账号(不影响当前登录态, 只是忘掉它的凭据)
pub fn account_remove(user_id: u64) -> Result<bool, FfiError> {
    let _write = IDENTITY_WRITE.lock()?;
    let store = store_handle()?;
    account_remove_from_store(&store, user_id)
}

/// Storage half of [`account_remove`]. Keeping the backend operation before
/// the account-book write makes a secure-backend failure visible and leaves a
/// restartable, self-consistent account snapshot.
fn account_remove_from_store(
    store: &ncm_service::IdentityStore,
    user_id: u64,
) -> Result<bool, FfiError> {
    let mut book = store.load_accounts().map_err(FfiError::from)?;
    // Remove the secure copy before changing the account-book snapshot. Apple
    // must not report success while a Keychain error can still resurrect it.
    if store.credential_status().requires_secure_backend() && store.credential_backend().is_none() {
        return Err(FfiError::from(std::io::Error::other(
            store.credential_status().note(),
        )));
    }
    if let Some(creds) = store.credential_backend() {
        if let Err(error) = creds.remove(ncm_service::credential_store::CredentialKey::Account(
            user_id,
        )) {
            if store.credential_status().requires_secure_backend() {
                return Err(FfiError::from(error.into_io()));
            }
        }
    }
    let removed = book.remove(user_id);
    store.save_accounts(&book).map_err(FfiError::from)?;
    Ok(removed)
}

/// 导入登录 cookie(手机端/浏览器导出), 与设备指纹合并后持久化.
///
/// **必须先在传入的 cookie 里看到 MUSIC_U 才合并**:
/// 之前无条件把 incoming 并进 existing 再问 is_logged_in —— 于是"已经有一个有效账号"
/// 时, 用户在登录页直接关闭/登录失败(传回来的是空的或只有设备指纹的 cookie),
/// 旧 MUSIC_U 仍在 session 里 ⇒ is_logged_in() 恒为 true ⇒ UI 弹「登录成功, 账号已记住」。
/// 这是用户反馈的「关闭登录页也提示登录成功」的根因。
pub fn login_with_cookie(cookie: String) -> Result<bool, FfiError> {
    let incoming = cookie.trim();
    if !cookie_has_music_u(incoming) {
        // 不合并、不改会话: 明确告诉 UI 这次没有登录态
        return Ok(false);
    }
    persist_login(incoming)
}

// 登录 cookie 判据(原在 api.rs 末尾, 按域归到登录): 这次拿到的 cookie 里真有 MUSIC_U 才算登录。
/// 传入的 cookie 里是否真的有非空 MUSIC_U("MUSIC_U=xxx")。
///
/// 单独抽出来是为了有一处可单测的判据: 登录成功与否只看**这次**拿到的凭据,
/// 不看会话里之前那个账号。
fn cookie_has_music_u(cookie: &str) -> bool {
    cookie.split(';').any(|pair| {
        let pair = pair.trim();
        pair.strip_prefix("MUSIC_U=")
            .is_some_and(|v| !v.trim().is_empty())
    })
}

#[cfg(test)]
mod account_flow_tests {
    //! These tests exercise the storage half of the exported account calls in
    //! their production order.  They deliberately use a synthetic credential
    //! backend: no account or device data leaves the test temp directory.

    use super::{
        account_remove_from_store, logout_on, logout_store, switch_on, sync_active_on, FfiError,
        SessionState,
    };
    use ncm_domain::{Profile, Session};
    use ncm_service::credential_store::{
        CredentialError, CredentialKey, CredentialStatus, CredentialStore,
    };
    use ncm_service::{AccountBook, IdentityStore, StoredAccount};
    use std::collections::BTreeMap;
    use std::path::PathBuf;
    use std::sync::{Arc, Mutex};

    struct FakeCredentialStore {
        values: Mutex<BTreeMap<String, String>>,
        removed: Mutex<Vec<String>>,
        gets: Mutex<Vec<String>>,
        puts: std::sync::atomic::AtomicUsize,
        remove_error: bool,
        get_error: std::sync::atomic::AtomicBool,
    }

    impl FakeCredentialStore {
        fn new(remove_error: bool) -> Self {
            Self {
                values: Mutex::new(BTreeMap::new()),
                removed: Mutex::new(Vec::new()),
                gets: Mutex::new(Vec::new()),
                puts: std::sync::atomic::AtomicUsize::new(0),
                remove_error,
                get_error: std::sync::atomic::AtomicBool::new(false),
            }
        }

        fn value(&self, key: CredentialKey) -> Option<String> {
            self.values.lock().unwrap().get(&key.id()).cloned()
        }

        fn set_get_error(&self) {
            self.get_error
                .store(true, std::sync::atomic::Ordering::SeqCst);
        }

        fn was_removed(&self, key: CredentialKey) -> bool {
            self.removed.lock().unwrap().contains(&key.id())
        }

        fn was_read(&self, key: CredentialKey) -> bool {
            self.gets.lock().unwrap().contains(&key.id())
        }
    }

    impl CredentialStore for FakeCredentialStore {
        fn put(&self, key: CredentialKey, secret: &str) -> Result<(), CredentialError> {
            self.puts.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            self.values.lock().unwrap().insert(key.id(), secret.into());
            Ok(())
        }

        fn get(&self, key: CredentialKey) -> Result<Option<String>, CredentialError> {
            self.gets.lock().unwrap().push(key.id());
            if self.get_error.load(std::sync::atomic::Ordering::SeqCst) {
                return Err(CredentialError::Unavailable(
                    "synthetic backend is locked".into(),
                ));
            }
            Ok(self.values.lock().unwrap().get(&key.id()).cloned())
        }

        fn remove(&self, key: CredentialKey) -> Result<(), CredentialError> {
            self.removed.lock().unwrap().push(key.id());
            if self.remove_error {
                return Err(CredentialError::Unavailable(
                    "synthetic backend is locked".into(),
                ));
            }
            self.values.lock().unwrap().remove(&key.id());
            Ok(())
        }

        fn available(&self) -> Result<(), CredentialError> {
            Ok(())
        }
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("ncm-ffi-account-{tag}-{unique}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn attach(store: &IdentityStore, backend: Option<Arc<FakeCredentialStore>>, secure: bool) {
        let status = if secure {
            CredentialStatus::AppleKeychainUnavailable {
                reason: "synthetic locked Keychain".into(),
            }
        } else {
            CredentialStatus::Secure {
                backend: "synthetic",
                migrated: false,
            }
        };
        store.set_credential_backend(backend.map(|fake| fake as Arc<dyn CredentialStore>), status);
    }

    fn logged_session(store: &IdentityStore, fake: &Arc<FakeCredentialStore>) -> Session {
        let session = store.load_or_create().unwrap();
        let session =
            ncm_service::identity::login_session(&session, "MUSIC_U=session-secret; __csrf=c");
        store.save(&session).unwrap();
        assert!(fake
            .value(CredentialKey::Session)
            .as_deref()
            .is_some_and(|value| value.contains("MUSIC_U=session-secret; __csrf=c")));
        session
    }

    fn remembered_book(store: &IdentityStore, user_id: u64) -> AccountBook {
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id,
            nickname: "synthetic account".into(),
            avatar_url: None,
            vip: false,
            cookie: format!("MUSIC_U=account-{user_id}"),
        });
        store.save_accounts(&book).unwrap();
        book
    }

    fn raw_accounts(store: &IdentityStore) -> String {
        std::fs::read_to_string(store.path().with_file_name("accounts.json")).unwrap()
    }

    struct TestState {
        store: Arc<IdentityStore>,
        session: Mutex<Session>,
    }

    impl SessionState for TestState {
        fn snapshot(&self) -> Result<(Arc<IdentityStore>, Session), FfiError> {
            Ok((self.store.clone(), self.session.lock()?.clone()))
        }

        fn commit(&self, next: Session) -> Result<(), FfiError> {
            *self.session.lock()? = next;
            Ok(())
        }
    }

    // auth_epoch 是进程级变量，三个时序在同一测试内顺序运行，不互相干扰。
    #[tokio::test]
    async fn sync_active_commits_current_profile_but_not_after_logout_or_switch() {
        use std::sync::atomic::Ordering;
        use tokio::sync::oneshot;

        let dir = temp_dir("sync-active");
        let store = Arc::new(IdentityStore::open(&dir).unwrap());
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        let state = TestState {
            session: Mutex::new(logged_session(&store, &fake)),
            store: store.clone(),
        };
        remembered_book(&store, 2);
        let a = Profile {
            user_id: 1,
            nickname: "current".into(),
            ..Profile::default()
        };
        let dto = sync_active_on(&state, async { Ok(a.clone()) })
            .await
            .unwrap();
        assert!(dto.active && dto.user_id == a.user_id && dto.nickname == a.nickname);
        assert_eq!(state.session.lock().unwrap().profile.as_ref(), Some(&a));
        assert_eq!(store.load_or_create().unwrap().profile.as_ref(), Some(&a));
        assert_eq!(store.load_accounts().unwrap().active, Some(a.user_id));
        assert!(fake.value(CredentialKey::Account(a.user_id)).is_some());

        for switch_to_b in [true, false] {
            let (started, pending) = oneshot::channel();
            let (release, reply) = oneshot::channel();
            let sync = sync_active_on(&state, async {
                started.send(()).unwrap();
                reply.await.unwrap()
            });
            let change = async {
                pending.await.unwrap();
                // 桩确实挂起后才修改会话，等待资料期间必须能拿到两把锁。
                assert!(super::IDENTITY_WRITE.try_lock().is_ok());
                assert!(state.session.try_lock().is_ok());
                if switch_to_b {
                    assert!(switch_on(&state, 2).unwrap());
                } else {
                    assert!(logout_on(&state).unwrap());
                }
                let before = (
                    std::fs::read(store.path()).unwrap(),
                    raw_accounts(&store),
                    fake.puts.load(Ordering::Relaxed),
                );
                release
                    .send(Ok(Profile {
                        nickname: "late".into(),
                        ..a.clone()
                    }))
                    .unwrap();
                before
            };
            let (result, (identity, accounts, puts)) = tokio::join!(sync, change);
            assert!(matches!(result, Err(err) if err.kind == "internal"));
            assert!(std::fs::read(store.path()).unwrap() == identity);
            assert!(raw_accounts(&store) == accounts);
            assert_eq!(fake.puts.load(Ordering::Relaxed), puts);
            let expected = switch_to_b.then_some(2);
            let restarted = IdentityStore::open(&dir).unwrap();
            attach(&restarted, Some(fake.clone()), true);
            let restored = restarted.load_or_create().unwrap();
            let memory = state.session.lock().unwrap().clone();
            // 重启会重新合并设备字段，验证登录凭据归属而不是整串字段顺序。
            for session in [&memory, &restored] {
                assert_eq!(session.is_logged_in(), switch_to_b);
                if switch_to_b {
                    assert!(session
                        .cookie
                        .split(';')
                        .any(|pair| pair.trim() == "MUSIC_U=account-2"));
                }
            }
            assert_eq!(memory.profile.as_ref().map(|p| p.user_id), expected);
            assert_eq!(restored.profile, memory.profile);
            assert_eq!(restarted.load_accounts().unwrap().active, expected);
            if switch_to_b {
                assert!(switch_on(&state, a.user_id).unwrap());
            }
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn logout_storage_order_clears_active_then_session_and_restart_stays_logged_out() {
        let dir = temp_dir("logout-order");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        let session = logged_session(&store, &fake);
        remembered_book(&store, 7);
        fake.set_get_error();
        assert!(raw_accounts(&store).contains("\"active\": 7"));

        let next = logout_store(&store, &session).expect("生产注销顺序应成功");
        assert!(!next.is_logged_in());
        assert!(
            !raw_accounts(&store).contains("\"active\""),
            "active 必须先清掉"
        );
        assert!(fake.was_removed(CredentialKey::Session));
        assert!(
            fake.value(CredentialKey::Account(7)).is_some(),
            "注销不应忘掉记住的账号"
        );
        assert!(
            !fake.was_read(CredentialKey::Account(7)),
            "注销不应因锁定的其它账号而读取 Keychain"
        );

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, Some(fake), true);
        let restored = restarted.load_or_create().unwrap();
        assert!(
            !restored.is_logged_in(),
            "注销后的重启不得从无 active 的账号簿恢复身份"
        );
        assert_eq!(restored.device_id, session.device_id);
    }

    #[test]
    fn logout_storage_remove_failure_is_visible_scrubs_files_and_tombstone_blocks_restart() {
        let dir = temp_dir("logout-remove-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(true));
        attach(&store, Some(fake.clone()), true);
        let session = logged_session(&store, &fake);
        remembered_book(&store, 8);

        let error = logout_store(&store, &session).expect_err("后端删除失败必须返回错误");
        assert!(
            error.detail.contains("synthetic backend is locked"),
            "{error:?}"
        );
        assert!(
            !raw_accounts(&store).contains("\"active\""),
            "active 清理结果必须可见"
        );
        assert!(!std::fs::read_to_string(store.path())
            .unwrap()
            .contains("MUSIC_U"));
        assert!(!std::fs::read_to_string(dir.join("accounts.json"))
            .unwrap()
            .contains("MUSIC_U"));
        assert!(ncm_service::credential_store::CredentialPolicy::load(&dir).session_logout_pending);

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, Some(fake), true);
        let restored = restarted.load_or_create().unwrap();
        assert!(!restored.is_logged_in(), "墓碑必须阻止失败注销后的自动恢复");
        assert_eq!(restored.device_id, session.device_id);
    }

    #[test]
    fn logout_storage_missing_backend_is_visible_and_does_not_restore_on_restart() {
        let dir = temp_dir("logout-no-backend");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        let session = logged_session(&store, &fake);
        remembered_book(&store, 9);
        attach(&store, None, true);

        let error = logout_store(&store, &session).expect_err("缺失 Apple 后端必须返回错误");
        assert!(
            error.detail.contains("Keychain") || error.detail.contains("后端"),
            "{error:?}"
        );
        assert!(
            !raw_accounts(&store).contains("\"active\""),
            "active 清理结果必须可见"
        );
        assert!(ncm_service::credential_store::CredentialPolicy::load(&dir).session_logout_pending);

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, None, true);
        assert!(!restarted.load_or_create().unwrap().is_logged_in());
    }

    #[cfg(unix)]
    #[test]
    fn logout_storage_clear_active_write_failure_is_visible_and_restart_keeps_login() {
        use std::os::unix::fs::PermissionsExt;

        let dir = temp_dir("logout-clear-active-write-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        let session = logged_session(&store, &fake);
        remembered_book(&store, 14);
        let before = raw_accounts(&store);

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o500)).unwrap();
        let result = logout_store(&store, &session);
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap();
        let error = result.expect_err("clear_active_account_for_logout 写失败必须可见");
        assert!(!error.detail.is_empty());
        assert_eq!(raw_accounts(&store), before, "清 active 失败不得改账号簿");
        assert!(
            fake.value(CredentialKey::Session).is_some(),
            "清 active 失败不得继续删除 Session"
        );

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, Some(fake), true);
        assert!(
            restarted.load_or_create().unwrap().is_logged_in(),
            "重启应保留原登录态"
        );
    }

    #[cfg(unix)]
    #[test]
    fn logout_storage_account_write_failure_is_visible_and_restart_keeps_login() {
        use std::os::unix::fs::PermissionsExt;

        let dir = temp_dir("logout-account-write-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), false);
        let session = logged_session(&store, &fake);
        remembered_book(&store, 10);
        let before = raw_accounts(&store);

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o500)).unwrap();
        let result = logout_store(&store, &session);
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap();
        let error = result.expect_err("账号簿写失败必须在 save_logout 前可见");
        assert!(!error.detail.is_empty());
        assert_eq!(raw_accounts(&store), before, "失败不得假清 active");
        assert!(
            fake.value(CredentialKey::Session).is_some(),
            "save_logout 不应被错误地调用"
        );

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, Some(fake), false);
        assert!(
            restarted.load_or_create().unwrap().is_logged_in(),
            "重启应保留原登录态"
        );
    }

    #[test]
    fn account_remove_storage_remove_failure_is_visible_and_keeps_book_for_restart() {
        let dir = temp_dir("account-remove-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(true));
        attach(&store, Some(fake.clone()), true);
        remembered_book(&store, 11);
        assert!(raw_accounts(&store).contains("\"active\": 11"));

        let error = account_remove_from_store(&store, 11).expect_err("账号凭据删除失败必须可见");
        assert!(
            error.detail.contains("synthetic backend is locked"),
            "{error:?}"
        );
        assert!(raw_accounts(&store).contains("\"active\": 11"));
        assert!(
            raw_accounts(&store).contains("\"user_id\": 11"),
            "失败不得先删账号簿条目"
        );
        assert!(fake.value(CredentialKey::Account(11)).is_some());

        let restarted = IdentityStore::open(&dir).unwrap();
        attach(&restarted, Some(fake), true);
        assert!(restarted.load_accounts().unwrap().find(11).is_some());
    }

    #[test]
    fn account_remove_storage_success_deletes_backend_then_book_entry() {
        let dir = temp_dir("account-remove-success");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        remembered_book(&store, 12);

        assert!(account_remove_from_store(&store, 12).unwrap());
        assert!(fake.was_removed(CredentialKey::Account(12)));
        assert!(fake.value(CredentialKey::Account(12)).is_none());
        assert!(!raw_accounts(&store).contains("\"user_id\": 12"));
    }

    // Apple 的删除失败必须阻止移除，见 account_remove_storage_remove_failure_*。
    #[cfg(not(target_vendor = "apple"))]
    #[test]
    fn account_remove_non_apple_keeps_legacy_nonblocking_remove_failure() {
        let dir = temp_dir("account-remove-non-apple");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(true));
        attach(&store, Some(fake.clone()), false);
        remembered_book(&store, 15);

        assert!(account_remove_from_store(&store, 15).unwrap());
        assert!(!raw_accounts(&store).contains("\"user_id\": 15"));
        assert!(
            fake.value(CredentialKey::Account(15)).is_some(),
            "非 Apple 保持旧语义: 后端删除失败不阻塞账号簿移除"
        );
    }
    #[test]
    fn account_remove_storage_missing_backend_does_not_fake_delete() {
        let dir = temp_dir("account-remove-no-backend");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = Arc::new(FakeCredentialStore::new(false));
        attach(&store, Some(fake.clone()), true);
        remembered_book(&store, 13);
        attach(&store, None, true);
        let before = raw_accounts(&store);

        assert!(account_remove_from_store(&store, 13).is_err());
        assert_eq!(raw_accounts(&store), before);
        assert!(raw_accounts(&store).contains("\"user_id\": 13"));
    }
}

#[cfg(test)]
mod login_cookie_tests {
    use super::cookie_has_music_u;

    #[test]
    fn only_real_music_u_counts() {
        assert!(!cookie_has_music_u(""));
        assert!(!cookie_has_music_u("MUSIC_A=abc; NMTID=x"));
        // 空值不算登录(登录页关闭时常见: 只有设备指纹)
        assert!(!cookie_has_music_u("MUSIC_U=; __csrf=1"));
        assert!(cookie_has_music_u("MUSIC_U=abc123; __csrf=1"));
        assert!(cookie_has_music_u("a=1; MUSIC_U=abc123"));
    }
}
