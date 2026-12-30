# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=95 archived=1 ready=1 doing=2 blocked=0 overdue=0 stale=0
- 状态：doing=2 done=50 new=4 todo=39
- 等级（未终态）：p1=45

## 待领取（ready，按 priority/level/seq）
- t-20261230-f710e8 [p1｜P54] R0 · Apple 无凭据时默认禁发及原三端资产回归 · 验收=python3 tools/test_apple_ci.py；bash tools/ci-gates.sh list；模拟过期 SHA/版本不匹配、无环境授权…

## 进行中 / 阻塞
- t-20261230-cd8bd5 [p1｜P85] doing 10% S2 · 把代次与系统事件协调接入生产播放线程 · 验收=cd core && cargo test --locked --offline -p ncm-playback --lib && cargo clippy … — db0e1fe 基线，apple/m3-s2 独立工作树已派发；父持租约复核接口、整合和 Darwin 证据。
- t-20261230-6fc7a5 [p1｜P82] doing 10% S5 · 为双端 Keychain 原生验证提供隔离的 Rust 测试入口 · 验收=cd core && cargo test --locked --offline -p ncm-service -p ncm_ffi && cargo cli… — db0e1fe 基线，apple/m3-s5 独立工作树已派发；父持租约复核接口、整合和 Darwin 证据。

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-2d8c37 [p1] done 2026-12-30T02:02:00.843Z S4 · 原生测试门：拒绝空测试、失败和缺 SDK 的假绿 — 03f1fde → 048423f。Apple CI 7/7；iOS 模拟器原生 5/5，macOS 原生 4/4，均零跳过零失败；两端双冷启动、三目标构建与 Darwin 共享回归通过。未做真机、…
- t-20261230-5cd185 [p1] done 2026-12-30T01:39:31.204Z S1 · Apple 账号能力按宿主逐项探测，默认关闭 — 70cdd6a → 048423f。Apple 登录、投影和官方活动页独立探测，同走 ncm/auth v1，异常及过期操作不外跳，原三端兼容。假宿主验收，系统后端和原生登录未验。
- t-20261230-bbad49 [p1] done 2026-12-30T01:09:11.208Z D1 · macOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — macOS f112ac5 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。4 项原生测试已提交待 S4 …
- t-20261230-8225f5 [p1] done 2026-12-30T01:09:11.143Z C1 · iOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — iOS 33812df 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。5 项原生测试已提交待 S4 执行…
- t-20261228-cd74cf [p1] done 2026-12-30T00:27:10.078Z G4 · 按平台拆保护环境、签名和分发验证 — 已排 8 张分发卡。无密钥负例先行，两端独立审批及 M3 依赖，签名与分发 4 卡保留草稿。Apple 默认禁发，未接触凭据。
- t-20261228-c15835 [p1] done 2026-12-30T00:26:28.466Z G3 · 按 M2 实际接口拆两个平台的原生开发与真机用例 — 已排 37 卡：5 共享、iOS 10 和 macOS 11 原生能力、双端 Runner 核证及 9 项独立实机验收。首对 C1/D1 外链桥，按端串行。
- t-20261228-12a60a [p1] done 2026-12-30T00:16:13.942Z M2 验收 · 五平台能力分流与降级回归 — M2 五平台共享层通过：四项修复已整合，v0.57.0 dce16ee 全量 2315 含 21 像素 golden，CI 6/6、Release 8/8、Apple 无签名 7/7。只发布原三端。
- t-20261229-922df4 [p1] done 2026-12-29T23:50:45.530Z P5a · 音频设置使用同一平台来源并修正 iOS 解码说明 — 父审合入 92e9a58 → main@1c7ab66，播放设置统一注入或实际进程平台；五端淡入、缓存与解码分流，iOS 保留仅前台说明，未改播放后端。
- t-20261229-df91e6 [p1] done 2026-12-29T23:36:59.245Z P4a · MV 取消时恢复歌曲且不报播放失败 — MV 取消只回滚本次实际暂停，不误报失败；缺宿主、拒绝和成功按实际结果提示，处理前台恢复早于回执。apple/p4a 8fd042c 已合入 main 534bf6f。
- t-20261229-7c8c67 [p1] done 2026-12-29T23:25:09.996Z P3a · 图片保存取消不报失败 — 六处保存入口取消后静默、解除忙碌并可手动重试；缺宿主、拒绝与实际错误仍提示。0b01a8e 合入本地 main bc42afc。
<!-- END generated:taskboard-pointer -->
