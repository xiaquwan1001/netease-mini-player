# L10 — 网易云客户端指纹 / 风控详查（只读研究，2026-11-25）

> 2026-12-09 校订: 下文路径按迁后位置书写（`ncm-service` 的 `netease` 模块 2026-11 已拆到 `content/netease/`, 评论/社区在 `social/`）, 行号仍是当时的读数。

> 本文件即任务书要求的 `.pi/plans/audit-2026-11-25/fingerprint.md`（子代理只能写 hits 输出目录，请编排者归档到该路径）。
> 全程只读：未改 `core/**`、`ui/**`、`docs/**`，未 commit。文中无任何真实 cookie/token；设备值一律脱敏为 `***`。
> 标注约定：**〔直接证据〕**=我在代码/资料里逐字读到的；**〔解释〕**=我对证据的推断；**〔推测〕**=无证据的假设，必须真机验。

---

## Summary

D11 的判词需要修正一半：`identity.rs` 的 os/appver/osver/channel **逐个值与 vendor `util::config` 完全一致**（不是我们编的），"同一指纹内两个客户端版本号"这件事是**上游 api-enhanced 的历史债**，继承到了我们身上。真正的问题因此从"我们写错了"变成"要不要偏离上游、跟哪个版本"的**决策问题**。外部可查的实测证据表明：**跨类别**不一致（PC 字段 + iPhone UA）会显著抬高 `-460` 命中率，并被同账号 A/B 复现两次；但**同类别内子版本不一致**（3.1.17 vs 3.0.18）是否有害，目前**没有任何证据**，因此推荐「先测后改」的 B 方案（B0 观测/门禁 → B1 桌面 → B2 安卓），C 方案（整体重做派生）作为紧随其后的独立批次。

---

## 一、我们到底发了哪些指纹字段（字段一致性清单）

### 1.1 生效链路（先看清"谁在决定字段"）

| 层 | 事实 | 证据 |
|---|---|---|
| vendor 决定 `os` 档位 | `let os = get_os_config(cookie_map.get("os").unwrap_or("pc"))`，随后把 `osver/os/channel/appver/deviceId` 作为 **cookie 缺省值**注入 | `core/vendor/ncm-api/src/request.rs`（cookie 注入段）**〔直接证据〕** |
| vendor 决定 eapi `header` 对象 | `header` = `{osver, deviceId, os, appver, versioncode, mobilename, buildver, resolution, __csrf, channel, requestId, [MUSIC_U/MUSIC_A]}`，全部**优先取 cookie**，缺了才用默认值 `versioncode=140`、`mobilename=""`、`buildver=<当前 unix 秒>`、`resolution=1920x1080` | 同上 **〔直接证据〕** |
| vendor 决定 UA | eapi/api 分支 `options.ua.unwrap_or_else(|| choose_user_agent("api", "iphone"))` ⇒ **默认发 iPhone UA** `NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)` | `request.rs` eapi/api 分支 + `config.rs:72+` **〔直接证据〕** |
| 我们覆盖 UA | `Inner.ua = NCM_UA || platform_profile().ua`，注释明写"vendor 对 eapi 的默认值是 iPhone UA，与我们的 os 声明不一致，必须显式覆盖"；所有能力模块经 `make_query(&cookie,&domain,&ua)` 带上 | `ncm-service/src/content/netease/mod.rs`（`NeteaseProvider::new` / `Inner::query` / `make_query`）；抽查 `search.rs`、`account.rs`（`user_detail_raw`/`signin`/`update_signature`）全部走 `make_query` **〔直接证据〕** |
| 登录通道**不**用客户端 UA | 扫码/短信登录用独立 `qr_option(domain)`（weapi，不注入客户端 UA）⇒ 登录态是"浏览器身份"，与客户端身份分离 | `ncm-service/src/content/netease/account.rs`（`login_qr_create`/`login_qr_check`/`login_sms_send`/`login_sms_verify` 全用 `qr_option`，故意丢弃 `_ua`）**〔直接证据〕** |
| 网页/WebView 登录（Android） | 系统 WebView 默认 UA，未接管 | 本轮未逐行核对 **〔缺失证据〕** |

### 1.2 字段清单（这是交付①）

**A 组——"客户端声明"四键（必须成套，且必须与 UA 同类同版本）**

| 字段 | 桌面当前值 | 安卓当前值 | 来源 | 必须与谁一致 |
|---|---|---|---|---|
| `os` | `pc` | `android` | vendor `OS_PC`/`OS_ANDROID`，逐字复制 | UA 的类别（NeteaseMusicDesktop ↔ pc；NeteaseMusic/…Dalvik ↔ android）、`channel`、`osver` |
| `appver` | `3.1.17.204416` | `8.20.20.231215173437` | 同上 | **UA 里的版本段**（← 当前两端都不等，即 D11） |
| `osver` | `Microsoft-Windows-10-Professional-build-19045-64bit` | `14` | 同上 | UA 的 `Windows NT 10.0` / `Android 14`（当前**一致**） |
| `channel` | `netease` | `xiaomi` | 同上 | `os` 类别（desktop↔netease / android↔分发渠道） |

代码位置：`core/crates/ncm-service/src/identity.rs:39-44`（ANDROID）、`:45-52`（DESKTOP）；算上 `platform_profile()` 的 `cfg!(target_os)` 分派。vendor 真源：`core/vendor/ncm-api/src/util/config.rs:35-40`（OS_PC）、`:49-54`（OS_ANDROID）、`choose_user_agent`（第 72 行起）。**两端逐字相同〔直接证据〕**。

