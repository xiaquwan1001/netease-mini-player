//! 身份与会话持久化.
//!
//! 两条硬规则(2026-11 实战结论):
//! - device_id 首次生成后**永久复用**: 每次随机等于每次换一台新设备, 会被风控盯上.
//! - 设备 cookie 与登录 cookie 一起落盘, 登出不清除 device_id.

pub use ncm_domain::Session;

use crate::identity::credential_store::{self, CredentialKey, CredentialStatus, CredentialStore};
use crate::lock_ignore_poison;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

const IDENTITY_FILE: &str = "identity.json";

/// 平台形态: **os/appver/osver/channel 四个键必须与 UA、与网页入口的形态自洽**。
///
/// 反面教材(2026-11-04 修正): 以前 cookie 写死 `os=pc` + Win10 指纹, 而 vendor 库对
/// `eapi` 默认发 **iPhone UA**(api-enhanced 的默认值), 于是"身份说 PC、UA 说 iPhone",
/// 风控视角就是一台自相矛盾的客户端 —— 这类不一致最坏的结果是**假通过**(静默降权、
/// 取链只给试听), 比直接报错难查得多。
///
/// 取值全部对齐 vendor `util::config`(OS_ANDROID / OS_PC 与 `choose_user_agent`),
/// 不自己编版本号。
pub struct PlatformProfile {
    pub os: &'static str,
    pub appver: &'static str,
    pub osver: &'static str,
    pub channel: &'static str,
    /// 与 os 形态配套的 UA(安卓端 = 官方安卓客户端 UA, 桌面端 = 官方 PC 客户端 UA)
    pub ua: &'static str,
}

/// 安卓端: 与 vendor `OS_ANDROID` + `choose_user_agent("eapi", "android")` 一致
pub const ANDROID_PROFILE: PlatformProfile = PlatformProfile {
    os: "android",
    appver: "8.20.20.231215173437",
    osver: "14",
    channel: "xiaomi",
    ua: "NeteaseMusic/9.1.65.240927161425(9001065);Dalvik/2.1.0 (Linux; U; Android 14; 23013RK75C Build/UKQ1.230804.001)",
};

/// 桌面端: 与 vendor `OS_PC` + `choose_user_agent("eapi", "pc")` 一致
pub const DESKTOP_PROFILE: PlatformProfile = PlatformProfile {
    os: "pc",
    appver: "3.1.17.204416",
    osver: "Microsoft-Windows-10-Professional-build-19045-64bit",
    channel: "netease",
    ua: "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36 Chrome/91.0.4472.164 NeteaseMusicDesktop/3.0.18.203152",
};

/// 当前构建目标对应的形态(安卓 App 用安卓形态, 其它按桌面形态)
pub fn platform_profile() -> &'static PlatformProfile {
    if cfg!(target_os = "android") {
        &ANDROID_PROFILE
    } else {
        &DESKTOP_PROFILE
    }
}

/// 形态无关的默认值(缺了才补, 已有值不覆盖)
const IDENTITY_DEFAULTS: &[(&str, &str)] = &[
    ("WEVNSM", "1.0.0"),
    ("__remember_me", "true"),
    ("ntes_kaola_ad", "1"),
];

/// 只取登录凭据(与 `clear_login_cookie` 互补), 用于按账号存档
pub fn extract_login_cookie(cookie: &str) -> String {
    cookie
        .split(';')
        .map(str::trim)
        .filter(|pair| !pair.is_empty())
        .filter(|pair| {
            let key = pair.split('=').next().unwrap_or("").trim();
            LOGIN_KEYS.contains(&key)
        })
        .collect::<Vec<_>>()
        .join("; ")
}

/// cookie 里是否真有登录凭据(非空 MUSIC_U / MUSIC_A)。
///
/// `__remember_me=true` 等伴随键由 [merge_device_cookie] 默认补齐, **不能**
/// 单独算登录: 否则匿名会话的 `extract_login_cookie` 非空, 会把后端 Session
/// 误写成 `__remember_me=true` 或误删真实凭据 (2026-12-21 实证)。
pub fn has_login_cookie(cookie: &str) -> bool {
    cookie
        .split(';')
        .filter_map(|pair| pair.trim().split_once('='))
        .any(|(k, v)| matches!(k.trim(), "MUSIC_U" | "MUSIC_A") && !v.trim().is_empty())
}

/// 仅 eapi/客户端身份参数, 不属于 music.163.com 网页 cookie.
///
/// `merge_device_cookie` 为了让 vendor 请求形态自洽会写这几个键; 把它们塞进
/// WebView 没有意义(网页不认), 还会暴露客户端形态。其余键(登录凭据、设备指纹
/// `_ntes_*`/`NMTID`/`WNMCID`、`__remember_me` 等)都是网页域可见的 cookie.
const WEB_INAPPLICABLE_KEYS: &[&str] = &["os", "appver", "osver", "channel", "deviceId"];

/// 当前会话投影到 music.163.com WebView 的 cookie 串.
///
/// 未登录(`has_login_cookie` 为假)返回 None —— 调用方据此只清 WebView 登录键.
/// 已登录返回合并了设备指纹的会话 cookie, 但去掉仅适用于 eapi 的客户端形态参数.
pub fn web_cookie_for_session(session: &Session) -> Option<String> {
    if !session.is_logged_in() || !has_login_cookie(&session.cookie) {
        return None;
    }
    let out = session
        .cookie
        .split(';')
        .map(str::trim)
        .filter(|pair| !pair.is_empty())
        .filter(|pair| {
            let key = pair.split('=').next().unwrap_or("").trim();
            !WEB_INAPPLICABLE_KEYS.contains(&key)
        })
        .collect::<Vec<_>>()
        .join("; ");
    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

/// 登录态代际: 登录/登出/切号/导入 cookie 时单调 +1(进程内).
///
/// UI/WebView 投影按它判断"Rust 会话是否又变过", 避免每次操作都重复投影;
/// 进程重启后 Dart 侧缓存为空, 会强制投影一次, 因此不需要跨进程持久化.
static AUTH_EPOCH: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// 当前登录态代际.
pub fn auth_epoch() -> u64 {
    AUTH_EPOCH.load(std::sync::atomic::Ordering::SeqCst)
}

/// 记一次登录态变更(登录成功/退出/切号/导入 cookie), 返回新代际.
pub fn bump_auth_epoch() -> u64 {
    AUTH_EPOCH.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1
}

const ACCOUNTS_FILE: &str = "accounts.json";
/// Apple 切号中间态标记(只含 uid 与旧 profile, 无任何凭据).
const SWITCH_MARKER_FILE: &str = "switch_pending.json";

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
struct SwitchMarker {
    target: u64,
    previous_active: Option<u64>,
    previous_profile: Option<ncm_domain::Profile>,
}

/// 记住的一个账号: **只存登录凭据**, 设备指纹(deviceId/_ntes_nuid/WNMCID/NMTID)在 identity.json 里共享.
/// 这样切换账号不用重新登录, 也不会让同一台设备看起来像多台设备.
#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct StoredAccount {
    pub user_id: u64,
    #[serde(default)]
    pub nickname: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avatar_url: Option<String>,
    /// 上次同步时的会员状态(离线也能显示标识, 不当作事实真相)
    #[serde(default)]
    pub vip: bool,
    /// 只含登录凭据的 cookie 串
    pub cookie: String,
}

#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct AccountBook {
    /// 当前正在使用的账号
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active: Option<u64>,
    #[serde(default)]
    pub accounts: Vec<StoredAccount>,
}

impl AccountBook {
    pub fn find(&self, user_id: u64) -> Option<&StoredAccount> {
        self.accounts.iter().find(|a| a.user_id == user_id)
    }

    /// 新增或更新(同一个 uid 只留一条), 并设为当前账号
    pub fn upsert(&mut self, account: StoredAccount) {
        self.active = Some(account.user_id);
        match self
            .accounts
            .iter_mut()
            .find(|a| a.user_id == account.user_id)
        {
            Some(slot) => *slot = account,
            None => self.accounts.push(account),
        }
    }

    /// 切换到已保存的账号, 返回该账号(没存过则 None)
    pub fn switch(&mut self, user_id: u64) -> Option<StoredAccount> {
        let found = self.find(user_id).cloned()?;
        self.active = Some(user_id);
        Some(found)
    }

    pub fn remove(&mut self, user_id: u64) -> bool {
        let before = self.accounts.len();
        self.accounts.retain(|a| a.user_id != user_id);
        if self.active == Some(user_id) {
            self.active = None;
        }
        before != self.accounts.len()
    }

    pub fn clear_active(&mut self) {
        self.active = None;
    }
}

// ---------------- 会话/账号簿的纯内存计算(供"锁外落盘"的两段式调用) ----------------
//
// 下面四个函数**不碰磁盘**: 落盘(`IdentityStore::save`/`save_accounts` → 钥匙串
// `set_password`, 无超时)必须由调用方在 `Core` 锁外做 —— 持 `Core` 锁做阻塞外部 IO
// 会让全进程所有 FFI 入口(含 init/poll)一起挂(锁审计 #1).
// 调用顺序: 短锁取快照 → 锁外这些纯计算 + 落盘 → 短锁 `Core::commit_session`.

/// 把外部拿到的登录凭据(网页/扫码/短信登录)并入会话: 设备指纹保留. 纯内存.
///
/// 新登录可能换了账号: 旧 profile 里的 uid/nickname 必须清空,
/// 否则资料同步完成前 `myUid()`/日推分区会继续指向旧账号 (2026-12-21)。
pub fn login_session(session: &Session, incoming: &str) -> Session {
    let mut next = session.clone();
    next.cookie = merge_device_cookie(&session.cookie, incoming, &session.device_id);
    next.profile = None;
    next
}

/// 退出登录: 只清登录凭据, 设备指纹(deviceId/_ntes_*/WNMCID/NMTID)保留. 纯内存.
pub fn logout_session(session: &Session) -> Session {
    let mut next = session.clone();
    next.cookie = clear_login_cookie(&next.cookie);
    next.profile = None;
    next
}

/// 记住账号: 账号簿 upsert(只存登录凭据, 指纹共享) + 下一份会话. 纯内存.
pub fn prepare_remember(
    session: &Session,
    mut book: AccountBook,
    profile: &ncm_domain::Profile,
) -> (AccountBook, Session) {
    book.upsert(StoredAccount {
        user_id: profile.user_id,
        nickname: profile.nickname.clone(),
        avatar_url: profile.avatar_url.clone(),
        vip: profile.vip,
        cookie: extract_login_cookie(&session.cookie),
    });
    let mut next = session.clone();
    next.profile = Some(profile.clone());
    (book, next)
}

// MUSIC_A 和伴随键可以存档，但不能据此切换/恢复用户身份。
fn music_u(cookie: &str) -> Option<&str> {
    cookie
        .split(';')
        .filter_map(|pair| pair.trim().strip_prefix("MUSIC_U="))
        .map(str::trim)
        .rfind(|v| !v.is_empty())
}

/// 切到已保存的账号: 账号簿置 active + 下一份会话. 纯内存; 账号不存在或不可登录 ⇒ None.
pub fn prepare_switch(
    session: &Session,
    mut book: AccountBook,
    user_id: u64,
) -> Option<(AccountBook, Session)> {
    let account = book.switch(user_id)?;
    music_u(&account.cookie)?;
    // 设备指纹取自当前会话(与账号无关), 登录凭据换成目标账号的
    let device_only = clear_login_cookie(&session.cookie);
    let cookie = merge_device_cookie(
        &device_only,
        &extract_login_cookie(&account.cookie),
        &session.device_id,
    );
    let mut next = session.clone();
    next.cookie = cookie;
    next.profile = Some(ncm_domain::Profile {
        user_id,
        nickname: account.nickname,
        avatar_url: account.avatar_url,
        vip: account.vip,
    });
    Some((book, next))
}

pub struct IdentityStore {
    dir: PathBuf,
    /// 凭据后端(启动时由 Core::open 经 credential_store::open_backend 注入).
    /// None = 无可用后端（未同意明文回退，或后端不可用/被拒绝/锁定）:
    /// Apple 与其它平台一致，经同意门决定是否退回 0600 FileStore；
    /// 未同意时拒绝写登录凭据，不静默落明文。
    creds: Mutex<Option<Arc<dyn CredentialStore>>>,
    /// 最近一次后端选择/迁移/降级的状态(给 FFI credential_status 上报用)
    cred_status: Mutex<CredentialStatus>,
    #[cfg(test)]
    fail_write: Mutex<Option<&'static str>>,
}

impl IdentityStore {
    pub fn open(dir: &Path) -> io::Result<Self> {
        fs::create_dir_all(dir)?;
        Ok(Self {
            dir: dir.to_path_buf(),
            creds: Mutex::new(None),
            #[cfg(test)]
            fail_write: Mutex::new(None),
            cred_status: Mutex::new(CredentialStatus::PlaintextFallback {
                reason: "尚未选择后端(直接 open, 未经 Core::open)".into(),
            }),
        })
    }

