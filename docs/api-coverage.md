# 网易云接口覆盖清单(vendor ncm-api ↔ 本仓库)

> 最近更新: **2026-11-28** 现算(`bash tools/api-coverage.sh`): vendor endpoint 模块 **137** / service 已调用 **136**(99%)/ 未接入 **1**(`vip_sign_info`, 有意弃用); FFI 导出 **185** 个里 **5** 个无 UI 入口。
> 那 5 个**全都是有意保留的宿主口/备用口**(见下表), 没有「待产品决策」项了(`user_play_ranking` 已随 v0.37.0 接进他人主页)。
> 口径: 「已接入」= `core/crates/ncm-service/src/netease/**` 里出现 `client.<method>(`(跨行匹配);「UI 有没有入口」= `ui/lib/src`(排除 `src/rust/`)里出现 `rust.<camelCase>`, **匹配大小写不敏感**(frb 生成名不总是严格 camelCase, 如 `lyric_lines_i18n` → `lyricLinesI18N`)。
> 剩余待办怎么分批、哪些能并行、怎么派工: [`docs/remaining-batches.md`](remaining-batches.md) §2(流程)+ §11(13 条活项)。

复算(数字只信脚本, 本文件不维护第二套):

```bash
bash tools/api-coverage.sh          # 只打统计
bash tools/api-coverage.sh --list   # 附带已接入/未接入全名单
```

## 无 UI 入口的 5 个导出(唯一需要人判断的部分)

| 导出 | 用途 | 去留 |
|---|---|---|
| `cache_stats` | 缓存命中统计 | 保留: 诊断面板预留的宿主口 |
| `cloud_song_url` | 云盘条目直链 | 保留: 云盘行实际走 `song_url_v1`, 此为备用 |
| `consent_plaintext_storage` | 凭据明文回退的同意门 | 保留: 三端凭据后端已落, 回退路径未做 UI |
| `eq_profile_normalize` | EQ 曲线归一化 | 保留: 宿主口(UI 侧已有自己的实现) |
| `player_tuning` | 播放器调参(硬解/淡入) | 保留: 宿主口 |

> **静态清单已移位**: 「22 项 UI 能力 ↔ endpoint 对账」「§3 建议优先做 / §4 中价值 / §5 明确不建议实现」
> 「附录: 未接入 294 个 endpoint 按前缀分组」与 B13 TTML 段, 全部在
> [`archive/api-coverage-full-2026-11-19.md`](archive/api-coverage-full-2026-11-19.md)(2026-11-19 快照, 里面的
> 134/135/0/158/6 是当时口径, **不要照抄**; 每批接入后用 `--list` 现算)。