**B 组——设备标识（我们自己负责，纪律是"永久复用"）**

| 字段 | 当前值 | 来源 | 必须与谁一致 |
|---|---|---|---|
| `deviceId` | 52 位十六进制 | `identity.rs::new_device_id()`，落 `identity.json`，首启生成后不变 | 只要求**跨会话不变**；不要与真实硬件绑定（也不该绑） |
| `_ntes_nuid` | 16 字节 hex | 我们生成并持久化 | 被 `_ntes_nnid` 前缀引用 |
| `_ntes_nnid` | `{nuid},{unix_ms}` | 我们生成 | **前缀必须等于 `_ntes_nuid`**（合并逻辑已保证） |
| `WNMCID` | `{6 位小写字母}.{unix_ms}.01.0` | 我们生成 | 无外部约束 |
| `NMTID` | 8 字节 hex | 我们生成 | 无外部约束 |
| `WEVNSM` / `__remember_me` / `ntes_kaola_ad` | `1.0.0` / `true` / `1` | 我们硬编码 `IDENTITY_DEFAULTS` | 无外部约束 |

**C 组——登录凭据（与指纹严格分离，登出不清指纹）**

`MUSIC_U` / `MUSIC_A` / `__csrf` / `JSESSIONID-WYYY` / `_iuqxldmzr_` / `__remember_me`（`LOGIN_KEYS`）→ 存 `CredentialStore`，`identity.json` 只留骨架。**〔直接证据〕**

**D 组——eapi 加密 `header` 里我们"没管"的四个字段（新发现，D11 未提）**

| 字段 | 实际发出值 | 来源 | 一致性要求 |
|---|---|---|---|
| `versioncode` | `140` | vendor 默认值（我们 cookie 里没有） | 真实安卓客户端应为"与 appver 对应的整数"；桌面 140 恰好正确 |
| `mobilename` | 空串 | vendor 默认值 | 安卓应等于 UA 里的机型（`23013RK75C`） |
| `buildver` | **当前 unix 时间戳（10 位）** | vendor 默认值（每次请求都变！） | 安卓应等于 UA 的 `Build/...`；桌面恰好就是 unix 秒 |
| `resolution` | `1920x1080` | vendor 默认值 | 安卓不符（且我们桌面形态来自同一默认，恰好正确） |

来源：`request.rs` 的 `header_map` 构造（`cookie_map.get(k).cloned().unwrap_or_else(|| 默认)`），`identity.rs` 从不写这四项 **〔直接证据〕**。
判读 **〔解释〕**：**桌面档除版本号外整体自洽**（见 §2 的第三方实测记录，官方桌面客户端就是 `versioncode=140 / mobilename= / buildver=<unix 秒> / resolution=1920x1080`）；**安卓档这四项全是"桌面味道的默认值"**，比版本号更不像真机。

**E 组——HTTP `User-Agent`（三条并存的 UA，注意它们不属于同一信任域）**

| 用途 | 值 | 位置 | 一致性要求 |
|---|---|---|---|
| API（eapi/weapi 之外的所有调用） | 桌面 `Mozilla/5.0 (Windows NT 10.0; WOW64) … Chrome/91.0.4472.164 NeteaseMusicDesktop/3.0.18.203152`；安卓 `NeteaseMusic/9.1.65.240927161425(9001065);Dalvik/2.1.0 (Linux; U; Android 14; 23013RK75C Build/UKQ1.230804.001)` | `identity.rs` 两个 profile 的 `ua` | **必须与 A 组同类、同版本** |
| CDN 取链/图片/下载 | `Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 … Chrome/120.0.0.0 Mobile Safari/537.36`（`kImageUserAgent`） | `ui/lib/src/cover_art.dart:20-23`；下载透传在 `home/song_action_wiring.dart`（`userAgent: kImageUserAgent`）；桌面 curl 在 `ui/lib/src/platform.dart`（`desktopCurlDownloadArgs`，现已带 `Referer: https://music.163.com/`） | CDN 只要求"非 `Dart/3.x` + 带 Referer"，**不同域不要求与 A 组同源**；但同一安装对外自称两种完全不同的客户端，是可被关联的弱特征 **〔推测〕** |
| 登录网页通道 | vendor `choose_user_agent("weapi","pc")` = Mac Chrome/Edge 124 | `request.rs` weapi 分支（`qr_option` 不覆盖 ua） | 与 A 组**故意不同源**（浏览器身份），正确 |

**F 组——既有的"自检"覆盖情况**

`identity.rs` 单测 `platform_profile_ua_matches_os`（只断"UA 含 Android / 含 NeteaseMusicDesktop"）、`playback_ua_carries_client_version`（只断"版本段形如 x.y.z.build、4 段、安卓带 Dalvik/ 与 Build/"）。**没有任何断言要求 appver 的版本 == UA 的版本** ⇒ 漂移无人拦。**〔直接证据〕**

---

## 二、上游怎么定义的：有没有"桌面/移动两套指纹"，我们是否混用

