# docs/archive —— 已完工车道的执行记录

这里的文档都是**已完成批次的过程记录**（现状与结论已并入 [`../PROGRESS.md`](../PROGRESS.md)），
保留是为了查"当时怎么验的、踩了什么坑"，不再随代码更新。新批次请只写 PROGRESS 的小节。

| 文件 | 内容 | 状态 |
|---|---|---|
| [ui-batch-a.md](ui-batch-a.md) | UI/UX 审计 A 批：返回键三级语义 / 时长格式 / 红心可点 / 48dp | ✅ 已完成(2026-11-09) |
| [ui-batch-b.md](ui-batch-b.md) | B 批：评论输入面板 + 播放队列面板 | ✅ |
| [ui-batch-c.md](ui-batch-c.md) | C 批：信息架构重排（设置瘦身 / 账号入口 3→1 / 专辑 Dialog→全页） | ✅ |
| [ui-batch-d6.md](ui-batch-d6.md) | D6：PagedListView 抽取与迁移 | ✅ |
| [ui-song-detail-share.md](ui-song-detail-share.md) | 播放条合并 + 歌曲详情页 + 分享卡片 | ✅ |
| [PROGRESS-v1.md](PROGRESS-v1.md) | v1(WebView 版)阶段进度记录, 从 PROGRESS 拆出归档 | 📦 归档(2026-11-13) |
| [remaining-batches-history.md](remaining-batches-history.md) | 待办规划历史口径: B0 收尾批 / 推荐波次 / 精简项排队 / UI 走查批 A–D / §11.A-1 2026-11-14 反馈批 | 📦 归档(2026-11-17) |
| [PROGRESS-2026-11-13-11-19.md](PROGRESS-2026-11-13-11-19.md) | v0.8.0–v0.19.0 的按日批次明细(S 级拆壳各步 / 平台层审计落地 / 列表行 B+C 级 / 各用户反馈批), 从 PROGRESS 迁出 | 📦 归档(2026-11-17) |
| [plans-2026-11/](plans-2026-11/README.md) | 2026-11-13 ~ 11-19 的 37 份车道任务书/执行记录(原本地 `.pi/plans/`, gitignore), 每份对到落地提交; 含 `HANDOFF-2026-11-19.md`(**已作废**)与 4 份只读审计 | 📦 归档(2026-11-19) |

## 2026-11-17 归档批次(PROGRESS 第二次拆分)

`docs/PROGRESS.md` 从 1212 行压到 517 行: v0.19.0 及更早的按日批次(2026-11-13 ~ 11-16)整段迁出,
主文件只留 **v0.20.0 起**的活跃批次(版本时间线表仍覆盖 v0.8.0 起全部版本)。

| 旧路径 | 新路径 | 归档理由 |
|---|---|---|
| docs/PROGRESS.md §「2026-11-16(日) 收尾批 v0.19.0」…「2026-11-13 结构性债务第 1 波」 | [PROGRESS-2026-11-13-11-19.md](PROGRESS-2026-11-13-11-19.md) | 活跃批次只保留 v0.20.0 起; 旧批次明细不再随开发更新, 一行摘要留在版本时间线表。**归档** |

## 2026-11-15 归档批次(PROGRESS 拆分)

`docs/PROGRESS.md` 从 1656 行压到 517 行: 2026-11-12 及更早的按日批次(60 个 `##` 小节)与
「专题小节」(歌词打分择优 / 自动更新 / arm64 CI / Keystore 通道层 / 启动 3s 归因等)整段迁出。
结论层早已在 `.pi/memory/`(`notes-build.md` / `notes-api.md` / `notes-ui-rules.md`), 这里只留"当时怎么验的"。

| 旧路径 | 新路径 | 归档理由 |
|---|---|---|
| docs/PROGRESS.md §「2026-11-12(晚)」…「v2 重启(2026-11-03)」+「专题小节」 | [PROGRESS-2026-11-03-11-12.md](PROGRESS-2026-11-03-11-12.md) | 活跃时间线只保留 v0.8.0 起; 早期批次与专题小节不再随开发更新。**归档** |

## 2026-11-14 归档批次(从 `docs/` 根目录迁入)

这一批的共同点: 工作已完工/结论已定, 且其中可执行的部分**已并入 [`../PROGRESS.md`](../PROGRESS.md) 或 `.pi/memory/`**。
迁移用 `git mv`, 历史链接按"旧路径 → 新路径"对照解析(旧路径 = `docs/<文件名>`)。

