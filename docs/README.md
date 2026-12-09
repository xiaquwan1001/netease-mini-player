# 文档索引(docs/) —— 唯一入口

> `docs/` 根只留 **7 篇**(本索引 + 6 篇活跃件); 每篇一行用途 + 最后更新时间, 新文件进这里才存在。
> 状态口径: **活跃** = 会随开发继续更新; **归档** = 结论已定/工作已完成, 只作留痕(全在 [`archive/`](archive/README.md),
> 含**旧路径 → 新路径**对照表, 历史链接按那张表解析)。

## 1. 核心入口

| 文件 | 用途 | 最后更新 |
|---|---|---|
| [PROGRESS.md](PROGRESS.md) | 进度总账: **门禁基线(唯一权威口径)** + 版本时间线 + 未发版在飞状态; 更早的按日批次已归档(`archive/PROGRESS-v1.md` / `-2026-11-03-11-12.md` / `-2026-11-13-11-19.md`)。**活跃** | 2026-12-02 |
| [remaining-batches.md](remaining-batches.md) | 待办与派发: **§11 = 8 条活项(唯一入口; 全部需要真人/真机)** + §2 派发流程(并行矩阵/单批七步/工单模板) + §12–§15 一行 stub 指归档。**活跃** | 2026-11-29 |
| [api-coverage.md](api-coverage.md) | 接口覆盖: 脚本现算(vendor/已调用/未接入 · FFI 导出 · 无 UI 入口)+ 无入口那几个的去留。**数字只信 `tools/api-coverage.sh`, 索引不抄第二份**(曾出现 185/5 与正文 183/6 矛盾)。**活跃** | 2026-12-02 |
| [README.md](README.md) | 本文件: 文档索引(唯一入口)+ 归档规则。**活跃** | 2026-11-28 |

## 2. 构建 / 发布 / 测试

| 文件 | 用途 | 最后更新 |
|---|---|---|
| [testing.md](testing.md) | **多端测试指南(唯一入口)**: 上篇=日常自测流程(Android 真机 P40 Pro `MDX5T20730009849`(SDK 31)· Linux 虚拟屏 `ncm-ui` · 语义树驱动 uix/uitap/shot + 踩坑速查; 模拟器已于 2026-12-09 退役) · 下篇=桌面端(Linux/Windows)发布前 31 条人工冒烟清单(每条带通过判据, 配套 `tools/smoke-desktop.sh`)。旧验证表见 `archive/testing-2026-11-08-snapshot.md`。**活跃** | 2026-12-09 |
| [android-signing.md](android-signing.md) | Android 签名与 versionCode 纪律, 发版必读(`release.yml` 引用)。**活跃** | 2026-11-09 |
| [android-keystore-wiring-design.md](android-keystore-wiring-design.md) | 凭据后端接线设计(Keystore / secret-service / DPAPI 三端)+ 候选对比与失败回退表。**活跃** | 2026-11-12 |

## 3. 目录与留痕

| 路径 | 用途 |
|---|---|
| [archive/](archive/README.md) | 已完工/已决策的专题、调研/spike/原始 dump、三段 PROGRESS 归档、`plans-2026-11/`(37 份车道记录)、`remaining-batches-history.md`; 每份都有「旧路径 → 新路径 + 理由」 |
| [audit/](audit/) | 只读审计报告, 命名 `YYYY-MM-DD-<topic>.md`, 一份审计一份文件、结论落地后不加新版本号; 最新 `2026-11-25-full-audit.md`(13 条 P1 全落地, 遗留进 `remaining-batches.md` §11 a1/a2) |
| images/ | README 截图素材(hero / 手机截图 / 分享卡片) |
| [../tools/diag-worker/README.md](../tools/diag-worker/README.md) | 匿名诊断「一键提交」Worker 部署说明(8 步, 含 fine-grained PAT、自定义域、限流/幂等) |

## 4. 归档规则(照此判定, 别临时决定)

一份文档进 [`archive/`](archive/README.md) 当且仅当**四条全满足**: ① 结论已进某个 SSOT(`AGENTS.md` / `.pi/memory/notes-*.md` / `PROGRESS.md` / 代码注释);
② `grep -rn "<文件名>"` 在 `tools/`、`.github/`、`core/`、`ui/` 里 **0 命中**; ③ 文中引用的行号/文件/数字已失效(明确是历史快照);
④ 属「过程记录」而非「现行规则」(现行规则 = 会被违反、需要人照着做的东西)。
**被 code/CI/tools 引用的一律留在原地**(哪怕只有一行注释); **空壳(正文 < 10 行且无结论)直接删**;
**不新开文档** —— 新内容就地并入 `PROGRESS.md`(进度/决策)或 `.pi/memory/*.md`(机制/坑), 写完只在这里记一行。

新读者路径: 根 `README.md` → 本文件 → `PROGRESS.md` 进度总览 → `remaining-batches.md` §11 挑活。