1. **vendor 有 4 套 OS 档**：`OS_PC` / `OS_LINUX` / `OS_ANDROID` / `OS_IPHONE`（`config.rs:35-61`），UA 表按 `(crypto, ua_type∈{pc,android,iphone,linux})` 索引（`choose_user_agent`）。所以"两套指纹"在 vendor 里是**概念存在**的：`os` cookie 决定用哪套 OS 常量，`ua_type` 决定哪条 UA。**〔直接证据〕**
2. **vendor 自己把两套混着用了**：eapi 分支的 UA 默认值是 `("api","iphone")`，与它刚按 cookie `os` 注入的 `os=pc/android…` **天然冲突**。这是 api-enhanced 的历史默认（Node 版默认 uaType 也是 iphone）。**〔直接证据〕** 我们 `identity.rs` 顶部注释警告的就是这件事（"以前 cookie 写死 os=pc + Win10 指纹，而 vendor 对 eapi 默认发 iPhone UA"），2026-11-04 已修。
3. **我们没混用类别，只继承了版本号矛盾**：`platform_profile()` 按编译目标二选一，四键 + UA 成套覆盖；安卓 App 用安卓档，桌面用 PC 档。**没有**"桌面 JSON 被安卓复用"的路径（有单测 `stale_desktop_identity_migrates_to_android` 把旧 `os=pc` 就地纠正）。**〔直接证据〕**
4. **矛盾在上游常量本身**：`OS_PC.appver=3.1.17.204416` 与 PC UA 的 `NeteaseMusicDesktop/3.0.18.203152` 不同版本；`OS_ANDROID.appver=8.20.20.231215173437` 与安卓 UA 的 `NeteaseMusic/9.1.65.240927161425` 差一个主版本。**〔直接证据：两行常量〕**
5. **"应该同源"的正面样本（外部）**：
   - 桌面：对已安装官方客户端（Microsoft Store build 3.1.23）做 `cloudmusic.dll` 字符串分析，记录的 client build string 是 `3.1.23.204814`，UA 为 `…Windows NT 10.0; WOW64…NeteaseMusicDesktop/3.1.23.204814`，cookie/`appver` 也是 `3.1.23.204814`，并且 `versioncode=140 / mobilename= / buildver=<unix seconds> / resolution=1920x1080`、**eapi 不发 Referer**。→ **官方桌面客户端里 UA 版本 ≡ appver 版本**。〔来源：<https://github.com/XDflight/NeteaseMusicDownloader/blob/main/docs/PROTOCOL.md>〕**〔直接证据（第三方逆向记录）〕，中等置信**
   - 安卓：rooted 设备抓包记录显示 UA 形如 `NeteaseMusic/<version>(<code>);<http.agent>`，由 `NeteaseMusicUtils.J(context)/H(context)` 拼；`x-appver` 取 `CloudMusicCookieStore.getAppVer()`，**与 cookie `appver` / 包 `versionName` 同值**（例 `9.5.05`）。〔来源：<https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced/issues/174>，仅见搜索摘要，未抓全文〕**〔间接证据〕，置信中等偏低**
   - ⇒ 结论 **〔解释〕**：真实客户端的 UA 版本与 appver 是**同一来源**；我们两端都不等，安卓端差整个主版本，更像上游两次独立升级（先升 appver、后换 UA 或反之）留下的债。桌面端两个值也都偏旧（真实 Store 版已到 3.1.23，我们是 3.0.18/3.1.17）⇒ 服务端看到的是一个 1~2 年前的客户端。

---

## 三、参考 `~/coolapk-desktop-dev`：可直接照搬的规则（file:line 证据）

Coolapk 与网易云的机制不同（Token V3 签名 + 数盟 DUID），但**字段一致性治理**做得很系统，值得逐条抄。

