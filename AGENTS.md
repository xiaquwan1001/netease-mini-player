# netease-mini-player — 项目说明

轻音 MiniNCM —— 网易云音乐第三方客户端,**Android + Linux + Windows 三端**(Windows 桌面版 2026-11-09 合入,产物只在 Windows 上构建)。

## 架构(2026-11 重启后)

- `core/` Rust workspace: `ncm-domain`(模型) / `ncm-provider`(Provider 抽象) / `ncm-service`(身份 + 网易云 provider) / `ncm-playback`(播放状态机 + 桌面 rodio/CPAL 后端 + 响度/EQ) / `ncm-plugin`(QuickJS 音源插件宿主，实验性、**已接进 Core/FFI/设置页但默认不扫描**) / `ncm-ffi`(Flutter 桥) / `ncm-cli`(headless 验证)。
- 播放层归属：**全部在 `core/crates/ncm-playback`**（状态机 + 平台后端；`ncm-ffi`/`ncm-cli` 只消费它，不自己开音频）—— 改播放行为先改该 crate。
- `core/vendor/ncm-api`: api-enhanced 的 Rust 移植,**锁定 commit**(见 `core/vendor/UPSTREAM.txt`),协议/加解密/风控细节都在这里,不要自己重写加密。
- `ui/` Flutter(android + linux + **windows** 一份 UI),桥接用 flutter_rust_bridge 2.13,由 `ui/rust_builder`(cargokit)在构建时编译 Rust。
  `ui/windows/**` 是 `flutter create` 产物,只有 `runner/main.cpp`(窗口标题/尺寸)与 `rust_builder/windows/CMakeLists.txt`(manifest 路径 + 库名 `ncm_ffi`)是手改过的,别整体重新生成。
- 平台层: Android 用 Kotlin(Media3/MediaSession/登录 WebView),桌面(Linux/Windows)用 **rodio/CPAL**(纯 Rust + symphonia, 无系统依赖;Linux=ALSA、Windows=WASAPI,同一份代码两个 `cfg`;代码在 `ncm-playback`)。
  MV 播放: Android 有独立 `MvPlayerActivity`(VideoView),桌面用系统播放器打开直链。早期设计写的 mpv + MPRIS **未实现**(见 `docs/archive/architecture-restart.md` §3 的现状注记),不要再按 mpv 规划。
- `legacy/` 是 v1 的 WebView 实现,只读存档,不要再往里加功能。

## 环境(用户级, 已就绪)

- `~/android-dev/`: JDK21 / Android SDK(platform 36, build-tools 36, **NDK 28.2.13676358**)；Gradle 用项目 wrapper **9.5.0**(腾讯镜像,= Flutter 3.50.1 模板值;AGP 9.3.1 / Kotlin 2.4.20),现查 `ui/android/gradle/wrapper/gradle-wrapper.properties`。
- **Flutter 3.50.1 stable** 不在 `~/android-dev`（2026-12-09 起物理归并）：唯一入口 `/home/xuqianhui/flutter/sdks/3.50.1`（Dart 3.14.0, engine 4d357148 = arm64 桌面引擎已链 libfontconfig）；索引 `~/flutter/INDEX.md`，体检 `~/flutter/bin/fl-status`，`tools/env.sh` 的 `FLUTTER_ROOT` 已按此设置。
- Rust **1.100.1**,由仓库根 `rust-toolchain.toml` 钉版本(clippy/rustfmt + Android×4/linux-arm64/windows-msvc 共 6 个 target),rustup 会按需自动装;全局默认工具链不必手动切。
- 统一入口: `source tools/env.sh`(会配好 PATH 与国内镜像)。
- 构建: `bash tools/build-linux.sh` / `bash tools/build-android.sh` / `bash tools/ci.sh`。
  **Windows 本机(本 Linux 机)编不了**(Flutter 桌面不支持交叉编译): 产物由 `.github/workflows/windows.yml` 在 `windows-latest` 上出 `MiniNCM-<ver>-windows-x64.zip`(已验证 ~17 MB),别试图在 Linux 上 `flutter build windows`。

## 规则

