# Taskboard 任务指针

<!-- BEGIN generated:taskboard-pointer -->
> 本段由 `taskboard index --write` 生成，勿手改（`taskboard index --check` 校验漂移）；数据源：board.db · board=netease-mini-player-3d57b1ab。
> 时间口径：UTC（到期/过期按当前时刻现算；块内不含生成时间，重复生成幂等）。

## 总览
- active=97 archived=1 ready=1 doing=1 blocked=2 overdue=0 stale=0
- 状态：blocked=2 doing=1 done=57 new=4 todo=33
- 等级（未终态）：p1=40

## 待领取（ready，按 priority/level/seq）
- t-20261230-439547 [p1｜P53] RM1 · macOS 独立保护环境和拒签负例 · 验收=python3 tools/test_release_macos.py；无审批、非受信 ref、缺该端 M3/版本/凭据/独立授权、SHA 不符均禁发。普通 …

## 进行中 / 阻塞
- t-20261230-b46bdb [p1｜P81] blocked 85% C2 · iOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source… · needs=定位 S5 隔离后端失败阶段（仅返回枚举；不输出原始值），核验模拟器测试宿主权限和写读、重开、清理，修复后须同 SHA 重验。不启用明文回退或签名。 — c33aa20 Apple CI 52680480019 job 163033209375：iOS 模拟器构建通过，RunnerTests exit 65，p…
- t-20261230-09d906 [p1｜P81] blocked 80% D2 · macOS 隔离核验系统 Keychain 后端 · 验收=写/读/重启/移除，拒绝与锁定不得退明文；未实际进入系统后端不算通过，禁止输出敏感值。 交付含可运行原生测试与 git diff --check；source… · needs=无签名 Apple 宿主调用现有数据保护 Keychain 返回 errSecMissingEntitlement(-34018)：iOS 在 availab… — 97df776 Apple CI https://github.com/xiaquwan1001/netease-mini-player/actions/ru…
- t-20261230-163339 [p1｜P53] doing 5% RI1 · iOS 独立保护环境和拒签负例 · 验收=python3 tools/test_release_ios.py；无审批、非受信 ref、缺该端 M3/版本/凭据/独立授权、SHA 不符均禁发。普通 CI… — 已从 50fc14c 开 apple-m3-ri1；新增独立 iOS 保护环境就绪检查工作流与拒签负例。

## 到期 / 过期（时效性）
- （无）

## 最近完成（最近 10 条，轮回窗口外已归档）
- t-20261230-baa860 [p1] done 2026-12-30T05:48:55.051Z K7 · 无签名宿主 Keychain 门不伪绿并保留签名往返入口 — 0c46bee → 本地 main：普通无签名 hosted 门仍编译 KeychainTests 但跳过执行，输出明确 host-only/非系统 Keychain 验收；新增 --keychai…
- t-20261230-f710e8 [p1] done 2026-12-30T05:40:55.465Z R0 · Apple 无凭据时默认禁发及原三端资产回归 — a5dfa61 → 本地 main：新增只读 apple-release-gate，默认按固定原因拒绝，只有显式 SHA 批准、版本一致、环境授权/M3/凭据齐全才输出 readiness（不构建/…
- t-20261230-541abd [p1] done 2026-12-30T05:37:02.196Z K6 · 诊断 Apple Keychain 无签名准入失败并定出修复契约 — 根因确认：CODE_SIGNING_ALLOWED=NO 剥离宿主 entitlement，iOS 探针与 macOS 写入均返回 errSecMissingEntitlement(-34018)，…
- t-20261230-2dea86 [p1] done 2026-12-30T05:27:27.271Z S3b · 异步输出错误可见、可重试且不误删缓存 — 260195e → 整合入本地 main：PlayerState.output_error 仅投影稳定 PlaybackFailure，区分缓存/输出失败，错误通道只回稳定码；输出失败可见、去重、不…
- t-20261230-c42c9f [p1] done 2026-12-30T04:38:48.746Z S3a · 接出音频宿主注册与事件投递边界 — 990c7be + 75ab4ba → 5530872，Apple 音频宿主注册和按代次投递已接出。三目标归档已核验；不含 Swift 注册、真机出声及 S3b 界面错误投影。
- t-20261230-6fc7a5 [p1] done 2026-12-30T03:19:06.834Z S5 · 为双端 Keychain 原生验证提供隔离的 Rust 测试入口 — 1206e55 + b120279 → 04aecea。双端测试镜像有隔离自检入口，三目标普通产物无入口，C2/D2 契约已记录。未执行系统 Keychain 实测或进程重启。
- t-20261230-cd8bd5 [p1] done 2026-12-30T03:19:06.757Z S2 · 把代次与系统事件协调接入生产播放线程 — 3f11b55 → 04aecea，测试锁断言 ceedaeb。生产线程接入 OutputCoordinator，宿主与 CPAL 代次事件、撤销、失效输出重建、渐进待跳通过。未验真机出声及 Swi…
- t-20261230-2d8c37 [p1] done 2026-12-30T02:02:00.843Z S4 · 原生测试门：拒绝空测试、失败和缺 SDK 的假绿 — 03f1fde → 048423f。Apple CI 7/7；iOS 模拟器原生 5/5，macOS 原生 4/4，均零跳过零失败；两端双冷启动、三目标构建与 Darwin 共享回归通过。未做真机、…
- t-20261230-5cd185 [p1] done 2026-12-30T01:39:31.204Z S1 · Apple 账号能力按宿主逐项探测，默认关闭 — 70cdd6a → 048423f。Apple 登录、投影和官方活动页独立探测，同走 ncm/auth v1，异常及过期操作不外跳，原三端兼容。假宿主验收，系统后端和原生登录未验。
- t-20261230-bbad49 [p1] done 2026-12-30T01:09:11.208Z D1 · macOS 注册原生外链桥，验证 ncm/open v1 与 MV 降级 — macOS f112ac5 合入本地 main f14b894。ncm/open v1 仅承接显式 HTTP(S)/MV 系统打开，不扩权限；无签名构建和双冷启动通过。4 项原生测试已提交待 S4 …
<!-- END generated:taskboard-pointer -->