| # | 规则 | 证据（file:line） | 我们该怎么用 |
|---|---|---|---|
| 1 | **版本号三件套必须同源，且用"参数化"而非各自硬编码**：签名内版本编码必须等于请求头版本编码，否则服务端直接回"请求验证错误" | `src-tauri/src/coolapk/auth.rs:7-8`（`// 签名中的版本编码必须与请求头一致，否则服务端会返回"请求验证错误"。` + `pub(crate) const APP_CODE: u64 = 2_610_162;`）、`auth.rs:41-46`（`get_app_token_with_app_code(app_code)`）、`client.rs:1367-1368`（`get_app_token_with_app_code(self.request_app_code()?)`）、`client.rs:1371-1372`（`// 签名必须使用实际发送的版本编码`） | 把 `appver` 与 UA 版本段都从**一个** `const VERSION_BUILD: &str`（如 `"3.1.23.204814"`）派生，任何人改版本只改一处 |
| 2 | **UA 与头字段同源于一个 `DeviceProfile`，缺省值也是"整套常量"**：`X-App-Version=16.6.5`、`X-App-Code=APP_CODE`、`X-App-Supported=APP_CODE`、`X-Api-Version=16`、`X-Sdk-Int` 取自 profile（缺省 `36`）、UA 取自 profile（缺省 `COMPATIBILITY_UA`） | `client.rs:1243-1256`（`fn build_api_clients` 的 `headers.insert(...)` 整段） | 我们的 A 组四键 + UA 应来自同一结构体（方案 C 的核心），而不是 `PlatformProfile` 里 5 个字符串字段平行写死 |
| 3 | **UA 由机型字段拼装，且把"版本-版本编码"写在同一段**：`+CoolMarket/16.6.5-2610162-universal` 里的 `16.6.5` 与 `2610162` 正是 `X-App-Version` 与 `APP_CODE`；非安卓平台**不泄漏宿主真实机型**，回落固定兼容档 | `src-tauri/src/coolapk/native_device.rs:4`（`COMPATIBILITY_UA`）、`:6`（`APP_SUFFIX`）、`:24-33`（UA format）、`:59-66`（非安卓 `DeviceProfile::default()`）、`:80-88`（单测 `non_android_uses_compatibility_profile_instead_of_host_identity`） | 我们桌面档必须继续用**固定 Win10 指纹**而不是宿主真实发行版（现在是对的）；UA 里应把版本与 build 一起生成，避免只改一半 |
| 4 | **覆盖默认值要用"替换"，不能追加**：注释明写"自定义值必须替换已有请求头，不能与默认版本一起重复发送"；`X-App-Supported` 可独立配置但"签名仍使用 X-App-Code" | `client.rs:1642`（注释）、`client.rs:1633-1678`（`apply_device_profile_with_code`，用 `headers.insert` 而非 `append`）、`client.rs:1667`（`// 支持版本可以独立配置，留空沿用请求版本号。签名仍使用 X-App-Code。`） | 我们 CDN 侧的 UA 踩过"追加而非替换"的坑（`cover_art.dart:15-19` 注释记录 `Image.network(headers:)` 会追加成 `Dart/3.x, Mozilla/...`）⇒ 同一原则，别在新代码里重犯 |
| 5 | **机型是被签名内容的一部分，必须与 UA 同步**：设备码里嵌 model/build，切机型时"保留账号/游客设备标识，只覆盖机型部分" | `client.rs`（`sync_device_code`：`device_code_with_profile(&code, &self.effective_device_profile())`）、`client.rs`（`account_device_code` → `generate_device_code_with_device_id(dev_id, model, build)`） | 等价约束：**改了 UA 里的机型/版本，就等于改了"设备身份"，不能只改一半**；这也是方案 B 要"一次只改一个方向"的原因 |
| 6 | **随机标识的生成策略：一设备一次 + 分账号隔离 + 失败节流**：DUID 游客/账号分开缓存、登录态不自动生成、失败后 60s 内不重试、生成结果要过 `auth_epoch` 校验 | `src-tauri/src/coolapk/shuzilm.rs:14-35`（`IdentityState::active_id` / `should_generate_guest`）、`client.rs`（`ensure_guest_device_identity`：`should_generate_guest(...)` + `last_failure` + 共享一次生成）、`client.rs`（`generate_device_identity_with`：`auth_epoch != epoch` ⇒ 拒绝应用） | 我们已经做对了 device_id / `_ntes_nuid` 的"永久复用、登出不清"；可补的是"生成失败不要立刻重试"与"切账号不换指纹"（后者已有 `accounts.json` 纪律） |
| 7 | **指纹/凭据头只发给官方域**：`is_coolapk_host()` 白名单，注释"登录 Cookie / App 指纹头等凭据只允许发送给酷安域，严禁携带到任意第三方域名" | `client.rs`（`fn is_coolapk_host` 及其注释） | 我们现在是对的（指纹只在 `interface.music.163.com`/`music.163.com`；CDN 只带 UA+Referer，不带 cookie）——但值得写成显式白名单函数，防止将来某个"自定义域名"开关把 cookie 带出去（`NCM_DOMAIN` 环境变量就是这样一个口子） |

**其它可抄的"风控运维"细节**：失败分类器把 `请求验证错误 / captcha / rate_limit / authentication` 分开统计并按端点限流打日志（`client.rs` `classify_api_failure` + `ApiFailureLogLimiter`，单测 `api_failure_log_tests`）——这正是我们缺的"能不能测量"的基础设施。

---

## 四、风控命中证据：哪些现象可能是"指纹自相矛盾"造成的，以及怎么区分

### 4.1 现有事实（分层，别混为一谈）

| 码 | 语义 | 现有归因 | 来源 |
|---|---|---|---|
| `-462` | `请完成验证操作` + `data.verifyUrl`（易盾 H5，`verifyType:40`） | **出口 IP / 频率层**：同一条请求，平板直连（家宽/移动）正常、经 PC 校园 NAT 出口转发的同一请求 `-462`；同一时刻 `suggestkw`/`hotdetail` 仍 200 | `.pi/memory/notes-api.md`（2026-11-23 决定性对照）**〔直接证据，本项目实测〕** |
| `-460` | `检测到您的网络环境存在风险，请稍后再试`（被第三方归类为 "cheating"/限流族，与 405/406/8821 并列） | **客户端身份不一致**（PC 字段 + iPhone UA） | sogud issue #1 / PR #27、zhangnjsd issue #10、XDflight PROTOCOL.md **〔外部实测，中等置信〕** |
| `8821` | 行为验证（易盾滑块）；eapi 原生登录族会撞 | 我们的登录改走网页 weapi 通道规避 | `notes-api.md`、`account.rs` 注释 **〔直接证据〕** |

**关键推论〔解释〕**：D11 的"指纹自相矛盾"最可能表现为 **`-460`**，**不是 `-462`**。历史上我们把 `-462` 记在指纹账上属于归因错位（`notes-api.md` 里的定性证据反而是干净的：换出口即好）。

### 4.2 外部实测强度（照抄数据，但别当定论）

