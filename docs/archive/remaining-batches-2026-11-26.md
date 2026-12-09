# 剩余待办 · 分批与并行派发规划

> 2026-12-09 校订: 下文路径按迁后位置书写（`ncm-service` 的 `netease` 模块 2026-11 已拆到 `content/netease/`, 评论/社区在 `social/`）, 行号仍是当时的读数。

> 📦 **只读留档(2026-11-28)**: 这是 `docs/remaining-batches.md` 在**瘦身前**的全量原文(479 行, 2026-11-26 口径),
> 正文一字未删 —— 只把 7 处相对链接改指本目录(`../PROGRESS.md` / `../audit/…` / `remaining-batches-history.md` / `api-notes-full-20261119.md`)。
> 现行版本(≤110 行, 只留 8 条活项)在 [`../remaining-batches.md`](../remaining-batches.md)。

> 用途: 后续每轮开工前先在这里选批次, 按「并行矩阵」决定能不能同时派。
> 配套: `docs/api-coverage.md`(接口差集, 用 `bash tools/api-coverage.sh` 复算)、
> `docs/PROGRESS.md`(已落地功能与协议事实)、`docs/archive/remaining-batches-history.md`(历史分批口径)。
>
> 口径日期: **2026-11-18**。**覆盖率 / FFI 导出数 / 测试数一律脚本现算**(`bash tools/api-coverage.sh`、
> `bash tools/ci-gates.sh list`), 本文件**不维护任何数字副本** —— 权威口径只在
> [`PROGRESS.md`](../PROGRESS.md) 头部「当前门禁」表。
>
> **2026-11-18(四) 已落地**: 播放条/队列面板 7 条用户反馈(明细见 `PROGRESS.md` 2026-11-18(四))。
>
> **当前状态**: 功能批次 Wave 1–9 全部完成、D7(frb 直透 domain) 57/57 关闭、技术债 D 批收口;
> 平台层审计 22 条已落 **21.5 条**(P-01..P-22 只剩 P-10 的真机听感; P-11 ③「通知点击」已由用户 2026-11-21 验过(H5), 仅留 BAL 拦戴 1 例 assume-skip, 见 §13);
> main.dart 拆壳 **S0–S8 全部完成**(3877→**48 行**门面, `ui/lib/src/home/`); 列表行 A/B 级清零、C 级第一批已落;
> Android 侧三道门全进 CI(`android-unit` / `android-lint` 阻塞, `android-instrumented` 需 `NCM_INSTRUMENTED=1`);
> 已发布版本 **见 `PROGRESS.md` 头部的版本时间线**(本文件不复述版本号与门禁数字); 版本时间线与门禁基线只看 `PROGRESS.md`。
>
> **2026-11-24 已收**: 两条只读审计完成(报告 `docs/audit/2026-11-24-error-codes.md` 与 `-arch-boundary.md`), 合计 24 条(P0=0 / P1=4 / P2=20)。**3 条 P1 已随 v0.38.8 修复**(vendor HTTP200+非 JSON 静默成功 / friendlyError 三条中性文案 / resourceId 显式报错); vendor UPSTREAM.txt 记账缺口已补录。**余下 P2 按批次清理**(503 三路不一致 / -2·-460 显式分支 / 吞错 catch 补日志 / playback 双实现错误面 / plugins 过期注释等), 见两份审计报告。
>
> **下一轮从哪挑**: **§11 · 待办**(功能/小改) → **§12 · 结构性债务** → **§13 · 平台层审计剩余项**。
> **2026-11-22 晚(第四批反馈 F1~F5 收口, v0.38.1)**: 安卓淡入淡出重做(FadePolicy + 淡出) / 歌单详情的去标题+评论入口+创建者可点 /
> 播客详情的同构三条 + 顶部「听众」换「收藏」(新增 vendor `dj_sub` → service → FFI, 补 `PodcastRadio.dj_id/subed/sub_count`)。
> 剩余未做项: 切歌**交叉淡入淡出**(通道同步语义要先改, 见 `.pi/memory/notes-wip.md`)、播放器淡入默认值(fadeMs 默认仍 0, 等用户裁决)。
>
> **2026-11-22 核实(静态 + 全量门禁独立复跑 `tools/ci-gates.sh verify` = EXIT=0, Rust 545 / Dart 1528 / golden 21)**:
> 功能与小改待办**已清零**; §12 结构性债务、§14 UI 浮层、§15 横屏双列**全部落地**;
> 余项一律是**待人测试/真人动作**(§11.A0 的 H3/H6/H7/H8 + §11.A-6 自定义域, §13 的 P-10 真机听感)或 **issue 驱动**(Windows)。
> 没有可自主开工的待办时, 本文件的入口是「整理文档 + 派只读审计」, 不要为凑任务造活。

## 1. 硬约束(决定哪些事不可能真并行)

| 约束 | 影响 |
|---|---|
| provider 实现按能力域分模块: `core/crates/ncm-service/src/content/netease/{song,playlist,search,…}.rs`(2026-11-13 起, 最大 `song.rs` 1091 行) | 同一能力域的两批同时加接口 = 同文件冲突 |
| Provider trait 在 `core/crates/ncm-provider/src/trait.rs`(+ `caps/` 13 个能力 trait), FFI 在 `core/crates/ncm-ffi/src/api.rs` | 同上, 且必须成对改 |
| `flutter_rust_bridge_codegen` 一次重写 `ui/lib/src/rust/*` + `core/crates/ncm-ffi/src/frb_generated.rs` | **codegen 是全局串行点**, 同一时刻只能有一个批次跑它 |
| `cargo` 共用 `core/target`, Gradle/Flutter 共用 `ui/build` | 两个批次同时 `cargo test`/`flutter build` 会互相排队或锁死 |
| 模拟器有两台(**a34 / a36**, 一般占 5554/5556), 真机只在发布冒烟用 | 单台设备内实测串行; 两台可各跑一个批次(用 `adb -s` 指定), 但同一账号的写操作仍要串行 |
| UI 测试按文件拆分(`ui/test/*.dart`), `flutter test` 可全量跑 | Dart 测试本身可并行开发, 但全量跑建议集成时一次 |

**结论**: 同仓同工作树里, 真正安全的并行度是 **2**: 一条「Rust 桥」车道(独占 codegen) + 一条「纯 Dart」车道(只改自己那份 `ui/lib/src/*.dart` 与 `ui/test/*.dart`)。
超过 2 条要么上 `git worktree`(合并时仍需串行 codegen), 要么只做只读调研/文档。

## 2. 批次清单(按成本分级)

### S 级 · 只读接口 + 现有 DTO 能装下(1 轮 1 个, 半天量)

| 批次 | 目标 | 新增接口 | Rust 改动 | UI 文件 | 设备 |
|---|---|---|---|---|---|
| ~~**B1 消息增强**~~ ✅已做 | @我 / 最近联系人 / 私信分页 | `msg_forwards` `msg_recentcontact` | parse 2 个 + FFI 2 个 | `messages_page.dart` | 已验(a36) |
| ~~**B2 评论统计**~~ ✅已做 | 评论/分享/点赞计数(无收藏数/热评数) | `comment_info_list` | `CommentStats` DTO + parse + FFI 1 个 | `comment_stats_bar.dart`(新) + `comment_thread.dart` | 已验 |
| ~~**B3 会员只读**~~ ✅已做 | 黑胶会员卡/成长值/每日签到/任务(不碰支付) | `vip_info_v2` `vip_growthpoint` `signin_progress` `vip_tasks`(`vip_sign_info` 已弃用) | `vip_overview` 1 个聚合方法(内部 join4) + FFI 1 个 | `vip_page.dart` + `settings_view.dart` 入口 | 已验(a36 登录/未登录) |
| ~~**B4 搜索增强**~~ ✅已做 | 精确实体条/关键词联想/热搜榜 | `search_multimatch` `search_suggest`(web/mobile) `search_hot_detail` | parse 3 + FFI 3 | `search_exact_bar.dart`(新) + `search_suggest.dart` + 落地页热榜 | 已验(a36) |
| ~~**B8 等级/勋章**~~ ✅已做 | 等级进度 + 勋章墙 | `user_level` `user_medal` | parse 2 + FFI 2(勋章接口有界重试) | `medal_wall.dart`(新) + `mine_view.dart` 入口 | 已验(a36) |

> B4 搜索增强的实测细节(`search_multimatch` 空命中伪装成功、`type` 参数无效、CLI raw 用位置参数 `k=v`)全部在 [`docs/archive/api-notes-full-20261119.md` §1](api-notes-full-20261119.md); 结论层在 `.pi/memory/notes-api.md`, 本文件不再复述。

### M 级 · 要新交互/新页面/vendor 有限制(1 轮 1 个, 1~2 天量)

