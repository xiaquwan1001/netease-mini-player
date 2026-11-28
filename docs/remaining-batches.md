# 剩余待办 · 分批与并行派发规划

> 用途: 每轮开工前在这里挑活 —— **§11 是唯一入口**(功能/小改), 派发流程看 **§2**。
> 配套: [`PROGRESS.md`](PROGRESS.md)(门禁基线唯一权威 + 版本时间线)、`.pi/memory/notes-wip.md`(在飞状态)、
> [`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md)(**本文件瘦身前的全量原文**:
> 批次清单 B1–B18、§11.A/B/C/D 历史明细、§12 结构性债务 9 小节、§13 平台层审计、§14 UI 浮层、§15 横屏双列的完整过程记录)。
>
> 口径: 2026-11-28。**覆盖率 / FFI 导出数 / 测试数一律脚本现算**(`bash tools/api-coverage.sh`、`bash tools/ci-gates.sh list`),
> 本文件**不维护任何数字副本** —— 权威只在 [`PROGRESS.md`](PROGRESS.md) 头部「当前门禁」表。
>
> **现状**: 功能批次 Wave 1–9 / B1–B13 / D1–D7 全部完成; 结构性债务(§12)主体清零; 平台层审计 22 条落 21.5 条(只余真机听感);
> UI 浮层(§14)、横屏双列(§15)全部落地。**没有可自主开工的待办时, 入口是「整理文档 + 派只读审计」, 不要为凑任务造活。**

## 1. 硬约束(决定哪些事不可能真并行)

| 约束 | 影响 |
|---|---|
| provider 实现按能力域分模块: `core/crates/ncm-service/src/netease/{song,playlist,comment,…}.rs`(2026-11-29 `wc -l` 实测最大 `search.rs` **1270 行**, `song.rs` 1201) | 同一能力域的两批同时加接口 = 同文件冲突 |
| `Provider` trait 在 `core/crates/ncm-provider/src/trait.rs`(+ `caps/` **13** 个能力 trait); FFI 在 `core/crates/ncm-ffi/src/api/`(**18** 个域文件, 原单文件 `api.rs` 已按域拆) | 同上, 且 trait 与 FFI 必须成对改 |
| `flutter_rust_bridge_codegen` 一次重写 `ui/lib/src/rust/*` + `core/crates/ncm-ffi/src/frb_generated.rs` | **codegen 是全局串行点**, 同一时刻只能有一个批次跑它 |
| `cargo` 共用 `core/target`, Gradle/Flutter 共用 `ui/build` | 两个批次同时 `cargo test`/`flutter build` 会互相排队或锁死 |
| 模拟器两台(a34 / a36, 一般占 5554/5556), 真机只在发布冒烟用 | 单台设备内实测串行; 两台可各跑一个批次(`adb -s`), 但同一账号的写操作仍要串行 |
| Android `applicationId = "com.minincm.minincm"`(`ui/android/app/build.gradle.kts`, debug 后缀 `.dev`); `io.github.xiaquwan1001.MiniNCM` 只是 Linux AppStream/metainfo 的 id | 改包名 = 连签名/数据目录迁移/单实例/打包一起做, **不许顺手改** |

**结论**: 同仓同工作树真正安全的并行度是 **2**: 一条「Rust 桥」车道(独占 codegen) + 一条「纯 Dart」车道(只改自己那份 `ui/lib/src/*.dart` 与 `ui/test/*.dart`)。超过 2 条要么上 `git worktree`(合并仍需串行 codegen), 要么只做只读调研/文档。

## 2. 派发流程(并行矩阵 + 单批七步 + 工单模板)

| 组合 | 能否并行 | 说明 |
|---|---|---|
| 任两个 S 级(只读接口 + 现有 DTO 能装下) | ❌ | 都要改 `netease/<域>.rs` + `api/<域>.rs` + codegen |
| 一个 S/M 级 + 「纯 Dart 收尾批」 | ✅ | Dart 批只改自己文件 |
| 一个 S/M 级 + 「只读调研/文档」 | ✅ | 不改代码, 产物写 `/tmp` 或 docs |
| 一个 Rust 批 + 另一个批的「mock UI + widget test」 | ✅ | 前提: DTO 形状已先定稿 |
| 两个 Rust 批(不同 worktree) | ⚠️ | 可行但合并要串行 codegen, 只有大改才值得 |
| 两条设备实测 | ✅(上限 2) | 各绑一台模拟器, 写操作别抢同一账号 |
| 两次 `flutter build` / `cargo build` | ❌ | 构建锁, 由编排者最后跑一次 `bash tools/ci.sh` |

单批七步(所有批次共用):

1. **抓形状**: 先用 `ncm-cli` 加临时命令或 `NCM_DUMP_*` 打印真实响应, 不按文档猜字段。
2. **domain**: `ncm-domain` 加/改 DTO(`serde(default)` 兼容旧数据) + parse 函数单测。
3. **provider**: trait 默认实现返回 `unsupported` + `netease/<域>.rs` 实现; 新能力记得加 `CAPABILITIES`(否则 FFI 报 "no provider supports xxx")。
4. **FFI + codegen**(独占窗口): `flutter_rust_bridge_codegen generate --rust-input crate::api --rust-root core/crates/ncm-ffi --dart-output ui/lib/src/rust` → `cargo build -p ncm_ffi`(漏了报 content hash 不一致)。
5. **UI**: 先写 mock loader 的 widget test, 再接真实 Rust 调用。
6. **实测**: 模拟器 a34 或 a36 手动路径 + logcat; 涉及系统行为(Media3/通知/权限)的批次两台各跑一次; 真机只在发布冒烟。
7. **收口**: 更新 `PROGRESS.md` 新小节 + `.pi/memory/` 协议事实; 门禁 `bash tools/ci-gates.sh verify` 由编排者独立重跑(不信 worker 自报)。

派发工单模板:

```text
【批次】<编号 + 目标一句话>
【必读】AGENTS.md、docs/remaining-batches.md §2、docs/PROGRESS.md 最近两节、.pi/memory/notes-wip.md
【范围】只做 <接口/文件面>; 不碰支付/兑换/发送类写操作
【允许改】<精确文件清单>
【禁止】ui/lib/src/rust/*(生成物)、core/vendor/*、tools/*、flutter build、其他批次文件
【codegen】本批是 Rust 批: 允许跑且必须只跑一次; 跑完 cargo build -p ncm_ffi
【步骤】① dump 抓真实响应 ② domain+parse+单测 ③ trait+impl+CAPABILITIES ④ FFI+codegen ⑤ UI(widget test 先行) ⑥ 模拟器实测 ⑦ PROGRESS + memory 更新
【验收】把 `bash tools/ci-gates.sh verify` 与 `flutter test` 输出贴回; 只派 1 个批次/1 个子代理
【设备】本批用 a34(或 a36), adb -s emulator-XXXX 指定; 不要两台同时写同一账号
【落盘】每完成 ①②④ 各写一次文件/commit 说明, 不要攒到最后一次性输出
```

**编排者收口清单**
- [ ] `git status` 只含本批文件; 无生成物手改
- [ ] `bash tools/ci.sh` → `CI OK`(编排者自己跑, 不信 worker); vendor 匿名真实联网 smoke 允许 WARN 不阻塞(`NCM_VENDOR_SMOKE_STRICT=1` 才硬核验)
- [ ] 模拟器走查(a34/a36 任选, 系统相关改动两台各一次), 空态/未登录各一次
- [ ] `bash tools/api-coverage.sh` 与 `PROGRESS.md` 头部数字一致
- [ ] memory 写入协议事实(字段名/分页字段/风控坑)
- [ ] 一个 commit, 不含 `.pi/fabric/mesh/state.json`

**风险(原 §8 摘要)**: 同文件冲突是主要成本(默认串行) · codegen 产物冲突只能由当前窗口的批次重新生成 · 接口形状不可信文档(必须 dump) · 写操作先小样本 · 只跑 debug 包 · 长跑任务设时间盒(15 分钟无进展就落盘换直连重派)。

## 11. 待办(唯一入口 · 2026-11-29 去重后 10 条)

> 只剩**待人测试**与**待决策/待前置**两类; 已完工的整段外迁。状态**以代码为准**(修好那条就删那一行)。
> 旧锚点已作废(这张表重编号过 3 次): 原 §11.A / §11.A0 / §11.B / §11.C / §11.D 的已完成项与明细在
> [`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md) §11; 仍在做/待决策的 10 条已全搬到本表
> (a1–a8 = 2026-11-25 全仓审计与前几轮的尾巴; a9–a10 = 2026-11-28 缓存审计剩下 2 条, **都有前置阻塞**)。
> 2026-11-29 已落地并从本表移除: C7② `lyric_new` 内嵌 `lrc` 复用(`WordLyric.line_level`, 老歌不再打第二次 `/api/song/lyric`)、
> P2-7 底部 inset 归属(`listBottomPadding` + `app_shell` 的 `removePadding`)、P2-11 播客详情 `embedded` 闸门; 判据用例在
> `core/crates/ncm-service/src/netease/tests/song.rs`、`ui/test/list_bottom_inset_test.dart`、`ui/test/podcast_detail_two_column_test.dart`。

| # | 项 | 需要的动作 / 先决条件 | 来源 |
|---|---|---|---|
| a1 | D11 指纹 `appver`/`UA` | 我们的值与 vendor 逐个一致, 外部证据只支持「跨类别」不一致; `NCM_UA` 可零代码 A/B(2026-11-25 已 A/B 无差异)⇒ 按预案**不偏离 vendor**, 需真实信号(账号被标记/数周自然使用)再议 | 2026-11-25 全仓审计遗留 a3 · a12 |
| a2 | R2 跨进程文件锁 | 响度表已进程内串行(锁内重读), 两个进程共用一个 dataDir 仍会丢更新; 需跨进程文件锁(平台差异大) | 审计遗留 a4 |
| a3 | -462 的 App 内闭环 | 命中时把上游 `data.verifyUrl`(易盾 H5, `verifyType=40`)交给 `url_launcher` 打开, 回 App 重试; **先决条件** = 拿到一次真实 -462 的完整回包(字段名 / 是否要 `event_id`+`sign`) | 审计遗留 a7 · 原 §11.A #8 |
| a4 | D16 设置 setter 白名单 | 生产只走 `update()`, `audioLevel` setter 无白名单; 纯设计债, 顺手批带过 | 审计遗留 a8 |
| a5 | 诊断 Worker 自定义域 + PAT 轮换 | 需用户: `wrangler secret put GH_TOKEN` → 绑自有域(workers.dev 大陆超时) → 填 `app_meta.dart` 端点 | 原 §11.A0 H3 · §11.A #6 |
| a6 | 桌面听感 / P-10 微调 | 真机听一遍缓冲与切歌听感(`SWAP_FADE` 是否有可闻接缝); 需用户 | 原 §11.A0 H6 · §13 P-10 |
| a7 | Windows 侧 | **issue 驱动**: 收不到 issue 不主动处理(本机无 Windows 桌面, 产物由 CI 出) | 原 §11.A0 H7 · §11.A #4 |
| a8 | 插件宿主 App 内走查 | 设置→插件 开总开关→放插件→取一次链的人眼一遍(引擎级 `android_smoke` = `SMOKE_PASS`) | 原 §11.A0 H8 |
| a9 | C5「我喜欢的音乐」曲目层去重/缓存 | **方案 A 已落(2026-11-29, `96aa7c0`: 白名单外只读端点单飞/不存结果, 并发进页 7→4 次); 方案 B 待定 —— 测量数据**:: liked=1000 首次进页 = **4 次请求 / 1.39 MiB**(`user/playlist` + `playlist_detail s=8` + `song_detail` 2×500 首, 单首假体 1.4KB 是**下限**); 同会话连进两次 = 5 次 / 2.72 MiB, 两个入口并发 = 7 次(零单飞)。⇒ 先做**方案 A: 非白名单端点单飞(不存结果, ≈25 行)**, 并发入口 7→4 次; 方案 B(账号键曲目层缓存)要先解决 `privileges` 账号绑定 + `set_like`/`update_session` 失效 | 2026-11-28 缓存审计 C5 · `.pi/plans/c5-liked-measure-20261129.md` |
| a10 | C6 下载 `Range` 续传 | **服务端已确认支持(2026-11-29 实测)**: `curl -r 0-1023` → **206** + `Accept-Ranges: bytes` + `Content-Range`, 越界 → 416, 开区间 206, http/https 一致(**HEAD 不返回 `Accept-Ranges`, 别拿 HEAD 判**)。代码侧仍 `grep -c Range cache.rs` = 0、取消与失败同路删残片 ⇒ 最小改法 ≈40 行(保留 `.part` + `Range: bytes=N-` + 200 回退截断 + 416 清空重下); **风险**: 续传不校验 md5 ⇒ 旧残片+新直链可能拼出静默坏文件, 落盘前要记长度/校验 | 2026-11-28 缓存审计 C6 · `.pi/plans/c6-range-probe-20261129.md` |

## 12. 结构性债务

§12 全部落地(§12.0 门禁补齐 / §12.1 `netease.rs` 按能力域拆 / §12.1b `api.rs` 按域拆 / **§12.2 `Provider` 拆能力 trait**
= `caps/` 13 个能力 trait / §12.3 载入空态错误统一 / §12.4 `main.dart` 拆壳 / §12.5 去源码 grep 断言 / §12.6 `AppSettings` 形状 /
§12.7 FFI 样板 / §12.8 派发建议), 各节原状与验收原文见 [`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md) §12。

## 13. 平台层审计剩余项

22 条落 21.5 条(P-01..P-22 只剩 P-10 真机听感 = §11 a6; P-11 ③ 通知点击 2026-11-21 用户验过), 原文见
[`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md) §13。

## 14. UI 浮层 / 返回栈 / 生命周期

U-01..U-08 全部落地, 原文见 [`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md) §14。

## 15. 横屏双列布局

S0–S4 已落(S3「我的」判不做: 左右差 55.1% > 40% 阈值), 原文见
[`archive/remaining-batches-2026-11-26.md`](archive/remaining-batches-2026-11-26.md) §15。