- sogud/mygo-music-netease issue #1（同账号、同出口、唯一变量 `User-Agent`）：原样（UA 说 iPhone，其它头说 PC/Windows）**9 次里 5 次 `-460`**；只把 UA 换成桌面客户端 **9/9 成功**；匿名对照 iPhone UA **6/6 失败** vs 桌面 UA **6/6 成功**。<https://github.com/sogud/mygo-music-netease/issues/1>
- 同一作者 PR #27 描述：`/eapi/song/enhance/player/url/v1` 的风控拒绝 PC 载荷 + iOS UA 的混搭，`code:-460`；修复后实测播放正常。<https://github.com/sogud/mygo-music-netease/pull/27>
- zhangnjsd/mygo-music issue #10：把 `eapiUA` 改为 `…NeteaseMusicDesktop/3.1.17.204416` 后同一接口"5 次里 4 次拿不到 URL"→"10/10 200"；并记录 eapi 取链 20 次 15 次 `-460`，而 Web API `player/url/v1` 20/20 成功。<https://github.com/zhangnjsd/mygo-music/issues/10>
- himatthew/mygo-cloudmusic v0.2.18 release notes：把"错误的移动端 UA"改成桌面 CEF/Chromium UA，并补齐 `Referer/Origin/Accept`，称消除了 `-460` 诱因。<https://github.com/himatthew/mygo-cloudmusic/releases/tag/v0.2.18>
- **反面提醒**：sogud 自己在 11-12 的评论里写"这不证明服务端 `-460` 的根因或真实失败率已改善"、"拒绝具有间歇性"。⇒ 采信为"强相关、非严格因果"。

### 4.3 "是不是这条"的区分判据（可执行）

1. **换 UA 同源后仍 `-460`** ⇒ 不是版本一致性问题（同一类别内子版本差异可能无所谓）。
2. **只 eapi 取链失败、webapi/weapi 通道 200** ⇒ 身份一致性类（外部数据正是这个形状）。
3. **换出口（手机热点）即好 / 与时间强相关** ⇒ IP/频率层（`-462` 的既有结论），与指纹无关。
4. **换 deviceId 才有效** ⇒ 设备号层（但换 deviceId 违反我们的纪律，不要作为修复手段，只能作为**诊断**一次）。
5. **全接口同时失败（含 `suggestkw`/`hotdetail`）** ⇒ 出口级封禁/挑战，不是指纹。
6. **取链 200 但 `url=null` / `freeTrialInfo` 出现在非 VIP 曲** ⇒ "假通过/静默降权"候选（`identity.rs` 顶部注释警告的最坏结果）；**必须**用同账号在官方客户端对同一首歌比对才能定性 **〔推测〕**。

### 4.4 一个必须先解决的测量阻塞

`ncm-service/src/content/netease/mod.rs::map_code` 只把 `8821 | -462` 映射 `riskControl`，**`-460` 落 `internal`** ⇒ 用户看到"服务端异常"，日志里也没有 `[riskControl]` 前缀（`docs/audit/2026-11-24-error-codes.md` P2 已记同样的坑）。**在改指纹之前先补这条映射**，否则 A/B 实验根本统计不到因变量。

---

## 五、方案 A / B / C

> 三档共同前提：**改指纹 = 改"设备身份"**。因此每一档都必须遵守「一次只动一个方向」「同一 deviceId 下先做基线」「有回滚值」。

### 方案 A —— 不动（保持与 vendor 1:1）

- **改动面**：0 行代码（可选：只加一条注释说明"已知继承上游不一致"）。
- **可回滚性**：N/A。
- **必须的真机验证**：仍需 §6 的基线采样（否则永远不知道现状是几成成功率）。
- **最坏情况**：维持现状。若服务端确实按"版本不一致"抽查，我们会持续吃到间歇 `-460`，且因为我们把它映射成 `internal`，用户看到的是"服务端异常"，永远查不出来；更坏的是**假通过**（静默降权、只给试听），它比报错难查得多（`identity.rs` 注释原话）。
- **何时选 A**：真机对照证明"换 UA 版本不影响成功率"，或判断"老版本客户端反而是稳定态"（老版本被放过是常见风控策略 **〔推测〕**）。**在有基线数据前，A 是默认状态，不是推荐状态。**

### 方案 B —— 只同源化 appver + UA 版本号（最小改动，推荐，分三步）

- **B0（不改协议行为，只建测量与门禁）**：
  1. `map_code` 增 `-460 => riskControl`（附带一条单测）。
  2. `identity.rs` 增一致性单测 `profile_versions_agree_with_ua`：`appver.split('.').take(4)` 与 UA 版本段**完全相同**（先 `#[ignore]`/先只 warning 也行，取决于是否立刻修）。
  3. 启动时打一行 debug（脱敏）：`fingerprint os=… appver=… osver=… channel=… ua_ver=… deviceId=***(len)`。
  4. `ncm-cli` 增/用只读命令跑 24h 基线。
- **B1（桌面）**：UA 版本段对齐。两个候选：
  - **保守**：UA → `NeteaseMusicDesktop/3.1.17.204416`（与现有 appver 同值，改动最小，只需改 UA 一处）；
  - **激进**：`appver` 与 UA 一起升到已被第三方核实自洽的 `3.1.23.204814`（服务端是否仍接受该版本未知）。
- **B2（安卓）**：把其中一侧拉齐——推荐 **UA 9.1.65 → 8.20.20**（只改 UA，避免"升级客户端"带来的新未知），或 **appver → `9.1.65.240927161425`**（与 UA 同源，等于"升级到 9.1.65"）。
- **改动面**：`identity.rs` 两个常量的**一部分**（1~2 个字符串）+ 现有测试里 4 处硬编码期望值（`profile_declares_matching_os_fields`、`stale_desktop_identity_migrates_to_android` 分别断言 desktop/android 的 appver）+ 1~3 个新单测。**不碰 vendor、不碰 FFI、不碰 UI。**
- **可回滚性**：最高。单常量回退，一个 commit；建议在常量旁写 `// 回滚：把 ua 换回 2026-11-25 之前的串`。
- **真机验证**：§6 的 T1/T2/T3/T4/T5/T7（每步只改一个平台，各跑一轮基线 vs 改后）。
- **最坏情况**：新串被当成"未知/可疑客户端"（比"老客户端"更严），取链 `-460`/`url=null` 比例上升；或因为身份变了而 deviceId 不变，被判"设备指纹漂移"。**缓解**：一次只改 UA *或*一次只改 appver，不同时改；任何一步失败立即回滚并记录。
- **代价（必须写进代码注释）**：改了以后我们**不再与 vendor 1:1**。`identity.rs` 顶部"取值全部对齐 vendor"的注释必须改写为"结构与 os 档对齐 vendor；`appver`/UA 版本**有意偏离**上游，理由 + 外部证据 + 复测日期"，否则半年后又会有人"修回去"。