- 协议/风控/加解密**只用 vendor 库**,我们只做包装、身份注入与 DTO 转换。
- 跨层只传 `ncm-domain` 里可序列化的类型;UI 不直接吃 `serde_json::Value`。
- 任何 provider 的外部错误都转成 `ProviderError{kind,retryable,detail}`,UI 按 `kind` 决策。
- 身份纪律:device_id 首启生成后**永久复用**;设备 cookie(`_ntes_nuid/_ntes_nnid/NMTID/WNMCID`)必须持久化,禁止每进程随机。
- 扫码/点应用等**设备侧操作由用户执行 = 全局规则 5**；助手只备资产、给精确步骤、盯 `adb logcat`。
- 第二份工作副本 `ncm-wt/ldata`（分支 `lane/data-profile`）**已不在盘**；重建就在该分支 checkout，**记忆唯一权威仍是本仓 `.pi/memory/`**（worktree 里的 `AGENTS.md` 随分支落后属正常）。
- 项目记忆 `.pi/memory/`（`mem -t project` 自动搜；`history/` 被跳过）：`FAILURES.md` 失败教训｜`notes-build.md` 构建/工具链/CI/体积基线｜`notes-gradle.md` Gradle/AGP 依赖解析与 429 历史｜`notes-api.md` 登录/取链/歌词/评论协议｜`notes-ui-rules.md` UI 规则层｜`notes-credentials.md` 凭据存储决策｜`notes-wip.md` 在飞状态与门禁基线｜`media-notification-custom-buttons.md` Media3 通知/按钮槽位｜`USER.md` 项目专属口径｜`history/HINDSIGHT.md` 2026-10~11-04 历史 hindsight（存量事实，按需查）。项目技能已上提全局：`~/.pi/agent/skills/software-development/netease-cloud-music-api-reverse/`（2026-12-04；原因 = `.pi/` 被 gitignore，`~/ncm-wt/*` 与 `~/worktrees/netease-mini-player/*` 都看不到项目技能）。
  **`.pi/` 只在本地工作区, 已在 `.gitignore` 排除、不进公开仓库**(2026-11-10 起)。
- **任务板（taskboard，机械任务队列）**：入口 = 工具 `taskboard` / CLI `taskboard` / `/board`（create→claim→progress --note→done；board 键按 cwd 自动派生 = `netease-mini-player-3d57b1ab`）。与现有队列/handoff 分工：**同一工作不双写** —— 未入板可留原路径，已入板只走板。指针文件 `.pi/taskboard-pointer.md`（生成块外可手写）；收尾命令 `taskboard index --check`（漂移 exit 1；`.pi/` 不入 CI 检出故不接 `ci-gates.sh`）。
- **docs/ 根只留 7 篇**(索引见 `docs/README.md`); **新内容不新开文件** —— 进 `docs/PROGRESS.md` 或 `.pi/memory/`。

## 四条硬纪律（其余细节都在上面那些 memory 文件里）

- 改 Rust API 固定三步：`flutter_rust_bridge_codegen generate --rust-input crate::api --rust-root core/crates/ncm-ffi --dart-output ui/lib/src/rust` → `cargo build -p ncm_ffi` → `flutter test`；漏第二步报 `Content hash on Dart side ... different from Rust side`。codegen 需 rustfmt。
- 静态检查门固定 `cd ui && dart analyze`（`flutter analyze` 本机会偶发 SIGSEGV，别重试或重装 Flutter）；Rust 侧 `cargo clippy --workspace --all-targets` 必须 0 warning（2026-11-13 清零，别再引入）。`dart format` 用 Dart 3.13 tall style 会重排全仓（~10k 行 diff），**不要顺手跑**；要统一格式就单独立一次提交并同时加 CI 门。
  **推送前 hook**（2026-12-13，起因 = v0.48.1/v0.50.0 两次红在 `format check`）：`.githooks/pre-push` 自动跑 `dart-format` + `dart-analyze`（	≈6s，与 CI 同源转发 `tools/ci-gates.sh`）；每份克隆启用一次 `git config core.hooksPath .githooks`，临时绕过用 `SKIP_PRE_PUSH=1 git push`。
- **发布纪律（2026-11-15 用户口径；双远端/CI 归属 = 全局 `rules/publish-ci.md`，本仓不复述）**：本仓增量 = **CI 与 Release 必须同时做**（不许只跑 CI 而不发 release）+ 版本号分级：**≤5 个 bug 反馈只加最小号**（patch +1，如 0.12.2→0.12.3）；**≤15 个反馈、或含架构改动加 0.1**（minor，如 0.12.x→0.13.0）；**1.0 只在用户明确认可「可以真实发布」时才提**。流程：`tools/bump-version.sh` → 提交 `chore(release): vX.Y.Z` → `git-dual-push`（分支 + tag）→ **GitHub CI + Release 绿就发完**（USTC 只作镜像，不等/不贴其 pipeline 号）。
- **界面文案走 `tr()`**：新增/改写用户可见文案一律 `tr('中文原文')`（带插值用 `trArgs('… {0}', [...])`），
  并补 `ui/lib/src/i18n/strings_en.dart` 的英文条目 —— `ui/test/i18n_coverage_test.dart` 会红（漏翻 / 死键 / 残留中文）。
  枚举与默认参数值里**不能**调函数：枚举用 switch 写字面量再 `tr()`，默认值存中文原文、展示处 `tr(字段)`；
  命令行参数、`.desktop` 文件内容等数据串不要翻。语言判定顺序与口径见 `ui/lib/src/i18n/i18n.dart` 头注释。
- UI 新代码固定入口：四态走 `AsyncView`；小组标题走 `SectionTitle`、区块标题走 `SectionHeader`；长文本/徽标走 `AdaptiveText`/`AdaptiveTextRow`；间距圆角字号只允许 `layout.dart` 与 `tools/check-tokens.sh` 的有限集合(例外写 `// token-ok: 理由`)。
