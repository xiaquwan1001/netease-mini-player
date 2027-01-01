<div align="center">

# 轻音 MiniNCM

**网易云音乐第三方客户端 · Android · Linux · Windows · iOS/macOS（开发预览）**

[**中文**](README.md) · [English](README.en.md)

Rust core(协议/身份/缓存/播放) + Flutter UI(一份代码跑三端，并带 Apple 开发预览) + 平台层(Android Media3 / Linux·Windows rodio+CPAL / Apple Swift 原生桥)

[![Flutter](https://img.shields.io/badge/Flutter-3.50-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Rust](https://img.shields.io/badge/Rust-core-DEA584?logo=rust&logoColor=white)](https://www.rust-lang.org)
[![Android](https://img.shields.io/badge/Android-14%2B-3DDC84?logo=android&logoColor=white)](#)
[![Linux](https://img.shields.io/badge/Linux-desktop-FCC624?logo=linux&logoColor=black)](#)
[![Windows](https://img.shields.io/badge/Windows-x64-0078D4?logo=windows&logoColor=white)](https://github.com/xuqianhui1001/netease-mini-player/actions/workflows/windows.yml)
[![Apple](https://img.shields.io/badge/Apple-iOS%20%2F%20macOS%20preview-000000?logo=apple&logoColor=white)](https://github.com/xuqianhui1001/netease-mini-player/actions/workflows/apple.yml)
[![CI](https://github.com/xuqianhui1001/netease-mini-player/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/xuqianhui1001/netease-mini-player/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![tests](https://img.shields.io/badge/tests-Dart%201800%20%2B%20Rust%20640-brightgreen)](#测试与门禁)

<img src="docs/images/hero.png" alt="轻音 MiniNCM 界面" width="100%">

</div>

## 这是什么

一个**极简、可长期维护**的网易云音乐客户端:播放条只有一行、点开就是歌词详情页,
不喜欢的歌一律不推;协议、加解密、风控与身份都在 Rust 里,UI 只负责"好看好用"。

- **一份 UI 跑三个发行平台，并带 Apple 开发预览**:`ui/` 的 Dart 代码同时构建 Android APK、Linux 桌面与 Windows x64；`ui/ios` 与 `ui/macos` 复用同一 Flutter UI 与 Rust 核心，平台差异收敛在能力接口与各端原生桥。
- **协议不自研**:加解密/风控/接口形态全部来自 `core/vendor/ncm-api`(api-enhanced 的 Rust 移植,
  锁定 commit),我们只做身份注入、DTO 转换与缓存。
- **界面中/英双语**:跟随系统语言(`zh*` 用中文,其它默认英文),也可以在「外观与布局 → 界面语言」
  里手动锁定;文案表在 `ui/lib/src/i18n/`(键就是中文原文,漏翻会自动回落,`ui/test/i18n_coverage_test.dart` 守着覆盖率)。
- **身份纪律**:`device_id` 首启生成后永久复用,设备 cookie(`_ntes_nuid/_ntes_nnid/NMTID/WNMCID`)
  落盘 0600,禁止每进程随机 —— 少一次"莫名其妙被风控"。

## 界面

<table>
<tr>
<td width="33%"><img src="docs/images/phone-recommend.png" alt="推荐"></td>
<td width="33%"><img src="docs/images/phone-lyric-i18n.png" alt="歌曲详情页"></td>
<td width="33%"><img src="docs/images/phone-share-sheet.png" alt="分享"></td>
</tr>
<tr>
<td align="center">推荐:每日推荐 / 排行榜 / 风格</td>
<td align="center">歌曲详情页:逐行歌词 + 翻译开关</td>
<td align="center">歌词多选 → 分享卡片</td>
</tr>
<tr>
<td width="33%"><img src="docs/images/phone-search.png" alt="搜索结果"></td>
<td width="33%"><img src="docs/images/phone-lyric-select.png" alt="多选歌词"></td>
<td width="33%"><img src="docs/images/phone-audio.png" alt="播放与音质"></td>
</tr>
<tr>
<td align="center">搜索:单曲/歌单/播客分类</td>
<td align="center">长按歌词 → 多选</td>
<td align="center">播放与音质:响度均衡 / AutoEQ</td>
</tr>
<tr>
<td width="33%"><img src="docs/images/phone-row-menu.png" alt="长按歌曲行唤出歌曲操作面板"></td>
<td width="33%"><img src="docs/images/phone-playlist-search.png" alt="歌单详情页搜索本页"></td>
<td width="33%"><img src="docs/images/phone-podcast-search.png" alt="播客详情页搜索本页"></td>
</tr>
<tr>
<td align="center">长按/右键歌曲行 → 统一「歌曲操作」面板</td>
<td align="center">歌单详情:AppBar「搜索本页」常驻</td>
<td align="center">播客详情:节目列表 + 「搜索本页」</td>
</tr>
</table>

### 分享卡片

歌词长按进多选,选中后右上角「分享所选歌词」→ 生成带封面、歌词与二维码的卡片
(二维码指向官方网页,任何扫码器可打开),可系统分享或存图库:

<img src="docs/images/share-card.png" alt="分享卡片" width="360">

### 桌面端与更多实时截图

桌面端宽屏:

<img src="docs/images/showcase/desktop-recommend.jpg" alt="桌面端推荐页" width="100%">

手机端实时运行样例(完整 21 张的清单与对应页面见 [`docs/images/showcase/`](docs/images/showcase/README.md)):

<table>
<tr>
<td width="33%"><img src="docs/images/showcase/recommend-daily.jpg" alt="每日推荐"></td>
<td width="33%"><img src="docs/images/showcase/song-detail.jpg" alt="歌曲详情"></td>
<td width="33%"><img src="docs/images/showcase/settings-plugins.jpg" alt="插件设置"></td>
</tr>
<tr>
<td align="center">推荐 · 每日推荐</td>
<td align="center">歌曲详情（歌词页）</td>
<td align="center">设置 · 插件</td>
</tr>
<tr>
<td width="33%"><img src="docs/images/showcase/search-playlist-square.jpg" alt="歌单广场"></td>
<td width="33%"><img src="docs/images/showcase/profile.jpg" alt="个人主页"></td>
<td width="33%"><img src="docs/images/showcase/settings-appearance.jpg" alt="外观设置"></td>
</tr>
<tr>
<td align="center">搜索 · 歌单广场</td>
<td align="center">个人主页</td>
<td align="center">设置 · 外观</td>
</tr>
</table>

## 功能一览

| 分组 | 已实现 |
|---|---|
| 播放 | 一行播放条、播放队列(跳转/拖拽排序/清空/存为歌单)、播放顺序 4 档(列表循环/单曲循环/顺序/随机)、心动模式与私人 FM 是**独立引导态**(FM 自动续播、专属通知图标)、MV 播放(Android 内嵌 VideoView / 桌面系统播放器)、边听边存 + 缓存上限 LRU、自动检查更新(off/每日/每周/每月) |
| 推荐 | 顶栏三格固定「歌单广场 / 心动模式 / 私人 FM」;每日推荐页签自然宽不裁字、播客卡副标题两行;历史日推 = 在线日期 + 本地按天缓存合并去重(歌单与单曲同落盘 v2 格式, 兼容旧 v1),上游重复日的歌单只留一行 |
| 长文字 | 统一 `AdaptiveText`:歌名/歌单名/专辑名/艺人名放不下时**单向跑马灯**(放得下不动),副标题走 ellipsis,封面卡标题 2 行 |
| 歌词 | 行级滚动高亮、**逐字歌词带字内进度渐变**(双层裁剪 + 行内 60fps 插值)、**默认 AMLL TTML 逐字**(人工审核逐字库; 设置里可切「自动择优」/「网易云优先」)、翻译开关、歌词多选 → 分享卡片、封面取色背景 |
| 歌单 | 歌单广场按**官方两级分类分组**浏览(语种/风格/场景/情感/主题;分组与子分类名全部取自 `/api/playlist/catlist`, 后台调整 UI 自动跟随)、热门/精品两种模式互斥、分类筛选条常驻;排行榜;收藏/新建/编辑/删除、批量加曲、歌单内搜索点歌策略(全列表/追加队列)、我喜欢按收藏时间排序、最近播放四分类 |
| 社区 | 评论(热门/全部/楼层回复/点赞/删除/IP 归属)、私信与 @我(只读)、关注动态(游标翻页补历史)、他人/艺人动态(`/api/event/get/<uid>`, 匿名可取)、关注/粉丝列表、动态配图预览(1 大图 / 2 两列 / 3+ 三列)、动态/评论分享卡片(可选水印)、转发、签到 |
| 桌面 | Linux(deb/AppImage/tar.gz)与 Windows(setup.exe/zip)同一套 rodio 后端(ALSA/WASAPI)、OLED 纯黑主题、精细音量 -40..0 dB、定时关闭(立刻/播完这首)、关闭主窗口可选退出或最小化到托盘(托盘能力由原生探测, 不支持时如实降级) |
| 主页 | 艺人与用户共用同一套主页骨架:高清横幅(按屏宽×DPR×清晰度档位取图, 点开全屏可保存原图)、身份卡(简介在昵称下、统计行占整卡宽:关注/粉丝/等级/作品数)、声明式 tab(艺人=推荐单曲/全部歌曲/专辑/MV/动态 · 用户=动态/我喜欢/歌单);「我的」可看/改简介与动态 |
| 会员只读 | 黑胶会员卡/成长值/本周签到/任务、数字专辑已购、云贝签到(只读展示, 不碰支付) |
| 云盘 | 音乐云盘列表(容量/大小)、播放、删除、上传本地音频(md5 查重/秒传 → NOS 上传 → 云端转码 → 发布), 上传进度提示;分片上传只落地了规划/续传引擎,生产路径仍是单请求(缺音乐云盘桶的分片 HTTP 形状, 需真机抓包取证) |
| 搜索与发现 | 搜索(历史 / **猜你想搜**格子 / 热门搜索可开关 / 联想 / 多板块含 MV 分类;落地页含排行榜)、每日推荐、私人 FM、心动模式、新歌新碟分地区、风格推荐、播客广场(电台已并入播客口径) |
| 布局 | **三档响应式**(窄 <600 / 中 600–899 / 宽 ≥900):内容宽上限 840、宽档双列与歌单详情主从分栏、宽档 NavigationRail;300dp 窄屏与 1.25 字号有 golden 锁 |
| 可扩展性 | 音源插件宿主切片 1(`ncm-plugin`:rquickjs 宿主 + lx 兼容层 + 沙箱预算),仅在 crate 内落地——未注册路由、不进 `ncm_ffi`/APK |
| 音质 | 响度均衡(EBU R128 + ReplayGain 2.0)、AutoEQ 曲线导入(PK·LS·HS)、淡入淡出、硬解/软解、封面清晰度三档 |

> 会员/签到/评论等写操作均只做经实测验证的子集, 支付与兑换明确不做。

## 架构

```text
┌─────────────── Flutter UI(ui/, 一份 UI 跑三端)───────────────┐
│  页面/组件 · 播放条 · 歌曲详情页 · 分享卡片                 │
└───────────┬───────────────────────────────┬──────────────┘
            │ flutter_rust_bridge 2.13        │ ncm/player (MethodChannel)
┌───────────▼───────────────┐      ┌─────────▼──────────────┐
│ Rust core (core/)          │      │ Android 平台层 (Kotlin) │
│  ncm-domain   纯模型        │      │  Media3 ExoPlayer       │
│  ncm-provider Provider 抽象 │      │  MediaSessionService    │
│  ncm-service  身份 + 网易云  │      │  登录 WebView / 分享    │
│  ncm-ffi      Flutter 桥    │      └────────────────────────┘
│  ncm-cli      headless 验证 │      ┌────────────────────────┐
│  vendor/ncm-api 协议(锁定)  │      │ 桌面平台层(纯 Rust)     │
└────────────────────────────┘      │  rodio + CPAL + symphonia│
                                     │  Linux=ALSA / Win=WASAPI │
                                     └────────────────────────┘
```

- 跨层只传 `ncm-domain` 里可序列化的类型;provider 错误统一转
  `ProviderError{kind, retryable, detail}`,UI 按 `kind` 决策。
- Linux 与 Windows 端**零系统播放器依赖**(不用 mpv/MPRIS,同一套 rodio:Linux 走 ALSA、Windows 走 WASAPI),
  Linux 桌面包解压即用,Windows 包解压后运行 `minincm.exe`。

## 下载(三端)

从 [**GitHub Releases**](https://github.com/xuqianhui1001/netease-mini-player/releases/latest) 获取:

| 平台 | 资产 | 安装方式 |
|---|---|---|
| Android arm64 | `MiniNCM-<ver>-android-arm64.apk` | 直接安装(固定正式签名, 可覆盖升级) |
| Linux | `*.tar.gz` / `.deb` / `*.AppImage` | 解压运行 / `apt install ./minincm_*.deb` / chmod +x 直接跑 |
| Windows x64 | `*-setup.exe` / `*-x64.zip` | 安装向导 / 解压运行 `minincm.exe` |
| 校验 | `SHA256SUMS.txt` | `sha256sum -c SHA256SUMS.txt` |

每次打 tag 由 Release 流水线统一产出上表资产(APK / tar.gz / deb / AppImage / Windows setup.exe / zip + `SHA256SUMS.txt`);确切文件名以 [`release.yml`](.github/workflows/release.yml) 的拼装规则为准,体积见各次 Release 页面。

**iPhone / Mac 用户**：见 [Apple 预览版下载、个人签名和续签教程](docs/apple-self-sign.md)。不需要付费开发者会员。

## 快速开始

```bash
git clone https://github.com/xuqianhui1001/netease-mini-player.git
cd netease-mini-player
source tools/env.sh          # 用户级 JDK21 / Flutter / Android SDK / Rust(按需改成本机路径)

bash tools/build-linux.sh    # → ui/build/linux/x64/debug/bundle/minincm
bash tools/build-android.sh  # → ui/build/app/outputs/flutter-apk/app-x86_64-debug.apk(模拟器)
                             #   ui/build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk(真机)
bash tools/ci.sh             # 单测 + 桥接测试 + Linux/Android 构建
```

不想本地编译? CI 每次 push 都产可直接安装的调试包:
**Actions → CI → 最新一次运行 → Artifacts → `minincm-debug-apk`**
(内含 `MiniNCM-debug-x86_64.apk` 给模拟器、`MiniNCM-debug-arm64.apk` 给真机; 包名带 `.dev` 后缀, 可与正式包并存)。

**桌面分发物**(本地也能打, 脚本在 [`packaging/`](packaging/)):

```bash
bash packaging/linux/build-deb.sh       # → dist/minincm_<ver>_amd64.deb(装到 /opt/minincm + /usr/bin/minincm)
bash packaging/linux/build-appimage.sh   # → dist/MiniNCM-<ver>-linux-x86_64.AppImage(免安装单文件)
# Windows 安装包(Inno Setup)只能在 Windows 上编:
#   iscc /DAppVersion=<ver> /Odist packaging\windows\installer.iss
```

Windows 桌面版**只能在 Windows 上构建**(Flutter 桌面端不支持交叉编译),因此没有本地脚本;
由 [`.github/workflows/windows.yml`](.github/workflows/windows.yml) 在 `windows-latest` 上产出
`MiniNCM-<version>-windows-x64.zip`(已验证约 17 MB)。在 Windows 上手工构建则是:
`flutter config --enable-windows-desktop` → `flutter build windows --release`(cargokit 会自动编 Rust 侧 `ncm_ffi`);
内嵌 WebView(WebView2)所需的 SDK 用 `pwsh -File tools/fetch-webview2-sdk.ps1` 拉取并设 `WEBVIEW2_SDK_DIR`
(不设也能构建, 只是登录降级为扫码/导入 Cookie)。

**桌面内嵌 WebView 依赖**: Linux 运行期需要 `libwebkit2gtk-4.1-0`(deb 已放 `Recommends`),
Windows 运行期需要 Microsoft Edge WebView2 Runtime(Win11/多数 Win10 自带)。缺依赖时应用照常启动,
登录弹层「网页登录」页签会明示降级文案并引导改用扫码/导入 Cookie; 年度报告 H5 退回系统浏览器打开。

### Apple 平台（开发预览）

`ui/ios`（iOS 15+）与 `ui/macos`（macOS 12+，Apple Silicon）复用同一份 Flutter UI 与 Rust 核心，
并通过 Swift 原生桥接登录与活动页、前台音频事件、文件导入、图片保存与分享、下载和窗口快捷键。
[Apple CI](.github/workflows/apple.yml) 在 macOS runner 上验证三目标 Rust FFI、无签名 iOS 模拟器/设备及 macOS arm64 Runner 构建、
原生 RunnerTests 和两端两次冷启动。

[个人安装教程](docs/apple-self-sign.md)：iPhone 用户可在自己的 Fork 手动构建未签名 IPA，用 Windows 或 Mac 在本地签名，或直接用 Xcode 安装。Mac 用户可在本机从源码运行。
主仓不提供签名、代签或 Apple 发行包。真机 Keychain、音频输出与签名分发尚未验收。可复现的 Apple 门禁见 [CONTRIBUTING.md](CONTRIBUTING.md)。

### 发布产物(每次打 tag 由 Release 流水线产出)

| 平台 | 文件 | 安装方式 |
|---|---|---|
| Android arm64 | `MiniNCM-<ver>-android-arm64.apk` | 直接安装(固定正式签名, 可覆盖升级) |
| Linux 通用 | `MiniNCM-<ver>-linux-x64.tar.gz` | 解压运行 `bundle/minincm` |
| Debian/Ubuntu | `minincm_<ver>_amd64.deb` | `sudo apt install ./minincm_*_amd64.deb` |
| Linux 免安装 | `MiniNCM-<ver>-linux-x86_64.AppImage` | `chmod +x` 后直接运行(无 FUSE 时加 `--appimage-extract-and-run`) |
| Windows x64 | `MiniNCM-<ver>-windows-x64-setup.exe` | 安装包(开始菜单/桌面快捷方式 + 卸载项) |
| Windows 免安装 | `MiniNCM-<ver>-windows-x64.zip` | 解压运行 `minincm.exe` |
| 校验 | `SHA256SUMS.txt` | `sha256sum -c SHA256SUMS.txt` |

Linux 产物运行时基线(glibc ≥ 2.34、GLib ≥ 2.72、GTK 3): Ubuntu 22.04 jammy 及更新的发行版都能直接跑。
构建机头文件再新也不会把 GLib 2.80 的符号带进产物 —— `ui/linux/CMakeLists.txt` 把
`GLIB_VERSION_{MIN,MAX}_ALLOWED` 钉在 2.72, CI 与 `packaging/linux/build-deb.sh` 各有一道符号回归门
(见 issue #2)。

无 UI 也能验证链路(headless CLI):

```bash
cd core
cargo run -p ncm-cli -- search 晴天 --limit 5
cargo run -p ncm-cli -- url 186016 --download /tmp/a.mp3
cargo run -p ncm-cli -- lyric 186016
```

## 测试与门禁

各道门的**口径与实现**集中在 [`tools/ci-gates.sh`](tools/ci-gates.sh)(`bash tools/ci-gates.sh list` 看全部子命令); 接口覆盖现值用 `bash tools/api-coverage.sh` 现算。

这些命令**只在 `tools/ci-gates.sh` 里实现一次**(`bash tools/ci-gates.sh list` 看全部子命令):
本地 `tools/ci.sh`、GitHub `.github/workflows/ci.yml` 的 rust/flutter 两个 job、`.github/workflows/release.yml` 的 verify job
调的都是同一处 —— 发版门不会再比 CI 弱(token / write-guard / format / clippy / golden 在 CI 与发版里都跑)。

## 项目进度(版本号唯一事实来源是 `ui/pubspec.yaml`; 当前已发布线见 [Releases](https://github.com/xuqianhui1001/netease-mini-player/releases/latest))

| 阶段 | 内容 | 状态 |
|---|---|---|
| M0 | Rust workspace 分层、Provider 抽象、headless CLI | ✅ |
| 协议 | vendor 移植 + 裁剪(LOC 12k → 4k);接口覆盖情况由 `bash tools/api-coverage.sh` 现算 | ✅ |
| 三端壳 | Flutter Android/Linux/Windows、FRB 2.13 桥、三端构建链路(Windows 走 CI) | ✅ |
| Apple 开发预览 | iOS 15+ / macOS 12+（Apple Silicon）无签名构建、原生 RunnerTests 与冷启动 CI | 🚧 无公开发行包，真机/签名未验 |
| 播放 | Media3(Android)/ rodio(Linux ALSA · Windows WASAPI)、响度均衡、AutoEQ、缓存 | ✅ |
| UI | 五栏 IA、推荐/搜索/关注/我的/设置、播放条一行、歌曲详情页、分享卡片 | ✅ |
| 真机验收 | 听感项(EQ 削波 / 淡入手感 / 响度均衡 A/B / 硬解)与 MV 播放均已于 2026-11-10 在真机通过 | ✅ |
| 待办 | 视觉人工过目、打包后冒烟(deb/keyring)、L 级立项(一起听/听歌识曲; 云盘主体已落地, 分片上传待真机抓包补齐) | ⏳ |

## 文档

公开文档与素材索引见 [`docs/README.md`](docs/README.md); 实时运行截图合集见 [`docs/images/showcase/`](docs/images/showcase/README.md)。内部开发生产资料不随公开仓分发。

## 许可

本项目代码以 **MIT** 发布,见 [`LICENSE`](LICENSE)。第三方组件与许可(WTFPL / MIT / MPL-2.0 / BSD-3-Clause)
逐项列在 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md),其中网易云接口实现
(`core/vendor/ncm-api`,WTFPL)由 api-enhanced(MIT, © 2013-2022 Binaryify)移植而来。

## 声明

仅供学习与研究,请支持正版。本项目不提供、不存储任何音频内容,播放直链由官方接口按需获取;
登录态只保存在本机(0600 文件),不上传任何服务器。
