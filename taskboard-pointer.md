# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=13 archived=1 ready=3 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=6 todo=7
- 等级（未终态）：p1=7

## 待领取（ready，按 priority/level/seq）
- t-20261228-c81636 [p1｜P80] 生成 iOS 与 macOS Flutter 工程骨架 · 验收=在 macOS 上 `flutter build ios --no-codesign`（或明确记录的等价命令）与 `flutter build macos -…
- t-20261228-a32380 [p1｜P73] Apple 共享音频：CoreAudio 输出、失效与恢复状态 · 验收=两平台均不落 stub；假设备覆盖无输出、打断、旧回调、重建失败，保留 P-10 与 EQ/AGC 测试；Darwin 构建与测试有证据，出声另由 C/D 验。
- t-20261228-7d267e [p1｜P72] Apple 共享身份：Keychain 持久化与失败保护 · 验收=测试覆盖 Keychain 成功、锁定、写删失败及重启；模拟失败时 identity.json/账户文件无登录键，设备标识保留；Apple 系统集成验收另见 …

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-20f554 [p1] done 2026-12-28T11:34:39.779Z E0 · 独立的 Apple 构建预检，先于 Flutter 宿主 — macOS runner 无签名预检通过：三份 arm64 归档和 FRB 导出符号，非 Darwin 区分 SKIP 与 required 失败。
- t-20261228-d098ff [p1] done 2026-12-28T11:34:39.716Z B3 · 打通 Apple Rust 三目标与 CocoaPods 静态库契约 — 三目标 Rust 静态库已实编，iOS bindgen 与 CocoaPods 归档名/路径已修；脚本通过夹具，未验 Runner 链接。
- t-20261228-2a911a [p0] done 2026-12-28T11:12:01.682Z 冻结 Apple 播放后端 ADR — 已完成架构决策（非设备验收）：Rust/rodio/CPAL CoreAudio 为首选，iOS AVAudioSession 原生管理，AVAudioEngine 为后备；后台、打断、渐进缓存、E…
- t-20261227-b658a4 [p1] done 2026-12-27T12:09:03.429Z 收口验收：合并 cred-sync + desktop-webview 两条 lane 并跑全量门禁 — 两条 lane 已合并入 main（b4fd032 cred-sync、48f0d56 desktop-webview，5cba843 格式修正）；去重 session_web_cookie（保留 …
- t-20261227-f96b4b [p1] done · UNVERIFIED 2026-12-27T11:47:42.470Z 桌面 WebView 宿主：内嵌官方登录页(短信/易盾/扫码) + 年度报告共享当前账号 — Linux 内嵌 WebKitGTK WebView 登录页与年度报告 H5 已实现并本地构建/冒烟通过；Windows WebView2 本机未构建(需 windows-latest CI 验证)
- t-20261227-e25221 [p1] done 2026-12-27T11:33:27.526Z 凭据同步专项：Rust 单一事实源 + Android WebView cookie 投影 + 凭据落盘去掉 Dart 异步 hop — 问题1根治：Rust 单一事实源(session_web_cookie/auth_epoch) + Android 主密钥单文件 AES-256-GCM 后端(旧 *.bin 迁移) + Kotli…
<!-- END generated:taskboard-pointer -->