| 批次 | 目标 | 接口 | 风险点 |
|---|---|---|---|
| ~~**B5 逐字歌词**~~ ✅ 已完成(契约层+UI 车道) | 歌词页逐字高亮 | `lyric_new`(已接) `song_lyrics_mark*`(只读 dump, 写不接) | 契约层已合入；**ytlrc/yromalrc 实测恒空** ⇒ 翻译只能行级; 老歌无 yrc 必须回落 |
| **B6 榜单 v2** | 「更新 N 首」/歌手榜细分 | `toplist` `toplist_detail_v2` `toplist_artist` | ROI 低, 现有 detail 已够用 |
| **B7b 歌单细分编辑**(与已完成的 B7a 写接口 create/加曲是两回事, 见 §11.A) | 私密切换/标签/排序/换封面 | `playlist_privacy` `playlist_order_update` `playlist_tags_update` `playlist_cover_update` | **vendor 把 privacy 写死 0**; 其余要自己拼请求或上传 |
| ~~**B10 电台补充**~~ ✅已做(只读) | 电台榜单/分类/推荐/主播 | `dj_toplist*` `dj_catelist` `dj_category_*` `dj_recommend_type` `dj_program_toplist` `dj_subscriber` | 12 DTO + 6 parse + FFI 4 + `radio_explore_page.dart`(新); **`dj_sub` 订阅与 `dj_difm_*`(6) 不做**(写/语义未验证) |
| ~~**B12 数字专辑只读**~~ ✅已做 | 已购/销量/详情 | `digital_album_detail` `digital_album_purchased` `digital_album_sales` `song_purchased` | 6 DTO + 4 parse + FFI 4 + `digital_album_page.dart`(新) + 我的页入口; 下单不碰 |

### L 级 · 需要新能力(单独立项, 不建议和上面混批)

| 批次 | 能力 | 前置 |
|---|---|---|
| B9 | 最近播放的视频/声音页签 | 视频播放器落地(Media3/mpv 已有, UI/防盗链未做) |
| B11 | 听歌识曲 `audio_match` | 录音权限 + 约 10s 指纹采集, Kotlin/Linux 各一套采集 |
| B13 | 云盘 | 分片上传 + 文件选择 + 匹配库 |
| B14 | MV/视频 | 播放器 + 视频详情/时间线 |
| B15 | 一起听 | 房间 + 心跳 + 指令同步, 需双端联调 |
| B16 | 动态发送/话题 | 发包链路 + 审核/删除语义 |
| B17 | 云贝任务/兑换 | `yunbei_*`(11), 兑换类不碰 |
| B18 | 资料/账号安全 | 跳官方网页, 不自己实现 |

### X 级 · 明确不做(避免重复评估)

原生登录族(8821 风控) / 埋点上报 / 内部灰度与算法向量 / 支付与兑换 / 创作者中心与粉丝中心 / 账号安全改绑。

## 3. 并行矩阵

| 组合 | 能否并行 | 说明 |
|---|---|---|
| 任两个 S 级 | ❌ | 都要改 `netease.rs` + `api.rs` + codegen |
| 一个 S/M 级 + 「纯 Dart 收尾批」 | ✅ | Dart 批只改自己文件(见 §4 B0) |
| 一个 S/M 级 + 「只读调研/文档」 | ✅ | 调研不改代码, 产物写 `/tmp` 或 docs |
| 一个 Rust 批 + 另一个批的「mock 版 UI + widget test」 | ✅ | 前提: DTO 形状已先定稿(见 §5 schema 先行) |
| 两个 Rust 批(不同 worktree) | ⚠️ | 可行但合并要串行 codegen, 只有大改(如 B5)才值得 |
| 两条设备实测 | ✅(上限 2) | 各绑一台模拟器(a34/a36), 用 `adb -s emulator-5554/5556` 区分; 写操作(点赞/签到/歌单编辑)不要两台同时用同一账号 |
| 两次 `flutter build` / `cargo build` | ❌ | 构建锁, 由编排者最后跑一次 `bash tools/ci.sh` |

> 「4. B0 · 纯 Dart 收尾批(任何轮次都能搭车)」是已完成/历史口径, 原文见 [`docs/archive/remaining-batches-history.md`](remaining-batches-history.md)。

> 「5. 推荐波次(pipeline)」是已完成/历史口径, 原文见 [`docs/archive/remaining-batches-history.md`](remaining-batches-history.md)。

## 6. 单批固定流程(所有批次共用)

1. **抓形状**: 先用 `ncm-cli` 加临时命令或 `NCM_DUMP_*` 打印真实响应, 不按文档猜字段。
2. **domain**: `ncm-domain` 加/改 DTO(`serde(default)` 兼容旧数据) + parse 函数单测。
3. **provider**: trait 默认实现返回 `unsupported` + `netease.rs` 实现; 新能力记得加 `CAPABILITIES`(否则 FFI 报 "no provider supports xxx")。
4. **FFI + codegen**(独占窗口):
   `flutter_rust_bridge_codegen generate --rust-input crate::api --rust-root core/crates/ncm-ffi --dart-output ui/lib/src/rust`
   然后 `cargo build -p ncm_ffi`(漏了会报 content hash 不一致)。
5. **UI**: 先写 mock loader 的 widget test, 再接真实 Rust 调用。
6. **实测**: 模拟器 a34 或 a36 手动路径 + logcat(两台可并行分担不同批次); 真机只在发布冒烟。
   a34(API 34)与 a36(API 36)版本不同, 涉及系统行为(Media3/通知/权限)的批次建议两台各跑一次。
7. **收口**: 更新 `docs/api-coverage.md` 数字(跑 `tools/api-coverage.sh`)、`docs/PROGRESS.md` 新小节、`.pi/memory/history/HINDSIGHT.md` 协议事实。
8. **提交**: 一个批次一个 commit, 消息格式 `feat: <能力>(<关键接口>)`。

## 7. 派发工单模板(fabric_exec)

> 只派 **1 个批次/1 个子代理**; 用 `agents.spawn` 异步, 不要在一个程序里 `Promise.allSettled` 等全部。
> 模型写真实 `provider/id`(如 `custom.ustc-pool/ustc-worker`, **必须带 `custom.` 前缀**), 不用别名; `tools` 必须显式列出。

```text
【批次】B1 消息增强
【必读】AGENTS.md、docs/remaining-batches.md §6、docs/PROGRESS.md 最近两节、.pi/memory/history/HINDSIGHT.md
【范围】只做 msg_forwards / msg_recentcontact + 私信分页; 不碰支付/发送
【允许改】core/crates/ncm-service/src/netease.rs(仅新增 parse/impl)、
          core/crates/ncm-provider/src/lib.rs、core/crates/ncm-ffi/src/api.rs、
          core/crates/ncm-domain/src/lib.rs、ui/lib/src/messages_page.dart、ui/test/messages_page_test.dart、
          docs/PROGRESS.md、docs/api-coverage.md、.pi/memory/history/HINDSIGHT.md
【禁止】ui/lib/src/rust/*(生成物)、core/vendor/*、tools/*、flutter build、其他批次文件
【codegen】本批是 Rust 批: 允许跑, 且必须只跑一次; 跑完 cargo build -p ncm_ffi
【步骤】① 先用 CLI/env dump 抓真实响应并写进注释 ② domain+parse+单测 ③ trait+impl+CAPABILITIES
        ④ FFI+codegen ⑤ UI(widget test 先行) ⑥ 模拟器实测 ⑦ docs/memory 更新
【验收(必须把命令输出贴回)】
  unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
  cargo test --manifest-path core/Cargo.toml
  (cd ui && flutter analyze --no-fatal-infos && flutter test)
【落盘节奏】每完成 ①②④ 各写一次文件/commit 说明, 不要攒到最后一次性输出
【自报不可信】最终由编排者重跑 ci.sh + 模拟器走查
【设备】本批用 a36(或 a34), 用 adb -s emulator-XXXX 指定; 不要两台同时写同一账号
```

**编排者收口清单**
- [ ] `git status` 只含本批文件; 无生成物手改
- [ ] `bash tools/ci.sh` → `CI OK`(编排者自己跑, 不信 worker); 其中 vendor 的 4 例
      **匿名真实联网 smoke**(P1 裁剪后 8→4, 删的 4 例打在未接入 endpoint 上)允许打 `WARN` 不阻塞(上游风控/公网抖动, 3 次重试), 需要硬核验公网时
      `NCM_VENDOR_SMOKE_STRICT=1 tools/ci.sh`; 本地 workspace 单测/analyze/flutter test/双端构建仍是硬门
- [ ] 模拟器走查(a34/a36 任选一台; 系统相关改动两台各一次), 空态/未登录各一次
- [ ] `bash tools/api-coverage.sh` 数字与 docs 一致
- [ ] memory 写入协议事实(字段名/分页字段/风控坑)
- [ ] 一个 commit, 不含 `.pi/fabric/mesh/state.json`

