# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=43 archived=1 ready=2 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=29 todo=14
- 等级（未终态）：p1=14

## 待领取（ready，按 priority/level/seq）
- t-20261228-bcac6e [p1｜P78] P1 · 定义五平台能力与可注入的调用结果 · 验收=cd ui && dart analyze；flutter test 指定新增测试，列出五平台、缺插件、协议不匹配、拒绝与用户取消的断言。
- t-20261228-da6d4b [p1｜P69] A1c · 接通 Apple rodio/CPAL 输出与按需重建 · 验收=三目标 cargo tree --locked 均含 rodio/CPAL，cargo test --locked -p ncm-playback --lib…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-c81636 [p1] done 2026-12-29T07:24:21.053Z M1 验收 · 两端 Runner 构建、实启与 FRB 证据（非真机） — M1 无签名宿主验收通过：03ae08e 同一版 Apple CI 首次运行 7/7，三项构建、macOS 及 iOS 模拟器各两次冷启与 Linux 既有回归均通过。非真机、出声、签名或发布验收。
- t-20261229-565ef1 [p1] done 2026-12-29T07:24:02.090Z R2d · 避免 iOS 模拟器探针退出时截断控制台阶段 — 03ae08e 仅在 iOS 冒烟探针 flush 后延迟 1 秒退出，保留控制台及回执双校验。iOS 18.5 两次冷启通过。
- t-20261228-77f819 [p1] done 2026-12-29T07:24:01.973Z E2 · 给 Darwin 增加共享 Rust 和 Dart 回归测试 — Darwin 共享回归通过。ab8fb0c 隔离身份与增加真实 dylib 测试，140805e 修正 3 个回环夹具继承非阻塞模式；7 项原失败全部恢复。
- t-20261228-273624 [p1] done 2026-12-29T06:17:52.964Z R2 · iOS 模拟器实启两次，核对 FRB 和数据目录 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
- t-20261229-7aa7f9 [p1] done 2026-12-29T06:17:52.766Z R2c · 修复 iOS 模拟器启动参数丢失并复验冷启 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
- t-20261229-732d92 [p1] done 2026-12-29T05:56:22.505Z R2b · 区分模拟器未进入 Dart、目录桥停滞与控制台丢标 — 8560806：R2b 已定位 iOS 首启在 Dart main 时报 missing_run，尚未进入目录桥。无实启通过声明。
- t-20261228-e83a89 [p1] done 2026-12-29T04:26:38.717Z R1 · macOS 应用实启两次，核对 FRB 和数据目录 — R1：4bc76dc 在 macOS 15.8.3 arm64 Runner 完成两次冷启动，FRB 初始化、沙盒读写和匿名设备标识复用通过。
- t-20261228-f5ac39 [p1] done 2026-12-29T04:26:38.570Z R0 · 在 macOS runner 验证三种无签名 Runner 构建 — R0：4bc76dc 三种无签名宿主构建通过，arm64、Pod 归档与应用镜像 FRB 检查通过，iOS Release 的 15 个入口均在。非签名/真机结论。
- t-20261229-d2ff24 [p1] done 2026-12-29T04:15:04.812Z R2a · 让 iOS 模拟器首启失败可定位且不泄露日志 — 1d7dfd8：模拟器改用非 PTY 采集，输出白名单错误码或首缺阶段，拒绝冲突、非零或缺标。Linux 离线通过，实启归 R2。
- t-20261229-14317c [p1] done 2026-12-29T04:14:27.662Z R0a · 保留 iOS Release Runner 中可供 Dart 查找的 FRB 符号 — 602f8d8：iOS Release/Profile 逐项保留 15 个 FRB 入口，实物检查拒绝仅含 hash 的 Runner。Linux 夹具通过，Darwin 实编另验 R0。
<!-- END generated:taskboard-pointer -->
