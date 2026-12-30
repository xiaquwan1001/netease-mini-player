# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=96 archived=1 ready=0 doing=2 blocked=2 overdue=0 stale=0
- 状态：blocked=2 doing=2 done=54 new=4 todo=34
- 等级（未终态）：p1=42

## 待领取（ready，按 priority/level/seq）
- （无）

## 进行中 / 阻塞
- t-20261230-541abd [p1｜P82] doing 5% K6 · 诊断 Apple Keychain 无签名准入失败并定出修复契约 · 验收=产出只读诊断：明确根因、1-2 个可行方案与风险、下一张实现卡的文件范围及验证命令；不承诺未实际验证的签名路径，不输出敏感信息。 — 只读诊断 97df776 无签名宿主 Keychain errSecMissingEntitlement；与 R0 并行。
- t-20261230-b46bdb [p1｜P81] blocked 85% C2 · iOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source… · needs=定位 S5 隔离后端失败阶段（仅返回枚举；不输出原始值），核验模拟器测试宿主权限和写读、重开、清理，修复后须同 SHA 重验。不启用明文回退或签名。 — c33aa20 Apple CI 52680480019 job 163033209375：iOS 模拟器构建通过，RunnerTests exit 65，p…
- t-20261230-09d906 [p1｜P81] blocked 80% D2 · macOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source… · needs=无签名 Apple 宿主调用现有数据保护 Keychain 返回 errSecMissingEntitlement(-34018)：iOS 在 availab… — 97df776 Apple CI https://github.com/xiaquwan1001/netease-mini-player/actions/ru…
- t-20261230-f710e8 [p1｜P54] doing 5% R0 · Apple 无凭据时默认禁发及原三端资产回归 · 验收=python3 tools/test_apple_ci.py；bash tools/ci-gates.sh list；模拟过期 SHA/版本不匹配、无环境授权… — 已从 ab926fb 开独立 worktree apple-m3-r0，核对禁发与原三端发布回归门。

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-2dea86 [p1] done 2026-12-30T05:27:27.271Z S3b · 异步输出错误可见、可重试且不误删缓存 — 260195e → 整合入本地 main：PlayerState.output_error 仅投影稳定 PlaybackFailure，区分缓存/输出失败，错误通道只回稳定码；输出失败可见、去重、不…
- t-20261230-c42c9f [p1] done 2026-12-30T04:38:48.746Z S3a · 接出音频宿主注册与事件投递边界 — 990c7be + 75ab4ba → 5530872，Apple 音频宿主注册和按代次投递已接出。三目标归档已核验；不含 Swift 注册、真机出声及 S3b 界面错误投影。
- t-20261230-6fc7a5 [p1] done 2026-12-30T03:19:06.834Z S5 · 为双端 Keychain 原生验证提供隔离的 Rust 测试入口 — 1206e55 + b120279 → 04aecea。双端测试镜像有隔离自检入口，三目标普通产物无入口，C2/D2 契约已记录。未执行系统 Keychain 实测或进程重启。
- t-20261230-cd8bd5 [p1] done 2026-12-30T03:19:06.757Z S2 · 把代次与系统事件协调接入生产播放线程 — 3f11b55 → 04aecea，测试锁断言 ceedaeb。生产线程接入 OutputCoordinator，宿主与 CPAL 代次事件、撤销、失效输出重建、渐进待跳通过。未验真机出声及 Swi…
- t-20261230-2d8c37 [p1] done 2026-12-30T02:02:00.843Z S4 · 原生测试门：拒绝空测试、失败和缺 SDK 的假绿 — 03f1fde → 048423f。Apple CI 7/7；iOS 模拟器原生 5/5，macOS 原生 4/4，均零跳过零失败；两端双冷启动、三目标构建与 Darwin 共享回归通过。未做真机、…
- t-20261230-5cd185 [p1] done 2026-12-30T01:39:31.204Z S1 · Apple 账号能力按宿主逐项探测，默认关闭 — 70cdd6a → 048423f。Apple 登录、投影和官方活动页独立探测，同走 ncm/auth v1，异常及过期操作不外跳，原三端兼容。假宿主验收，系统后端和原生登录未验。
- t-20261230-bbad49 [p1] done 2026-12-30T01:09:11.208Z D1 · macOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — macOS f112ac5 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。4 项原生测试已提交待 S4 …
- t-20261230-8225f5 [p1] done 2026-12-30T01:09:11.143Z C1 · iOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — iOS 33812df 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。5 项原生测试已提交待 S4 执行…
- t-20261228-cd74cf [p1] done 2026-12-30T00:27:10.078Z G4 · 按平台拆保护环境、签名和分发验证 — 已排 8 张分发卡。无密钥负例先行，两端独立审批及 M3 依赖，签名与分发 4 卡保留草稿。Apple 默认禁发，未接触凭据。
- t-20261228-c15835 [p1] done 2026-12-30T00:26:28.466Z G3 · 按 M2 实际接口拆两个平台的原生开发与真机用例 — 已排 37 卡：5 共享、iOS 10 和 macOS 11 原生能力、双端 Runner 核证及 9 项独立实机验收。首对 C1/D1 外链桥，按端串行。
<!-- END generated:taskboard-pointer -->