## 8. 风险与注意事项

- **同文件冲突是主要成本**: 两个 Rust 批并行后合并 `netease.rs` 往往比串行做更慢; 默认串行。
- **codegen 产物冲突无法手工解决**: 一律由当前 codegen 窗口的批次重新生成, 其他批次 `git checkout -- ui/lib/src/rust core/crates/ncm-ffi/src/frb_generated.rs` 后再合。
- **接口形状不可信文档**: vendor 是 api-enhanced 移植, 但 hasMore/more、areaId/area 这类差异反复出现, 必须先 dump。
- **写操作先小样本**: 签到/评论/歌单编辑先在模拟器用测试号验证, 避免污染真实账号数据。
- **两台模拟器都只跑 debug 包**: a34/a36 可并行分担批次, 但端口(5554/5556)与账号写入要错开; vivo 只在 release 冒烟, 且会被用户拿走。
- **长跑任务设时间盒**: 子代理单批 15 分钟无进展就落盘卡点收尾, 换直连模型重派。

> 「9. 精简项排队(2026-11-09 审计产出, 按依赖顺序)」是已完成/历史口径, 原文见 [`docs/archive/remaining-batches-history.md`](remaining-batches-history.md)。

> 「10. UI/UX 走查批次(A–D, 2026-11-09 审计产出)」是已完成/历史口径, 原文见 [`docs/archive/remaining-batches-history.md`](remaining-batches-history.md)。

## 11. 待办(2026-11-17 更新)

> 这一节是「下一轮从哪挑」的**唯一入口**(功能/小改); **结构性债务单独立项见末尾 §12**(含派发波次);
> **平台层审计只剩一条尾巴(见 §13)**: P-10 的真机听感微调(需用户); P-11 ③ 通知点击已于 2026-11-21 用户验证通过(§11.A0 H5), 不再排期。
> **审计来源**(2026-11-25 起): 全仓功能审计(四条只读车道 + 同批 13 个 P1 落地复核)归档在
> [`docs/audit/2026-11-25-full-audit.md`](../audit/2026-11-25-full-audit.md); 它留下的**没做的项**登记在下面「审计遗留」小节,
> 不再另开文档。状态**以代码为准**(修好那条就删那一行)。
> P-05 长尾 / P-10 方案 B / P-12 / P-18 后半 / P-22 均已于 2026-11-16~11-18 落地, §13 顶部有 commit 与文件证据。
> §2–§3、§6–§8 是批次目录与派发流程, 历史口径见 `docs/archive/remaining-batches-history.md`。
> **基线数字不在这里维护**(曾经 4 处各写一套 ⇒ 已实测分叉): 唯一权威是 [`PROGRESS.md`](../PROGRESS.md) 头部「当前门禁」表。
> 本节只管「还剩什么没做」。

### 审计遗留(2026-11-25 全仓功能审计批次收口后)

> 来源 [`docs/audit/2026-11-25-full-audit.md`](../audit/2026-11-25-full-audit.md)。13 条 P1 已全落地, 这里只登**还没做**的。
> 2026-11-25 晚(未发版)又收了两批: Rust P2 收口(R7/R8/R10/R11/R12 + `-460` 映射 + `-460/-461` 用例)、
> Kotlin 焦点语义 U3/U7 与 U2 时长回传、D08/D09 描述对齐、**新功能**: 歌曲菜单「官方 MV」入口 + 搜索 MV 相关性过滤。
> 门禁 `verify` = **ALL GATES OK**(Rust 581 · Dart 1617 · golden 21)。下表已按实际状态更新。

| # | 项 | 状态 / 先决条件 |
|---|---|---|
| a1 | **D08 EQ 三端系数** — 三端各一份, Dart 曲线 LS/HS 忽略 Q | ✅ **已收口(2026-11-25, 用户裁决「描述与功能对齐」)**: 曲线旁标注「曲线为近似示意, 实际听感由播放端滤波器决定」(`settings_audio_page` 的 `eqCurveApproxNote`)+ 头注释判据。系数本身仍是三份, 要不要统一另行立项 |
| a2 | **D09 淡入淡出语义** — 两端包络不同 | ✅ **已收口(2026-11-25, 同上裁决)**: 文案按平台分开(Android「淡入淡出」/ 桌面「恢复淡入」+ 明说桌面切歌暂停不淡出), `fadeCardText(isAndroid:)` |
| a3 | **D11 指纹 appver/UA** | 📋 **详查完成, 待决策**: 结论见会话产出 `fingerprint.md`(要点已摘进本文件 §11 下方注释): 我们的值**逐个与 vendor 一致**, 不一致是上游 api-enhanced 历史债; 外部证据只支持**跨类别**不一致 → `-460`, 同类别子版本差异零证据 ⇒ 建议先测后改(`NCM_UA` 可零代码 A/B) |
| a4 | **R2 跨进程锁** — 响度表已进程内串行(锁内重读), 但两个进程共用同一 dataDir 仍会丢更新 | 仍开: 需跨进程文件锁(平台差异大) |
| a5 | **U2 时长回传** | ✅ **已完成(2026-11-25)**: `play` 通道补 `durationMs`(>0 才发), Kotlin `playResult` 不再写死 0 |
| a6 | **U3 + U7 Kotlin 焦点语义** | ✅ **已完成(2026-11-25, MV 听感用户通过)**: U3 走新通道 `pauseImmediate`(ALWAYS_PLAY 档立即停, 不叠音); U7 `focusRequestStep` 幂等(同档 `KEEP`), 3 条 JVM 用例 |
| a7 | **§11.A-8 的 -462 闭环** — 命中 -462 时把上游 `data.verifyUrl` 交给 `url_launcher` 打开, 验完回 App 重试 | 先决条件: 拿到一次真实 -462 的完整回包(字段名/是否要 `event_id`+`sign`) |
| a8 | **D16 设置 setter 校验收口** — 生产只走 `update()`, `audioLevel` setter 无白名单 | 纯设计债, 顺手批带过即可 |
| a9 | **`-460` 可观测性** | ✅ **已完成(2026-11-25)**: `-460` 不再落 `internal`, 显式映射 `risk_control` 且 `detail` 保留 `code=-460`(指纹 A/B 的可观测因变量); `-461` 仍 internal(有反向用例) |
| a10 | **搜索 MV 相关性** | ✅ **已完成(2026-11-25)**: MV 板块取消前缀截短回退(仅整页全空时试最长候选一次)+ 关键词归一化后的包含匹配过滤 + 相等名优先/播放量降序; 实测「咬合力」上游只回 1 条《浪荡妖怪》→ 过滤后 0 条(分区隐藏)。排障用 `ncm search-mv <kw>` + `NCM_DEBUG_SEARCH_MV=1` |
| a11 | **歌曲菜单「官方 MV」入口** | ✅ **已完成(2026-11-25)**: `song_mv_id`(vendor `/api/v3/song/detail` 的 `mv` 字段)→ 菜单打开即预取(`MvIdCache` LRU 200, Future 级合并)→ 有 MV 才出现「官方 MV」项 → 打开 MV 播放页 |
| a12 | **MV 指纹 A/B 实验** | ✅ **已实测(2026-11-25, 无差异 ⇒ 不动)**: 桌面 CLI 用 `NCM_UA` 做零代码 A/B(A=现状 UA / B=UA 版本与 `appver` 同源 `NeteaseMusicDesktop/3.1.17.204416`), 三档样本匿名 30v30、登录态 24v24、长窗口 5 分钟交替块 186v186(共 ~470 请求)全部 100% 成功, **两组 `-460`/`-462`/网络错均为 0**。⇒ 「同类别子版本不一致」在本账号/IP 上没有可测影响, 按预案**不偏离 vendor**。需真实信号的条件: 账号已被标记 或 数周自然使用; 再加大请求量只会自己触发风控 |


### A0. 待人测试待办(2026-11-20 立 · 收不到反馈就不主动处理, 不阻塞当轮)

用户口径(2026-11-20): 需要人眼/真机/真人操作的验收项**只记待办**, 不当作在飞任务。