| 旧路径 | 新路径 | 归档理由 |
|---|---|---|
| docs/architecture-restart.md | [architecture-restart.md](architecture-restart.md) | 2026-11-03 架构选型与决策记录; 决策早已落地(三端现状注记见 PROGRESS)。**归档(决策留痕)** |
| docs/m0-plan.md | m0-plan.md(**已删除 2026-12-03**) | M0 基建周清单, 全部完成。**归档** |
| docs/build-vs-fork.md | [build-vs-fork.md](build-vs-fork.md) | 2026-10-31 fork/PR/自建真机实测对比, 结论(只对 Melodia 提 PR)已执行。**归档** |
| docs/community-projects.md | [community-projects.md](community-projects.md) | 2026-10-31 社区项目盘点与路线选择; 已被架构重启取代。**归档** |
| docs/backend-service-options.md | [backend-service-options.md](backend-service-options.md) | 后端形态调研; 结论"不换形态、只裁剪"已落地。**归档** |
| docs/backend-prune.md | [backend-prune.md](backend-prune.md) | vendor 裁剪执行记录(382→118 endpoint, 12k→4k LOC), 已落地验收。**归档** |
| docs/api-overlap-audit.md | [api-overlap-audit.md](api-overlap-audit.md) | D1–D7 重叠审计, 全部执行完(方案 c 已裁决不切)。**归档** |
| docs/d7-frb-domain.md | [d7-frb-domain.md](d7-frb-domain.md) | D7 frb 直透 domain 车道日志, 57/57 收口、车道已关。**归档** |
| docs/audit-2026-11-10-organization.md | audit-2026-11-10-organization.md(**已删除 2026-12-03**) | 2026-11-10 文档/代码整理审计, 条目已逐条处理。**归档** |
| docs/ui-ux-audit.md | [ui-ux-audit.md](ui-ux-audit.md) | UI/UX 走查(P0 3 / P1 15 / P2 13); P0/P1 已修, 余项在 ui-row-audit.md 与 batches 里跟。**归档** |
| docs/research-2026-11-10-lyric-and-color.md | [research-2026-11-10-lyric-and-color.md](research-2026-11-10-lyric-and-color.md) | 歌词跟随与封面取色调研, 已落地(算法思想移植)。**归档** |
| docs/license-agpl-evaluation.md | license-agpl-evaluation.md(**已删除 2026-12-03**) | MIT vs AGPL 评估, 结论"保持 MIT"已执行。**归档** |
| docs/api-channel.md | [api-channel.md](api-channel.md) | interface vs interface3 通道实测, 结论"保持库默认 App 形态"已定。**归档** |

## 2026-11-19 归档批次(docs 根目录收口)

| 旧路径 | 新路径 | 归档理由 |
|---|---|---|
| docs/plan-2026-11-09-settings-and-player.md | [plan-2026-11-09-settings-and-player.md](plan-2026-11-09-settings-and-player.md) | 7 项全部验收; 行号口径已失效。代码注释里的路径同步改指本目录 |
| docs/credential-storage-options.md | [credential-storage-options.md](credential-storage-options.md) | 决策已固化在 `.pi/memory/notes-credentials.md`, 本文留调研过程 |
| docs/ui-row-audit.md | [ui-row-audit.md](ui-row-audit.md) | A/B/C 三级全部清零, 结论已进 `.pi/memory/notes-ui-rules.md` |
| docs/lx-plugin.md | [lx-plugin.md](lx-plugin.md) | 未落地设计稿 + 面向外部项目 Melodia, **加作废 banner** |
| docs/melodia-pr-workflow.md | [melodia-pr-workflow.md](melodia-pr-workflow.md) | 外部项目流程, 与本仓重启后的工程无关, **加作废 banner** |
| `.pi/plans/*.md`(37 份, gitignore) | [plans-2026-11/](plans-2026-11/README.md) | 车道任务书全部已落地, 整批留档 + 落地提交索引表 |
| docs/{b4,b5,b7,b10,b12,b13,c1,c2,c3,wave9}-*.md(10 份 908 行) | → [api-notes-full-20261119.md](api-notes-full-20261119.md)(2026-11-28 起在本目录) | 同体裁批次笔记合并成一份快照(原文零删改, 原文件删除) |

## 2026-11-28 归档批次(目录收口)

三个「留档」目录(`audits/` `reports/` `spikes/`)与 `b8-dumps/`(已于 2026-12-03 删除, 见文末精简批次) 一并收口: 审计统一到 `docs/audit/`(单数,
48 处代码引用都指向它, `docs/audits/` 是 0 处), 调研/spike/dump 进本目录。同时删掉 `docs/audit/2026-11-24-arch-boundary.md`
(2 行空壳, 正文从未落盘, 结论已无从查证)。

