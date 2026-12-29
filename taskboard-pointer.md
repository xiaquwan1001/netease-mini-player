# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=49 archived=1 ready=1 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=41 todo=8
- 等级（未终态）：p1=8

## 待领取（ready，按 priority/level/seq）
- t-20261229-df91e6 [p1｜P78] P4a · MV 取消时恢复歌曲且不报播放失败 · 验收=取消时只回滚本次真实暂停，不报失败；原本暂停不误恢复；缺宿主明确不可用，失败保留提示。iOS 外链文案准确，Android 仍走内嵌，不静默外跳。 sourc…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261229-7c8c67 [p1] done 2026-12-29T23:25:09.996Z P3a · 图片保存取消不报失败 — 六处保存入口取消后静默、解除忙碌并可手动重试；缺宿主、拒绝与实际错误仍提示。0b01a8e 合入本地 main bc42afc。
- t-20261229-646957 [p1] done 2026-12-29T23:07:15.919Z P2a · 登录取消、账号引导与活动页缺宿主提示 — Android 登录取消静默，账号页仅按实际能力提示扫码；年度报告区分未支持、取消和失败。apple/p2a b585a85 已合入本地 main 3365047。
- t-20261228-10fd13 [p1] done 2026-12-29T12:37:49.785Z P5 · iOS 不挂桌面壳，前后台策略可测试 — P5 已整合本地 main：iOS 只在 paused 暂停，拦截在途起播/曲末续播，回前台需手动继续；定时只停不退出，隐藏桌面壳与后台选项。macOS 使用桌面布局、Cmd+F 与系统退出，不走 …
- t-20261228-a32380 [p1] done 2026-12-29T12:11:57.382Z M2 验收 · Apple 输出、恢复与 Darwin 回归 — M2 共享音频核证通过（A1a–A1d + ADR，非设备可用性）：两端编入真实 rodio/CPAL，离线假输出与 Darwin 回归通过。iOS 未注册 AVAudioSession 激活器，当…
- t-20261228-8d1ff7 [p1] done 2026-12-29T12:01:25.813Z A1d · 验证 Darwin 播放构建与共享状态回归 — PASS · P-10 同步修复后同 SHA Apple 独立验证 7/7，替代旧 cbabf0d 失败。https://github.com/xiaquwan1001/netease-mini-p…
- t-20261228-c67f80 [p1] done 2026-12-29T11:48:14.792Z P4 · 外链、MV 与更新按实际平台分流 — 外链与 MV 按进程平台走显式能力；Apple 缺宿主明确提示，无适配资产不提示更新。Linux 双架构按 ABI 选包。1e0f248 合入本地 main 85a5306。
- t-20261229-0e0b21 [p1] done 2026-12-29T11:48:14.709Z A1d-P10 · 隔离 Darwin 渐进换源保持播放回归 — 换源后等待实际消费 2800 个样本，保留位置、相对进度、内容、播放与暂停断言；淡入按单调时钟精确验 5 个采样点。Darwin 同 SHA 通过，合入本地 main 873d005。
- t-20261229-6481f3 [p1] done 2026-12-29T11:06:02.497Z A1d-link · 修复 iOS/macOS Runner 的 Rust 静态音频框架链接 — A1d-link peer fabfc7d5-402b-4cc0-bd88-a11ced1ded20，apple/a1d-link 0022c0e → cbabf0d4f75bc6a28f7afc9…
- t-20261228-c8684e [p1] done 2026-12-29T11:03:12.221Z P3 · 文件、下载和分享不再误走桌面命令 — P3 peer 31a914b0-4d38-4b61-af54-00f021cc2cea apple/p3 0022c0e → a3ec859，主树整合 b7dfba1，另 979f51e 修正 i…
- t-20261228-333e4e [p1] done 2026-12-29T10:43:16.409Z P2 · 登录、活动页与安全存储缺失时的明确降级 — P2 主树 e36f315、0022c0e：Apple 登录/切号核实 secure + apple-keychain，活动页受控，缺 WebView 不外跳，丢弃过期结果。
<!-- END generated:taskboard-pointer -->