    /// 注入凭据后端(Core::open / 用户同意明文后调用)
    pub fn set_credential_backend(
        &self,
        creds: Option<Arc<dyn CredentialStore>>,
        status: CredentialStatus,
    ) {
        *lock_ignore_poison(&self.creds) = creds;
        *lock_ignore_poison(&self.cred_status) = status;
    }

    pub fn credential_status(&self) -> CredentialStatus {
        lock_ignore_poison(&self.cred_status).clone()
    }

    /// 同意门文件后端（PlaintextConsented）正在承载凭据。
    /// 它是门禁不是约定：撤回同意/写入被拒时必须上抛错误，绝不退回
    /// identity.json 明文兼容路径。
    fn consent_backend(&self) -> bool {
        matches!(
            self.credential_status(),
            CredentialStatus::PlaintextConsented { .. }
        )
    }

    /// 用户明确同意/撤销"0600 明文回退": 写策略标记 → 重建后端 → 补跑一次迁移.
    ///
    /// **阻塞**(后端探测有 `PROBE_TIMEOUT` 2s 上限, 迁移会写钥匙串) ⇒ 调用方必须
    /// 在 `Core` 锁外调(`ncm-ffi` 的 `consent_plaintext_storage` 先取 `store_handle()`).
    pub fn set_plaintext_consent(&self, consent: bool) -> io::Result<()> {
        let mut policy = credential_store::CredentialPolicy::load(&self.dir);
        policy.plaintext_consent = consent;
        policy.save(&self.dir)?;
        let (creds, status) = credential_store::open_backend(&self.dir);
        self.set_credential_backend(creds, status);
        let _ = self.migrate_legacy_cleartext();
        Ok(())
    }

    /// 共享句柄(Core::forget_account 用来删账号凭据)
    pub fn credential_backend(&self) -> Option<Arc<dyn CredentialStore>> {
        lock_ignore_poison(&self.creds).clone()
    }

    /// 旧明文 → CredentialStore 的一次性迁移(best-effort):
    /// - 后端就绪: 凭据搬进 store, 旧文件**清零但保留骨架**
    ///   (identity.json 只剩设备指纹字段, accounts.json 的 cookie 字段清空、元数据保留), 写迁移标记.
    /// - fail-closed 后端(Apple Keychain 可用或被拒绝/锁定): 始终清除登录键；
    ///   仅有伴随键时不迁移、不报错。
    /// - 无后端且未同意(含 Apple Keychain 不可用且未同意): 保留明文原样, 记录可上报状态,
    ///   不阻塞启动; 新凭据的写入仍由保存路径拒绝, 不静默落明文.
    ///
    /// 返回是否完成了迁移.
    pub fn migrate_legacy_cleartext(&self) -> io::Result<bool> {
        let mut policy = credential_store::CredentialPolicy::load(&self.dir);
        if policy.migrated {
            if self.credential_status().requires_secure_backend() {
                self.scrub_identity_file()?;
                self.scrub_accounts_file()?;
            }
            return Ok(false);
        }
        // 注意: 只克隆 Arc, 不能在整个迁移期间持有 self.creds 锁 ——
        // 下面会调 load_accounts(), 它自己要拿同一把锁(非重入 Mutex),
        // 持锁调用会自锁死(2026-11-12 实测: 测试挂在 futex_do_wait)。
        let creds = lock_ignore_poison(&self.creds).clone();
        let creds = creds.as_ref();
        let secure_required = self.credential_status().requires_secure_backend();
        let mut migrated_any = false;
        let mut failure: Option<String> = None;

        // 1) 会话凭据: identity.json 里 cookie 的登录键部分
        if let Ok(bytes) = fs::read(self.path()) {
            match serde_json::from_slice::<Session>(&bytes) {
                Ok(mut session) => {
                    let login = extract_login_cookie(&session.cookie);
                    if has_login_cookie(&session.cookie) {
                        match creds {
                            Some(c) => match c.put(CredentialKey::Session, &login) {
                                Ok(()) => migrated_any = true,
                                Err(e) => failure = Some(format!("会话凭据迁移失败: {e}")),
                            },
                            None => failure = Some(self.credential_status().note()),
                        }
                    }
                    // 能登录才写后端；fail-closed 口径下伴随键和空值也不能留在明文里。
                    if migrated_any || (secure_required && !login.is_empty()) {
                        session.cookie = clear_login_cookie(&session.cookie);
                        self.save_skeleton(&session)?;
                    }
                }
                Err(error) if secure_required => {
                    self.scrub_identity_file()?;
                    failure = Some(format!("会话凭据文件解析失败: {error}"));
                }
                Err(error) => {
                    failure = Some(format!("会话凭据文件解析失败: {error}"));
                }
            }
        }

        // 2) 账号簿凭据: 每条 StoredAccount.cookie
        let mut book = match fs::read(self.dir.join(ACCOUNTS_FILE)) {
            Ok(bytes) => match serde_json::from_slice(&bytes) {
                Ok(book) => book,
                Err(error) if secure_required => {
                    self.scrub_accounts_file()?;
                    failure = Some(format!("账号凭据文件解析失败: {error}"));
                    AccountBook::default()
                }
                Err(error) => {
                    return Err(io::Error::new(io::ErrorKind::InvalidData, error));
                }
            },
            Err(error) if error.kind() == io::ErrorKind::NotFound => AccountBook::default(),
            Err(error) => return Err(error),
        };
        let mut book_dirty = false;
        for a in &mut book.accounts {
            if has_login_cookie(&a.cookie) {
                match creds {
                    Some(c) => match c.put(CredentialKey::Account(a.user_id), &a.cookie) {
                        Ok(()) => {
                            a.cookie.clear();
                            book_dirty = true;
                            migrated_any = true;
                        }
                        Err(e) => {
                            failure.get_or_insert_with(|| format!("账号凭据迁移失败: {e}"));
                        }
                    },
                    None => {
                        failure.get_or_insert_with(|| self.credential_status().note());
                    }
                }
            }
            if secure_required && !a.cookie.is_empty() {
                a.cookie.clear();
                book_dirty = true;
            }
        }
        if book_dirty {
            self.write_accounts_skeleton(&book)?;
        }

        if migrated_any && failure.is_none() {
            policy.migrated = true;
            policy.backend = self.credential_status().backend_name().to_string();
            policy.save(&self.dir)?;
            *lock_ignore_poison(&self.cred_status) = match self.credential_status() {
                CredentialStatus::Secure { backend, .. } => CredentialStatus::Secure {
                    backend,
                    migrated: true,
                },
                CredentialStatus::PlaintextConsented { .. } => {
                    CredentialStatus::PlaintextConsented { migrated: true }
                }
                other => other,
            };
        } else if let Some(reason) = failure {
            if secure_required {
                self.note_secure_failure(&reason);
                return Err(io::Error::other(reason));
            }
            // 保留明文原样, 只上报 —— 不阻塞启动。
            // 同意门文件后端失败时不把状态误标成 PlaintextFallback。
            if !self.consent_backend() {
                *lock_ignore_poison(&self.cred_status) =
                    CredentialStatus::PlaintextFallback { reason };
            }
        }
        Ok(migrated_any)
    }

    pub fn path(&self) -> PathBuf {
        self.dir.join(IDENTITY_FILE)
    }

