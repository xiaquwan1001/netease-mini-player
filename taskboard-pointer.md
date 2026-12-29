# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=38 archived=1 ready=4 doing=0 blocked=0 overdue=0 stale=0
- 状态：done=19 todo=19
- 等级（未终态）：p1=19

## 待领取（ready，按 priority/level/seq）
- t-20261228-f5ac39 [p1｜P86] R0 · 在 macOS runner 验证三种无签名 Runner 构建 · 验收=附 GitHub run URL、SHA、三项 job 结论：cd ui 后 flutter build ios --no-codesign、flutter …
- t-20261228-77f819 [p1｜P83] E2 · 给 Darwin 增加共享 Rust 和 Dart 回归测试 · 验收=提供 macOS runner SHA、URL、cargo test --locked -p ncm-service -p ncm_ffi -p ncm-pl…
- t-20261228-bcac6e [p1｜P78] P1 · 定义五平台能力与可注入的调用结果 · 验收=cd ui && dart analyze；flutter test 指定新增测试，列出五平台、缺插件、协议不匹配、拒绝与用户取消的断言。
- t-20261228-da6d4b [p1｜P69] A1c · 接通 Apple rodio/CPAL 输出与按需重建 · 验收=三目标 cargo tree --locked 均含 rodio/CPAL，cargo test --locked -p ncm-playback --lib…

## 进行中 / 阻塞
- （无）

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-917496 [p1] done 2026-12-29T03:28:00.315Z A1b · 用假输出验证中断、暂停和过期回调 — 2e19ad3 A1b：播放输出按请求代次、重建尝试和恢复意图处理回调；假输出离线验收，不含 Swift 或音频硬件接线。
- t-20261228-ba9a64 [p1] done 2026-12-29T03:28:00.234Z S2 · 提供可复用的 Apple 启动及目录重启冒烟探针 — 3dfd794 S2：两次 Debug 冷启动校验目录、沙盒读写、FRB hash、ping、rust.init 及匿名设备标识复用；隔离共享 Keychain，清理仅限本次成功安装的模拟器测试包。…
- t-20261228-65dd90 [p1] done 2026-12-29T02:46:42.206Z A1a · 区分缓存损坏、线程断开和输出不可用 — A1a 已由租约持有会话交接整合：apple/a1a (d1cc7f6 → cbae7da → de6a159) 合入本地 main 2b12946。无输出/断线/超时返回可见失败、保留缓存，不重下…
- t-20261228-fcd40f [p1] done 2026-12-29T02:30:24.123Z S1 · 统一 Apple 首帧、Rust 初始化与重启使用的沙盒目录 — 主线 fb9030b + 00388c8：iOS/macOS 原生 Application Support 目录、缓存排除备份、首帧及初始化同源，拒绝或缺插件时本地化报错，不回退。Apple 真正重…
- t-20261228-15108d [p1] done 2026-12-29T00:59:08.238Z E1 · 把无签名 Runner 构建接入单一 Apple CI 门 — 已整合 apple/e1 至 d1cc7f6。apple-host 三目标门及只读 Apple workflow，保留 apple-ffi。复核修正 pub get 目录、.dev ID、macOS…
- t-20261228-86954e [p1] done 2026-12-29T00:57:07.401Z K4 · 拦截注销或切号后迟到的身份提交 — 已整合 b459bce（apple/k4 2dee5d3）。身份写入串行化，代际复核早于落盘；不跨网络 await 持锁。Darwin 未实跑，归 E2。
- t-20261228-68dab9 [p1] done 2026-12-29T00:44:40.464Z K3 · 验证切号失败的内存、磁盘与重启一致性 — 接续过期租约下已有 25f3932，另补 254efa0；主仓 0ed00cf / 9d7eb50。修复 Apple 切号回滚、重启、锁定后重试和匿名资料残留。假后端，未验 Darwin。
- t-20261228-d07851 [p1] done 2026-12-28T23:24:09.865Z H2 · 替换 Apple 模板图标，纳入现有像素门 — apple/h2 基线 1f4e73d 提交 49084ab。原几何图标生成 iOS 15 张 RGB、macOS 7 张圆角 PNG 并校验 29 个 Xcode 槽位；修复字节门漏文件、--ou…
- t-20261228-06e693 [p1] done 2026-12-28T15:28:08.251Z K2 · 验证注销、移除失败和重启的完整调用顺序 — K2 committed as dc1b6b0 on apple/k2; actual logout/account_remove storage-order tests and Apple res…
- t-20261228-1f9160 [p1] done 2026-12-28T15:25:30.499Z H3 · 校准 CocoaPods 静态链接与 FRB 装载入口 — H3 committed as 44e1b15 on apple/h3; PodSpec user-target force_load contract and checker updated.
<!-- END generated:taskboard-pointer -->