| # | 项 | 需要的动作 | 相关代码/判据 |
|---|---|---|---|
| ~~H1~~ | ~~扫码登录端到端~~ **不适用(2026-11-21 用户裁决)** | 我们的场景 PC 端没有 web 登录, 扫码全程在手机上完成; 8821 安全验证只存在于 PC web 登录 ⇒ 该验收项取消 | v0.30.0 QrClientKind / login_sheet.dart |
| ~~H2~~ | ~~他人主页「常听」排行~~ **有数据, 已排期(2026-11-21)** | 用户以登录态在官方 PC 网页确认: 关注用户「小猫屿海」有真实听歌排行(累积 6114 首 / 所有时间 / 最近一周)⇒ 此前「匿名恒空」不构成否决; 车道 `lane/user-rank` 接页面 | §11.A-2 |
| H3 | 诊断 Worker 自定义域 + PAT 轮换 (**2026-11-25 复核: 仍未做, 等用户**) | wrangler secret put GH_TOKEN + 绑自有域 + 填 app_meta.dart 端点 | §11.A-6 |
| ~~H4~~ | ~~云盘分片上传端点~~ **云盘操作已由用户验证通过(2026-11-21)** | 云盘上传/删除等操作实测可用; 分片端点抓包只剩「大文件速度优化」性质, 降级为可选(不再阻塞) | ncm-service/src/cloud_chunk.rs TODO |
| ~~H5~~ | ~~通知点击真机验证~~ **通过(2026-11-21 用户)** | 安卓系统状态栏点通知能跳转 App; 被 BAL 拦的那 1 例 instrumented 仍保留 assume-skip, 不再作为待办 | NotificationClickTest |
| H6 | 桌面听感 / P-10 微调 (**2026-11-25 复核: 仍未做, 需真人**) | 真机听一遍缓冲与切歌听感 | §13 P-10 |
| H7 | Windows 侧 | **issue 驱动**: 收不到 issue 不主动处理 | §11.A-4 |
| H8 | 插件宿主的 **App 内**走查 (**2026-11-25 复核: 仍未做, 需真人**) | 引擎级设备验收已完成(2026-11-21 `android_smoke` = `SMOKE_PASS`, 详见 `docs/audit/2026-11-21-plugin-android-crosscompile.md` §3.5); 只剩「设置→插件 开总开关→放插件→取一次链」的人眼一遍。2026-11-22 由 `.pi/memory/notes-wip.md` 的旧「待办」条目登记归位 | `ncm-plugin/README.md` §4 |

### A. 只剩这些没做(按成本排序, 2026-11-17 复核后重写)

| 序 | 项 | 说明 | 成本 |
|---|---|---|---|
| ~~1~~ | ~~视觉人工过目~~ ✅ **已通过(2026-11-19 用户: 视觉页面全部通过)** | 账号页层级 / 新歌新碟合并块 / 风格 chips 归属 / 全页 AppBar+TabBar 高度 / 设置页密度 / 我的页会员行位置 —— 已按反馈改过两轮, 仍需人眼确认 | S(需人眼) |
| ~~2~~ | ~~他人主页「常听」排行接页面~~ **✅ 已落 v0.37.0(2026-11-21)** | 用户以登录态在官方 PC 网页确认他人排行**有真实数据**(「小猫屿海」6114 首 / 所有时间 / 最近一周)⇒ 此前「匿名恒空 ⇒ 接了也看不到」只对匿名成立。落地: `ncm-ffi::user_play_ranking` 取消 `#[frb(ignore)]`(链路 = vendor `weapi POST /api/v1/play/record`, 与官方 web 同端点同加密通道)、新增 `#[frb(sync)] logged_in()` 区分「未登录」与「真没记录」(上游匿名返回 `200 + allData:[]`, 不是错误); 他人主页恒在「常听」栏(前 5 条 + 查看全部, 周期 所有时间/最近一周, tab 懒构建, 四态 AsyncView, 未登录「登录后可见」且不发请求)。用例 `user_ranking_tab_test` 6 例。**残余**: 跨账号读取仍可能被隐私/风控拦(那时只能显示 `Ta 还没有公开的听歌记录`); 上游单次只回前 100 条 ⇒ 不展示「累积 N 首」总量 | ✔ |
| ~~3~~ | ~~deb 运行期最小桌面冒烟~~ ✅ **已完成(2026-11-19 用户: deb 安装包已完成)** | 依赖闭包静态核查 100% 覆盖 + bundle 侧 2026-11-17 dbus+xvfb 真跑 + 装 `.deb` 实跑 | — |
| 4 | ~~Windows / 桌面扫码登录冒烟~~ **归为 issue 反馈驱动(2026-11-19 用户口径)**: Windows 侧不是人工项, **收不到 issue 不主动处理** | 同一份 Rust 链路; 本机无 Windows 桌面。触发条件 = 用户报 issue | — |
| ~~5~~ | ~~桌面 keyring 装包后冒烟~~ ✅ **随 deb 实装运行一并验证(2026-11-19 用户确认 deb 完成)**; 若后续出现凭据相关 issue 再单独立项 | secret-service 真实 D-Bus 单测 + 装包实跑 | — |
| 8 | **-462 人机验证的 App 内闭环**(2026-11-23 定位) | 现状: 后端把 -462 如实映射成 `riskControl`(v0.38.5), UI 显示「被网易云安全风控拦截」, 但用户只能自己换网络/换登录方式。可做的下一层: 命中 -462 时把上游 `data.verifyUrl`(易盾 H5, `verifyType=40`)交给 `url_launcher` 打开, 用户在浏览器过验证后回 App 重试; 若该接口要求回传 `secureCaptcha`(与扫码 8821 同一通道, 见 `login_sheet.dart` 的 `Captcha` 分支), 复用现有 `QrLoginState.Captcha` 通路即可。**先决条件**: 拿到一次真实 -462 的完整回包(字段名/是否需要 `event_id`+`sign`), 否则只能做半套。成本 M | M |
| ~~7~~ | ~~评论区补「时间」排序 + 去掉单条「热门」标签~~ ✅ **已落 v0.38.4(2026-11-23)** | ① 现在评论区只有「全部 / 热门」两个 ChoiceChip(`ui/lib/src/comment/comment_thread.dart` §页签 Wrap + `_switchMode(bool hot)`; 取数 `rust.hotComments` vs 默认页) ⇒ **增加按时间排序**的第三档(最新在前; 上游是 `comment_hot`/`comment_music` 的 `sortType`, 需要先查 vendor 里现有参数, 缺就补 service → FFI 一处通路); ② `ui/lib/src/comment/comment_tile.dart` 里热评标题旁的「热门」小标签**删掉** —— 单条已有互动数, 且页签「热门」分类已经表达同一件事, 重复且挤占昵称宽度(该行有已知的 300dp 折行问题)。落地: `CommentSortTab{all,hot,latest}` + vendor `sortType` 透传 + FFI `comments_sorted`; 单条「热门」标签已删 | ✔ |
| 6 | **诊断 Worker** —— ✅ 部署已完成(2026-11-18, Worker 正式地址已进 `app_meta.dart: kDiagUploadEndpoint`); 只剩**自定义域**(workers.dev 大陆超时)与 **PAT 轮换**(用户) | 原部署说明(已执行, 留档)在 `tools/diag-worker/`; 需要用户: 建 fine-grained PAT(只勾 Issues: write + 单仓库) → `wrangler secret put GH_TOKEN` → 部署 → 绑自定义域(workers.dev 国内不稳) → 把 `https://<域>/diag` 填进 `app_meta.dart: kDiagUploadEndpoint` 再发版。**仓库/客户端零 token** | S(需用户) |

> 原表里 §11.A-2(A) / A-7 / A-8 / A-9 / A-10 已于 2026-11-14~17 全部清零, 一行结论见下面 §11.B。

### B. 已完成(供对照, 不要重做)

详细验收证据见 `docs/PROGRESS.md` 对应日期小节; 已完工车道的执行记录见 `docs/archive/`:

- 只读批次 B1–B5 / B8 / B10 / B12 / B13(TTML) 与写接口 B7a(歌单 create / 批量加曲); FFI 清理 D1/D2/D5/D7(frb 直透 domain 57/57)。
- 技术债 D 批(弹层 21/21 统一、格式化去重、podcast 658→190 行、45 文件窄屏回归归零)与视觉批 A–C。
- 手机号+短信验证码登录(用户真机验过)、评论发送写操作走查 + `tools/check-write-guard.sh`。
- 桌面打包四态(deb / AppImage / tar.gz / setup.exe)、Linux arm64 腿、Windows 向导中文化、AppStream 元数据。
- 凭据三端(Android Keystore / Linux secret-service / Windows DPAPI) + 凭据不再过 FFI 回传 Dart。
- v0.6.0–v0.7.1 用户回归四连发(见 `docs/archive/PROGRESS-2026-11-03-11-12.md`「2026-11-12(晚)」)。
- 原 §11.A 的 ✅ 项(一行结论, 明细见 `docs/PROGRESS.md` 与 `archive/PROGRESS-2026-11-13-11-19.md`):
  **AppImage 首启「集成到应用菜单」**(2026-11-17, `89f523b`; 只写 `~/.local/share/applications` + hicolor 图标, 无需 root, 拒绝/已装不再问) ·
  **行高按 textScaler 缩放**(2026-11-14, `layout.dart: rowExtentFor` 全仓唯一实现) ·
  **筛选条 84 竖溢**(2026-11-14, `avatarStripHeightFor`) ·
  **列表行 C 级收敛**(2026-11-16/17: B 级 12 条清零 → 四个具名留白口径 → 取消 8/12 二分(现统一 12 线)→ 纵向 pitch 0/6 → `SongRow` 4 个静态工厂去重 12 处; 门 `check-row-padding.sh --strict` 已进 verify) ·
  **golden 接入 CI**(v0.13.0 12→18 张并进 CI; v0.16.0 门禁统一到 `tools/ci-gates.sh`)。

