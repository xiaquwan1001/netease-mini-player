# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=38 archived=1 ready=4 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=17 todo=21
- 等级（未终态）：p1=21

## 待领取（ready，按 priority/level/seq）
- t-20261228-ba9a64 [p1｜P85] S2 · 提供可复用的 Apple 启动及目录重启冒烟探针 · 验收=cd ui && dart analyze；用测试夹具证明未完成初始化、路径错误、超时均非零退出，记录两端实跑入口。普通发行包不增加调试出口。
- t-20261228-77f819 [p1｜P83] E2 · 给 Darwin 增加共享 Rust 和 Dart 回归测试 · 验收=提供 macOS runner SHA、URL、cargo test --locked -p ncm-service -p ncm_ffi -p ncm-pl…
- t-20261228-bcac6e [p1｜P78] P1 · 定义五平台能力与可注入的调用结果 · 验收=cd ui && dart analyze；flutter test 指定新增测试，列出五平台、缺插件、协议不匹配、拒绝与用户取消的断言。
- t-20261228-917496 [p1｜P70] A1b · 用假输出验证中断、暂停和过期回调 · 验收=cd core && cargo test --locked -p ncm-playback --lib；列出重复事件、旧代次、用户暂停、拔出、恢复允许/禁止…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-65dd90 [p1] done 2026-12-29T02:46:42.206Z A1a · 区分缓存损坏、线程断开和输出不可用 — A1a 已由租约持有会话交接整合：apple/a1a (d1cc7f6 → cbae7da → de6a159) 合入本地 main 2b12946。无输出/断线/超时返回可见失败、保留缓存，不重下…
- t-20261228-fcd40f [p1] done 2026-12-29T02:30:24.123Z S1 · 统一 Apple 首帧、Rust 初始化与重启使用的沙盒目录 — 主线 fb9030b + 00388c8：iOS/macOS 原生 Application Support 目录、缓存排除备份、首帧及初始化同源，拒绝或缺插件时本地化报错，不回退。Apple 真正重…
- t-20261228-15108d [p1] done 2026-12-29T00:59:08.238Z E1 · 把无签名 Runner 构建接入单一 Apple CI 门 — 已整合 apple/e1 至 d1cc7f6。apple-host 三目标门及只读 Apple workflow，保留 apple-ffi。复核修正 pub get 目录、.dev ID、macOS…
- t-20261228-86954e [p1] done 2026-12-29T00:57:07.401Z K4 · 拦截注销或切号后迟到的身份提交 — 已整合 b459bce（apple/k4 2dee5d3）。身份写入串行化，代际复核早于落盘；不跨网络 await 持锁。Darwin 未实跑，归 E2。
- t-20261228-68dab9 [p1] done 2026-12-29T00:44:40.464Z K3 · 验证切号失败的内存、磁盘与重启一致性 — 接续过期租约下已有 25f3932，另补 254efa0；主仓 0ed00cf / 9d7eb50。修复 Apple 切号回滚、重启、锁定后重试和匿名资料残留。假后端，未验 Darwin。
- t-20261228-d07851 [p1] done 2026-12-28T23:24:09.865Z H2 · 替换 Apple 模板图标，纳入现有像素门 — apple/h2 基线 1f4e73d 提交 49084ab。原几何图标生成 iOS 15 张 RGB、macOS 7 张圆角 PNG 并校验 29 个 Xcode 槽位；修复字节门漏文件、--ou…
- t-20261228-06e693 [p1] done 2026-12-28T15:28:08.251Z K2 · 验证注销、移除失败和重启的完整调用顺序 — K2 committed as dc1b6b0 on apple/k2; actual logout/account_remove storage-order tests and Apple res…
- t-20261228-1f9160 [p1] done 2026-12-28T15:25:30.499Z H3 · 校准 CocoaPods 静态链接与 FRB 装载入口 — H3 committed as 44e1b15 on apple/h3; PodSpec user-target force_load contract and checker updated.
- t-20261228-b26905 [p1] done 2026-12-28T14:45:58.898Z K1 · 接续身份草稿，验证迁移脱敏与设备标识保留 — K1 apple/identity 881760a → a57809d；原样接续 508606c 的 8 路径，仅在 account.rs 补 Apple 迁移/保存清除伴随键与空值、无后端和写失败…
- t-20261228-cf4225 [p1] done 2026-12-28T14:43:52.265Z H1 · 接续两端 Flutter 工程，收口名称、部署版本与沙盒权限 — apple/hosts 881760a → 6160e643f77a3f3fdf43dee31e349c8e0a28b091；双端轻音 MiniNCM，开发 .dev，macOS 出站。未验 Xco…
<!-- END generated:taskboard-pointer -->