### 方案 C —— 整体重做指纹派生（单真源 + 全字段显式 + 夹具）

- **内容**：
  1. 用一个 `ClientProfile` 结构表达 `{ version, build_tag, os_family, osver, channel, device{model,brand,build,sdk,resolution}, versioncode, mobilename, buildver, resolution }`，由它**派生** `ua()`（模板拼装，不整串硬编码）、A 组四键，以及 D 组四个字段（写进 cookie 即可，vendor 会优先读 cookie ⇒ **不需要改 vendor**）。
  2. `buildver` 固定为"每安装一次的常量"而不是每次请求的时间戳（桌面档恰好等于 unix 秒，但**每次请求变**本身就是特征；XDflight 的记录是"fixed per installation"）。
  3. CDN 侧 UA/Referer 常量收敛到一处（`kImageUserAgent` 与 `kMusic163Referer` 同表），并明确"CDN 域不需要与 API 同源"的注释。
  4. 夹具：`fixtures/client_profiles.json` 存"真实客户端样本"（桌面 3.1.23 抓取记录、安卓 9.x 抓取记录），单测断言我们的派生结果与该样本**逐字段相等**（不是"形如"）。
- **改动面**：`identity.rs` 重构 + `Session`/`identity.json` 增字段（向后兼容：缺字段回落默认，老文件不炸）+ 单测/夹具 + `ncm-cli` 打印。中等，跨 2~3 个 crate。
- **可回滚性**：中等偏低。需要在代码里留"新旧两套 profile 常量 + 一个开关（环境变量或设置项）"，否则只能 revert。
- **真机验证**：§6 全套 + T8（逐字段日志比对），且**必须分平台分步上线**（先桌面、观察 72h，再安卓）。
- **最坏情况**：一次性换掉 8 个字段 = 换掉整台"设备身份"。若服务端按 `deviceId + 版本组合` 记账，会呈现"同一设备突然大变"，短期内**可能更严**（也可能更松，未知）。另外 `mobilename` 非空、`resolution` 变化是否有下游副作用（例如某接口按分辨率返回不同图片规格）未验证 **〔推测〕**。
- **何时选 C**：B 拿到数据之后；且我们确定要长期维护三端。C 的真正价值不是"更真"，而是"**以后改版本只改一处 + 单测挡住再次漂移**"——即把 D11 这类问题变成编译期/测试期问题。

### 推荐

**B（B0 → B1 → B2，三步三个 commit），C 紧随其后作为独立批次。** 理由：
1. 现有外部证据只证明"**类别**不一致（iPhone UA vs PC 字段）"有害，**没有任何证据**证明"同一类别内**子版本**不一致"有害 ⇒ B 的收益不确定，但它也最便宜、最可回滚，且 B0 顺手补上了"测量能力"与"防漂移单测"（这两项无论后面选什么都要做）。
2. C 是**结构正确**但**当下无证据支撑**的大改；先把"改一处"的能力建起来（C 的核心），把"改哪些值"留到有真机数据之后。
3. 无论选哪个，**别只改一侧**（appver 或 UA 单独动 = 从"不一致"变成"另一种不一致"，纯亏）。

---

## 六、验证手段

### 6.1 无抓包条件下我们能做的（本地，可自动化）

| 手段 | 具体做法 | 能证什么 / 不能证什么 |
|---|---|---|
| 一致性单测 | `profile_versions_agree_with_ua`（appver 与 UA 版本段逐段相等）、`osver_agrees_with_ua`（`14` ↔ `Android 14`；`build-19045` ↔ `Windows NT 10.0`）、`channel_agrees_with_os` | 能防"再次漂移"；**不能**证明服务端接受 |
| 形态单测（已有） | `platform_profile_ua_matches_os`、`playback_ua_carries_client_version`、`stale_desktop_identity_migrates_to_android` | 已覆盖"类别/形态"；缺口正是"版本" |
| 夹具比对 | 把真实样本（桌面 3.1.23 / 安卓 9.x 的抓取记录）落成 JSON，断言派生结果逐字段相等 | 能证明"我们和目标样本一致"，把"要不要跟这个版本"变成显式决策 |
| `ncm-cli` 只读探针 | `ncm-cli search hello`（会打印 `[riskControl] code=-462` 之类，v0.38.5 起）、`ncm-cli song-url <id>`；一次只读请求看是否 200 + `url!=null` | 能证明"链路活着/码是多少"；单次不能证明风控倾向，必须**多次采样** |
| 日志对比 | 启动打一行无敏感值的指纹摘要；改前/改后各留一份 | 能证明"我们发的确实是以为的那串"；`-460` 命中统计要求先修 `map_code` |
| 代码级检查 | `cargo test -p ncm-service identity`、`cargo clippy --workspace --all-targets`（0 warning 门） | 常规门禁 |

