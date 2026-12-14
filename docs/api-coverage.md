# 网易云接口覆盖清单(vendor ncm-api ↔ 本仓库)

> 最近更新: **2026-12-13**(v0.50.1 后)现算(`bash tools/api-coverage.sh`): vendor endpoint 模块 **137** / service 已调用 **136**(99%)/ 未接入 **1**(`vip_sign_info`, 有意弃用); FFI 导出 **189** 个里 **9** 个无 UI 入口 = **6 个有意保留**(下表) + **3 个待删**(v0.49.x 新增的重复出口, 见下表末三行)。
> **2026-12-13 修口径漂移**: 本脚本此前读 `src/netease.rs`(v0.49.0 R2 后只剩兼容层), 静默统计成 **0/137**, 而文档照抄历史数字 136/137 一直没被发现。现在扫**整个 `ncm-service/src`**(端点不只在 `content/netease/`: social/media/cache 也直调)并自带非空性自检(endpoint 有货而命中 0 ⇒ 退出 3, 不当作 0% 覆盖率)。同时新增 `--json` / `--root`(给 `tools/golden-line.py` 与老 tag 回放用)。
> **2026-12-02 归并**: 删了两个真实零调用的导出 —— `feed_events`(与 `feed_page` 服务端实现逐字相同, 后者带游标更全) 与 `follow_counts`(与 `ProfileDetail.follows/followeds` 同源同义); 185 → 183。`follow_counts` 的 provider 能力与 `FollowCount` DTO 保留(是能力面, 不是导出面)。
> 口径: 「已接入」= `core/crates/ncm-service/src/**` 里出现 `client.<method>(`(跨行匹配, 覆盖全部能力域);「UI 有没有入口」= `ui/lib/src`(排除 `src/rust/`)里出现 `rust.<camelCase>`, **匹配大小写不敏感**(frb 生成名不总是严格 camelCase, 如 `lyric_lines_i18n` → `lyricLinesI18N`)。
> 剩余待办怎么分批、哪些能并行、怎么派工: [`docs/remaining-batches.md`](remaining-batches.md) §2(流程)+ §11(8 条活项)。

复算(数字只信脚本, 本文件不维护第二套):

```bash
bash tools/api-coverage.sh          # 只打统计
bash tools/api-coverage.sh --list   # 附带已接入/未接入全名单
```

## 无 UI 入口的 9 个导出(唯一需要人判断的部分)

| 导出 | 用途 | 去留 |
|---|---|---|
| `cache_stats` | 缓存命中统计 | 保留: 诊断面板预留的宿主口 |
| `cloud_song_url` | 云盘条目直链 | 保留: 云盘行实际走 `account::song_url`(即 `rust.songUrl`), 此为备用。**注**: 旧文写的 `song_url_v1` 这个导出不存在(2026-12-02 核实), 已改正 |
| `consent_plaintext_storage` | 凭据明文回退的同意门 | 保留: 三端凭据后端已落, 回退路径未做 UI |
| `eq_profile_normalize` | EQ 曲线归一化 | 保留: 宿主口(UI 侧已有自己的实现) |
| `player_tuning` | 播放器调参(硬解/淡入) | 保留: 宿主口 |
| `local_recent_songs` | "最近播放"的本地库直读 | 保留: `recent_songs` 内部在未登录/空/失败时**自己**回落它; UI 因此改回单一入口(v0.46.0 删掉 UI 那层重复 catch)。它作为独立宿主口仍有意义(离线场景可单测) |
| `comments_sorted` | 评论按时间排序 | **待删**: UI 已改走 `comments_page` 的 `sort` 参数(同一套档位), 此导出零调用 |
| `podcast_programs` | 播客节目(不带 asc) | **待删**: UI 已改走 `podcast_programs_ordered`; provider 老入口保留(有单测锁老行为), 只删 FFI 导出 |
| `song_like_state` | 单曲红心态 | **待删**: 红心态已随 `SongDto` 合并返回, UI 零调用 |

> 三条待删项已登记进 `tools/golden-line.baseline.json`(理由前缀「待删」), `tools/ci-gates.sh golden-line` 每次会以 WARN 点名, 不会静默沉淀。

> **静态清单已移位**: 「22 项 UI 能力 ↔ endpoint 对账」「§3 建议优先做 / §4 中价值 / §5 明确不建议实现」
> 「附录: 未接入 294 个 endpoint 按前缀分组」与 B13 TTML 段, 全部在
> [`archive/api-coverage-full-2026-11-19.md`](archive/api-coverage-full-2026-11-19.md)(2026-11-19 快照, 里面的
> 134/135/0/158/6 是当时口径, **不要照抄**; 每批接入后用 `--list` 现算)。