### C. 需要新能力的 L 级(单独立项, 不要混批)

视频/最近播放页页签(需视频播放器) · 听歌识曲(录音 + 指纹) · **云盘分片上传** —— **2026-11-19 已完成可验证部分**(`ncm-service/src/cloud_chunk.rs`: 分片规划纯函数 + 顺序上传引擎 + 每片「重试恰一次」+ 可恢复点 + 进度回调 + `ChunkUploader` 接缝; 20 例单测含本地假 HTTP 服务; Rust 325→345)。**端点未接线**: 音乐云盘桶的分片 HTTP 形状无可信证据(本地只有 voice 桶的 S3 式流程, 桶/主机/收尾都不同), 判据与验证步骤见该模块 TODO —— 需真人抓包; 接线只需实现一个 `ChunkUploader` + 在 `Chunked` 分支接上 + 把 `CLOUD_SINGLE_SHOT_CEILING` 换成实测值。旧编号 B13 与「B13 逐字歌词 TTML」撞号, 以后只称「云盘」 ·
MV 列表页/视频详情(播放器已有) · 一起听(房间 + 心跳, 需双端联调) · 动态发送(发包 + 审核语义) ·
云贝任务(兑换类不碰) · 音源插件化(QuickJS 宿主 + lx 兼容层, 设计边界见 `docs/archive/architecture-restart.md`) —— **切片 1 已完成(2026-11-19, 车道 `lane/plugin-host`)**: 新 crate `core/crates/ncm-plugin`(rquickjs 0.12.2, 默认特性只开 `std` 以保住自带分配器 ⇒ `set_memory_limit` 真生效) 提供 `lx.on(musicUrl/search)`/`lx.request`(注入 `Transport`, 生产未接真实网络)/`lx.log`/`lx.storage`(命名空间隔离)/`lx.utils.crypto.md5`, 沙箱预算 8s 硬超时(interrupt)+32MB 内存+512KB 栈+8 请求/次, 逃逸面用例断言 `require/process/fetch/XMLHttpRequest/Deno/module` 全 undefined; `ScriptProvider` 实现**既有** `Provider`(songUrl+search) 并标注实验性。**未接入产品**: 无 crate 依赖它(不进 `ncm_ffi`/APK), 未改 FFI/UI。Rust 347→368(plugin 21 例: 沙箱 14 + provider 6 + doctest 1)。**后续切片**(README §4 列 12 项): 插件管理层/导入启停/管理页、真实网络 transport、持久化 storage、FFI 与注册路由、交叉编译验证、进程外隔离二期。
> **2026-11-21 更新(切片 2/3 + Android 接线已完成)**: 插件管理层/管理页/真实 transport/持久化 storage/FFI 与路由/日志通道/平台自报均已落地, 且 **Android 目标也带插件宿主**(按 `docs/audit/2026-11-21-plugin-android-crosscompile.md` 推荐路径 b: 桌面预生成 bindings, Android 构建期 bindgen; 构建入口统一走 `tools/android-bindgen-env.sh`)。本节的「未接线」描述已过期, 进度以 `docs/PROGRESS.md` 版本时间线为准; 只剩设备侧验收(模拟器/真机)与进程外隔离二期。

### D. 明确不做

App 原生登录族(eapi, 8821 风控) —— **网页登录族**的手机号+验证码登录已在 2026-11-11 落地, 两者不是一回事 ·
埋点上报 · 内部灰度与算法向量 · 支付与兑换 · 创作者中心与粉丝中心 · 账号安全改绑 · `simi_user`(实测恒空)。

## 12. 结构性债务(2026-11-13 审计产出 · 单独立项, 不要和功能批混)

> 都是「改形状不改行为」, 每项**一个 commit 一条车道**; 先做 12.0 把门禁补齐, 再动后面的。
> 现状数据均为 2026-11-13 本机实测。

### 12.0 门禁补齐(S · 半天) ✅ **已完成(2026-11-13 格式化/clippy 三门, 2026-11-18 `android-lint`)**

结果: `cargo fmt --all -- --check` · `cargo clippy --workspace --all-targets -- -D warnings` ·
`dart format --set-exit-if-changed lib test` 三道门都进了 `tools/ci-gates.sh verify` 与 GitHub CI; Android 侧
`:app:lintDebug` 67 error → **0**(media3 `UnstableApi` opt-in 收口 + `LoginActivity` 迁 `OnBackPressedDispatcher`), 同样阻塞。
原状留档: 开工前 CI 只有 `cargo test` / `dart analyze` / `write-guard` / `flutter test`; `cargo fmt` 368 处差异、
`dart format` 会重排 143 文件(+5846 −4405, 已实测并回退)—— **仍然不要顺手跑全仓 format**。明细见 `PROGRESS.md` 2026-11-18 条。

验收: CI 三个新 step 全绿;`cargo test` / `flutter test` 数字不变。
**并行性: 独占** —— 格式提交会和任何在飞车道撞车, 必须先落地再开别的。

### 12.1 `netease.rs` 按能力域拆模块 ✅ **已完成(2026-11-13)**

结果: 8110 行 → `netease/{mod,provider,parse,song,search,community,vip,playlist,radio,account,comment,artist,album,lyric}.rs`
(最大 1038 行);`provider.rs` 保留唯一 `impl Provider`(116 个方法一行转发,零逻辑);111 个 `#[test]` 拆 9 文件。
函数名单前后各 371 个完全一致、`cargo test` 271 不变、`api-coverage` 123/123。

原状(留档): 8110 行 / 126 个顶层 fn,全部 provider 方法与 parse 混在一个文件(改任意接口都必冲突)。

目标: 拆成 `netease/{mod,parse,song,lyric,playlist,comment,community,account,radio,vip}.rs` ——
**先拆纯 parse 函数**(无状态、已有单测覆盖), 再拆 `impl Provider for NeteaseProvider` 的方法块。

验收: `cargo test` 全绿、public API 与 FFI 零变化(`api-coverage.sh` 仍 123/123)、单文件 ≤1200 行。
**并行性: 与 12.2 互斥**(同文件);与 12.3/12.4/12.5 可并行。

### 12.1b 后端审计剩余两条的**裁决(2026-11-17 复核)**

> 来源 `docs/archive/plans-2026-11/arch-audit-backend-2026-11-15.md` §7 建议 3 / 4。原计划第 3 项(锁中毒统一 + `fsutil` 收敛)
> 只差落地, 第 5 项(`api.rs` 按域拆)是唯一还开着的 M 级项。

**① 锁中毒 + `fsutil` 收敛 —— 生产侧已清零, 本批补了门**

| 检查 | 结果(2026-11-17 实测) |
|---|---|
| `rg '\.lock\(\)\.unwrap\(\)' core/crates` | **5 处, 全在 `ncm-playback` 的 `#[cfg(test)]` 模块里**(1316/1333/1351/1413/1532) |
| 生产代码里的同类写法 | **0**(`ncm-ffi` 用 `lock().map_err(..)`, `ncm-service` 用 `unwrap_or_else(|e| e.into_inner())`) |
| `fsutil::write_atomic` / `write_atomic_private` | 已是唯一实现, 7 个调用点(identity/credential×2/loudness/ttml/history) |
| 门 | 新增 `tools/ci-gates.sh lock-poison`(`bash tools/check-lock-poison.sh`, 已进 `verify`): 只放行 `#[cfg(test)]` 模块内, 负向探针实测会红 |

**② `api.rs` 按域拆 —— 结论: 现在不拆, 触发条件写明**

现状(2026-11-18 本机复核): `api.rs` **3 325 行** / `pub fn` **161** 个(其中 77 处走 `ffi_forward!` 转发, 即 **FFI 导出 161**) /
65 个 `#[frb(mirror)]` / 文件内已有 **20 个 `// ----` 分节**(即"逻辑上已按域分节", 只是没分文件)。Dart 侧 **173 个文件** 引用 `rust/api.dart`。
(2026-11-22 实测: T2 拆分后 `core/crates/ncm-ffi/src/api.rs` 已降到 **435 行**, 插件域后续追加; 结论「暂不拆」不变。)