**注意**：`NCM_DOMAIN` / `NCM_UA` 两个环境变量是"给风控实验用的临时旋钮"（`mod.rs` 注释原话）。它们可以**不改代码**就做 A/B：`NCM_UA='<同源化后的串>' ncm-cli song-url <id>` —— **这是本次研究最便宜的验证路径**，建议先用它跑数据，再决定要不要改常量。风险：`NCM_UA` 只改 UA 不改 cookie `appver`，等于人为造出另一种不一致，所以采样时必须清楚自己在测哪一侧。

### 6.2 必须用户在真机上验的清单

前置（对每条都成立）：**同一账号、同一网络、同一 deviceId**；不挂 mihomo/`http(s)_proxy`（`notes-api.md` 已证明校园 NAT 出口本身会 `-462`）；每轮 20 次、曲目固定（1 首 VIP + 1 首免费 + 1 首云盘）；记录 `code` / `url!=null` / `is_trial` / 错误 kind。

| 编号 | 做什么 | 判据 |
|---|---|---|
| T1 | 取链成功率基线 vs 改后（`/eapi/song/enhance/player/url/v1`，20 次） | 成功率与 `-460` 次数变化；不看单次 |
| T2 | "假通过"探测：本应可播的曲目是否出现 `url=null` / `freeTrialInfo` / 只给 30~45s | 出现 = 静默降权候选，需 T2b 用**同账号官方客户端**放同一首歌比对 |
| T3 | `-460` / `-462` 分码统计（**必须先完成 B0 的映射修复**，否则统计不到 `-460`） | 两码分开计数，别合并 |
| T4 | Android 登录：扫码 + 短信各 3 次；登录后 `/user/playlist`、取链各 10 次 | 是否触发 `8821`；登录态是否降低 `-460` 命中（`notes-api.md`：登录后命中率低很多） |
| T5 | 桌面（Linux + Windows）：取链 10 次 + 下载 3 首（含 1 首 flac） | CDN 是否 403（应与指纹无关，用来确认"没改坏 CDN 侧"） |
| T6 | 同一 `identity.json` 连续使用 24~72h | 是否"第一天正常、第二天开始 `-460`"（身份漂移记账）**〔推测，只能真机排除〕** |
| T7 | **因果对照（最关键）**：若改后仍 `-460`，立刻**只把 UA 换回旧值、其余不动**再测 10 次 | 仍失败 ⇒ 不是这条，停止在该方向投入；变好 ⇒ 就是这条，保留改动 |
| T8 | 附日志：`identity.json` 的 `os/appver/osver/channel`（`deviceId`/`_ntes_nuid` 脱敏为 `***`）+ 实际发出的 UA 串 | 作为验证报告附件，防止"以为改了其实没生效"（例如 launch 时加载了旧的 identity.json） |

**还有一条建议加进 T7 的对照组**：用 `NCM_UA` 环境变量做"零代码 A/B"（同上判据），成本最低、可回滚最快。

---

## 七、矛盾与缺失证据

### 7.1 矛盾 / 需要记录而不是悄悄解决的

1. **D11 判词 vs 代码事实**：D11 说 `identity.rs` "自称取值全部对齐 vendor，实际不一致"。实际上**值与 vendor 逐字相同**（`config.rs:35-40`/`:49-54` vs `identity.rs:39-52`）。矛盾真正成立的是**文档层面**：文件顶部注释警告"自相矛盾的客户端最坏导致假通过"，而它自己的数据就是自相矛盾的。⇒ D11 的"保留 vendor 派生"建议依然成立，但"我们认为自己偏离了 vendor"是错误的心理模型。
2. **`-460` 的归因强度**：issue 正文斩钉截铁"`-460` 不是服务端繁忙，已定位为客户端身份不一致引起的风控"，**同一 thread 里维护者又说"这不证明服务端 -460 的根因或真实失败率已改善"**。⇒ 采信"强相关"，不采信"根因"。
3. **桌面真实版本号**：第三方文档记录官方 Store 版是 `3.1.23.204814`（2026-09），api-enhanced 仍停在 `3.1.17.204416` / UA `3.0.18.203152`。两者谁"当前"无法由我核实（我们自己没有抓包能力）⇒ **"跟哪个版本"是决策点，不是事实问题**。
4. **`-462` 与指纹**：项目 memory 有干净对照（换出口即好）指向 IP 层；外部所有"身份不一致"案例都是 `-460`。两者**不冲突**（不同码），但引用时极易混为一谈——本文件已分开处理。

### 7.2 缺失证据（无法验证的）

1. 我们**没有自己的抓包**：既没有官方 PC/安卓客户端的一条 eapi 请求头，也没有我们自己的（`ncm-cli` 也不打印实际发出的 `Cookie`/`UA`）。所有"官方长什么样"都依赖第三方记录。
2. **安卓 eapi `header` 的真实 `versioncode/mobilename/buildver/resolution` 取值未验证**：我只有 vendor 默认值 + 桌面客户端的实测值。安卓档"这四项不对"是**推断**，不是证据。
3. api-enhanced issue #174 **只看到搜索摘要**，未抓全文 ⇒ "x-appver 与 UA 同源"目前是**摘要层证据**。
4. **"子版本不一致是否有害"零证据**（外部案例全是跨类别）。
5. **假通过/静默降权无法量化**：没有指标，只能靠"同账号官方客户端对照"。
6. `-460` 目前映射为 `internal`（`map_code`），**在修掉之前任何 A/B 都测不准**。
7. Android WebView 登录用的 UA 未核对（是否与 API UA 同域、是否会被关联）。

