# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=95 archived=1 ready=2 doing=2 blocked=0 overdue=0 stale=0
- 状态：doing=2 done=52 new=4 todo=37
- 等级（未终态）：p1=43

## 待领取（ready，按 priority/level/seq）
- t-20261230-09d906 [p1｜P81] D2 · macOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source…
- t-20261230-f710e8 [p1｜P54] R0 · Apple 无凭据时默认禁发及原三端资产回归 · 验收=python3 tools/test_apple_ci.py；bash tools/ci-gates.sh list；模拟过期 SHA/版本不匹配、无环境授权…

## 进行中 / 阻塞
- t-20261230-c42c9f [p1｜P84] doing 10% S3a · 接出音频宿主注册与事件投递边界 · 验收=cd core && cargo test --locked -p ncm_ffi && cargo test --locked -p ncm-playbac… — 907ffad 整合 v0.58.0 后，由 apple/m3-s3a 独立工作区实施，父持租约，待本地复验及 Apple CI。
- t-20261230-b46bdb [p1｜P81] doing 10% C2 · iOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source… — 907ffad 整合 v0.58.0 后，由 apple/m3-c2 独立工作区实施，父持租约，待本地复验及 Apple CI。

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-6fc7a5 [p1] done 2026-12-30T03:19:06.834Z S5 · 为双端 Keychain 原生验证提供隔离的 Rust 测试入口 — 1206e55 + b120279 → 04aecea。双端测试镜像有隔离自检入口，三目标普通产物无入口，C2/D2 契约已记录。未执行系统 Keychain 实测或进程重启。
- t-20261230-cd8bd5 [p1] done 2026-12-30T03:19:06.757Z S2 · 把代次与系统事件协调接入生产播放线程 — 3f11b55 → 04aecea，测试锁断言 ceedaeb。生产线程接入 OutputCoordinator，宿主与 CPAL 代次事件、撤销、失效输出重建、渐进待跳通过。未验真机出声及 Swi…
- t-20261230-2d8c37 [p1] done 2026-12-30T02:02:00.843Z S4 · 原生测试门：拒绝空测试、失败和缺 SDK 的假绿 — 03f1fde → 048423f。Apple CI 7/7；iOS 模拟器原生 5/5，macOS 原生 4/4，均零跳过零失败；两端双冷启动、三目标构建与 Darwin 共享回归通过。未做真机、…
- t-20261230-5cd185 [p1] done 2026-12-30T01:39:31.204Z S1 · Apple 账号能力按宿主逐项探测，默认关闭 — 70cdd6a → 048423f。Apple 登录、投影和官方活动页独立探测，同走 ncm/auth v1，异常及过期操作不外跳，原三端兼容。假宿主验收，系统后端和原生登录未验。
- t-20261230-bbad49 [p1] done 2026-12-30T01:09:11.208Z D1 · macOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — macOS f112ac5 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。4 项原生测试已提交待 S4 …
- t-20261230-8225f5 [p1] done 2026-12-30T01:09:11.143Z C1 · iOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — iOS 33812df 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。5 项原生测试已提交待 S4 执行…
- t-20261228-cd74cf [p1] done 2026-12-30T00:27:10.078Z G4 · 按平台拆保护环境、签名和分发验证 — 已排 8 张分发卡。无密钥负例先行，两端独立审批及 M3 依赖，签名与分发 4 卡保留草稿。Apple 默认禁发，未接触凭据。
- t-20261228-c15835 [p1] done 2026-12-30T00:26:28.466Z G3 · 按 M2 实际接口拆两个平台的原生开发与真机用例 — 已排 37 卡：5 共享、iOS 10 和 macOS 11 原生能力、双端 Runner 核证及 9 项独立实机验收。首对 C1/D1 外链桥，按端串行。
- t-20261228-12a60a [p1] done 2026-12-30T00:16:13.942Z M2 验收 · 五平台能力分流与降级回归 — M2 五平台共享层通过：四项修复已整合，v0.57.0 dce16ee 全量 2315 含 21 像素 golden，CI 6/6、Release 8/8、Apple 无签名 7/7。只发布原三端。
- t-20261229-922df4 [p1] done 2026-12-29T23:50:45.530Z P5a · 音频设置使用同一平台来源并修正 iOS 解码说明 — 父审合入 92e9a58 → main@1c7ab66，播放设置统一注入或实际进程平台；五端淡入、缓存与解码分流，iOS 保留仅前台说明，未改播放后端。
<!-- END generated:taskboard-pointer -->