- **收益**: 单文件变短、按域 review 更省; 但 Dart 侧 import 面不变(FRB 生成的 `api.dart` 仍是单一入口),
  也就是说**收益是"编辑体验", 不是行为/性能/架构边界**(边界早已由 crate 结构守住: `ncm-ffi` 的 Cargo.toml 里没有 `ncm-api-rs`)。
- **成本**: 迁移 161 个导出 + 65 个 mirror 会牵动 173 个 Dart 文件的 import 面(审计按 141 估, 现已 173),
  且必须整体重跑 codegen(`flutter_rust_bridge_codegen generate`) + 全量 `flutter test` 才能证明零 diff。
- **风险**: FRB 2.13 解析以 `rust_input` 为根的**模块树**; `api.rs → api/mod.rs + api/domain/*.rs` 形状合法,
  但 mirror 一旦跟着散开, Dart 类路径会碎成 N 份 —— 审计建议"mirror 先全搬 `api/dto.rs`"。
- **裁决(2026-11-17)**: **暂不拆**。触发条件(任一满足再做): ① 出现第二个需要并行改 FFI 的贡献者/车道;
  ② `api.rs` > 4 000 行; ③ 某次 code review 因单文件过大漏看(事故后复盘判定)。
  第一步永远只搬 mirror 到 `api/dto.rs` + 观察一次 codegen 零 diff, 不动业务 fn。
- **明确不做**: `ncm-service` 拆 `ncm-store`(审计 §7 建议 7, L 级 2~3 天, 当前无第二个消费方);
  `ncm-domain/src/lib.rs`(1 750 行 / 91 个 `pub struct`; 2026-11-18 本机 `wc -l` + `rg -c 'pub struct '` 实测)按域拆 —— 必须与 `api.rs` 拆同批, 单做只增加 mirror 路径漂移风险。

### 12.2 `Provider` 拆成能力 trait ✅ **已完成(v0.14.0, 2026-11-16; 本节 2026-11-18 订正)**

结果(现查 `core/crates/ncm-provider/src/trait.rs` 49 行 + `caps/` 13 个能力 trait):`Provider` 只剩
身份/能力声明 4 个核心方法, 超 trait 组合 `ReadProvider + LyricProvider + RecommendProvider +
PlaylistReadProvider + PlaylistWriteProvider + CommentProvider + AccountProvider +
ArtistAlbumProvider + RadioProvider + CommunityProvider + VipProvider + CloudProvider +
MessageProvider`; 能力声明(`Capability`)仍是路由唯一依据, FFI/Dart 零变化。

原状(留档):

现状: `pub trait Provider` **一个 trait 120 个方法**(god trait),任何新实现都要空实现一大片。

目标: 切 `ReadProvider / LyricProvider / PlaylistReadProvider / PlaylistWriteProvider / CommentProvider /
AccountProvider / RadioProvider / CommunityProvider`,再用
`pub trait Provider: ReadProvider + LyricProvider + … {}` 保持现有调用点(超 trait 自动提供全部方法)。

验收: `cargo test` 全绿、FFI 与 Dart 零变化; 新增的 mock provider(测试)可按能力只实现需要的那部分。
**并行性: 与 12.1 互斥**(两者都要大改 `netease.rs` 的 impl 头)。

### 12.3 UI 载入 / 空态 / 错误 / 分页统一 ✅ **已完成(2026-11-13)**

结果: `state_views.dart`(`LoadingView` / `LoadingView.inline` / `EmptyView`);
`CircularProgressIndicator` **48 处 / 26 文件 → 5 处 / 1 文件**,页面级 LoadingView 34 处、inline 14 处、EmptyView 25 处 / 15 文件;
文案一字未改;15 处裸 `ListView.builder` 只加 `// 非分页: <理由>`;新增 5 例测试。

原状(留档):

| 现状 | 数字 |
|---|---|
| 手写 `CircularProgressIndicator` 的文件 | **26 个**(已有 `search_loading.dart` 但只覆盖搜索) |
| 空态文案散落 | 9 个文件各自写「暂无 / 还没有 …」 |
| 用 `PagedListView` 的页面 | 11 处(其余用裸 `ListView.builder`, 分页语义不一致) |

目标: 抽 `LoadingView` / `EmptyView`(文案集中) / `ErrorView`(扩 `error_views.dart`),分页统一走 `PagedListView`
(不用的地方必须写明理由, 例如固定 10 条的榜单)。

验收: `rg -c CircularProgressIndicator ui/lib/src` ≤ 3(只剩共享组件); 全量测试绿; 300dp + 1.25 字号回归不退化。
**并行性: 纯 Dart 车道**, 可与 12.1 并行;但与 12.4 改同一批页面时要错开。

### 12.4 `main.dart` 拆壳 ✅ **已完成(2026-11-16, S0–S8)**

结果: `ui/lib/main.dart` **3877 → 48 行**(只剩 export 门面), 主体在
`src/home/home_page.dart`(1550)+ `home_wiring.dart`(127)+ 6 个 controller; 全量测试与 golden 绿。
原「S8 未提交: `~/ncm-wt/main-split` … main.dart 1555 行」**已作废(2026-11-16)**: 分支 `lane/main-split`
已合入 main, 且 2026-11-16 收尾批清掉了全部 lane worktree(只留 `~/ncm-wt/ldata`)。
目标 ≤1200 行, 其余进 `ui/lib/src/home/`(实际落点已从早期写的 `ui/lib/src/app/` 改为 `home/`)。

验收: 全量测试绿;release 包冷启动时间不变(用 `tools/devui` 的 `--run` 取数)。
**并行性: 与 12.3 冲突**(同批页面), 二选一先做。

### 12.5 去掉最后一处源码 grep 断言 ✅ **已完成(2026-11-13)**

结果: 改成「正则锚点 + 窗口 + 断言前剥行注释」,并做负向验证(titleLarge→titleMedium 立刻失败)。原状(留档):

`ui/test/marquee_long_title_test.dart` 仍 `readAsStringSync('lib/main.dart')` 做 substring 断言 ——
上一次 CI 挂(RangeError)就是它写死缩进。改成 geometry / widget 树断言(项目里已有大量同类写法可照抄)。

验收: `rg 'readAsStringSync' ui/test` 只剩读 `settings.json` / `pubspec.yaml` 的用例; 该测试文件仍能拦住回退。

### 12.6 `AppSettings` 形状(M · 可选, 加设置项前做) —— ✅ **两步均完成(2026-11-19)**

现况: `ui/lib/src/app_settings.dart` **732 → 584 行**(当时口径; 2026-11-18 队列批加了 `queueSwipeHintDismissed` 后现 **594** 行, `wc -l` 实测), 编解码已按域拆到同库 part
`ui/lib/src/app_settings_codec.dart`(七个 `_apply*` 同构于唯一一份 `toJson()`: 外观 / 播放 / 搜索
/ 平台窗口 / 更新 / 诊断 / 交互记录); `load()` 里 60 行 if 链 → `applyStoredJson(raw)`。
门: `ui/test/app_settings_codec_roundtrip_test.dart`(4 例) —— 落盘 key 面 = 期望表 + 全字段
写→读往返 + 二次落盘字节稳定 + 缺字段向后兼容 + `schemaVersion<2` 迁移。加设置项现在是
「字段 + 某域 `_apply` + `toJson` + 期望键表」四处且**漏一处测试就红**。

**第二步已完成(2026-11-19, 车道 `lane/settings-snapshot`, 合并 `ade2b97`)**: `@immutable AppSettingsSnapshot`(32 字段; 可空字段用 `_notPassed` 哨兵区分「没传/传 null」) + 单例持 `_snapshot`、保留全部同名 getter/setter(全仓读点零改动); 写入口统一 `_update(copyWith)` → `diffTo` 算七域变更集 → `_dispatch` 只通知订阅了受影响域的 `addScopedListener` 回调(全体 `addListener` 契约不变, 空写不通知); `update()`/`load()` 用批量窗口一次一条通知; 落盘仍整份 `toJson()`(键面/往返/字节稳定门未改)。实证迁移 4 处高频消费点(根 `MaterialApp` 只订外观域 ⇒ 根治音量拖动重建整棵树 · 播放与音质页 + `HomeWiring` 订播放域 · 诊断页订诊断域)。门: Dart **1293→1299**(`app_settings_scoped_notify_test.dart` 6 例: 单域只通知该域 / 20 次音量写播放 20 外观 0 / 空写 0 / 旧快照不变 / ScopedBuilder 重建次数), Rust 325, golden 20 未重出。

**仍开着(小尾)**: `settings_view.dart` 总设置页与 `SettingsScope` 跨多域, 未迁到单域(迁反而是错的) ⇒ 留作「按域拆界面/搜索/缓存/平台/更新分块订阅」的后续切片。

