# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=97 archived=1 ready=0 doing=2 blocked=0 overdue=0 stale=0
- 状态：doing=2 done=76 new=4 todo=15
- 等级（未终态）：p1=21

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- t-20261230-4e0709 [p1｜P74] doing 80% C9 · iOS 系统分享与剪贴板 · 验收=取消保持静默，权限拒绝和失败可见；无分享面板时需用户确认替代操作，不自动复制。 交付含可运行原生测试与 git diff --check；source too… — 接管 C9，b3b53f6 本地全门禁通过，52886041582 iOS 模拟器测试 exit 65 native-case；先增强脱敏诊断，保留现有测试。
- t-20261230-1be3b1 [p1｜P73] doing 10% D10 · macOS 沙盒下载与完成回执 · 验收=拒绝不安全重定向、取消、断网、失败清理临时文件与授权过期；写入完成才回成功。 交付含可运行原生测试与 git diff --check；source tool… — D9 单端验收通过；复用干净 worktree apple/m3-d10 @ b3b53f6 派给 6b26c59c，父复核整合并跑无签名 Apple CI。

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-a4d063 [p1] done 2026-12-31T03:28:30.775Z D9 · macOS 系统分享与剪贴板 — D9 62e1ada + 共享 UI bd6b297 → b3b53f6。macOS 分享等待服务完成，取消静默，失败可见，用户确认才复制。核实 macOS 单端通过，不含 iOS 失败、系统钥匙串…
- t-20261230-e5005b [p1] done 2026-12-31T01:48:09.637Z D8 · macOS 目录授权与图片保存 — 2161f1d → 347f266，0ef7984 补目录卷身份校验；持久书签与一次性 NSSavePanel 分离，最小 user-selected.read-write + app-scope，…
- t-20261230-cfb647 [p1] done 2026-12-31T01:48:09.542Z C8 · iOS 目录授权与图片保存 — f224365 → 393c39e，0ef7984 补图片文件名校验；目录面板与持久书签、独占落盘、授权范围清理，新增 12 项原生用例。 ncm/files v1 pickDirectory/sa…
- t-20261230-d0d0c4 [p1] done 2026-12-31T00:54:18.244Z D7 · macOS 受控文件选择和导入 — 75068a6 + 09a3880 → fbba949：macOS 仅用户选择的文件只读，NSOpenPanel 授权内异步复制、关闭授权后回唯一文件名，过期与失败按归属清理。无签名通过，真机授权交…
- t-20261230-f15c92 [p1] done 2026-12-31T00:54:18.104Z C7 · iOS 受控文件选择和导入 — 81c438f → d6923d5：iOS 单选音频，仅授权期内协调复制至 cloud_upload，关闭授权后回安全唯一文件名；旧引擎结果失效，过期副本按归属清理。无签名通过，真机授权交互未验。
- t-20261228-9cb5ed [p1] done 2026-12-30T23:54:11.363Z M4 验收 · Apple CI、签名隔离与分发证据 — 只读核证通过：普通 Apple CI 与两端独立的手动发布就绪门隔离；iOS 正式 IPA/TestFlight、macOS Developer ID 公证资产均禁发，未执行签名、归档、上传或真机验…
- t-20261230-2e7a78 [p1] done 2026-12-30T23:54:11.275Z D6 · macOS 输出设备及睡眠唤醒事件 — 0b133aa → 4e0c6e1：macOS 监听默认输出 ID，切换先丢失再接通；睡眠暂停，唤醒沿用捕获代次核实路由或丢弃旧流，不自动继续。无签名门通过，实机留 DV3。
- t-20261230-ab97a7 [p1] done 2026-12-30T23:53:54.878Z C6 · iOS 路由、中断及前后台事件 — 63e9dcb + 53504be → 763ee50：iOS 应用/场景后台暂停、系统中断按捕获代次和 shouldResume 配对，路由丢失/恢复与媒体重置投 Rust；无自动外放或回前台续播…
- t-20261230-65316d [p1] done 2026-12-30T12:33:55.530Z D5 · macOS 前台默认输出接线与失败重试 — cff3174 → main 9e40115：新增 macOS AudioDevice.swift 与合成测试；AudioDeviceHost 封装 S3a 只读代次查询/带显式代次事件投递（@_s…
- t-20261230-ca800d [p1] done 2026-12-30T12:33:55.454Z C5 · iOS 前台首次建流才激活音频会话 — f0cea36 + 父修 aa45fd5 → main fc58e73：新增 iOS AudioSessionActivator 与合成测试；引擎 setup 每进程注册一次 AVAudioSess…
<!-- END generated:taskboard-pointer -->
