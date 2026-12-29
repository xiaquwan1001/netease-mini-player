# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=45 archived=1 ready=3 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=34 failed=1 todo=10
- 等级（未终态）：p1=10

## 待领取（ready，按 priority/level/seq）
- t-20261229-0e0b21 [p1｜P77] A1d-P10 · 隔离 Darwin 渐进换源保持播放回归 · 验收=指出失败断言和可复核依据；保留渐进换源位置、相对进度、内容、播放/暂停语义；Linux cargo test --locked -p ncm-playback…
- t-20261228-c67f80 [p1｜P74] P4 · 外链、MV 与更新按实际平台分流 · 验收=cd ui && dart analyze；用假宿主断言 iOS 不走 Process.run，Apple 不走 xdg-open、不下发 Linux 包；M…
- t-20261228-10fd13 [p1｜P72] P5 · iOS 不挂桌面壳，前后台策略可测试 · 验收=cd ui && dart analyze；注入平台、焦点和生命周期测试覆盖 iOS 不退出/不启动桌面命令、后台暂停及 macOS 桌面分流，原三端既有测试…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261229-6481f3 [p1] done 2026-12-29T11:06:02.497Z A1d-link · 修复 iOS/macOS Runner 的 Rust 静态音频框架链接 — A1d-link peer fabfc7d5-402b-4cc0-bd88-a11ced1ded20，apple/a1d-link 0022c0e → cbabf0d4f75bc6a28f7afc9…
- t-20261228-c8684e [p1] done 2026-12-29T11:03:12.221Z P3 · 文件、下载和分享不再误走桌面命令 — P3 peer 31a914b0-4d38-4b61-af54-00f021cc2cea apple/p3 0022c0e → a3ec859，主树整合 b7dfba1，另 979f51e 修正 i…
- t-20261228-333e4e [p1] done 2026-12-29T10:43:16.409Z P2 · 登录、活动页与安全存储缺失时的明确降级 — P2 主树 e36f315、0022c0e：Apple 登录/切号核实 secure + apple-keychain，活动页受控，缺 WebView 不外跳，丢弃过期结果。
- t-20261228-da6d4b [p1] done 2026-12-29T09:28:49.788Z A1c · 接通 Apple rodio/CPAL 输出与按需重建 — apple/a1c 基线 18df0b0 → d51203c；只改 ncm-playback。解码就绪才按需接输出，iOS 未注册 IOS_SESSION_ACTIVATOR 拒绝建流。回调原子投递…
- t-20261228-bcac6e [p1] done 2026-12-29T09:26:32.944Z P1 · 定义五平台能力与可注入的调用结果 — P1 apple/p1 基线 18df0b0 提交 43bdfa8；仅加 ui/lib/src/platform_capabilities.dart 和 ui/test/platform_capab…
- t-20261228-c81636 [p1] done 2026-12-29T07:24:21.053Z M1 验收 · 两端 Runner 构建、实启与 FRB 证据（非真机） — M1 无签名宿主验收通过：03ae08e 同一版 Apple CI 首次运行 7/7，三项构建、macOS 及 iOS 模拟器各两次冷启与 Linux 既有回归均通过。非真机、出声、签名或发布验收。
- t-20261229-565ef1 [p1] done 2026-12-29T07:24:02.090Z R2d · 避免 iOS 模拟器探针退出时截断控制台阶段 — 03ae08e 仅在 iOS 冒烟探针 flush 后延迟 1 秒退出，保留控制台及回执双校验。iOS 18.5 两次冷启通过。
- t-20261228-77f819 [p1] done 2026-12-29T07:24:01.973Z E2 · 给 Darwin 增加共享 Rust 和 Dart 回归测试 — Darwin 共享回归通过。ab8fb0c 隔离身份与增加真实 dylib 测试，140805e 修正 3 个回环夹具继承非阻塞模式；7 项原失败全部恢复。
- t-20261228-273624 [p1] done 2026-12-29T06:17:52.964Z R2 · iOS 模拟器实启两次，核对 FRB 和数据目录 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
- t-20261229-7aa7f9 [p1] done 2026-12-29T06:17:52.766Z R2c · 修复 iOS 模拟器启动参数丢失并复验冷启 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
<!-- END generated:taskboard-pointer -->