~~**未做(仍开着)**~~ ✅ **已由 12.6 第二步收口(2026-11-19, `ade2b97`)**: 不可变 `AppSettingsSnapshot` +`diffTo` 定向通知已落地; 上方「仍开着(小尾)」只剩「跨域分块订阅」这一尾。原口径留档: 字段以前是可变单例、`notifyListeners()` 靠调用方手工发(高频音量拖动会带动全页重建)。
**触发条件(任一)**: ① 下次真加 ≥3 个设置项; ② 再出现「某控件拖动导致全页重建/掉帧」的反馈;
③ 某次通知漏发 / 多发造成状态与落盘不一致的 bug。
**并行性: 与 12.3 冲突**(设置页)。

### 12.7 FFI 逐接口样板(低优先 · 暂不做)

`api.rs` **380** 行(2026-11-20 T2 按域拆到 `api/*.rs` **15 个域文件 + 1 个测试文件**后, 见 §12.1b; 拆前 3 334 行)里大部分是 `ffi_forward!` 样板(加一个接口 = FFI 一处 + Dart 一处 + 测试一处)。
接口数不翻倍就不动;若真要动, 方向是「按能力域批量生成 + 一份导出清单」, 不是继续手抄。

### 12.8 派发建议

| 波次 | 车道 | 说明 |
|---|---|---|
| 第 0 波(独占) | 12.0 格式 + 门禁 | 一个人一条车道, 落地后再开别的 |
| ~~第 1 波~~ ✅ **已完成 2026-11-13** | 12.1 Rust 拆分 ∥ 12.3 UI 统一 | 两个 worktree 并行,编排者独立重跑门禁后合并 |
| ~~第 2 波~~ ✅ **已完成** | 12.2 能力 trait ∥ ~~12.4 main 拆分~~ ✅ | 12.1/12.2/12.3/12.4 均已落地(12.2 见本节订正; 12.4 **S0–S8 全完成, main.dart 48 行**); §12 只剩 **12.6 跨域分块订阅(小尾)** 与 12.7(低优先, 暂不做); 12.6 第二步不可变快照已落 `ade2b97` |
| 零散 | 12.5 / 12.6 | 随时可搭车, 都是一天内 |

每波收口由编排者**独立重跑**(数字现算, 勿抄): `cargo test` · `cargo clippy` 0 · `dart analyze` 0 · `flutter test` · `api-coverage` · `write-guard` OK; 权威值见 `PROGRESS.md` 头部「当前门禁」表。

## 13. 平台层审计剩余项(2026-11-16 登记 · 只登记不排期)

> 来源: `docs/archive/plans-2026-11/arch-audit-platform-2026-11-16.md`(22 条: P1×6 / P2×11 / P3×5)。
> **已落 21 条**: P-01..P-22 除下表 P-10 的**真机听感**以外全部落地; P-11 ③「通知点击」**已由用户 2026-11-21 验证通过**(§11.A0 H5), 仅留 BAL 拦戴 1 例 assume-skip;
> **P-11 的桌面自动化部分 2026-11-18 已补齐**(交互级 X11 断言进入 `tools/smoke-desktop-headless`)。
> **P-18 后半 已完成(2026-11-17)**: application-id / AppStream id / 用户数据目录统一到
> `io.github.xiaquwan1001.MiniNCM` + 严格单实例 + 数据目录一次性迁移(幂等, 旧目录留 `.migrated`)。
> 明细见 `PROGRESS.md` 2026-11-17(三); 迁移四态判据/降级步骤见 `.pi/memory/notes-build.md` 与 `core/crates/ncm-service/src/fsutil.rs` 模块注释。
> 2026-11-17 复核时又订正了两条早已完成的：
> - **P-12** 已随 P-01/P-02 批落地(`b6281b8`, `PlaybackService.kt:92` `setSessionActivity(openAppPendingIntent())`), 不再排。
> - **P-22** cleartext 白名单 `6a3ea6f` 已合入 main(2026-11-16, `res/xml/network_security_config.xml` + manifest
>   改 `android:networkSecurityConfig`, 不再有全局 `usesCleartextTraffic`) ⇒ 原「在飞/未提交」记载**作废(2026-11-16)**。
> - **P-05 长尾**(EQ 三端共享 fixture)也已落地 `7274fcf`(2026-11-16): 同一份
>   `ui/test/fixtures/eq_profile_cases.json` 被 Rust(`ncm-domain/src/eq_profile.rs:435` `include_str!`)、
>   Dart(`ui/test/eq_profile_fixture_test.dart`)、Kotlin(`EqProfileParserFixtureTest.kt`, 已进 `android-unit` 门)
>   三边读取 ⇒ 原「待办」记载**作废(2026-11-16)**。
> 下表只写「为什么没做 / 触发条件 / 预计工作量」; 方案原文在审计文件里, 不在此复制。

> **P-11 第一步已落(2026-11-17)**: 仓库首个 instrumented 设施 ——
> `NotificationSlotsTest.kt`(3 例: 渠道 importance / action 槽位 + `compactActions` / 喜欢·模式回推) + `tools/devui/notif-slots`
> (解析 `dumpsys notification` 的 `NotificationRecord`) + `tools/devui/androidtest`(只允许 `emulator-*` 的设备守卫)。明细见 `PROGRESS.md` 2026-11-17(五)。

| 项 | 为什么没做 | 触发条件(什么时候做) | 预计工作量 |
|---|---|---|---|
| **P-11 完整版** · 桌面自动化(**Android instrumented** 第一步 2026-11-17 已落, 设备级门已接 ci-gates · **桌面交互级断言 2026-11-18 已落**) | 审计只给方向(纯函数抽测 / Kotlin JVM 单测 / adb 断言), 要新建设备无关测试设施; 现状 `ui/android/app/src/` 只有 `main`/`debug`/`profile` + 刚建的 `test/`(只有 EQ 夹具一个类), **无 `androidTest/`**; `tools/devui` 只有截图/点击脚本, 没有通知槽位断言。审计里的 6 条 P1 已全部修完并真机验过 ⇒ 紧急度下降 | ① 下一次动 `PlaybackService` 的通知/按钮槽位; ② 或再出现「只有真机能发现」的回归(参照 P-01/P-02 那一类) | ~~M~~ ⇒ **只剩 ③**: ① ~~接进 `ci-gates.sh`~~ ✅(2026-11-17: `android-instrumented` 子命令, 无模拟器 SKIP, `NCM_INSTRUMENTED=1` 才进 verify, a34 实跑 3/3); ② 桌面(Linux)自动化 ✅(2026-11-17 起步 + **2026-11-18 交互级**: `tools/smoke-desktop-headless` 第 ⑧ 段真的注入 X11 输入 —— windowfocus 回读 · XTEST space/Tab/space/Escape · 播放条 4 次点击 · 缩窗 640x480/320x240/还原, 每步断言存活 + 几何/标题/Map State 不变 + 主窗口仍 1 个 + 日志无崩溃痕迹; 实测 PASS 26 项 / 61s); ③ 通知**点击**行为仍靠真机冒烟。**已知边界**: xvfb 无 WM 时看不到 Dart 层状态(语义树空/标题是编译期常量) ⇒ 「空格真的切了播放」需 app 侧埋点(debug 日志 / `--e2e` 通道)才能断言, 属后续立项 |
| ~~**P-10 方案 B** · pending_seek~~ ✅ **已全部落地(2026-11-17 引擎 + 2026-11-18 UI 面)** | 已做: 渐进期 seek 登记成待跳(`SeekOutcome::Queued` + `PlayerState::pending_seek_ms`)、下载完成后**换源重建**可 seek 解码器并跳到待跳位置(25ms 淡入消爆音, 播放/暂停态·音量·EQ·时长沿用)、同一首歌下载完成后不再需要重播一次才能 seek。设计见 `core/crates/ncm-playback/P10-NOTES.md`, 批次记录见 `PROGRESS.md` 2026-11-17 条。**UI 面 2026-11-18**(`fe604e2`): 进度条在渐进期照常可拖(`canSeek` 只看量程)、拇指停在待跳点、信息行前缀「已排队→mm:ss」、真被拒才从 `seek_error` 回传并 toast; `flutter test` 1128→1130 | 遗留(需真人/真机): 真机听感微调(`SWAP_FADE` 常量是否有可闻接缝) | 剩余 ≈ S(真机听感冒烟, **需用户**) |

## 14. UI 浮层 / 返回栈 / 生命周期(2026-11-18 审计登记 · 只登记不排期)

