# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=42 archived=1 ready=3 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=26 todo=16
- 等级（未终态）：p1=16

## 待领取（ready，按 priority/level/seq）
- t-20261228-77f819 [p1｜P83] E2 · 给 Darwin 增加共享 Rust 和 Dart 回归测试 · 验收=提供 macOS runner SHA、URL、cargo test --locked -p ncm-service -p ncm_ffi -p ncm-pl…
- t-20261228-bcac6e [p1｜P78] P1 · 定义五平台能力与可注入的调用结果 · 验收=cd ui && dart analyze；flutter test 指定新增测试，列出五平台、缺插件、协议不匹配、拒绝与用户取消的断言。
- t-20261228-da6d4b [p1｜P69] A1c · 接通 Apple rodio/CPAL 输出与按需重建 · 验收=三目标 cargo tree --locked 均含 rodio/CPAL，cargo test --locked -p ncm-playback --lib…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-273624 [p1] done 2026-12-29T06:17:52.964Z R2 · iOS 模拟器实启两次，核对 FRB 和数据目录 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
- t-20261229-7aa7f9 [p1] done 2026-12-29T06:17:52.766Z R2c · 修复 iOS 模拟器启动参数丢失并复验冷启 — f8c1fa4 iOS 18.5 模拟器两次冷启、FRB 与设备身份复用通过（非真机）。
- t-20261229-732d92 [p1] done 2026-12-29T05:56:22.505Z R2b · 区分模拟器未进入 Dart、目录桥停滞与控制台丢标 — 8560806：R2b 已定位 iOS 首启在 Dart main 时报 missing_run，尚未进入目录桥。无实启通过声明。
- t-20261228-e83a89 [p1] done 2026-12-29T04:26:38.717Z R1 · macOS 应用实启两次，核对 FRB 和数据目录 — R1：4bc76dc 在 macOS 15.8.3 arm64 Runner 完成两次冷启动，FRB 初始化、沙盒读写和匿名设备标识复用通过。
- t-20261228-f5ac39 [p1] done 2026-12-29T04:26:38.570Z R0 · 在 macOS runner 验证三种无签名 Runner 构建 — R0：4bc76dc 三种无签名宿主构建通过，arm64、Pod 归档与应用镜像 FRB 检查通过，iOS Release 的 15 个入口均在。非签名/真机结论。
- t-20261229-d2ff24 [p1] done 2026-12-29T04:15:04.812Z R2a · 让 iOS 模拟器首启失败可定位且不泄露日志 — 1d7dfd8：模拟器改用非 PTY 采集，输出白名单错误码或首缺阶段，拒绝冲突、非零或缺标。Linux 离线通过，实启归 R2。
- t-20261229-14317c [p1] done 2026-12-29T04:14:27.662Z R0a · 保留 iOS Release Runner 中可供 Dart 查找的 FRB 符号 — 602f8d8：iOS Release/Profile 逐项保留 15 个 FRB 入口，实物检查拒绝仅含 hash 的 Runner。Linux 夹具通过，Darwin 实编另验 R0。
- t-20261228-917496 [p1] done 2026-12-29T03:28:00.315Z A1b · 用假输出验证中断、暂停和过期回调 — 2e19ad3 A1b：播放输出按请求代次、重建尝试和恢复意图处理回调；假输出离线验收，不含 Swift 或音频硬件接线。
- t-20261228-ba9a64 [p1] done 2026-12-29T03:28:00.234Z S2 · 提供可复用的 Apple 启动及目录重启冒烟探针 — 3dfd794 S2：两次 Debug 冷启动校验目录、沙盒读写、FRB hash、ping、rust.init 及匿名设备标识复用；隔离共享 Keychain，清理仅限本次成功安装的模拟器测试包。…
- t-20261228-65dd90 [p1] done 2026-12-29T02:46:42.206Z A1a · 区分缓存损坏、线程断开和输出不可用 — A1a 已由租约持有会话交接整合：apple/a1a (d1cc7f6 → cbae7da → de6a159) 合入本地 main 2b12946。无输出/断线/超时返回可见失败、保留缓存，不重下…
<!-- END generated:taskboard-pointer -->