    /// 读已有身份; 不存在则生成 device_id 并落盘.
    ///
    /// identity.json 里的 cookie 是"设备指纹骨架"(迁移后)或旧明文全量(未迁移);
    /// 登录凭据部分从 CredentialStore 回填合并.
    pub fn load_or_create(&self) -> io::Result<Session> {
        let secure_required = self.credential_status().requires_secure_backend();
        if secure_required {
            self.recover_interrupted_switch()?;
        }
        let (mut session, mut dirty, existed) = match fs::read(self.path()) {
            Ok(bytes) => {
                let mut session: Session = serde_json::from_slice(&bytes)
                    .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
                let mut dirty = false;
                if session.device_id.is_empty() {
                    session.device_id = new_device_id();
                    dirty = true;
                }
                (session, dirty, true)
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {
                let device_id = new_device_id();
                let session = Session {
                    cookie: merge_device_cookie("", "", &device_id),
                    device_id,
                    profile: None,
                };
                (session, false, false)
            }
            Err(e) => return Err(e),
        };

        // 解析优先级(2026-12-21 启动丢登录修复):
        // 1) identity.json 里的明文登录键(旧明文/回退写入)最权威: 后端里即使有
        //    旧的 Session 也不能覆盖它; 成功后回写后端并写回骨架自愈。
        // 2) 否则读后端 Session(区分 Ok(None) 与 Err, Err 不删任何凭据)。
        // 3) Session 都拿不到时回落账号簿 active + Account(uid), 连元数据一起恢复。
        let inline_login = if has_login_cookie(&session.cookie) {
            extract_login_cookie(&session.cookie)
        } else {
            String::new()
        };
        let creds = lock_ignore_poison(&self.creds).clone();
        let backend_session = if secure_required && self.logout_pending() {
            // A previous logout could not delete the Keychain item. Do not
            // resurrect it on restart; the tombstone remains until a new
            // successful login replaces the item.
            None
        } else {
            creds.as_ref().map(|c| c.get(CredentialKey::Session))
        };

        let mut login: Option<String> = if secure_required {
            // fail-closed 后端(Apple Keychain 可用/被锁定)不接受 identity.json 里的旧内联明文。
            match backend_session {
                Some(Ok(Some(login))) if has_login_cookie(&login) => {
                    if !inline_login.is_empty() {
                        session.cookie = clear_login_cookie(&session.cookie);
                        dirty = true;
                    }
                    Some(login)
                }
                Some(Err(e)) => {
                    if !inline_login.is_empty() {
                        session.cookie = clear_login_cookie(&session.cookie);
                        dirty = true;
                    }
                    self.note_secure_failure(&format!("凭据后端读取失败: {e}"));
                    None
                }
                _ => {
                    if !inline_login.is_empty() {
                        session.cookie = clear_login_cookie(&session.cookie);
                        dirty = true;
                    }
                    if !inline_login.is_empty() {
                        self.note_secure_failure("凭据后端没有可用的登录凭据");
                    }
                    None
                }
            }
        } else {
            // Linux/Windows/Android compatibility path: an existing inline
            // cookie remains authoritative and can self-heal into its backend.
            if !inline_login.is_empty() {
                let stale_or_missing = match &backend_session {
                    Some(Ok(Some(b))) => b != &inline_login,
                    Some(Ok(None)) | None => true,
                    Some(Err(_)) => true,
                };
                if stale_or_missing {
                    if let Some(c) = creds.as_ref() {
                        match c.put(CredentialKey::Session, &inline_login) {
                            Ok(()) => dirty = true,
                            Err(_) => self.note_fallback(),
                        }
                    }
                } else if matches!(backend_session, Some(Ok(Some(_)))) {
                    dirty = true;
                }
                Some(inline_login)
            } else {
                match backend_session {
                    Some(Ok(Some(login))) if has_login_cookie(&login) => Some(login),
                    _ => None,
                }
            }
        };

        // Session 缺失时才回落账号簿 active + Account(uid); load_accounts 会从
        // 后端回填 Account(uid) 凭据。正常有 Session 时不额外读一遍账号簿
        // (每条 Account(uid) 都是一次 keyring get, 启动路径不该多做 N 次阻塞读)。
        // 注销已清掉 active 后也不要在重启时读取所有记住账号: fail-closed 后端(Apple Keychain)
        // 可能仍锁着, 但这不应阻塞一个明确已注销的匿名启动。
        let logout_pending = secure_required && self.logout_pending();
        if login.is_none()
            && !logout_pending
            && (!secure_required || self.active_account_id_on_disk()?.is_some())
        {
            let book = match self.load_accounts() {
                Ok(book) => book,
                Err(error) if secure_required => return Err(error),
                Err(_) => AccountBook::default(),
            };
            if let Some(acct) = book.active.and_then(|uid| book.find(uid)) {
                if has_login_cookie(&acct.cookie)
                    && (!secure_required || music_u(&acct.cookie).is_some())
                {
                    login = Some(acct.cookie.clone());
                    // 凭据来源就是 active Account(uid): 元数据必须与凭据同账号,
                    // 覆盖 identity.json 里可能属于上个账号的 profile。
                    let profile = ncm_domain::Profile {
                        user_id: acct.user_id,
                        nickname: acct.nickname.clone(),
                        avatar_url: acct.avatar_url.clone(),
                        vip: acct.vip,
                    };
                    if session.profile.as_ref() != Some(&profile) {
                        session.profile = Some(profile);
                        dirty = true;
                    }
                }
            }
        }
        if secure_required
            && login.as_deref().and_then(music_u).is_none()
            && session.profile.is_some()
        {
            // fail-closed 后端: 恢复不到任何登录凭据时不能保留上个账号的 UID/资料。
            session.profile = None;
            dirty = true;
        }
        if let Some(login) = login {
            let merged = merge_device_cookie(&session.cookie, &login, &session.device_id);
            if merged != session.cookie {
                session.cookie = merged;
                dirty = true;
            }
        }
        let normalized = merge_device_cookie(&session.cookie, "", &session.device_id);
        if normalized != session.cookie {
            session.cookie = normalized;
            dirty = true;
        }
        if !existed || dirty {
            self.save(&session)?;
        }
        Ok(session)
    }

    fn active_account_id_on_disk(&self) -> io::Result<Option<u64>> {
        match fs::read(self.dir.join(ACCOUNTS_FILE)) {
            Ok(bytes) => serde_json::from_slice::<AccountBook>(&bytes)
                .map(|book| book.active)
                .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error)),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// 读取已保存的账号簿(不存在则空). 文件里 cookie 是骨架(空), 从凭据后端回填.
    pub fn load_accounts(&self) -> io::Result<AccountBook> {
        let mut book: AccountBook = match fs::read(self.dir.join(ACCOUNTS_FILE)) {
            Ok(bytes) => serde_json::from_slice(&bytes)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?,
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(AccountBook::default()),
            Err(e) => return Err(e),
        };
        let secure_required = self.credential_status().requires_secure_backend();
        let logout_pending = secure_required && self.logout_pending();
        let creds = lock_ignore_poison(&self.creds).clone();
        let mut dirty = false;
        let mut failure = None;
        for a in &mut book.accounts {
            let had_inline = has_login_cookie(&a.cookie);
            if secure_required && had_inline {
                // Inline account cookies are legacy plaintext and are never
                // accepted while the backend is fail-closed (Apple Keychain
                // available/denied/locked); 同意门 FileStore 下走与其它平台
                // 一致的旧内联→后端回填路径。
                a.cookie.clear();
                dirty = true;
            }
            if !logout_pending && (!had_inline || secure_required) {
                if let Some(c) = creds.as_ref() {
                    match c.get(CredentialKey::Account(a.user_id)) {
                        Ok(Some(secret)) => a.cookie = secret,
                        Err(e) => failure = failure.or(Some(e.to_string())),
                        Ok(None) => {}
                    }
                }
            }
        }
        drop(creds);
        if dirty {
            if secure_required {
                let mut skeleton = book.clone();
                for account in &mut skeleton.accounts {
                    account.cookie.clear();
                }
                self.write_accounts_skeleton(&skeleton)?;
            } else {
                self.write_accounts_skeleton(&book)?;
            }
        }
        if let Some(reason) = failure {
            if secure_required {
                let reason = format!("凭据后端读取账号失败: {reason}");
                self.note_secure_failure(&reason);
                return Err(io::Error::other(reason));
            }
        }
        Ok(book)
    }

    /// 锁外切号；仅返回 Some 时调用方才可提交内存态。
    pub fn switch_account(&self, current: &Session, uid: u64) -> io::Result<Option<Session>> {
        let book = self.load_accounts()?;
        let previous_active = book.active;
        let Some((mut book, next)) = prepare_switch(current, book, uid) else {
            return Ok(None);
        };
        if !self.credential_status().requires_secure_backend() {
            self.save(&next)?;
            self.save_accounts(&book)?;
            return Ok(Some(next));
        }

        // 普通 save/save_accounts 即使 Keychain 失败也必须脱敏落盘，不能用它们
        // 发布切号。只回写刚读出的目标条目，不改其它账号；Session 是最后的提交点。
        let creds = self
            .credential_backend()
            .ok_or_else(|| io::Error::other(self.credential_status().note()))?;
        let put = |key, secret: &str| {
            creds.put(key, secret).map_err(|e| {
                self.note_secure_failure(&e.to_string());
                e.into_io()
            })
        };
        put(CredentialKey::Account(uid), &book.find(uid).unwrap().cookie)?;
        // 先写无凭据标记：即使后续任一步失败/进程中断，下次启动也能恢复一致。
        let marker = SwitchMarker {
            target: uid,
            previous_active,
            previous_profile: self.identity_profile_on_disk()?,
        };
        let marker_bytes = serde_json::to_vec_pretty(&marker)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
        self.write_private(SWITCH_MARKER_FILE, &marker_bytes)?;
        for account in &mut book.accounts {
            account.cookie.clear();
        }
        let write_profile = |session: &Session| {
            let mut skeleton = session.clone();
            skeleton.cookie = clear_login_cookie(&session.cookie);
            self.save_skeleton(&skeleton)
        };
        if let Err(error) = write_profile(&next) {
            self.clear_switch_marker();
            return Err(error);
        }
        if let Err(error) = self.write_accounts_skeleton(&book) {
            if write_profile(current).is_ok() {
                self.clear_switch_marker();
            }
            return Err(error);
        }
        if let Err(error) = put(CredentialKey::Session, &extract_login_cookie(&next.cookie)) {
            book.active = previous_active;
            // 即使其中一处回滚失败，也必须尝试恢复另一处；回滚未完成时保留
            // 标记，下次启动由 recover_interrupted_switch 收敛。
            let account_result = self.write_accounts_skeleton(&book);
            let profile_result = write_profile(current);
            if account_result.is_ok() && profile_result.is_ok() {
                self.clear_switch_marker();
            }
            account_result?;
            profile_result?;
            return Err(error);
        }
        self.clear_switch_marker();
        Ok(Some(next))
    }

    fn clear_switch_marker(&self) {
        let _ = fs::remove_file(self.dir.join(SWITCH_MARKER_FILE));
    }

    fn identity_profile_on_disk(&self) -> io::Result<Option<ncm_domain::Profile>> {
        match fs::read(self.path()) {
            Ok(bytes) => Ok(serde_json::from_slice::<Session>(&bytes)
                .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?
                .profile),
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// 收敛被中断/回滚失败的 fail-closed 切号：标记里没有凭据，用 `Session` 与目标
    /// `Account(uid)` 的凭据是否一致判定切号已提交，再修正两份骨架保持一致。
    fn recover_interrupted_switch(&self) -> io::Result<()> {
        let marker_path = self.dir.join(SWITCH_MARKER_FILE);
        let bytes = match fs::read(&marker_path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error),
        };
        // 读取失败不等于未提交。保留标记和两份骨架，解锁后重试，
        // 否则可能将已提交的 B 凭据与回滚后的 A 资料一起返回。
        let invalid = |error| io::Error::new(io::ErrorKind::InvalidData, error);
        let marker: SwitchMarker = serde_json::from_slice(&bytes).map_err(invalid)?;
        let creds = self
            .credential_backend()
            .ok_or_else(|| io::Error::other(self.credential_status().note()))?;
        let read = |key| {
            creds.get(key).map_err(|error| {
                self.note_secure_failure(&error.to_string());
                error.into_io()
            })
        };
        // Session 会补默认伴随键、调整顺序，不能与 Account 的原始字符串比较。
        let committed = match read(CredentialKey::Session)?.as_deref().and_then(music_u) {
            Some(login) => {
                let target = read(CredentialKey::Account(marker.target))?;
                let target = target
                    .as_deref()
                    .and_then(music_u)
                    .ok_or_else(|| io::Error::other("切号恢复缺少目标账号凭据"))?;
                login == target
            }
            None => false,
        };
        let mut book: AccountBook =
            serde_json::from_slice(&fs::read(self.dir.join(ACCOUNTS_FILE))?).map_err(invalid)?;
        let mut session: Session =
            serde_json::from_slice(&fs::read(self.path())?).map_err(invalid)?;
        if committed {
            let account = book
                .find(marker.target)
                .ok_or_else(|| io::Error::other("切号恢复缺少目标账号资料"))?;
            session.profile = Some(ncm_domain::Profile {
                user_id: account.user_id,
                nickname: account.nickname.clone(),
                avatar_url: account.avatar_url.clone(),
                vip: account.vip,
            });
            book.active = Some(marker.target);
        } else {
            session.profile = marker.previous_profile;
            book.active = marker.previous_active;
        }
        for account in &mut book.accounts {
            account.cookie.clear();
        }
        session.cookie = clear_login_cookie(&session.cookie);
        self.save_skeleton(&session)?;
        self.write_accounts_skeleton(&book)?;
        fs::remove_file(&marker_path)?;
        Ok(())
    }

    pub fn save_accounts(&self, book: &AccountBook) -> io::Result<()> {
        let mut persisted = book.clone();
        let creds = lock_ignore_poison(&self.creds).clone();
        let status = self.credential_status();
        let secure_required = status.requires_secure_backend();
        // 同意门文件后端同样不得退明文: 撤回同意后写入被拒要上抛。
        let refuse_plaintext = secure_required
            || matches!(status, CredentialStatus::PlaintextConsented { .. });
        let mut fallback = false;
        let mut secure_failure: Option<io::Error> = None;
        for a in &mut persisted.accounts {
            if has_login_cookie(&a.cookie) {
                match creds.as_ref() {
                    Some(c) => match c.put(CredentialKey::Account(a.user_id), &a.cookie) {
                        Ok(()) => a.cookie.clear(),
                        Err(e) if refuse_plaintext => secure_failure = Some(e.into_io()),
                        Err(_) => fallback = true,
                    },
                    None if refuse_plaintext => {
                        secure_failure = Some(io::Error::other(status.note()));
                    }
                    None => fallback = true,
                }
            }
            if refuse_plaintext {
                a.cookie.clear();
            }
        }
        drop(creds);
        if fallback {
            self.note_fallback();
        }
        self.write_accounts_skeleton(&persisted)?;
        if secure_required {
            // 单独保存账号簿也不能把旧会话的登录键留在磁盘上。
            self.scrub_identity_file()?;
        }
        if let Some(error) = secure_failure {
            self.note_secure_failure(&error.to_string());
            return Err(error);
        }
        Ok(())
    }

    /// 安全后端(fail-closed)注销专用：只改账号簿元数据，不读取每个账号的 Keychain 凭据。
    ///
    /// 注销不应因为某个已记住账号的 Keychain 条目暂时锁定而无法清除
    /// Session；凭据仍保留，供用户下次主动切回，但 active 必须立即清空。
    pub fn clear_active_account_for_logout(&self) -> io::Result<()> {
        let path = self.dir.join(ACCOUNTS_FILE);
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error),
        };
        let mut book = match serde_json::from_slice::<AccountBook>(&bytes) {
            Ok(book) => book,
            Err(error) => {
                // 不能安全解析就不能证明文件里没有明文凭据；在 fail-closed
                // 口径下先替换为合法的空骨架，再继续注销。
                self.scrub_accounts_file()?;
                return Err(io::Error::new(io::ErrorKind::InvalidData, error));
            }
        };
        book.clear_active();
        for account in &mut book.accounts {
            account.cookie.clear();
        }
        self.write_accounts_skeleton(&book)
    }