---

## 八、来源

### Kept

- **XDflight/NeteaseMusicDownloader `docs/PROTOCOL.md`** — <https://github.com/XDflight/NeteaseMusicDownloader/blob/main/docs/PROTOCOL.md> — 最接近一手：对已安装官方桌面客户端（Store build 3.1.23）做 `cloudmusic.dll` 字符串分析 + 实测，记录 UA 逐字（版本与 appver 同值）、cookie/header 全字段与默认值、eapi 不发 Referer、节流码含 `-460`、设备标识"一安装一台机器"的取舍。**为什么重要**：它是判断"官方桌面客户端到底长什么样"的唯一可核实材料。
- **sogud/mygo-music-netease issue #1 + PR #27** — <https://github.com/sogud/mygo-music-netease/issues/1>、<https://github.com/sogud/mygo-music-netease/pull/27> — 同账号同出口、唯一变量 UA 的 A/B（5/9 失败 → 9/9 成功；匿名 6/6 → 6/6）。**为什么重要**：唯一带对照组的实测，"PC 字段 + iPhone UA"有害的直接证据。
- **zhangnjsd/mygo-music issue #10** — <https://github.com/zhangnjsd/mygo-music/issues/10> — 独立复核同一现象（5/4 → 10/10），并给出 eapi 取链 vs Web API 的对照（15/20 `-460` vs 20/20 成功）。**为什么重要**：第二个独立样本，且示范了"用通道差异定位"的方法。
- **himatthew/mygo-cloudmusic v0.2.18 release notes** — <https://github.com/himatthew/mygo-cloudmusic/releases/tag/v0.2.18> — 同方向修复（移动端 UA → 桌面 CEF UA + 补 Referer/Origin/Accept）。**为什么重要**：说明这类修法在多个项目里被独立采纳（弱但同向）。
- **api-enhanced issue #174**（搜索摘要层） — <https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced/issues/174> — 安卓 rooted 抓包：UA 由客户端代码 `NeteaseMusic/ + J(context) + ( + H(context) + ); + http.agent` 生成、`x-appver` 与 cookie `appver`/`versionName` 同值。**为什么重要**：安卓侧"UA 版本 ≡ appver"的唯一线索（置信偏低，仅摘要）。
- **本仓第一手代码**：`core/vendor/ncm-api/src/util/config.rs`、`src/request.rs`、`core/crates/ncm-service/src/identity.rs`、`src/content/netease/mod.rs`、`src/content/netease/account.rs`、`src/content/netease/search.rs`、`ui/lib/src/cover_art.dart`、`ui/lib/src/platform.dart`、`ui/lib/src/home/song_action_wiring.dart`；`.pi/memory/notes-api.md`；`docs/audit/2026-11-24-error-codes.md`。
- **coolapk 参照**：`~/coolapk-desktop-dev/src-tauri/src/coolapk/{auth.rs,client.rs,native_device.rs,shuzilm.rs}` + `README.md`（隐私段："客户端标识在每次启动时临时生成，不使用开发者或用户的固定设备指纹"）。

### Rejected / deprioritized

- **docs.rs `ncm-api-rs`**（<https://docs.rs/crate/ncm-api-rs/latest/source/src/util/config.rs>）— 与我们 vendor 同源（同一批常量），不是独立证据；仅用于确认"上游原样"。
- **greasyfork 用户脚本 / 52pojie / CSDN 的 `UserAgentMap`** — 都是从 api-enhanced 抄的常量（循环引证），不能证明官方客户端长什么样。
- **`NeteaseMusic/9.1.65.240927161425` 的通用搜索** — 只返回 vendor 同源代码与 xeapi 相关提交，没有独立抓包记录。
- **各类"网易云官网下载"landing page** — 与问题无关。
- **第三方仓库 README/Release 的营销性表述**（"消除风控诱因"）— 只在与其他两条独立样本同向时作为弱佐证。

---

## 九、Next steps（按性价比排序）

1. **修 `map_code`：`-460 => riskControl`**（1 行 + 1 单测）。没有它，后面所有实验都测不出因变量。
2. **零代码 A/B**：用 `NCM_UA='…NeteaseMusicDesktop/3.1.17.204416…'` 跑 `ncm-cli song-url` ×20 ×3 轮（同曲同账号同网络），记录 `-460` 与 `url=null`。数据决定 B1 做不做。
3. **B0 的两个门禁**：`profile_versions_agree_with_ua` 单测 + 启动指纹摘要日志（脱敏）。
4. **请用户提供一次抓包**（最有价值的一步）：官方 PC 客户端 + 官方 Android 客户端各一条 eapi 请求的**请求头**（可只给 `User-Agent` + cookie 的 `os/appver/osver/channel/versioncode/mobilename/buildver/resolution`，不含 `MUSIC_U`）。拿到后 B/C 都能收敛成"抄真实样本"，本文件 §2 的"中等置信"全部升级为直接证据。
5. **决策点**：桌面跟 `3.1.17.204416`（保守）还是 `3.1.23.204814`（最新，需先确认服务端仍接受）；安卓是"降 UA 到 8.20.20"还是"升 appver 到 9.1.65"。
6. 以上有数之后再谈 C（结构重构 + 夹具），并把 D 组四字段（`versioncode/mobilename/buildver/resolution`）作为 C 的第一批显式化对象（**不需要改 vendor**，写进 cookie 即可）。
