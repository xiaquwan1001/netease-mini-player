# 文档索引(docs/) —— 唯一入口

> 本文件是 `docs/` 的**唯一索引**: 每个仍留在 `docs/` 根目录的文件都在下面列全, 一行一句用途 + 最后更新时间。
> 状态口径: **活跃** = 会随开发继续更新;**归档** = 结论已定/工作已完成, 只作留痕; 已移入 `archive/` 的
> 见 [`archive/README.md`](archive/README.md)(含**旧路径 → 新路径**对照表, 历史链接按那张表解析)。
> 规则: 不新开文档 —— 新内容就地并入 `PROGRESS.md`(进度/决策)或 `.pi/memory/*.md`(机制/坑);
> 一次性调研/任务书写完并落地后, 由本索引记一行再 `git mv` 进 `archive/`。

## 1. 核心入口(先读这几个)

| 文件 | 用途 | 最后更新 |
|---|---|---|
| [PROGRESS.md](PROGRESS.md) | 进度总账:**门禁基线(唯一权威口径)** + 版本时间线(v0.20.0 起) + 未发版在飞状态;按日批次已归档, 见 `archive/PROGRESS-2026-11-13-11-19.md`、`archive/PROGRESS-2026-11-03-11-12.md` 与 `archive/PROGRESS-v1.md`。**活跃** | 2026-11-25 |
| [remaining-batches.md](remaining-batches.md) | 待办与分批规划: 硬约束/并行矩阵/批次清单, **下一轮从 §11 挑功能活(含「审计遗留」小节), §12 结构性债务, §13 未做的平台层审计项**。**活跃** | 2026-11-25 |
| [api-coverage.md](api-coverage.md) | 接口覆盖清单(vendor ↔ 本仓库), 跑 `bash tools/api-coverage.sh` 复算。**活跃** | 2026-11-16 |
| [README.md](README.md) | 本文件: 文档索引(唯一入口)。**活跃** | 2026-11-18 |

## 2. 构建 / 发布 / 测试

| 文件 | 用途 | 最后更新 |
|---|---|---|
| [android-signing.md](android-signing.md) | Android 签名与 versionCode 纪律, 发版必读。**活跃** | 2026-11-09 |
| [android-keystore-wiring-design.md](android-keystore-wiring-design.md) | 凭据后端接线设计(Keystore / secret-service / DPAPI 三端)。**活跃** | 2026-11-12 |
| [testing.md](testing.md) | **多端测试指南(唯一入口)**: 上篇=日常自测流程(Android 模拟器 a34 · Linux Xvfb · 语义树驱动 uix/uitap/shot + 踩坑速查) · 下篇=桌面端(Linux/Windows)发布前 31 条人工冒烟清单(每条带通过判据, 配套 `tools/smoke-desktop.sh`)。2026-11-19 由 `testing-dual-platform.md`(旧标题误写「dual」, 实为三端)与 `smoke-desktop.md` 合并, 原文零删改。**活跃** | 2026-11-19 |

> 2026-11-19 合并(旧路径 → 新路径): `docs/testing-dual-platform.md`(三端测试记录, 标题误写「dual」)与
> `docs/smoke-desktop.md`(桌面冒烟 31 条)已删除, **内容原样**并入 [testing.md](testing.md) 的上篇/下篇;
> 代码注释与脚本里的旧路径按本行解析(历史归档件不改原文)。

## 3. 批次接口实测笔记(已合并为一份快照)

| 文件 | 内容 | 最后更新 |
|---|---|---|
| [api-notes-snapshot-20261119.md](api-notes-snapshot-20261119.md) | **10 份批次笔记的原文合并**(B4 搜索 / B5 逐字歌词 / B7 歌单写(含 code=500 半成功坑) / B10 电台 / B12 数字专辑 / B13 AMLL TTML / C1 歌手页 / C2 歌词来源质量抽样 / C3 MV / Wave9 endpoint), 每节带原小节标题, 顶部有索引。2026-11-19 精简时由 `b4/b5/b7/b10/b12/b13/c1/c2/c3/wave9-*.md`(共 908 行)合并且原文件删除(合并脚本逐行断言 missing=0, 一字未删) | 2026-11-19 |

协议/风控/加解密的**结论层**在 `.pi/memory/notes-api.md`; 这里只放"当时的原始响应长什么样"。

## 4. 其他

| 路径 | 用途 | 最后更新 |
|---|---|---|
| [archive/](archive/README.md) | 已完工/已决策的专题文档 + `plans-2026-11/`(31 份车道记录) + 三段 PROGRESS 归档(`PROGRESS-v1.md` v1 WebView 时代 · `PROGRESS-2026-11-03-11-12.md` v2 早期批次 · `PROGRESS-2026-11-13-11-19.md` v0.8.0–v0.19.0 批次) + `remaining-batches-history.md`; 2026-11-28 又收进历史留痕 `login-risk-analysis-2026-11-17.md`(登录风控静态分析) · `ncm-crate-spike-2026-11-09.md`(换 vendor crate 的 spike) · [b8-dumps/](archive/b8-dumps/README.md)(B8 原始 dump)。**归档** | 2026-11-28 |
| [audit/](audit/) | 只读架构审计: `2026-11-20-architecture.md` 模块边界/FFI 面/门禁漂移/守卫缺口 + 排序后的建议清单(每条带 `文件:行`); `2026-11-21-plugin-android-crosscompile.md` 插件宿主的 Android 可行性实测(缺预生成 bindings ⇒ `bindgen` 路线真机跑通, 触发条件与成本见文末); `2026-11-21-lx-script-compat.md` LX 社区脚本兼容对照(3 份真实脚本 ⇒ `request` 事件适配 / `setTimeout` / 回调式 `lx.request` 三个必做缺口 + 12 项补齐清单); `2026-11-21-plugin-isolation-phase2.md` 插件隔离二期(锁面/panic/预算/ANR 四方案评估 + 切片 A/B/C 落地); `2026-11-22-project-audit.md` 文档-代码一致性审计(7 条文档漂移已修 + 5 处 `#[frb(ignore)]` 观察期到期项 + 4 处弱断言); `2026-11-24-error-codes.md` 错误码边界审计(18 条: HTTP200+非 JSON 静默成功 / friendlyError 缺三个 kind 文案 / resourceId 残余路径等); **`2026-11-25-full-audit.md` 全仓功能性审计**(四条只读车道: Rust 并发/UI 争用/实现重复/显示错误 ⇒ 13 条 P1 全落地 + 33 条 P2 逐条定状态 + 2 条明确证伪 + 6 项仍开, 每条带 `文件:行` 与判据用例名)。另含 2026-11-28 并入的 4 份早期审计(`2026-11-12-code-audit.md` · `-ui-layout.md` · `-ui-alignment.md` · `2026-11-13-asset-docs-audit.md`, 原 `audits/` 目录, 数字为当时快照)。**活跃** | 2026-11-28 |
| images/ | README 截图素材(hero/手机截图/分享卡片) | — |
| [../tools/diag-worker/README.md](../tools/diag-worker/README.md) | 匿名诊断「一键提交」Worker 部署说明(8 步, 含 fine-grained PAT、自定义域、限流/幂等、已知不稳定点)。**活跃** | — |

新读者路径: 根 `README.md` → 本文件 → `PROGRESS.md` 进度总览 → `remaining-batches.md` §11 挑活。