| 旧路径 | 新路径 | 归档理由 |
|---|---|---|
| docs/audits/2026-11-12-code-audit.md | [../audit/2026-11-12-code-audit.md](../audit/2026-11-12-code-audit.md) | 冗余/死码审计, 条目已落地; 目录统一到 `audit/`(代码 0 处引用 `docs/audits/`) |
| docs/audits/2026-11-12-ui-alignment.md | [../audit/2026-11-12-ui-alignment.md](../audit/2026-11-12-ui-alignment.md) | UI 对齐审计(leading 槽宽/缩进归因), 结论=统一 12dp 栅格, 已落地; 目录统一 |
| docs/audits/2026-11-12-ui-layout.md | [../audit/2026-11-12-ui-layout.md](../audit/2026-11-12-ui-layout.md) | 页面/行级水平留白审计, 同批结论; 目录统一 |
| docs/audits/2026-11-13-asset-docs-audit.md | [../audit/2026-11-13-asset-docs-audit.md](../audit/2026-11-13-asset-docs-audit.md) | 资产/文档/死码审计(历史快照), 结构性结论已执行(批次清单/§11 重写等); 目录统一 |
| docs/reports/login-risk-analysis-2026-11-17.md | login-risk-analysis-2026-11-17.md(**已删除 2026-12-03**) | PC 网页登录风控的静态分析; 结论层在 `.pi/memory/notes-api.md`(8821 / -462 段), 这里只留推理链 |
| docs/spikes/2026-11-09-netease-music-spike.md | ncm-crate-spike-2026-11-09.md(**已删除 2026-12-03**) | 「换 vendor crate」spike, 结论=不切(已执行, vendor 锁定 commit) |
| docs/b8-dumps/ | b8-dumps/(**已删除 2026-12-03**) | B8 等级/勋章接口原始 dump(无测试引用), 只留痕 |
| docs/api-notes-snapshot-20261119.md | [api-notes-full-20261119.md](api-notes-full-20261119.md) | 988 行批次笔记全文(原文零删改, 仅加只读 banner); 6 段独有结论已并入 `.pi/memory/notes-api.md`, 根目录不再留第二份协议 SSOT |
| docs/remaining-batches.md(瘦身前全文) | [remaining-batches-2026-11-26.md](remaining-batches-2026-11-26.md) | 479 → 109 行: 批次清单 B1–B18 / §11.A–D 历史明细 / §12–§15 全部过程记录留档; 现行版只留 8 条活项 + 派发流程(路径/文件名不变 ⇒ 17 处引用零改动) |
| docs/testing.md §3 验证项与结果 / §4 本轮发现并修复的问题 | [testing-2026-11-08-snapshot.md](testing-2026-11-08-snapshot.md) | 2026-11-08 的验证表与修复清单, 随版本过期会误导「现状」; 主文件只留可复用的流程与踩坑 |
| docs/api-coverage.md(精简前全文) | [api-coverage-full-2026-11-19.md](api-coverage-full-2026-11-19.md) | 241 → 28 行: 静态清单(22 项 UI 能力对账 / 294 个未接入 endpoint / 明确不建议实现)留档; 主文件只留脚本现算数字 + 5 个无 UI 入口的去留(数字层由 `tools/api-coverage.sh` 覆盖) |
| docs/audit/2026-11-20-architecture.md | 2026-11-20-architecture.md(**已删除 2026-12-03**) | 2026-11-20 架构审计(30KB, 结论已逐批落地并进 PROGRESS/`remaining-batches.md`); 全仓 `rg` 0 引用(代码/CI/tools/文档均无指针), 按归档规则④(过程记录)进 `archive/` |
| docs/audit/2026-11-22-project-audit.md | 2026-11-22-project-audit.md(**已删除 2026-12-03**) | 2026-11-22 项目审计(处置注记已在文首, A 节漂移已就地修正); 全仓 `rg` 0 引用, 同属过程记录 ⇒ 归档 |

## 2026-12-03 精简批次(删除无引用的过程记录)

依据 `.pi/plans/repo-doc-slim-2026-12-03.md` 的只读审计: 下列文件在全仓(代码/CI/tools/文档)按文件名 `rg` **0 命中**,
且结论已被 `PROGRESS.md` / `.pi/memory/` / `docs/audit/` 吸收, 直接删除(不迁移, 需要时按 git 历史取回;
上表里的「旧路径 → 新路径」行保留映射并标注已删除, 保证历史链接仍能解析到"它去哪了"):

- `ui-batch-b2.md`(31 行, 一次性修复记录, 日期占位没填)
- `ui-batch-d.md`(D 批技术债收敛的片段)
- `ui-batch-d6b.md`(并与 `ui-batch-d6.md`, 主体已在那份里)
- `DOCS-REPORT-2026-11-10.md`(一次性报告, 数字为当时快照)
- `ffi-cleanup-d1d2d5.md`(D1/D2/D5 审计快照, 结论已进 `api-coverage.md`)
- `m0-plan.md`(M0 清单全部完成)
- `audit-2026-11-10-organization.md`(文档/代码整理审计, 条目已逐条处理)
- `license-agpl-evaluation.md`(结论「保持 MIT」已固化)
- `login-risk-analysis-2026-11-17.md`(推理链已进 `.pi/memory/notes-api.md`)
- `ncm-crate-spike-2026-11-09.md`(结论「不切 vendor crate」已执行)
- `2026-11-20-architecture.md`(30KB 架构审计, 结论已逐批落地)
- `2026-11-22-project-audit.md`(项目审计, 处置注记已进 PROGRESS)
- `b8-dumps/`(120KB 勋章/等级接口原始 dump, 形状已固化在 DTO 与单测, 无代码引用)

**保留未删**(审计也列为"可删", 但复核后判定不该动): `plans-2026-11/**` 的车道任务书 —— 每份对到落地提交,
删了就丢失"哪个提交做了什么"的索引; `tools/verify-ui-resolutions.sh`(刚加的 5 组分辨率截图矩阵, 仍是唯一入口);
`tools/apt-install.sh`(CI 在跑)与 `tools/install-android.sh`(CONTRIBUTING 里的真机安装入口)。