    fn scrub_identity_file(&self) -> io::Result<()> {
        let path = self.path();
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error),
        };
        let mut session = match serde_json::from_slice::<Session>(&bytes) {
            Ok(session) if extract_login_cookie(&session.cookie).is_empty() => return Ok(()),
            Ok(session) => session,
            Err(_) => {
                // A malformed legacy identity cannot be inspected safely. Do
                // not leave an unredacted blob behind while fail-closed.
                let device_id = new_device_id();
                Session {
                    cookie: merge_device_cookie("", "", &device_id),
                    device_id,
                    profile: None,
                }
            }
        };
        // merge_device_cookie 也会为新设备补 __remember_me。
        session.cookie = clear_login_cookie(&session.cookie);
        self.save_skeleton(&session)
    }

    fn scrub_accounts_file(&self) -> io::Result<()> {
        let path = self.dir.join(ACCOUNTS_FILE);
        let bytes = match fs::read(&path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(error) => return Err(error),
        };
        // A malformed legacy file cannot be safely inspected for cookies.
        // Replace it with an empty valid book rather than leaving an
        // unredacted secret behind while fail-closed.
        let mut book = serde_json::from_slice::<AccountBook>(&bytes).unwrap_or_default();
        for account in &mut book.accounts {
            account.cookie.clear();
        }
        self.write_accounts_skeleton(&book)
    }

    /// 写入已按策略处理的账号簿；fail-closed 或同意门调用方必须先清空所有 cookie。
    fn write_accounts_skeleton(&self, book: &AccountBook) -> io::Result<()> {
        let data = serde_json::to_vec_pretty(book)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        self.write_private(ACCOUNTS_FILE, &data)
    }

    /// 原子写 + 0600 权限(Linux). 敏感文件不进日志.
    ///
    /// 凭据拆分: 登录键 → CredentialStore; identity.json 只写设备指纹骨架.
    /// 仅"无后端且未同意"的旧兼容态(PlaintextFallback)才退回旧明文路径;
    /// Apple Keychain 不可用且未同意时无后端 → 拒绝写入并上报, 不落明文;
    /// 同意门 FileStore(PlaintextConsented) 撤回同意后写入被拒也上抛, 不改走明文。
    ///
    /// **没有登录键时绝不删除后端已有的 Session 凭据** (只有明确 logout 走
    /// [save_logout] 才删): 启动初始化/后端读失败时的普通 save 不能把用户凭据
    /// 误删 (2026-12-21 Linux 升级后不自登根因).
    pub fn save(&self, session: &Session) -> io::Result<()> {
        let status = self.credential_status();
        let secure_required = status.requires_secure_backend();
        // 同意门文件后端正在承载凭据: 写入被拒(如撤回同意)不得退明文。
        let consent_gated = matches!(status, CredentialStatus::PlaintextConsented { .. });
        let has_login = has_login_cookie(&session.cookie);
        let creds = lock_ignore_poison(&self.creds);
        let has_backend = creds.is_some();
        let result = if has_login {
            match creds.as_ref() {
                Some(c) => {
                    let login = extract_login_cookie(&session.cookie);
                    c.put(CredentialKey::Session, &login)
                        .map_err(credential_store::CredentialError::into_io)
                }
                None => Err(io::Error::other(status.note())),
            }
        } else {
            Ok(())
        };
        drop(creds);

        if consent_gated && result.is_err() {
            // 写前重检拒绝(撤回同意/后端失败): 上抛, 不改走 identity.json 明文。
            return Err(result.err().unwrap());
        }
        if !secure_required && (!has_backend || result.is_err()) {
            if has_login {
                self.note_fallback();
            }
            let data = serde_json::to_vec_pretty(session)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            return self.write_private(IDENTITY_FILE, &data);
        }

        let mut skeleton = session.clone();
        skeleton.cookie = clear_login_cookie(&session.cookie);
        self.save_skeleton(&skeleton)?;
        if secure_required {
            self.scrub_accounts_file()?;
            if let Err(error) = result {
                self.note_secure_failure(&error.to_string());
                return Err(error);
            }
            if has_login {
                self.set_logout_pending(false)?;
            }
        }
        Ok(())
    }

    /// 明确退出登录: 落盘无登录态骨架并删除后端 Session 凭据.
    ///
    /// 与普通 [save] 分开: 只有用户退出这条路径允许删凭据, 避免初始化/读失败误删。
    pub fn save_logout(&self, session: &Session) -> io::Result<()> {
        let mut skeleton = session.clone();
        skeleton.cookie = clear_login_cookie(&session.cookie);
        let creds = lock_ignore_poison(&self.creds);
        let remove_result = creds.as_ref().map(|c| c.remove(CredentialKey::Session));
        drop(creds);
        if let Some(Err(e)) = remove_result {
            // 删除后端凭据失败时不能只写无登录骨架: 否则下次解锁读到旧 Session
            // 会被重新自动登录。上抛错误让 UI 提示重试, 本地状态保持不变。
            // fail-closed 口径下旧文件可能仍含明文: 返回失败前先把 identity/accounts
            // 脱敏, 并留下注销墓碑阻止旧 Session 下次启动被重新采用。
            if self.credential_status().requires_secure_backend() {
                let data = serde_json::to_vec_pretty(&skeleton)
                    .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
                self.write_private(IDENTITY_FILE, &data)?;
                self.scrub_accounts_file()?;
                self.set_logout_pending(true)?;
                self.note_secure_failure(&e.to_string());
            }
            return Err(e.into_io());
        }
        if remove_result.is_none() && self.credential_status().requires_secure_backend() {
            let data = serde_json::to_vec_pretty(&skeleton)
                .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
            self.write_private(IDENTITY_FILE, &data)?;
            self.scrub_accounts_file()?;
            self.set_logout_pending(true)?;
            let error = io::Error::other(self.credential_status().note());
            self.note_secure_failure(&error.to_string());
            return Err(error);
        }
        let data = serde_json::to_vec_pretty(&skeleton)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        self.write_private(IDENTITY_FILE, &data)?;
        if self.credential_status().requires_secure_backend() {
            self.scrub_accounts_file()?;
            self.set_logout_pending(false)?;
        }
        Ok(())
    }

    /// 迁移成功后 identity.json 骨架写回(凭据已搬走)
    fn save_skeleton(&self, session: &Session) -> io::Result<()> {
        let data = serde_json::to_vec_pretty(session)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        self.write_private(IDENTITY_FILE, &data)
    }

    fn logout_pending(&self) -> bool {
        credential_store::CredentialPolicy::load(&self.dir).session_logout_pending
    }

    fn set_logout_pending(&self, pending: bool) -> io::Result<()> {
        let mut policy = credential_store::CredentialPolicy::load(&self.dir);
        policy.session_logout_pending = pending;
        policy.save(&self.dir)
    }

    /// 记录 fail-closed 安全后端的失败(读取/迁移/写入/删除); 状态对 UI 可见。
    fn note_secure_failure(&self, reason: &str) {
        let mut st = lock_ignore_poison(&self.cred_status);
        *st = CredentialStatus::AppleKeychainUnavailable {
            reason: reason.to_string(),
        };
    }

    fn note_fallback(&self) {
        let mut st = lock_ignore_poison(&self.cred_status);
        if !matches!(&*st, CredentialStatus::PlaintextFallback { .. }) {
            *st = CredentialStatus::PlaintextFallback {
                reason: "凭据后端不可用或未获明文回退同意, 已按旧明文兼容路径落盘".into(),
            };
        }
    }

    fn write_private(&self, name: &str, data: &[u8]) -> io::Result<()> {
        #[cfg(test)]
        {
            let mut failure = lock_ignore_poison(&self.fail_write);
            if *failure == Some(name) {
                *failure = None;
                return Err(io::Error::other(format!("injected failure: {name}")));
            }
        }
        crate::fs::fsutil::write_atomic_private(&self.dir, name, data)
    }
}

/// 登录凭据键: 退出登录只清这些, 设备指纹(deviceId/_ntes_nuid/_ntes_nnid/WNMCID/NMTID)
/// 一律保留 —— **换账号不等于换设备**, 随机换指纹反而是风控特征。
const LOGIN_KEYS: &[&str] = &[
    "MUSIC_U",
    "MUSIC_A",
    "__csrf",
    "JSESSIONID-WYYY",
    "_iuqxldmzr_",
    "__remember_me",
];

/// 去掉登录态, 返回仍然可用的 cookie(纯函数)
pub fn clear_login_cookie(cookie: &str) -> String {
    cookie
        .split(';')
        .map(str::trim)
        .filter(|pair| !pair.is_empty())
        .filter(|pair| {
            let key = pair.split('=').next().unwrap_or("").trim();
            !LOGIN_KEYS.contains(&key)
        })
        .collect::<Vec<_>>()
        .join("; ")
}

/// 合并 cookie: incoming 里的登录凭据优先, 设备指纹键保持既有值, 缺失则补默认值.
///
/// 为什么必须持久化这些键: 库在缺失时会**每进程随机**生成
/// (_ntes_nuid/_ntes_nnid/NMTID/WNMCID/deviceId) —— 在风控眼里等于每次换新设备.
pub fn merge_device_cookie(existing: &str, incoming: &str, device_id: &str) -> String {
    merge_device_cookie_with(existing, incoming, device_id, platform_profile())
}

/// 同 `merge_device_cookie`, 但显式指定形态(便于单测两种形态).
///
/// 形态四键(os/appver/osver/channel)是**声明式的身份**, 一律按 profile 覆盖:
/// 老版本写过 `os=pc` 的 identity.json 在安卓上会被就地纠正, 其余指纹
/// (deviceId/_ntes_nuid/_ntes_nnid/WNMCID/NMTID) 与登录凭据原样保留。
pub fn merge_device_cookie_with(
    existing: &str,
    incoming: &str,
    device_id: &str,
    profile: &PlatformProfile,
) -> String {
    use std::collections::BTreeMap;
    let mut map: BTreeMap<String, String> = BTreeMap::new();
    let mut absorb = |raw: &str, overwrite: bool| {
        for pair in raw.split(';') {
            let pair = pair.trim();
            if pair.is_empty() {
                continue;
            }
            if let Some((k, v)) = pair.split_once('=') {
                let (k, v) = (k.trim(), v.trim());
                if !k.is_empty() && !v.is_empty() {
                    if overwrite {
                        map.insert(k.to_string(), v.to_string());
                    } else {
                        map.entry(k.to_string()).or_insert_with(|| v.to_string());
                    }
                }
            }
        }
    };
    // 设备指纹先入, 登录 cookie 后入并可覆盖(换账号时 MUSIC_U 必须更新)
    absorb(existing, false);
    absorb(incoming, true);

    for (k, v) in IDENTITY_DEFAULTS {
        map.entry(k.to_string()).or_insert_with(|| v.to_string());
    }
    for (k, v) in [
        ("os", profile.os),
        ("appver", profile.appver),
        ("osver", profile.osver),
        ("channel", profile.channel),
    ] {
        map.insert(k.to_string(), v.to_string());
    }
    map.entry("deviceId".into())
        .or_insert_with(|| device_id.to_string());

    let nuid = map
        .entry("_ntes_nuid".into())
        .or_insert_with(|| random_hex(16))
        .clone();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    map.entry("_ntes_nnid".into())
        .or_insert_with(|| format!("{nuid},{now_ms}"));
    map.entry("WNMCID".into())
        .or_insert_with(|| format!("{}.{}.01.0", random_alpha(6), now_ms));
    map.entry("NMTID".into()).or_insert_with(|| random_hex(8));

    map.iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("; ")
}

fn random_hex(bytes: usize) -> String {
    let mut state = seed();
    (0..bytes * 2)
        .map(|_| {
            state = next(state);
            b"0123456789abcdef"[(state & 0xF) as usize] as char
        })
        .collect()
}

fn random_alpha(n: usize) -> String {
    let mut state = seed();
    (0..n)
        .map(|_| {
            state = next(state);
            b"abcdefghijklmnopqrstuvwxyz"[(state % 26) as usize] as char
        })
        .collect()
}

fn seed() -> u64 {
    let t = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0);
    t ^ ((std::process::id() as u64) << 32) ^ 0x9E37_79B9_7F4A_7C15
}

fn next(mut x: u64) -> u64 {
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    x
}

