# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=94 archived=1 ready=0 doing=2 blocked=0 overdue=0 stale=0
- 状态：doing=2 done=46 new=4 todo=42
- 等级（未终态）：p1=48

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- t-20261230-8225f5 [p1｜P90] doing 15% C1 · iOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 · 验收=验证探测版本、未知能力、重复注册、成功/拒绝/无处理程序、重复回调与恶意 URL；只允许有 host 无用户信息的 HTTP(S)，不记 URL，不静默跳转或… — 已派独立 worktree apple/c1@1b6e95d。主仓契约、MV 回滚、启动与工具接线定向 68/68，Apple CI 脚本 9/9；等待原生实…
- t-20261230-bbad49 [p1｜P89] doing 15% D1 · macOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 · 验收=验证探测版本、未知能力、重复注册、成功/拒绝/无处理程序、重复回调与恶意 URL；只允许有 host 无用户信息的 HTTP(S)，不记 URL，不静默跳转或… — 已派独立 worktree apple/d1@1b6e95d。主仓契约、MV 回滚、启动与工具接线定向 68/68，Apple CI 脚本 9/9；等待原生实…

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261228-cd74cf [p1] done 2026-12-30T00:27:10.078Z G4 · 按平台拆保护环境、签名和分发验证 — 已排 8 张分发卡。无密钥负例先行，两端独立审批及 M3 依赖，签名与分发 4 卡保留草稿。Apple 默认禁发，未接触凭据。
- t-20261228-c15835 [p1] done 2026-12-30T00:26:28.466Z G3 · 按 M2 实际接口拆两个平台的原生开发与真机用例 — 已排 37 卡：5 共享、iOS 10 和 macOS 11 原生能力、双端 Runner 核证及 9 项独立实机验收。首对 C1/D1 外链桥，按端串行。
- t-20261228-12a60a [p1] done 2026-12-30T00:16:13.942Z M2 验收 · 五平台能力分流与降级回归 — M2 五平台共享层通过：四项修复已整合，v0.57.0 dce16ee 全量 2315 含 21 像素 golden，CI 6/6、Release 8/8、Apple 无签名 7/7。只发布原三端。
- t-20261229-922df4 [p1] done 2026-12-29T23:50:45.530Z P5a · 音频设置使用同一平台来源并修正 iOS 解码说明 — 父审合入 92e9a58 → main@1c7ab66，播放设置统一注入或实际进程平台；五端淡入、缓存与解码分流，iOS 保留仅前台说明，未改播放后端。
- t-20261229-df91e6 [p1] done 2026-12-29T23:36:59.245Z P4a · MV 取消时恢复歌曲且不报播放失败 — MV 取消只回滚本次实际暂停，不误报失败；缺宿主、拒绝和成功按实际结果提示，处理前台恢复早于回执。apple/p4a 8fd042c 已合入 main 534bf6f。
- t-20261229-7c8c67 [p1] done 2026-12-29T23:25:09.996Z P3a · 图片保存取消不报失败 — 六处保存入口取消后静默、解除忙碌并可手动重试；缺宿主、拒绝与实际错误仍提示。0b01a8e 合入本地 main bc42afc。
- t-20261229-646957 [p1] done 2026-12-29T23:07:15.919Z P2a · 登录取消、账号引导与活动页缺宿主提示 — Android 登录取消静默，账号页仅按实际能力提示扫码；年度报告区分未支持、取消和失败。apple/p2a b585a85 已合入本地 main 3365047。
- t-20261228-10fd13 [p1] done 2026-12-29T12:37:49.785Z P5 · iOS 不挂桌面壳，前后台策略可测试 — P5 已整合本地 main：iOS 只在 paused 暂停，拦截在途起播/曲末续播，回前台需手动继续；定时只停不退出，隐藏桌面壳与后台选项。macOS 使用桌面布局、Cmd+F 与系统退出，不走 …
- t-20261228-a32380 [p1] done 2026-12-29T12:11:57.382Z M2 验收 · Apple 输出、恢复与 Darwin 回归 — M2 共享音频核证通过（A1a–A1d + ADR，非设备可用性）：两端编入真实 rodio/CPAL，离线假输出与 Darwin 回归通过。iOS 未注册 AVAudioSession 激活器，当…
- t-20261228-8d1ff7 [p1] done 2026-12-29T12:01:25.813Z A1d · 验证 Darwin 播放构建与共享状态回归 — PASS · P-10 同步修复后同 SHA Apple 独立验证 7/7，替代旧 cbabf0d 失败。https://github.com/xiaquwan1001/netease-mini-p…
<!-- END generated:taskboard-pointer -->
