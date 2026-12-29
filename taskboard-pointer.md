# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=49 archived=1 ready=1 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=39 todo=10
- 等级（未终态）：p1=10

## 待领取（ready，按 priority/level/seq）
- t-20261229-646957 [p1｜P80] P2a · 登录取消、账号引导与活动页缺宿主提示 · 验收=Android 取消无提交、无失败提示；Linux/Windows 仍有扫码入口，iOS/macOS 不误导扫码；活动页缺宿主明确不可用、取消静默、真正失败提…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-10fd13 [p1] done 2026-12-29T12:37:49.785Z P5 · iOS 不挂桌面壳，前后台策略可测试 — P5 已整合本地 main：iOS 只在 paused 暂停，拦截在途起播/曲末续播，回前台需手动继续；定时只停不退出，隐藏桌面壳与后台选项。macOS 使用桌面布局、Cmd+F 与系统退出，不走 …
- t-20261228-a32380 [p1] done 2026-12-29T12:11:57.382Z M2 验收 · Apple 输出、恢复与 Darwin 回归 — M2 共享音频核证通过（A1a–A1d + ADR，非设备可用性）：两端编入真实 rodio/CPAL，离线假输出与 Darwin 回归通过。iOS 未注册 AVAudioSession 激活器，当…
- t-20261228-8d1ff7 [p1] done 2026-12-29T12:01:25.813Z A1d · 验证 Darwin 播放构建与共享状态回归 — PASS · P-10 同步修复后同 SHA Apple 独立验证 7/7，替代旧 cbabf0d 失败。https://github.com/xiaquwan1001/netease-mini-p…
- t-20261228-c67f80 [p1] done 2026-12-29T11:48:14.792Z P4 · 外链、MV 与更新按实际平台分流 — 外链与 MV 按进程平台走显式能力；Apple 缺宿主明确提示，无适配资产不提示更新。Linux 双架构按 ABI 选包。1e0f248 合入本地 main 85a5306。
- t-20261229-0e0b21 [p1] done 2026-12-29T11:48:14.709Z A1d-P10 · 隔离 Darwin 渐进换源保持播放回归 — 换源后等待实际消费 2800 个样本，保留位置、相对进度、内容、播放与暂停断言；淡入按单调时钟精确验 5 个采样点。Darwin 同 SHA 通过，合入本地 main 873d005。
- t-20261229-6481f3 [p1] done 2026-12-29T11:06:02.497Z A1d-link · 修复 iOS/macOS Runner 的 Rust 静态音频框架链接 — A1d-link peer fabfc7d5-402b-4cc0-bd88-a11ced1ded20，apple/a1d-link 0022c0e → cbabf0d4f75bc6a28f7afc9…
- t-20261228-c8684e [p1] done 2026-12-29T11:03:12.221Z P3 · 文件、下载和分享不再误走桌面命令 — P3 peer 31a914b0-4d38-4b61-af54-00f021cc2cea apple/p3 0022c0e → a3ec859，主树整合 b7dfba1，另 979f51e 修正 i…
- t-20261228-333e4e [p1] done 2026-12-29T10:43:16.409Z P2 · 登录、活动页与安全存储缺失时的明确降级 — P2 主树 e36f315、0022c0e：Apple 登录/切号核实 secure + apple-keychain，活动页受控，缺 WebView 不外跳，丢弃过期结果。
- t-20261228-da6d4b [p1] done 2026-12-29T09:28:49.788Z A1c · 接通 Apple rodio/CPAL 输出与按需重建 — apple/a1c 基线 18df0b0 → d51203c；只改 ncm-playback。解码就绪才按需接输出，iOS 未注册 IOS_SESSION_ACTIVATOR 拒绝建流。回调原子投递…
- t-20261228-bcac6e [p1] done 2026-12-29T09:26:32.944Z P1 · 定义五平台能力与可注入的调用结果 — P1 apple/p1 基线 18df0b0 提交 43bdfa8；仅加 ui/lib/src/platform_capabilities.dart 和 ui/test/platform_capab…
<!-- END generated:taskboard-pointer -->