/// 52 位十六进制设备 id, 与官方客户端形态一致.
pub fn new_device_id() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let mut state = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0)
        ^ (std::process::id() as u64) << 32;
    let mut out = String::with_capacity(52);
    const HEX: &[u8] = b"0123456789ABCDEF";
    // xorshift64*, 不引入 rand 依赖
    for _ in 0..52 {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out.push(HEX[(state & 0xF) as usize] as char);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmpdir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!("ncm-test-{}-{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&p);
        p
    }

    #[test]
    fn device_cookie_is_seeded_and_preserved() {
        let merged = merge_device_cookie("", "", "ABC");
        assert!(merged.contains("deviceId=ABC"), "{merged}");
        assert!(merged.contains("os=pc"), "{merged}");
        assert!(merged.contains("_ntes_nuid="), "{merged}");
        assert!(merged.contains("WNMCID="), "{merged}");
        // 再合并一次不能换指纹
        let again = merge_device_cookie(&merged, "", "ABC");
        assert_eq!(again, merged);
        // 登录 cookie 覆盖且不破坏指纹
        let logged = merge_device_cookie(&merged, "MUSIC_U=x; os=pc", "ABC");
        assert!(logged.contains("MUSIC_U=x"));
        assert!(logged.contains("_ntes_nuid="));
    }

    #[test]
    fn extract_login_cookie_keeps_only_credentials() {
        let all = "MUSIC_U=u; __csrf=c; JSESSIONID-WYYY=j; deviceId=D; _ntes_nuid=n; os=android";
        let only = extract_login_cookie(all);
        assert_eq!(only, "MUSIC_U=u; __csrf=c; JSESSIONID-WYYY=j");
    }

    #[test]
    fn account_book_roundtrip_and_switch() {
        let dir = tmpdir("accounts");
        let store = IdentityStore::open(&dir).unwrap();
        #[cfg(target_vendor = "apple")]
        attach_apple_fake(&store, Arc::new(FakeStore::new()));
        let mut book = store.load_accounts().unwrap();
        assert!(book.accounts.is_empty());

        book.upsert(StoredAccount {
            user_id: 1,
            nickname: "A".into(),
            avatar_url: None,
            vip: false,
            cookie: extract_login_cookie("deviceId=D; MUSIC_U=a; __csrf=1; _ntes_nuid=n"),
        });
        book.upsert(StoredAccount {
            user_id: 2,
            nickname: "B".into(),
            avatar_url: Some("http://avatar".into()),
            vip: true,
            cookie: "MUSIC_U=b".into(),
        });
        // 只存登录凭据, 设备指纹不进账号簿
        assert!(book.accounts[0].cookie.contains("MUSIC_U=a"));
        assert!(!book.accounts[0].cookie.contains("deviceId"));
        store.save_accounts(&book).unwrap();

        let mut reloaded = store.load_accounts().unwrap();
        assert_eq!(reloaded.accounts.len(), 2);
        assert_eq!(reloaded.active, Some(2), "最后一次 upsert 的账号是当前账号");

        let switched = reloaded.switch(1).expect("已保存的账号应能直接切换");
        assert_eq!(switched.nickname, "A");
        assert_eq!(reloaded.active, Some(1));
        assert!(reloaded.switch(999).is_none());

        assert!(reloaded.remove(2));
        assert_eq!(reloaded.accounts.len(), 1);
        assert!(reloaded.find(2).is_none());
    }

    #[test]
    fn logout_clears_credentials_but_keeps_fingerprint() {
        let cookie = "MUSIC_U=secret; __csrf=abc; JSESSIONID-WYYY=x; deviceId=DEV;                       _ntes_nuid=aa; _ntes_nnid=aa,1; WNMCID=w; NMTID=n; os=android";
        let out = clear_login_cookie(cookie);
        for gone in ["MUSIC_U", "__csrf", "JSESSIONID-WYYY"] {
            assert!(!out.contains(gone), "{gone} 还在: {out}");
        }
        for kept in [
            "deviceId=DEV",
            "_ntes_nuid=aa",
            "_ntes_nnid=aa,1",
            "WNMCID=w",
            "NMTID=n",
            "os=android",
        ] {
            assert!(out.contains(kept), "{kept} 丢了: {out}");
        }
        // 清完之后再合并一次(等价于 App 重启加载), 指纹不能变
        let reloaded = merge_device_cookie_with(&out, "", "DEV", &ANDROID_PROFILE);
        assert!(reloaded.contains("deviceId=DEV"));
        assert!(reloaded.contains("_ntes_nuid=aa"));
        assert!(!reloaded.contains("MUSIC_U"));
    }

    #[test]
    fn profile_declares_matching_os_fields() {
        let android =
            merge_device_cookie_with("", "MUSIC_U=x; os=web; appver=1", "DEV", &ANDROID_PROFILE);
        assert!(android.contains("os=android"), "{android}");
        assert!(android.contains("appver=8.20.20.231215173437"), "{android}");
        assert!(android.contains("channel=xiaomi"), "{android}");
        // 登录凭据与设备指纹都不能被形态覆盖冲掉
        assert!(android.contains("MUSIC_U=x"), "{android}");
        assert!(android.contains("deviceId=DEV"), "{android}");

        let desktop = merge_device_cookie_with("", "", "DEV", &DESKTOP_PROFILE);
        assert!(desktop.contains("os=pc"), "{desktop}");
        assert!(desktop.contains("appver=3.1.17.204416"), "{desktop}");
        assert!(desktop.contains("channel=netease"), "{desktop}");
    }

    #[test]
    fn stale_desktop_identity_migrates_to_android() {
        let existing = "os=pc; appver=3.0.6; osver=10.0.19045; channel=netease; deviceId=DEV;                         _ntes_nuid=aa; WNMCID=w; MUSIC_U=keepme";
        let migrated = merge_device_cookie_with(existing, "", "DEV", &ANDROID_PROFILE);
        assert!(migrated.contains("os=android"), "{migrated}");
        assert!(!migrated.contains("os=pc"), "{migrated}");
        assert!(
            migrated.contains("appver=8.20.20.231215173437"),
            "{migrated}"
        );
        // 指纹与凭据原样保留
        assert!(migrated.contains("_ntes_nuid=aa"), "{migrated}");
        assert!(migrated.contains("WNMCID=w"), "{migrated}");
        assert!(migrated.contains("MUSIC_U=keepme"), "{migrated}");
        assert!(migrated.contains("deviceId=DEV"), "{migrated}");
    }

    #[test]
    fn platform_profile_ua_matches_os() {
        let a = platform_profile();
        if a.os == "android" {
            assert!(a.ua.contains("Android"), "{}", a.ua);
        } else {
            assert!(a.ua.contains("NeteaseMusicDesktop"), "{}", a.ua);
        }
    }

    /// UA 里 `NeteaseMusic/<版本>/...` 的版本段是 CDN/风控识别客户端的关键.
    /// 升级客户端版本时**只改 identity.rs 这一处**: 播放器(Android ExoPlayer)通过 FFI
    /// 拿同一串(P-21), 这里断言"版本号形态还在", 免得有人手改成没有版本号或带空白的串,
    /// 让 CDN 侧静默降权(表现为偶发 403/试听).
    #[test]
    fn playback_ua_carries_client_version() {
        fn version_token(ua: &str) -> &str {
            let (_, rest) = ua
                .split_once("NeteaseMusic")
                .unwrap_or_else(|| panic!("UA 必须自称 NeteaseMusic 客户端: {ua}"));
            let (_, rest) = rest
                .split_once('/')
                .unwrap_or_else(|| panic!("UA 缺版本号段(.../x.y.z.build): {ua}"));
            let end = rest
                .find(|c: char| !(c.is_ascii_digit() || c == '.'))
                .unwrap_or(rest.len());
            &rest[..end]
        }

        for profile in [&ANDROID_PROFILE, &DESKTOP_PROFILE] {
            let ua = profile.ua;
            assert_eq!(ua.trim(), ua, "UA 两端不许有空白: {ua}");
            assert!(!ua.is_empty(), "UA 不许为空");
            let version = version_token(ua);
            assert!(
                version.as_bytes().first().is_some_and(u8::is_ascii_digit),
                "版本号必须以数字开头: {version} (来自 {ua})"
            );
            assert!(
                version.matches('.').count() >= 3,
                "版本号至少要 4 段(x.y.z.build): {version} (来自 {ua})"
            );
        }
        // 安卓 UA 还要带 build 指纹段: 只有 Dalvik/ 前缀的串会被 CDN 当成非官方客户端
        assert!(
            ANDROID_PROFILE.ua.contains("Dalvik/") && ANDROID_PROFILE.ua.contains("Build/"),
            "{}",
            ANDROID_PROFILE.ua
        );
    }

    #[test]
    fn device_id_is_stable_across_reloads() {
        let dir = tmpdir("stable");
        let store = IdentityStore::open(&dir).unwrap();
        let a = store.load_or_create().unwrap();
        let b = store.load_or_create().unwrap();
        assert_eq!(a.device_id, b.device_id);
        assert_eq!(a.device_id.len(), 52);
        assert!(!a.is_logged_in());
    }

    /// 迁移: 旧凭据搬进可用后端（Apple 用内存替身，其它平台走同意门）。
    #[test]
    fn migration_moves_cleartext_into_store_and_keeps_skeleton() {
        let dir = tmpdir("migrate-consent");
        let store = IdentityStore::open(&dir).unwrap();
        // 造旧明文数据(v0.5.3 形态): identity.json 全量 cookie + accounts.json
        let legacy = Session {
            cookie: "MUSIC_U=old_secret; __csrf=c9; deviceId=DEV; _ntes_nuid=aa; os=pc".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &legacy);
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 1001,
            nickname: "A".into(),
            avatar_url: None,
            vip: false,
            cookie: "MUSIC_U=acct_secret; __csrf=a1".into(),
        });
        fs::write(
            dir.join(ACCOUNTS_FILE),
            serde_json::to_vec_pretty(&book).unwrap(),
        )
        .unwrap();

        #[cfg(target_vendor = "apple")]
        attach_apple_fake(&store, Arc::new(FakeStore::new()));
        #[cfg(not(target_vendor = "apple"))]
        {
            let mut policy = credential_store::CredentialPolicy::load(&dir);
            policy.plaintext_consent = true;
            policy.save(&dir).unwrap();
            store.set_credential_backend(
                Some(Arc::new(credential_store::FileStore::new(&dir))),
                CredentialStatus::PlaintextConsented { migrated: false },
            );
        }
        let migrated = store.migrate_legacy_cleartext().unwrap();
        assert!(migrated);

        // 后端里是凭据
        let creds = store.credential_backend().unwrap();
        assert_eq!(
            creds.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=old_secret; __csrf=c9")
        );
        assert_eq!(
            creds.get(CredentialKey::Account(1001)).unwrap().as_deref(),
            Some("MUSIC_U=acct_secret; __csrf=a1")
        );

        // identity.json 只剩设备指纹(骨架), 不再含登录键
        let on_disk = fs::read_to_string(store.path()).unwrap();
        assert!(!on_disk.contains("old_secret"), "{on_disk}");
        assert!(!on_disk.contains("MUSIC_U"), "{on_disk}");
        assert!(on_disk.contains("deviceId"), "{on_disk}");

        // accounts.json 元数据保留、cookie 清空
        let book_raw = fs::read_to_string(dir.join("accounts.json")).unwrap();
        assert!(!book_raw.contains("acct_secret"), "{book_raw}");
        assert!(book_raw.contains("\"user_id\": 1001"), "{book_raw}");
        assert!(book_raw.contains("A"), "{book_raw}");

        // 迁移标记已写
        assert!(credential_store::CredentialPolicy::load(&dir).migrated);
        // 二次调用幂等
        assert!(!store.migrate_legacy_cleartext().unwrap());

        // 加载回路: 会话/账号簿凭据从 store 回填, 登录态完整
        let reloaded = store.load_or_create().unwrap();
        assert!(reloaded.is_logged_in());
        assert!(reloaded.cookie.contains("MUSIC_U=old_secret"));
        assert!(reloaded.cookie.contains("deviceId=DEV"));
        let book2 = store.load_accounts().unwrap();
        assert_eq!(book2.accounts[0].cookie, "MUSIC_U=acct_secret; __csrf=a1");
    }

    /// 迁移: 无后端且未同意 → 保留明文原样, 不阻塞, 状态可上报.
    // Apple 的反向断言见 apple_fail_closed_migration_scrubs_all_accounts_without_backend。
    #[cfg(not(target_vendor = "apple"))]
    #[test]
    fn migration_without_backend_keeps_cleartext_and_reports() {
        let dir = tmpdir("migrate-none");
        let store = IdentityStore::open(&dir).unwrap();
        let legacy = Session {
            cookie: "MUSIC_U=keepme; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        store.save(&legacy).unwrap();
        store.set_credential_backend(
            None,
            CredentialStatus::PlaintextFallback {
                reason: "测试: 未同意".into(),
            },
        );
        let migrated = store.migrate_legacy_cleartext().unwrap();
        assert!(!migrated);
        // 明文原样
        let raw = fs::read_to_string(store.path()).unwrap();
        assert!(raw.contains("MUSIC_U=keepme"), "{raw}");
        assert!(matches!(
            store.credential_status(),
            CredentialStatus::PlaintextFallback { .. }
        ));
    }

    // ---------------- 启动恢复/防误删回归(2026-12-21) ----------------

    struct FakeStore {
        inner: Mutex<std::collections::BTreeMap<String, String>>,
        get_err: bool,
        put_err: bool,
        fail_put: Mutex<Option<CredentialKey>>,
        remove_err: bool,
        removed: Mutex<Vec<String>>,
    }

    impl FakeStore {
        fn new() -> Self {
            Self {
                inner: Mutex::new(std::collections::BTreeMap::new()),
                get_err: false,
                put_err: false,
                fail_put: Mutex::new(None),
                remove_err: false,
                removed: Mutex::new(Vec::new()),
            }
        }
        fn with_get_err(mut self) -> Self {
            self.get_err = true;
            self
        }
        fn with_remove_err(mut self) -> Self {
            self.remove_err = true;
            self
        }
        fn with_put_err(mut self) -> Self {
            self.put_err = true;
            self
        }
        fn seed(&self, key: CredentialKey, value: &str) {
            lock_ignore_poison(&self.inner).insert(key.id(), value.to_string());
        }
        fn value(&self, key: CredentialKey) -> Option<String> {
            lock_ignore_poison(&self.inner).get(&key.id()).cloned()
        }
    }

    impl CredentialStore for FakeStore {
        fn put(
            &self,
            key: CredentialKey,
            secret: &str,
        ) -> Result<(), crate::credential_store::CredentialError> {
            let failed = lock_ignore_poison(&self.fail_put).take_if(|k| *k == key);
            if self.put_err || failed.is_some() {
                return Err(crate::credential_store::CredentialError::Backend(
                    "put err".into(),
                ));
            }
            lock_ignore_poison(&self.inner).insert(key.id(), secret.to_string());
            Ok(())
        }
        fn get(
            &self,
            key: CredentialKey,
        ) -> Result<Option<String>, crate::credential_store::CredentialError> {
            if self.get_err {
                return Err(crate::credential_store::CredentialError::Unavailable(
                    "get err".into(),
                ));
            }
            Ok(lock_ignore_poison(&self.inner).get(&key.id()).cloned())
        }
        fn remove(
            &self,
            key: CredentialKey,
        ) -> Result<(), crate::credential_store::CredentialError> {
            lock_ignore_poison(&self.removed).push(key.id());
            if self.remove_err {
                return Err(crate::credential_store::CredentialError::Unavailable(
                    "remove err".into(),
                ));
            }
            lock_ignore_poison(&self.inner).remove(&key.id());
            Ok(())
        }
        fn available(&self) -> Result<(), crate::credential_store::CredentialError> {
            Ok(())
        }
    }

    fn attach_fake(store: &IdentityStore, fake: std::sync::Arc<FakeStore>) {
        store.set_credential_backend(
            Some(fake),
            CredentialStatus::Secure {
                backend: "fake",
                migrated: false,
            },
        );
    }

    fn attach_apple_fake(store: &IdentityStore, fake: std::sync::Arc<FakeStore>) {
        store.set_credential_backend(
            Some(fake),
            CredentialStatus::Secure {
                backend: credential_store::BACKEND_APPLE_KEYCHAIN,
                migrated: false,
            },
        );
    }

    fn write_identity(dir: &Path, session: &Session) {
        fs::create_dir_all(dir).unwrap();
        fs::write(
            dir.join(IDENTITY_FILE),
            serde_json::to_vec_pretty(session).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn identity_missing_restores_backend_session() {
        let dir = tmpdir("restore-session");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new());
        fake.seed(CredentialKey::Session, "MUSIC_U=secret; __csrf=1");
        attach_fake(&store, fake.clone());

        let loaded = store.load_or_create().unwrap();
        assert!(
            loaded.is_logged_in(),
            "identity.json 缺失时也必须从后端恢复登录"
        );
        assert!(
            loaded.cookie.contains("MUSIC_U=secret"),
            "{}",
            loaded.cookie
        );
        let stored = fake.value(CredentialKey::Session).unwrap_or_default();
        assert!(stored.contains("MUSIC_U=secret"), "{stored}");
        assert!(stored.contains("__csrf=1"), "{stored}");
        assert!(
            lock_ignore_poison(&fake.removed).is_empty(),
            "初始化不得删除凭据"
        );
    }

    #[test]
    fn missing_session_falls_back_to_active_account_with_metadata() {
        let dir = tmpdir("restore-account");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new());
        // 账号簿骨架: active=42, 元数据在文件, 凭据在 Account(42)
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 42,
            nickname: "小明".into(),
            avatar_url: Some("http://avatar".into()),
            vip: true,
            cookie: String::new(),
        });
        store.save_accounts(&book).unwrap();
        fake.seed(CredentialKey::Account(42), "MUSIC_U=acct42; __csrf=a");
        attach_fake(&store, fake.clone());
        let anon = Session {
            cookie: merge_device_cookie("", "", "DEV"),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &anon);

        let loaded = store.load_or_create().unwrap();
        assert!(loaded.is_logged_in());
        assert!(
            loaded.cookie.contains("MUSIC_U=acct42"),
            "{}",
            loaded.cookie
        );
        let profile = loaded.profile.expect("应从 active 账号恢复资料元数据");
        assert_eq!(profile.user_id, 42);
        assert_eq!(profile.nickname, "小明");
        assert_eq!(profile.avatar_url.as_deref(), Some("http://avatar"));
        assert!(profile.vip);
    }

    #[test]
    fn backend_read_error_never_deletes_credentials() {
        let dir = tmpdir("read-err");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new().with_get_err());
        fake.seed(CredentialKey::Session, "MUSIC_U=keep; __csrf=1");
        attach_fake(&store, fake.clone());
        let anon = Session {
            cookie: merge_device_cookie("", "", "DEV"),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &anon);

        let loaded = store.load_or_create().unwrap();
        assert!(!loaded.is_logged_in(), "后端读错时本次按未登录");
        assert_eq!(
            fake.value(CredentialKey::Session).as_deref(),
            Some("MUSIC_U=keep; __csrf=1")
        );

        // 普通 save(无登录键)也不得调用 remove 删掉已有凭据
        store.save(&loaded).unwrap();
        assert_eq!(
            fake.value(CredentialKey::Session).as_deref(),
            Some("MUSIC_U=keep; __csrf=1")
        );
        assert!(
            lock_ignore_poison(&fake.removed).is_empty(),
            "普通 save 不得删凭据"
        );
    }

    /// fail-closed 安全后端(Apple Keychain 可用/被锁定): 只信任后端, 旧内联明文被清除。
    #[test]
    fn conflicting_inline_and_backend_logins_follow_credential_policy() {
        let dir = tmpdir("inline-wins-secure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new());
        fake.seed(CredentialKey::Session, "MUSIC_U=old_backend");
        attach_apple_fake(&store, fake.clone());
        // 明文回退写入的 identity.json 带较新的登录键
        let plaintext = Session {
            cookie: "MUSIC_U=fresh_plain; __csrf=p; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &plaintext);

        // fail-closed 后端不看旧内联明文（与平台无关：状态由后端名/不可用态决定）。
        for _ in 0..2 {
            let loaded = store.load_or_create().unwrap();
            let stored = fake.value(CredentialKey::Session).unwrap();
            for cookie in [&loaded.cookie, &stored] {
                assert!(cookie.contains("old_backend") && !cookie.contains("fresh_plain"));
            }
            assert!(!fs::read_to_string(store.path())
                .unwrap()
                .contains("MUSIC_U"));
        }
    }

    /// 同意门文件后端(Apple Keychain 不可用 + 显式同意)与其它平台一致:
    /// 迁移/读写/重开/切号/注销正常；撤回同意后写前重检拒绝, 绝不退明文。
    #[test]
    fn consented_plaintext_fallback_works_and_never_falls_back_again() {
        let dir = tmpdir("consent-gate");
        let store = IdentityStore::open(&dir).unwrap();
        let mut policy = credential_store::CredentialPolicy::load(&dir);
        policy.plaintext_consent = true;
        policy.save(&dir).unwrap();
        store.set_credential_backend(
            Some(Arc::new(credential_store::FileStore::new(&dir))),
            CredentialStatus::PlaintextConsented { migrated: false },
        );
        // 旧明文(模拟 Keychain 不可用前留下的 identity.json / accounts.json)
        let legacy = Session {
            cookie: "MUSIC_U=fresh_plain; __csrf=p; deviceId=DEV; _ntes_nuid=n".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &legacy);
        let mut legacy_book = AccountBook::default();
        legacy_book.upsert(StoredAccount {
            user_id: 5,
            nickname: "甲".into(),
            avatar_url: None,
            vip: false,
            cookie: "MUSIC_U=acct5; __csrf=c".into(),
        });
        fs::write(
            dir.join(ACCOUNTS_FILE),
            serde_json::to_vec_pretty(&legacy_book).unwrap(),
        )
        .unwrap();

        // 迁移: 明文搬进 0600 credentials.json, 两份文件骨架脱敏
        assert!(store.migrate_legacy_cleartext().unwrap());
        assert_eq!(
            store.credential_status(),
            CredentialStatus::PlaintextConsented { migrated: true }
        );
        let identity = fs::read_to_string(store.path()).unwrap();
        assert!(
            !identity.contains("MUSIC_U") && !identity.contains("fresh_plain"),
            "{identity}"
        );
        assert!(identity.contains("deviceId") && identity.contains("DEV"));
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(
            !accounts.contains("MUSIC_U") && !accounts.contains("acct5"),
            "{accounts}"
        );
        assert!(accounts.contains("\"user_id\": 5"), "{accounts}");
        let creds = store.credential_backend().unwrap();
        assert_eq!(
            creds.get(CredentialKey::Session).unwrap().as_deref(),
            Some("MUSIC_U=fresh_plain; __csrf=p")
        );
        assert_eq!(
            creds.get(CredentialKey::Account(5)).unwrap().as_deref(),
            Some("MUSIC_U=acct5; __csrf=c")
        );

        // 重开读回: 登录态与账号簿凭据都来自同意门后端
        let reopened = IdentityStore::open(&dir).unwrap();
        reopened.set_credential_backend(
            Some(Arc::new(credential_store::FileStore::new(&dir))),
            CredentialStatus::PlaintextConsented { migrated: true },
        );
        let loaded = reopened.load_or_create().unwrap();
        assert!(loaded.is_logged_in());
        assert_eq!(loaded.device_id, "DEV");
        let book = reopened.load_accounts().unwrap();
        assert_eq!(book.accounts[0].cookie, "MUSIC_U=acct5; __csrf=c");

        // 切号与注销: 凭据全走 0600 文件后端
        let switched = reopened
            .switch_account(&loaded, 5)
            .unwrap()
            .expect("已同意的后端应允许切号");
        assert_eq!(switched.profile.as_ref().map(|p| p.user_id), Some(5));
        assert!(!fs::read_to_string(reopened.path())
            .unwrap()
            .contains("MUSIC_U"));
        let out = logout_session(&switched);
        reopened.save_logout(&out).unwrap();
        assert_eq!(creds.get(CredentialKey::Session).unwrap(), None);
        assert!(!fs::read_to_string(reopened.path())
            .unwrap()
            .contains("MUSIC_U"));

        // 撤回同意: 写前重检拒绝, 绝不退回到 identity.json / accounts.json 明文
        policy.plaintext_consent = false;
        policy.save(&dir).unwrap();
        let logged = Session {
            cookie: "MUSIC_U=again; __csrf=c; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        assert!(
            reopened.save(&logged).is_err(),
            "撤回同意后写入必须被拒"
        );
        assert!(
            reopened.save_accounts(&book).is_err(),
            "撤回同意后账号簿写入也必须被拒"
        );
        let identity = fs::read_to_string(reopened.path()).unwrap();
        assert!(
            !identity.contains("MUSIC_U") && !identity.contains("again"),
            "{identity}"
        );
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(!accounts.contains("MUSIC_U"), "{accounts}");
    }

    #[test]
    fn logout_is_the_only_path_that_removes_session_credential() {
        let dir = tmpdir("logout-only");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new());
        fake.seed(CredentialKey::Session, "MUSIC_U=secret");
        attach_fake(&store, fake.clone());

        let mut session = store.load_or_create().unwrap();
        assert!(session.is_logged_in());
        assert!(!lock_ignore_poison(&fake.removed).contains(&"session".to_string()));

        session.profile = Some(ncm_domain::Profile {
            user_id: 7,
            nickname: "A".into(),
            avatar_url: None,
            vip: false,
        });
        let login = login_session(&session, "MUSIC_U=new; __csrf=2");
        assert!(
            login.profile.is_none(),
            "新登录必须清空旧 profile, 避免分区指向旧账号"
        );

        let out = logout_session(&login);
        store.save_logout(&out).unwrap();
        assert_eq!(
            fake.value(CredentialKey::Session),
            None,
            "明确退出才删 Session 凭据"
        );
        assert!(lock_ignore_poison(&fake.removed).contains(&"session".to_string()));
    }

    #[test]
    fn load_accounts_backfills_when_file_cookie_is_only_remember_me() {
        let dir = tmpdir("accounts-backfill");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new());
        fake.seed(CredentialKey::Account(7), "MUSIC_U=real7");
        attach_fake(&store, fake);
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 7,
            nickname: "A".into(),
            avatar_url: None,
            vip: false,
            // 旧版可能把仅伴随键的非空 cookie 写进账号簿
            cookie: "__remember_me=true".into(),
        });
        let data = serde_json::to_vec_pretty(&book).unwrap();
        fs::create_dir_all(&dir).unwrap();
        fs::write(dir.join(ACCOUNTS_FILE), data).unwrap();
        let loaded = store.load_accounts().unwrap();
        assert_eq!(loaded.find(7).unwrap().cookie, "MUSIC_U=real7");
    }

    // Apple 改写骨架并留注销墓碑，见 apple_fail_closed_remove_failure_scrubs_legacy_identity。
    #[cfg(not(target_vendor = "apple"))]
    #[test]
    fn logout_remove_failure_keeps_login_state_instead_of_silent_resurrection() {
        let dir = tmpdir("logout-remove-err");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new().with_remove_err());
        fake.seed(CredentialKey::Session, "MUSIC_U=secret");
        attach_fake(&store, fake.clone());
        let session = store.load_or_create().unwrap();
        assert!(session.is_logged_in());
        let before = fs::read_to_string(store.path()).unwrap();

        let out = logout_session(&session);
        assert!(store.save_logout(&out).is_err(), "删后端失败应上抛 UI");
        // 本地骨架不应被写成已登出, 否则下次解锁会从后端旧 Session 复活登录态。
        assert_eq!(fs::read_to_string(store.path()).unwrap(), before);
        let stored = fake.value(CredentialKey::Session).unwrap_or_default();
        assert!(stored.contains("MUSIC_U=secret"), "{stored}");
    }

    // 伪造旧文件，不能借用待测的 save / save_accounts 来准备明文。
    fn legacy_files(tag: &str, with_login: bool) -> (IdentityStore, Session, AccountBook) {
        let store = IdentityStore::open(&tmpdir(tag)).unwrap();
        let companions = "__csrf=c; JSESSIONID-WYYY=j; _iuqxldmzr_=i; __remember_me=true";
        let mut session = Session {
            cookie: merge_device_cookie("", companions, "DEV"),
            device_id: "DEV".into(),
            profile: None,
        };
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 1,
            nickname: "保留资料".into(),
            avatar_url: Some("https://avatar".into()),
            vip: true,
            cookie: companions.into(),
        });
        if with_login {
            session.cookie.push_str("; MUSIC_U=session");
            book.upsert(StoredAccount {
                user_id: 2,
                cookie: "MUSIC_A=account; __csrf=c".into(),
                ..Default::default()
            });
        }
        book.upsert(StoredAccount {
            user_id: 3,
            cookie: "MUSIC_U=; MUSIC_A= ; __csrf=c".into(),
            ..Default::default()
        });
        write_identity(&store.dir, &session);
        fs::write(
            store.dir.join(ACCOUNTS_FILE),
            serde_json::to_vec(&book).unwrap(),
        )
        .unwrap();
        (store, session, book)
    }

    fn assert_apple_skeletons(store: &IdentityStore, session: &Session, book: &AccountBook) {
        let disk: Session = serde_json::from_slice(&fs::read(store.path()).unwrap()).unwrap();
        assert!(disk.device_id == session.device_id);
        assert!(extract_login_cookie(&disk.cookie).is_empty());
        for key in ["deviceId", "_ntes_nuid", "_ntes_nnid", "NMTID", "WNMCID"] {
            let pair = session
                .cookie
                .split("; ")
                .find(|p| p.starts_with(&format!("{key}=")))
                .unwrap();
            assert!(disk.cookie.split("; ").any(|p| p == pair), "{key} changed");
        }
        let accounts = fs::read(store.dir.join(ACCOUNTS_FILE)).unwrap();
        let mut expected = book.clone();
        for a in &mut expected.accounts {
            a.cookie.clear();
        }
        assert!(
            serde_json::from_slice::<serde_json::Value>(&accounts).unwrap()
                == serde_json::to_value(expected).unwrap()
        );
    }

    fn switch_fixture(tag: &str) -> (IdentityStore, Arc<FakeStore>, Session, AccountBook) {
        let store = IdentityStore::open(&tmpdir(tag)).unwrap();
        let fake = Arc::new(FakeStore::new());
        attach_apple_fake(&store, fake.clone());
        let base = store.load_or_create().unwrap();
        let mut book = AccountBook::default();
        for uid in [2, 1] {
            book.upsert(StoredAccount {
                user_id: uid,
                nickname: format!("user-{uid}"),
                avatar_url: Some(format!("avatar-{uid}")),
                vip: uid == 2,
                cookie: format!("MUSIC_U=secret-{uid}; __csrf=csrf-{uid}"),
            });
        }
        let (book, current) = prepare_switch(&base, book, 1).unwrap();
        store.save_accounts(&book).unwrap();
        store.save(&current).unwrap();
        (store, fake, current, book)
    }

    fn check_switch(
        store: &IdentityStore,
        fake: &Arc<FakeStore>,
        original: &Session,
        book: &AccountBook,
        current: &Session,
    ) {
        let (.., expected) = prepare_switch(original, book.clone(), book.active.unwrap()).unwrap();
        let restarted = IdentityStore::open(&store.dir).unwrap();
        attach_apple_fake(&restarted, fake.clone());
        for pass in [store, &restarted] {
            let restored;
            let session = if std::ptr::eq(pass, store) {
                current
            } else {
                restarted.migrate_legacy_cleartext().unwrap();
                restored = restarted.load_or_create().unwrap();
                &restored
            };
            assert!(session.is_logged_in());
            assert_eq!(session.profile, expected.profile);
            assert_eq!(session.device_id, original.device_id);
            assert_eq!(session.cookie, expected.cookie);
            assert_eq!(
                fake.value(CredentialKey::Session),
                Some(extract_login_cookie(&expected.cookie))
            );
            let disk: Session = serde_json::from_slice(&fs::read(pass.path()).unwrap()).unwrap();
            assert_eq!(disk.profile, expected.profile);
            assert_apple_skeletons(pass, original, book);
            assert_eq!(pass.load_accounts().unwrap().active, book.active);
        }
    }

    #[test]
    fn apple_switch_success_commits_and_restarts_as_target() {
        let (store, fake, original, mut book) = switch_fixture("switch-success");
        fake.seed(
            CredentialKey::Account(2),
            "MUSIC_U=secret-2; __csrf=csrf-2; deviceId=other; NMTID=other",
        );
        let next = store.switch_account(&original, 2).unwrap().unwrap();
        book.active = Some(2);
        check_switch(&store, &fake, &original, &book, &next);
    }

    #[test]
    fn apple_switch_key_failure_preserves_current_and_restart() {
        for key in [CredentialKey::Session, CredentialKey::Account(2)] {
            let (store, fake, current, book) = switch_fixture("switch-key-failure");
            *lock_ignore_poison(&fake.fail_put) = Some(key);
            assert!(store.switch_account(&current, 2).is_err());
            assert!(lock_ignore_poison(&fake.fail_put).is_none());
            check_switch(&store, &fake, &current, &book, &current);
        }
    }

    #[test]
    fn apple_switch_metadata_failure_preserves_current_and_restart() {
        for name in [IDENTITY_FILE, ACCOUNTS_FILE] {
            let (store, fake, current, book) = switch_fixture("switch-metadata-failure");
            *lock_ignore_poison(&store.fail_write) = Some(name);
            assert!(store.switch_account(&current, 2).is_err());
            assert!(lock_ignore_poison(&store.fail_write).is_none());
            check_switch(&store, &fake, &current, &book, &current);
        }
    }

    #[test]
    fn apple_switch_rejects_unknown_or_unusable_account_without_writes() {
        let (store, fake, current, book) = switch_fixture("switch-unusable");
        *lock_ignore_poison(&fake.fail_put) = Some(CredentialKey::Session);
        assert!(store.switch_account(&current, 404).unwrap().is_none());
        for cookie in [
            "",
            "__remember_me=true",
            "MUSIC_A=anon",
            "MUSIC_U= ; MUSIC_A=anon",
            "NOT_MUSIC_U=x",
        ] {
            fake.seed(CredentialKey::Account(2), cookie);
            assert!(store.switch_account(&current, 2).unwrap().is_none());
        }
        assert!(lock_ignore_poison(&fake.fail_put).take().is_some());
        check_switch(&store, &fake, &current, &book, &current);
    }

    #[test]
    fn apple_switch_failed_restore_never_exposes_previous_profile() {
        let (store, fake, current, book) = switch_fixture("switch-no-login");
        fake.remove(CredentialKey::Session).unwrap();
        fake.remove(CredentialKey::Account(1)).unwrap();
        let restarted = IdentityStore::open(&store.dir).unwrap();
        attach_apple_fake(&restarted, fake);
        restarted.migrate_legacy_cleartext().unwrap();
        let restored = restarted.load_or_create().unwrap();
        assert!(!restored.is_logged_in());
        assert!(restored.profile.is_none());
        assert_apple_skeletons(&restarted, &current, &book);
    }

    #[test]
    fn apple_switch_active_fallback_replaces_stale_profile() {
        let (store, fake, current, mut book) = switch_fixture("switch-active");
        fake.remove(CredentialKey::Session).unwrap();
        book.active = Some(2);
        store.save_accounts(&book).unwrap();
        let restored = store.load_or_create().unwrap();
        check_switch(&store, &fake, &current, &book, &restored);
    }

    fn write_marker(store: &IdentityStore, marker: &SwitchMarker) {
        fs::write(
            store.dir.join(SWITCH_MARKER_FILE),
            serde_json::to_vec(marker).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn apple_switch_crash_before_commit_restores_previous_account() {
        let (store, fake, current, book) = switch_fixture("switch-crash-before");
        let (target_book, next) = prepare_switch(&current, book.clone(), 2).unwrap();
        write_marker(
            &store,
            &SwitchMarker {
                target: 2,
                previous_active: Some(1),
                previous_profile: current.profile.clone(),
            },
        );
        // 模拟已写完目标 profile/active，但 Session 仍属于旧账号。
        let mut skeleton = next.clone();
        skeleton.cookie = clear_login_cookie(&next.cookie);
        store.save_skeleton(&skeleton).unwrap();
        let mut target_skeleton = target_book.clone();
        for account in &mut target_skeleton.accounts {
            account.cookie.clear();
        }
        store.write_accounts_skeleton(&target_skeleton).unwrap();

        let restarted = IdentityStore::open(&store.dir).unwrap();
        attach_apple_fake(&restarted, fake.clone());
        restarted.migrate_legacy_cleartext().unwrap();
        let restored = restarted.load_or_create().unwrap();
        assert!(!restarted.dir.join(SWITCH_MARKER_FILE).exists());
        check_switch(&restarted, &fake, &current, &book, &restored);
    }

    #[test]
    fn apple_switch_crash_after_commit_finishes_target_profile() {
        let (store, fake, current, mut book) = switch_fixture("switch-crash-after");
        book.active = Some(2);
        let mut skeleton_book = book.clone();
        for account in &mut skeleton_book.accounts {
            account.cookie.clear();
        }
        store.write_accounts_skeleton(&skeleton_book).unwrap();
        // 使用真正的切号写入格式：Session 有默认伴随键。
        let (_, next) = prepare_switch(&current, book.clone(), 2).unwrap();
        fake.seed(CredentialKey::Session, &extract_login_cookie(&next.cookie));
        write_marker(
            &store,
            &SwitchMarker {
                target: 2,
                previous_active: Some(1),
                previous_profile: current.profile.clone(),
            },
        );

        let restarted = IdentityStore::open(&store.dir).unwrap();
        attach_apple_fake(&restarted, fake.clone());
        restarted.migrate_legacy_cleartext().unwrap();
        let restored = restarted.load_or_create().unwrap();
        assert!(!restarted.dir.join(SWITCH_MARKER_FILE).exists());
        check_switch(&restarted, &fake, &current, &book, &restored);
    }

    #[test]
    fn apple_switch_locked_restart_preserves_marker_until_retry() {
        let (store, fake, current, mut book) = switch_fixture("switch-locked");
        let next = store.switch_account(&current, 2).unwrap().unwrap();
        book.active = Some(2);
        write_marker(
            &store,
            &SwitchMarker {
                target: 2,
                previous_active: Some(1),
                previous_profile: current.profile.clone(),
            },
        );
        let restart = IdentityStore::open(&store.dir).unwrap();
        attach_apple_fake(&restart, Arc::new(FakeStore::new().with_get_err()));
        assert!(restart.load_or_create().is_err());
        assert!(restart.dir.join(SWITCH_MARKER_FILE).exists());
        assert_eq!(restart.identity_profile_on_disk().unwrap(), next.profile);
        assert_apple_skeletons(&restart, &current, &book);
        check_switch(&store, &fake, &current, &book, &next);
        assert!(!restart.dir.join(SWITCH_MARKER_FILE).exists());
    }

    #[test]
    fn apple_switch_anonymous_credentials_do_not_restore_profile() {
        for key in [CredentialKey::Session, CredentialKey::Account(1)] {
            let (store, fake, _, _) = switch_fixture("switch-anon");
            fake.remove(CredentialKey::Session).unwrap();
            fake.seed(key, "MUSIC_A=guest");
            let restored = store.load_or_create().unwrap();
            assert!(restored.profile.is_none());
            assert!(!restored.is_logged_in());
        }
    }

    fn no_apple_backend(store: &IdentityStore) {
        store.set_credential_backend(
            None,
            CredentialStatus::AppleKeychainUnavailable {
                reason: "测试: locked".into(),
            },
        );
    }

    #[test]
    fn apple_companions_scrubbed_without_credential_writes() {
        let (store, session, book) = legacy_files("apple-companions", false);
        let fake = Arc::new(FakeStore::new().with_put_err());
        fake.seed(CredentialKey::Session, "MUSIC_U=previous");
        attach_apple_fake(&store, fake.clone());
        assert!(!store.migrate_legacy_cleartext().unwrap());
        assert_apple_skeletons(&store, &session, &book);
        store.save(&session).unwrap();
        store.save_accounts(&book).unwrap();
        assert_apple_skeletons(&store, &session, &book);
        assert!(fake.value(CredentialKey::Session).as_deref() == Some("MUSIC_U=previous"));
        assert!(!store.credential_status().migrated());
    }

    #[test]
    fn apple_migration_scrubs_mixed_accounts_and_keeps_device() {
        let (store, session, book) = legacy_files("apple-mixed", true);
        let fake = Arc::new(FakeStore::new());
        attach_apple_fake(&store, fake.clone());
        assert!(store.migrate_legacy_cleartext().unwrap());
        assert_apple_skeletons(&store, &session, &book);
        assert!(fake.value(CredentialKey::Session) == Some(extract_login_cookie(&session.cookie)));
        assert!(
            fake.value(CredentialKey::Account(2)) == Some(book.find(2).unwrap().cookie.clone())
        );
        assert!(fake.value(CredentialKey::Account(1)).is_none());
        assert!(fake.value(CredentialKey::Account(3)).is_none());
        assert!(store.credential_status().migrated());
        store.save_accounts(&book).unwrap();
        assert_apple_skeletons(&store, &session, &book);
    }

    #[test]
    fn apple_migration_put_failure_scrubs_mixed_accounts_and_keeps_device() {
        let (store, session, book) = legacy_files("apple-mixed-failure", true);
        attach_apple_fake(&store, Arc::new(FakeStore::new().with_put_err()));
        assert!(store.migrate_legacy_cleartext().is_err());
        assert_apple_skeletons(&store, &session, &book);
        assert!(!credential_store::CredentialPolicy::load(&store.dir).migrated);
        assert!(matches!(
            store.credential_status(),
            CredentialStatus::AppleKeychainUnavailable { .. }
        ));
    }

    #[test]
    fn apple_save_put_failure_scrubs_mixed_accounts_and_keeps_device() {
        let (store, session, book) = legacy_files("apple-save-mixed-failure", true);
        attach_apple_fake(&store, Arc::new(FakeStore::new().with_put_err()));
        assert!(store.save_accounts(&book).is_err());
        assert_apple_skeletons(&store, &session, &book);
        fs::write(
            store.dir.join(ACCOUNTS_FILE),
            serde_json::to_vec(&book).unwrap(),
        )
        .unwrap();
        assert!(store.save(&session).is_err());
        assert_apple_skeletons(&store, &session, &book);
    }

    #[test]
    fn apple_without_backend_scrubs_mixed_accounts_and_keeps_device() {
        let (store, session, book) = legacy_files("apple-mixed-no-backend", true);
        no_apple_backend(&store);
        assert!(store.migrate_legacy_cleartext().is_err());
        assert_apple_skeletons(&store, &session, &book);
        assert!(store.save_accounts(&book).is_err());
        assert_apple_skeletons(&store, &session, &book);
        assert!(store.save(&session).is_err());
        assert_apple_skeletons(&store, &session, &book);
    }

    #[test]
    fn apple_without_backend_saves_anonymous_skeletons() {
        let (store, session, book) = legacy_files("apple-anon-no-backend", false);
        no_apple_backend(&store);
        store.save(&session).unwrap();
        assert_apple_skeletons(&store, &session, &book);
        store.save_accounts(&book).unwrap();
        assert_apple_skeletons(&store, &session, &book);
    }

    #[cfg(not(target_vendor = "apple"))]
    #[test]
    fn non_apple_put_failure_preserves_legacy_fallback() {
        let (store, session, book) = legacy_files("non-apple-put-failure", true);
        attach_fake(&store, Arc::new(FakeStore::new().with_put_err()));
        assert!(!store.migrate_legacy_cleartext().unwrap());
        store.save(&session).unwrap();
        store.save_accounts(&book).unwrap();
        assert!(matches!(
            store.credential_status(),
            CredentialStatus::PlaintextFallback { .. }
        ));
        let disk: Session = serde_json::from_slice(&fs::read(store.path()).unwrap()).unwrap();
        assert!(disk.cookie == session.cookie && disk.device_id == session.device_id);
        let raw = fs::read(store.dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(
            serde_json::from_slice::<serde_json::Value>(&raw).unwrap()
                == serde_json::to_value(book).unwrap()
        );
    }

    #[test]
    fn apple_fail_closed_put_failure_scrubs_identity_and_accounts() {
        let dir = tmpdir("apple-put-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new().with_put_err());
        store.set_credential_backend(
            Some(fake),
            CredentialStatus::AppleKeychainUnavailable {
                reason: "测试: Keychain locked".into(),
            },
        );
        let session = Session {
            cookie: "MUSIC_U=secret; __csrf=c; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        assert!(store.save(&session).is_err());
        let identity = fs::read_to_string(store.path()).unwrap();
        assert!(!identity.contains("MUSIC_U") && !identity.contains("secret"));
        assert!(identity.contains("DEV"));

        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 9,
            nickname: "仍保留".into(),
            avatar_url: None,
            vip: true,
            cookie: "MUSIC_U=account-secret".into(),
        });
        assert!(store.save_accounts(&book).is_err());
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(!accounts.contains("account-secret") && !accounts.contains("MUSIC_U"));
        assert!(accounts.contains("仍保留"));
    }

    #[test]
    fn apple_fail_closed_remove_failure_scrubs_legacy_identity() {
        let dir = tmpdir("apple-remove-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let fake = std::sync::Arc::new(FakeStore::new().with_remove_err());
        fake.seed(CredentialKey::Session, "MUSIC_U=secret; __csrf=1");
        store.set_credential_backend(
            Some(fake.clone()),
            CredentialStatus::AppleKeychainUnavailable {
                reason: "测试: Keychain locked".into(),
            },
        );
        let legacy = Session {
            cookie: "MUSIC_U=secret; __csrf=1; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &legacy);
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 5,
            nickname: "注销后仍保留".into(),
            avatar_url: None,
            vip: false,
            cookie: "MUSIC_U=account-secret".into(),
        });
        fs::write(
            dir.join(ACCOUNTS_FILE),
            serde_json::to_vec_pretty(&book).unwrap(),
        )
        .unwrap();
        assert!(store.save_logout(&legacy).is_err());
        let identity = fs::read_to_string(store.path()).unwrap();
        assert!(!identity.contains("MUSIC_U") && !identity.contains("secret"));
        assert!(identity.contains("DEV"));
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(!accounts.contains("account-secret") && !accounts.contains("MUSIC_U"));
        assert!(accounts.contains("注销后仍保留"));
        assert!(credential_store::CredentialPolicy::load(&dir).session_logout_pending);

        // The failed delete left the backend item in place, but a restart must
        // honor the tombstone instead of silently restoring that old session.
        let restarted = IdentityStore::open(&dir).unwrap();
        attach_apple_fake(&restarted, fake);
        let restored = restarted.load_or_create().unwrap();
        assert!(!restored.is_logged_in());
        assert_eq!(restored.device_id, "DEV");
    }

    #[test]
    fn apple_fail_closed_migration_scrubs_all_accounts_without_backend() {
        let dir = tmpdir("apple-migration-all-accounts");
        let store = IdentityStore::open(&dir).unwrap();
        let legacy = Session {
            cookie: "MUSIC_U=session-secret; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &legacy);
        let mut book = AccountBook::default();
        for (user_id, secret) in [(1, "account-one-secret"), (2, "account-two-secret")] {
            book.upsert(StoredAccount {
                user_id,
                nickname: format!("账号{user_id}"),
                avatar_url: None,
                vip: false,
                cookie: format!("MUSIC_U={secret}"),
            });
        }
        fs::write(
            dir.join(ACCOUNTS_FILE),
            serde_json::to_vec_pretty(&book).unwrap(),
        )
        .unwrap();
        store.set_credential_backend(
            None,
            CredentialStatus::AppleKeychainUnavailable {
                reason: "测试: locked".into(),
            },
        );

        assert!(store.migrate_legacy_cleartext().is_err());
        let identity = fs::read_to_string(store.path()).unwrap();
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(!identity.contains("session-secret") && !identity.contains("MUSIC_U"));
        assert!(!accounts.contains("account-one-secret") && !accounts.contains("MUSIC_U"));
        assert!(!accounts.contains("account-two-secret"));
        assert!(accounts.contains("账号1") && accounts.contains("账号2"));
        assert!(identity.contains("DEV"));
    }

    #[test]
    fn apple_fail_closed_migration_scrubs_files_and_keeps_metadata() {
        let dir = tmpdir("apple-migration-failure");
        let store = IdentityStore::open(&dir).unwrap();
        let legacy = Session {
            cookie: "MUSIC_U=old-secret; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        write_identity(&dir, &legacy);
        let mut book = AccountBook::default();
        book.upsert(StoredAccount {
            user_id: 77,
            nickname: "保留资料".into(),
            avatar_url: Some("https://avatar".into()),
            vip: true,
            cookie: "MUSIC_U=account-secret".into(),
        });
        fs::write(
            dir.join(ACCOUNTS_FILE),
            serde_json::to_vec_pretty(&book).unwrap(),
        )
        .unwrap();
        store.set_credential_backend(
            None,
            CredentialStatus::AppleKeychainUnavailable {
                reason: "测试: locked".into(),
            },
        );
        assert!(store.migrate_legacy_cleartext().is_err());
        let identity = fs::read_to_string(store.path()).unwrap();
        let accounts = fs::read_to_string(dir.join(ACCOUNTS_FILE)).unwrap();
        assert!(!identity.contains("old-secret") && !identity.contains("MUSIC_U"));
        assert!(!accounts.contains("account-secret") && !accounts.contains("MUSIC_U"));
        assert!(identity.contains("DEV"));
        assert!(accounts.contains("保留资料") && accounts.contains("77"));
    }

    #[test]
    fn apple_backend_restart_restores_keychain_cookie_and_device_id() {
        let dir = tmpdir("apple-restart");
        let fake = std::sync::Arc::new(FakeStore::new());
        let first = IdentityStore::open(&dir).unwrap();
        attach_apple_fake(&first, fake.clone());
        let mut session = first.load_or_create().unwrap();
        let device_id = session.device_id.clone();
        session.cookie = merge_device_cookie(&session.cookie, "MUSIC_U=restart-secret", &device_id);
        first.save(&session).unwrap();
        let raw = fs::read_to_string(first.path()).unwrap();
        assert!(!raw.contains("restart-secret") && raw.contains(&device_id));

        let second = IdentityStore::open(&dir).unwrap();
        attach_apple_fake(&second, fake);
        let restored = second.load_or_create().unwrap();
        assert_eq!(restored.device_id, device_id);
        assert!(restored.cookie.contains("MUSIC_U=restart-secret"));
    }

    #[test]
    fn login_cookie_persists_and_device_id_kept() {
        let dir = tmpdir("cookie");
        let store = IdentityStore::open(&dir).unwrap();
        #[cfg(target_vendor = "apple")]
        attach_apple_fake(&store, Arc::new(FakeStore::new()));
        let mut s = store.load_or_create().unwrap();
        let id = s.device_id.clone();
        s.cookie = "MUSIC_U=deadbeef; os=pc".into();
        store.save(&s).unwrap();
        let loaded = store.load_or_create().unwrap();
        assert!(loaded.is_logged_in());
        assert_eq!(loaded.device_id, id);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(store.path()).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }
    }
    #[test]
    fn web_cookie_keeps_web_keys_and_drops_eapi_only_params() {
        let session = Session {
            cookie: "MUSIC_U=u; __csrf=c; MUSIC_A=a; JSESSIONID-WYYY=j; __remember_me=true; _ntes_nuid=n; NMTID=t; WNMCID=w; os=android; appver=9.1; osver=14; channel=xiaomi; deviceId=DEV".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        let web = web_cookie_for_session(&session).expect("已登录应返回 cookie");
        for kept in [
            "MUSIC_U=u",
            "__csrf=c",
            "MUSIC_A=a",
            "JSESSIONID-WYYY=j",
            "__remember_me=true",
            "_ntes_nuid=n",
            "NMTID=t",
            "WNMCID=w",
        ] {
            assert!(web.contains(kept), "{kept} 丢了: {web}");
        }
        for dropped in ["os=", "appver=", "osver=", "channel=", "deviceId="] {
            assert!(!web.contains(dropped), "{dropped} 不该进网页 cookie: {web}");
        }
    }

    #[test]
    fn web_cookie_is_none_when_not_logged_in() {
        let session = Session {
            cookie: "deviceId=DEV; _ntes_nuid=n; __remember_me=true; os=android".into(),
            device_id: "DEV".into(),
            profile: None,
        };
        assert_eq!(web_cookie_for_session(&session), None);
    }

    #[test]
    fn auth_epoch_bumps_monotonically() {
        let before = auth_epoch();
        let next = bump_auth_epoch();
        assert!(next > before, "bump 必须单调递增: {before} -> {next}");
        assert!(auth_epoch() >= next);
        let next2 = bump_auth_epoch();
        assert!(next2 > next);
    }
}