> 来源 `docs/archive/plans-2026-11/arch-audit-ui-overlay-2026-11-18.md`(13 条: P1×1 / P2×5 / P3×7)。**本表只列值得排期的 5 条**,
> P3 的 7 条(未处理 `didReplace` / 注释里的「桌面 Esc」实为 0 处 / 不可达 `SystemNavigator.pop()` /
> 每次构建都造新导航 / 缺页面级前后台钩子 / `identical(current)` 快照比较 / rail 在飞耦合点)按需查原文。
> 口径(2026-11-18 本机实测): sheet **23 处/18 文件** · dialog **20 处/16 文件** · 统一入口 `showAppSheet` **0** ·
> `PopScope` **3 处** · `WillPopScope`/`BackButtonListener`/`NavigatorPopHandler`/`RouteAware`/`didPopNext` **全 0** ·
> `WidgetsBindingObserver` **3 处/2 文件** · `TickerProviderStateMixin` **6 处/4 文件** · `AppLifecycleListener` 与
> `didChangeAppLifecycleState` **全 0** · `navigator.push` **28** / `Navigator.pop` **40** / `maybePop` **1**。

| 编号 | 问题 | 触发条件(什么时候值得做) | 预计工作量 |
|---|---|---|---|
| ~~**U-01**(P1)~~ ✅ **已落(v0.22.1)** | `NcmRouteObserver` 升级为 `PopupRoute` 登记表 + 统一 `dismissAllPopups()`, `_onTabSelected` 只调一处; 实测 `ui/lib/src` 44 处弹层全走登记表(5 类漏项覆盖), 5 例新测试 | 已做 | — |
| ~~**U-02**(P2)~~ ✅ **已落(v0.22.1)** | `QueueSheetController` 持有自己的 route, `close()` 用 `dismissPopupRoute`(`isCurrent ? pop : removeRoute`)不再 `maybePop()`; 登录弹层收敛同一实现。回归测试实证「换回旧写法就红」 | 已做 | — |
| ~~**U-04**(P2)~~ ✅ **已落(v0.22.1); 听感 2026-11-19 用户确认通过(无双音源并发)** | Dart 起播前暂停歌曲 + `MvPlayerActivity` 申请/放弃音频焦点 + 歌曲 ExoPlayer 开 `handleAudioFocus`(media3 1.9.4 默认 false, 已 `javap` 证实)。**需用户真机验 3 步**(见 PROGRESS 2026-11-18(十)) | 真机听感受限于用户 | — |
| ~~**U-03**(P2)~~ ✅ **已全收口(v0.25.0 入口 + 2026-11-19 `1a40332` 第二批 7 处)** | 新 `showAppSheet`/`showAppDialog` 统一入口; 最后 7 处(podcast 详情 / 我的 / home 5)已迁, `tools/check-sheet-entry.sh` 的 `PENDING_EXPECT` 名单已删(**已无待迁概念**, 裸调用即门, `--self-test` 能抓到直连回归); 现 `ui/lib/src` 仅 `app_sheet.dart` 自身一处 `showDialog` | 无 | 已完成(2026-11-21 复核: 门 + tokens/row-padding/global-slots 三道 checker + `dart analyze` + 10 个触及用例文件 78 例全绿) |
| ~~U-05/U-06(P2)~~ ✅ **已落(v0.25.0)** | `runPostFrameIfAlive` 守卫帧后写槽; `HomeWiring` 改实例栈 `_alive`(主人 detach 交还仍活着的上一个)。红→绿已实证(还原补丁后 `A→B→B detach` 等用例失败) | 已做 | — |
| ~~**U-08**(P2, 2026-11-19 登记)~~ ✅ **已落(2026-11-19 晚, 未发版)** | 「setState() called during build」: `ContentWidthLimit`(LayoutBuilder)把 HomePage 首次建树压在 layout 阶段, 而 `HomeWiring._installSlots` 在 initState 里同步写 `actionsHost` ⇒ `MaterialApp.builder` 的 `ValueListenableBuilder` 构建期被标脏(生产同形, 宽/窄两档都有)。修法: 两个 ValueNotifier 槽位(动作宿主 / 播放条回调)**一律帧后投递**(仍带 `_attached`/`_latest` 守卫), `_clearSlots` 对称帧后再清。回归 `test/app_shell_first_frame_test.dart`(带真壳 `MiniNcmApp` 宽/窄两档 + 槽位帧后到位断言), 把写入挪回同步即红 | 已做 | — |
| ~~U-07(P3)~~ ✅ **已落(v0.25.0)** | `NcmRouteObserver.didReplace` 补全(同时维护 pageDepth 与 popup 表), `pushReplacement` 两条用例红→绿 | 已做 | — |

## 15. 横屏双列布局(2026-11-18 评估产出 · 2026-11-22 核实: S0–S4 全部已落, 无待办)

> 来源 `docs/archive/plans-2026-11/wide-two-column-eval-2026-11-18.md`(253 行)。**推荐方案 A「页内双列」**, 只登记切片与验收:

| 序 | 切片 | 内容 | 成本 | 验收 |
|---|---|---|---|---|
| ~~S0~~ ✅ **已落(v0.24.0)** | 判据纯函数 `twoColumnFor(Size)`: 宽 ≥900 **且** 高 ≥560(横屏手机 780x360 排除); `layoutTierFor` 未动 | S | 9 例单测 ✔ |
| ~~S1~~ ✅ **已落(v0.24.0)** | 歌单详情双列左 300 / 间 12 / 右 528(填满 840); 两列各自滚动; 判据用 `MediaQuery.sizeOf`(窗口宽)以免被 840 限宽判死 | M | 6 条 `getRect` + 1 张 1280x720 golden ✔ |
| ~~S2~~ ✅ **已落(v0.25.0)** | 播客详情双列同构(左 300/间 12/右 528, 两列各自滚动; 窄/中档零几何变化) | S | 6 条 `getRect` + 1 张 1280x720 golden ✔ |
| ~~S3~~ ❌ **判不做(v0.25.0, 已量)** | 「我的」双列左 885 vs 右 1969 = **差 55.1% > 40% 阈值** ⇒ `mine_view.dart` 未改 | — | 测量数字见 `docs/archive/plans-2026-11/q1-two-column-s2s3-2026-11-18.md` |
| ~~S4~~ ✅ **已落(v0.27.0)** | 方案 B 最小切片: 新文件 `ui/lib/src/detail_pane.dart` —— `detailPaneSlot`(ValueNotifier, **不是路由**)+ 统一入口 `openDetail(context, key:, pane:, route:)`(三条否决: 宿主不在场 / 调用者不在根路由 / `twoColumnFor` 不成立 ⇒ 一律走原 push)+ `closeDetailPane()`; 右栏几何 840 内 **左 408 / 间 12 / 右 420**(`kDetailPaneWidth`); `_PlaylistDetailPage.embedded`(去 AppBar/返回箭头, 顶部一行收藏·管理·分享, 内嵌强制单列); `HomeBackAction.closeDetailPane` 插在 `resetTab` 之前(**两条语义**: 宽档只清右栏不 pop / 窄档 pop), HomePage 用 `ValueListenableBuilder` 监听槽位重算返回优先级; 选中态用**外框**(2dp primary 描边, 不塞进 857 行 `SongRow` 契约)。**主链路取「搜索结果 → 歌单详情」**: 歌单广场本身是 push 出来的全屏页, 在那里填右栏等于往看不见的层塞内容 ⇒ `openDetail` 第 2 条判据直接 push。右栏里弹 sheet 仍被根 observer 登记(`tab_switch_popups_test` 补 1 例, `pageDepth` 不变)。Dart **1299→1320**(+21), golden **20→21**(`master_detail_1280x720`, 既有 20 张未重出) | L | 证据: `detail_pane_test`(250 行)+ `master_detail_flow_test`(333 行)+ `playlist_detail_embedded_test`(206 行)+ golden 1 张 ✔ |

**明确不做**: 28 处 `push` 全改 · 宽档 push 时保留 rail(正交, 可单做) · 顶栏通栏 · 嵌套 Navigator · 按屏宽偷偷翻倍网格列数 · 840→1120 内容宽(需 `contentWidthRequest` 协商槽, 会重写现有坐标断言)。

> 与 §12.6 不可变快照、§11.A 的真人项**互不重叠**; 与 `lane/ui-adaptive`(断点/限宽/Rail)只在
> 「宽档下 `ContentWidthLimit` 会把浮层也限到 840」这一处交汇, 处置见 `PROGRESS.md` 2026-11-18(六)的复核补丁。

> 明确不做(审计 §3.3 已判, 不再重提): Kotlin 改从 Rust 拿 EQ 系数(跨 FFI 传数组 + 采样率协商) ·
> 给 Gradle 引 ktlint/detekt 插件 · 把 `APPLICATION_ID` 当**顺手改**(P-18 后半已按「连数据目录迁移/单实例/打包一起做」的口径落地, 见 §13 顶部注记 —— 单独改 id 仍然是禁止项)。
