# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=97 archived=1 ready=0 doing=0 blocked=7 overdue=0 stale=0
- 状态：blocked=7 done=82 todo=8
- 等级（未终态）：p1=15

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- t-20261230-a667c4 [p1｜P70] blocked 0% CV1 · iPhone 实机 · Keychain 重启与账户隔离 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 iPhone 真机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-945a02 [p1｜P70] blocked 0% DV1 · Apple Silicon Mac 实机 · Keychain 重启与账户隔离 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 Apple Silicon Mac 实机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-27aae8 [p1｜P69] blocked 0% CV2 · iPhone 实机 · 前台出声与缓存 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 iPhone 真机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-fe7da5 [p1｜P69] blocked 0% DV2 · Apple Silicon Mac 实机 · 前台出声与缓存 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 Apple Silicon Mac 实机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-7426df [p1｜P67] blocked 0% CV4 · iPhone 实机 · 外链、MV 与文件边界 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 iPhone 真机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-58d139 [p1｜P67] blocked 0% DV4 · Apple Silicon Mac 实机 · 外链、MV 与文件边界 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 Apple Silicon Mac 实机测试条件；只有用户明确说明具备条件后才恢复
- t-20261230-8d83be [p1｜P66] blocked 0% DV5 · Apple Silicon Mac 实机 · 干净环境安装与窗口行为 · 验收=仅用户实机核验：记录 SHA/版本、OS、机型（非序列号）、逐项预期、实际结果、脱敏证据。缺授权、缺包、无实机或部分用例未验须暂停；模拟器/编译/假数据不能代… · needs=用户未明确具备 Apple Silicon Mac 实机测试条件；只有用户明确说明具备条件后才恢复

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-891cad [p1] done 2026-12-31T07:33:55.372Z CR · iPhone 无签名 Runner 原生回归核证 — CR 只读核证通过：89fcb3a 的 iOS 无签名模拟器宿主、82 项 RunnerTests 与两次冷启动同 SHA CI 全过；仅无签名回归，非真机、Keychain 或分发验收。
- t-20261230-8f91a9 [p1] done 2026-12-31T07:33:39.520Z DR · Apple Silicon Mac 无签名 Runner 原生回归核证 — DR 只读核证通过：89fcb3a 的 macOS 无签名宿主、79 项 RunnerTests 与两次冷启动同 SHA CI 全过；仅无签名回归，非真机、Keychain 或分发验收。
- t-20261230-9422db [p1] done 2026-12-31T07:28:52.369Z D11 · macOS 窗口菜单与系统快捷键 — D11 75b1b80 + 父修 fe2d4b2 → 89fcb3a：macOS 关闭窗口保留 Flutter 引擎和播放状态，Dock 重开恢复同一窗口与焦点，Cmd+F/W/Q 按系统语义，防止…
- t-20261230-17ae07 [p1] done 2026-12-31T07:28:52.304Z C10 · iOS 沙盒下载与完成回执 — C10 250665c + 父修 89fcb3a → 89fcb3a：iOS URLSession 同源 HTTPS 下载、一次性目录授权、独占发布与完成回执；拒绝不安全重定向、取消、断网与过期清理。
- t-20261230-1be3b1 [p1] done 2026-12-31T05:03:41.018Z D10 · macOS 沙盒下载与完成回执 — D10 72bc62b + 011c264 → 452d000：macOS 用户授权目标、独占写入、同源 HTTPS 重定向、完成回执与失败清理。
- t-20261230-4e0709 [p1] done 2026-12-31T05:03:40.983Z C9 · iOS 系统分享与剪贴板 — C9 5efe110 + db42ebc 与共享 UI bd6b297，fa55b90 将 iPhone 可无 popover 与非空锚点分开测试。显式复制，取消静默，无分享能力须确认替代操作。
- t-20261230-a4d063 [p1] done 2026-12-31T03:28:30.775Z D9 · macOS 系统分享与剪贴板 — D9 62e1ada + 共享 UI bd6b297 → b3b53f6。macOS 分享等待服务完成，取消静默，失败可见，用户确认才复制。核实 macOS 单端通过，不含 iOS 失败、系统钥匙串…
- t-20261230-e5005b [p1] done 2026-12-31T01:48:09.637Z D8 · macOS 目录授权与图片保存 — 2161f1d → 347f266，0ef7984 补目录卷身份校验；持久书签与一次性 NSSavePanel 分离，最小 user-selected.read-write + app-scope，…
- t-20261230-cfb647 [p1] done 2026-12-31T01:48:09.542Z C8 · iOS 目录授权与图片保存 — f224365 → 393c39e，0ef7984 补图片文件名校验；目录面板与持久书签、独占落盘、授权范围清理，新增 12 项原生用例。 ncm/files v1 pickDirectory/sa…
- t-20261230-d0d0c4 [p1] done 2026-12-31T00:54:18.244Z D7 · macOS 受控文件选择和导入 — 75068a6 + 09a3880 → fbba949：macOS 仅用户选择的文件只读，NSOpenPanel 授权内异步复制、关闭授权后回唯一文件名，过期与失败按归属清理。无签名通过，真机授权交…
<!-- END generated:taskboard-pointer -->
