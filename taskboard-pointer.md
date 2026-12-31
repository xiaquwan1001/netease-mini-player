# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=97 archived=1 ready=0 doing=2 blocked=0 overdue=0 stale=0
- 状态：doing=2 done=80 new=4 todo=11
- 等级（未终态）：p1=17

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- t-20261230-891cad [p1｜P71] doing 5% CR · iPhone 无签名 Runner 原生回归核证 · 验收=bash tools/ci-gates.sh apple-native --required ios-simulator；bash tools/ci-gate… — 已基于已整合且 Apple CI 7/7 的 89fcb3a 开独立只读工作树 apple-m3-cr，peer 5ea1a2d2 接单核证同 SHA iOS…
- t-20261230-8f91a9 [p1｜P71] doing 5% DR · Apple Silicon Mac 无签名 Runner 原生回归核证 · 验收=bash tools/ci-gates.sh apple-native --required macos；bash tools/ci-gates.sh app… — 已基于已整合且 Apple CI 7/7 的 89fcb3a 开独立只读工作树 apple-m3-dr，peer ef9c4c53 接单核证同 SHA mac…

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-9422db [p1] done 2026-12-31T07:28:52.369Z D11 · macOS 窗口菜单与系统快捷键 — D11 75b1b80 + 父修 fe2d4b2 → 89fcb3a：macOS 关闭窗口保留 Flutter 引擎和播放状态，Dock 重开恢复同一窗口与焦点，Cmd+F/W/Q 按系统语义，防止…
- t-20261230-17ae07 [p1] done 2026-12-31T07:28:52.304Z C10 · iOS 沙盒下载与完成回执 — C10 250665c + 父修 89fcb3a → 89fcb3a：iOS URLSession 同源 HTTPS 下载、一次性目录授权、独占发布与完成回执；拒绝不安全重定向、取消、断网与过期清理。
- t-20261230-1be3b1 [p1] done 2026-12-31T05:03:41.018Z D10 · macOS 沙盒下载与完成回执 — D10 72bc62b + 011c264 → 452d000：macOS 用户授权目标、独占写入、同源 HTTPS 重定向、完成回执与失败清理。
- t-20261230-4e0709 [p1] done 2026-12-31T05:03:40.983Z C9 · iOS 系统分享与剪贴板 — C9 5efe110 + db42ebc 与共享 UI bd6b297，fa55b90 将 iPhone 可无 popover 与非空锚点分开测试。显式复制，取消静默，无分享能力须确认替代操作。
- t-20261230-a4d063 [p1] done 2026-12-31T03:28:30.775Z D9 · macOS 系统分享与剪贴板 — D9 62e1ada + 共享 UI bd6b297 → b3b53f6。macOS 分享等待服务完成，取消静默，失败可见，用户确认才复制。核实 macOS 单端通过，不含 iOS 失败、系统钥匙串…
- t-20261230-e5005b [p1] done 2026-12-31T01:48:09.637Z D8 · macOS 目录授权与图片保存 — 2161f1d → 347f266，0ef7984 补目录卷身份校验；持久书签与一次性 NSSavePanel 分离，最小 user-selected.read-write + app-scope，…
- t-20261230-cfb647 [p1] done 2026-12-31T01:48:09.542Z C8 · iOS 目录授权与图片保存 — f224365 → 393c39e，0ef7984 补图片文件名校验；目录面板与持久书签、独占落盘、授权范围清理，新增 12 项原生用例。 ncm/files v1 pickDirectory/sa…
- t-20261230-d0d0c4 [p1] done 2026-12-31T00:54:18.244Z D7 · macOS 受控文件选择和导入 — 75068a6 + 09a3880 → fbba949：macOS 仅用户选择的文件只读，NSOpenPanel 授权内异步复制、关闭授权后回唯一文件名，过期与失败按归属清理。无签名通过，真机授权交…
- t-20261230-f15c92 [p1] done 2026-12-31T00:54:18.104Z C7 · iOS 受控文件选择和导入 — 81c438f → d6923d5：iOS 单选音频，仅授权期内协调复制至 cloud_upload，关闭授权后回安全唯一文件名；旧引擎结果失效，过期副本按归属清理。无签名通过，真机授权交互未验。
- t-20261228-9cb5ed [p1] done 2026-12-30T23:54:11.363Z M4 验收 · Apple CI、签名隔离与分发证据 — 只读核证通过：普通 Apple CI 与两端独立的手动发布就绪门隔离；iOS 正式 IPA/TestFlight、macOS Developer ID 公证资产均禁发，未执行签名、归档、上传或真机验…
<!-- END generated:taskboard-pointer -->
