> **设备口径（2026-12-09 起）**：安卓模拟器已全部退役（AVD/system-images/emulator 包已删，`~/bin/avd` 只打退役提示 exit 3）。本文中 `emulator-5554/5556`、`a34/a35/median-ui/pihub-a35` 均为**历史记录**，不可再复现；现行唯一测试设备 = 真机 P40 Pro `MDX5T20730009849`（Android 12 / SDK 31），跨项目先用 `dev-lease`。高版本安卓用例登记在 `android-test-ledger`。

> **2026-12-13 用户反馈五条（已发 v0.50.1，tag `53d71c3`）**：
> ① **分享图不跟主题色 + 二维码留白大 + 歌词只显示几行 + 没有纯文字开关** —— `song_share.dart` 的强调色原本硬编码
> `0xFFEC4141`（`feed_share.dart` 同款）⇒ 改为 `Theme.colorScheme.primary`（卡片深色底不变）；二维码 `56+白边6` → `60+白边4`
> 且与左侧小字列垂直居中；歌词上限统一常量 `kShareMaxLyricLines = 12`，卡片 `maxLines` 不再写死 6
> （`LyricController.selectedTexts` 也改吃同一常量，旧版两处各截一次）；面板新增「纯文字卡片」开关（卡片 `showCover`）。
> ② **分享面板三按钮两行占高** —— 分享/保存/复制链接收进同一 Row 三等分紧凑尺寸（fontSize 13 / icon 18 / compact）。
> ③ **专辑页头部与播放/收藏按钮常驻占高（相对播客/歌单是回归）** —— 实证 `detail/podcast_detail_page.dart:546-563`
> 与 `detail/playlist_detail_page.dart:999-1010` 本就是 `CustomScrollView(SliverToBoxAdapter(头部) → 动作行 → 列表)`，
> 专辑页却是 `Column + 头部限高 45% + 内部滚动`；改为同一棵 sliver 树（头部/动作行随滚动滚走），
> `PlaylistActionRow` 四键统一紧凑尺寸（360dp 三键同一行）。golden 只重出 5 张（动作行及下方位移）。
> ④ **选中歌词后离开详情页仍显示「已选 N 句」且点画面切不回歌词面** —— `LyricController.collapse()` 不清选中集合，
> 多选态又关掉切面手势（`tappable: !selecting`）；`collapse()` 与「切到封面面」都清选中。
> ⑤ **底部五个导航栏常驻占高** —— 新增 `nav_autohide.dart`：内容区下滑累计 ≥24dp 收起、上滑 ≥24dp 唤回、
> 近顶强制显示、换 tab 复位、播放条不参与；收起终态仍让出 `bottomChromeInset`（三键导航机播放条不被系统按钮压住）；
> 只采信本屏页面 route 的滚动（弹层/sheet 里的滚动不收背后底栏）。
> **门禁**：新增 `.pi/plans/feedback-20261213/gate.sh`（17 项静态判据 + 分 lane 单测 + `dart analyze` + tokens；自带
> self-test 5 条坏样本必红）；reviewer 独立复核 = **27 PASS / 0 FAIL / 反向控制 6/6 红**，两个 P1 已修（
> 按钮 `textStyle` 裸 `TextStyle` 丢主题字族 ⇒ arm64 Linux 标签空白；底栏收起后系统 inset 无人承担）。
> 全量 `flutter test --exclude-tags network` = **2039 passed**；`dart analyze` 0 issue。
> 真机清单 `.pi/plans/feedback-20261213/TEST-CHECKLIST.md`（A 分享图 / B 专辑页 / C 歌词选中 / D 底栏收起）。
>
> **发版经过（两次才绿）**：`v0.50.0`（`1ed908d`，`0.50.0+132`）的 main CI `49092372938` 与 Release `49092373028`
> **双红在同一道 `dart format` 门**（本批 11 个文件没按 tall style 重排；Rust tests / Android JVM / analyze / tokens / 单测全绿）。
> 按纪律 tag 保留不重打 ⇒ 只对这 11 个文件跑 `dart format`（**不是全仓**：`--set-exit-if-changed lib test` 现在 0 changed），
> 并把 reviewer 遗留的第 2 批做完，发 **`v0.50.1`（`53d71c3`，`0.50.1+133`）**：
> 专辑页宽屏（≥900dp）双列（`twoColumnFor` + `kTwoColumnListWidth/Gap`，与歌单/播客同构）、
> 极窄屏/大字号主行动区短文案保一行（`<340dp` 或 `textScaler.scale(13)>16`；padded 命中区 40dp，48dp 记残留）、
> `clearsLyricSelection(face)` 纯函数 + 单测。golden 只重出 `playlist_detail_300x640_s125.png`。
> **结果**：main CI `49104459485` success、Release `49104459514` success，9 项资产
> （APK arm64 33.30MB / linux-x64 18.73MB / linux-arm64 18.07MB / AppImage 17.88MB / windows.zip 21.11MB /
> windows setup 16.37MB / deb amd64 13.76MB / deb arm64 12.59MB / SHA256SUMS）。
> 全量 `flutter test --exclude-tags network` = **2045 passed**（`account_actions_test` 的日推缓存隔离用例在并发全量里偶发红、
> 单独跑 19 条全绿，判为既有跨文件污染，已登记待查）。
> **别再踩**：本批两次「后台完成通知丢」都是因为收工前 `auto_switch off` —— 等异步件期间必须保持 on（另加 auto_timer 兜底）。

> **2026-12-12 用户反馈三条 → 已发 v0.49.5（tag `878ef2b`）**：
> ① **艺人页「共 N 首/搜索」与第一行之间的莫名空白**（回归）—— NestedScrollView 的 pinned SliverAppBar 已吃过一次状态栏高度，
> TabBarView 里**未传 `padding`** 的 ListView（`PagedListView`）又被 `ScrollView.buildSlivers` 自动补了一次
> `MediaQuery.padding.top`，两条叠加。修在 `ui/lib/src/profile_scaffold.dart` 的 body：每个 tab 包
> `MediaQuery.removePadding(removeTop: true)`；回归用例 `artist_page_tabs_test.dart`（注入 top=37 断言间距 < 24）。
> ② **评论区「全部/热门/时间」只有一种呈现** —— 老端点 `weapi /api/v1/resource/comments/R_SO_4_*` 的 `sortType`
> 实测被服务端忽略（weapi/eapi、body/query、int/string 全无效）；vendor 新增 eapi 端点 `comment_new.rs`
> （`/api/v1/resource/comments/{threadId}`，sortType 1 推荐/2 热度/3 时间），service `comments_new` +
> `parse_comments_new`，`comments_with_sort(sort≠0)` 改走它 ⇒ 「时间」是纯时间倒序（不再夹带精彩评论）。
> 排障入口：`ncm comments <kind> <id> [limit] [--sort 2|--hot]`、`ncm raw comment_new type=0 id=… sortType=3`。
> ③ **动态配图缩略图糊** —— `NetImage` 默认把**逻辑尺寸当像素**（380dp 只请求 380px，3.5 倍屏实际要铺 1330px ⇒ 放大 3.5 倍显示）；
> `feed_media.dart` 的动态图网格三处与 16:9 视频封面改 `useQualityTier: true`（按 显示尺寸×DPR×档位 取矩形图）。
> 门禁：`dart analyze` 0 · 相关用例全绿（artist_page_tabs / comment_thread / feed_media）· `cargo clippy` 干净。
>
> **2026-12-12 追加两条（v0.49.6）**：
> ④ **「时间」档翻页补 cursor** —— 新版评论端点文档要求 `sortType=3` 的第 2 页起带上一页末条 `time`
> 作 cursor；新增 FFI `comments_new(kind, resource_id, limit, page, cursor_ms, sort)`（cursor 是 u64，
> 不能用 u32 offset 截断），UI 的「时间」档按 `_latestPage`/末条 timeMs 自增，用例
> `comment_thread_test`「时间页翻页: pageNo 递增 + cursor = 上一页末条 time」。
> ⑤ **歌曲喜欢数/评论区第三项** —— 用户反馈「红心收藏数量接到点赞数上，两处都是 0」。实测
> `GET/POST /api/song/like/get?id=` **忽略 id**，固定回「当前账号红心歌曲 id 列表」`{ids, checkPoint}`
> （无 liked/likedCount，匿名 301），单曲红心总数公开接口里没有 ⇒ 删掉 vendor 的 `song_like_get`
> 模块、`song_like_state` 明确报 unsupported、歌曲菜单不再显示这一项（不再拿恒 0 的假数字占位）；
> 评论区第三项保持 `comment_info_list.likedCount`（抱一抱/线程点赞数），不冒充红心数。
> 协议事实落 `.pi/memory/notes-api.md`。
>
> **发版经过**：v0.49.4（`5a384e7`）的 Release **断在 Windows 腿**——GitHub 2026-12-12 起把 `windows-latest`
> 换成 `windows-2025-vs2026` 镜像，里面**没有 `unzip`** ⇒ `subosito/flutter-action@v2` 拉完 1.7GB zip 后
> `setup.sh: line 54: unzip: command not found`（exit 127），其余腿全绿、Publish 被 skip。**这不是网络**。
> 按纪律不重打 tag：`c469f2b fix(ci)` 把两条 Windows 腿改成「自己下官方 zip + `tar.exe` 解 + `GITHUB_PATH`」，
> 再 patch 到 **v0.49.5**（0.49.5+130）。**v0.49.4 的 tag 留在远端但没有 Release**（与 v0.49.0 同一种状态）。
>
> **v0.49.5 验收（CI 为准）**：main CI `48931013620` success · tag Release `48931013714` success
> （tests gate 9m25s → Windows 14m51s · Android+Linux 12m12s · Linux arm64 4m15s → publish 19s）。
> Dart **1991 passed + 10 skipped** · Rust workspace **666 passed**（`ncm-service` 453）· Windows 腿首绿。
> 资产 9 项：`MiniNCM-0.49.5-android-arm64.apk` 34.90 MB · `-linux-x64.tar.gz` 19.62 MB · `-linux-arm64.tar.gz` 18.94 MB ·
> `-linux-x86_64.AppImage` 18.73 MB · `-windows-x64.zip` 22.12 MB · `-windows-x64-setup.exe` 17.16 MB ·
> `minincm_0.49.5_amd64.deb` 14.42 MB · `minincm_0.49.5_arm64.deb` 13.19 MB · `SHA256SUMS.txt` 782 B。
>
> **v0.49.6 验收（CI 为准，2026-12-12 已发）**：main CI `48940101544` success 11m28s · tag Release `48940101309`
> success 23m42s（tests gate → Linux arm64 4m15s · Windows 14m51s · Android+Linux 12m12s → publish 19s；
> 六条 CI 腿全 success、Release 五 job 全 success，Windows 腿连续第二版绿）。
> Dart **1992 passed + 10 skipped**（+1 = 「时间页翻页: pageNo 递增 + cursor = 上一页末条 time」）·
> Rust workspace **665 passed**（`ncm-service` 452，−1 = 删掉 `parse_song_like_state` 的单测）。
> 资产 9 项（34.92 MB APK）：`MiniNCM-0.49.6-android-arm64.apk` 34.92 MB · `-linux-x64.tar.gz` 19.63 MB ·
> `-linux-arm64.tar.gz` 18.94 MB · `-linux-x86_64.AppImage` 18.74 MB · `-windows-x64.zip` 22.13 MB ·
> `-windows-x64-setup.exe` 17.16 MB · `minincm_0.49.6_amd64.deb` 14.42 MB · `minincm_0.49.6_arm64.deb` 13.19 MB ·
> `SHA256SUMS.txt` 782 B。**待真机复测**：时间档「加载更多」需登录态（匿名下服务端忽略 sortType/pageNo）。

> 最近更新: **2026-12-11**。**v0.49.1(patch: v0.49.0 发版失败后的修复版)** —— 功能主体四件事:
> ① **歌单/播客/队列正序倒序**(队列是**真实重排** `setAll(reversed,startAt)`,不是视图翻转);
> ② **长列表分页懒加载** + 队列续页 + 乐观移出收藏(顺带修 **>1000 首截断** —— `offset` 是展示序、`total=trackIds.length`);
> ③ **UI 渐进呈现**(详情页主行动区 `[播放全部][随机][收藏]` + AppBar ≤2 个动作、歌曲菜单 4 组、我的资产 2×2、设置两卡、排行榜折叠);
> ④ **后端分域**(`content/social/identity/media/cache/plugin/store/fs` + 旧路径兼容层、`route_target` 45 处显式化、
> `Core::builtin_account()`、`netease/` 降 `pub(crate)` + `deny(unreachable_pub)`、缓存三表合一、`level_hints` 键加 data_dir)。
> 两个真机反馈修复: **1「我喜欢的音乐」退出重进仍等几秒**(分页路径绕过 uid 键曲目缓存 ⇒ provider 加 `song_page_details` 钩子,
> `NeteaseProvider` 覆盖为 `liked_chunk(uid, ids)`,`813befa`)、**6 专辑页缺主行动区**(`6820b13`)。
> 计划与审计: `.pi/plans/order-lazy-ia-20261209/`(`PLAN.md` §2.1 口径 / §8 遗留 F1–F15 + 四份车道审计 + `TEST-CHECKLIST.md`)。
>
> **发版经过(踩坑)**: `v0.49.0`(tag → `ef7071e`)**CI 与 Release 双红** —— ① `cargo fmt --check` 挂了
> (`liked_cache` 新测试行宽超 rustfmt ⇒ 修 `d236de7`); ② `i18n_coverage_test` 红(v0.49.0 公告新文案缺 6 条英文 ⇒ 修 `ef7071e`)。
> 按发版纪律**不重打 v0.49.0**,改为 `tools/bump-version.sh patch` → `f79d048 chore(release): v0.49.1` → 双推
> `git-dual-push HEAD v0.49.1`。**`v0.49.0` tag 仍在远端但没有 Release**(它的 Release run 在 tests gate 就红,从未产资产),
> `releases/latest` 直接是 **v0.49.1**。**教训**: 发版前本地至少跑 `cargo fmt --check` + i18n_coverage 两条 —— 这两条是
> `ci-gates.sh verify` 里最容易被「只跑 dart analyze」漏掉的。
>
> **验收结果(CI 为准,本机不编 Android)**: main **CI `48322592323` success 14m17s**(`b18becd`)
> (Flutter 5m02s / Rust 1m25s / Android JVM 3m47s / Debug APK 8m48s / Linux x64 2m55s · arm64 2m47s);
> tag **Release `48322003947` success 22m05s**(tests gate 9m47s → Windows 11m36s · Android+Linux 11m38s · Linux arm64 4m26s → publish 29s)。
> 门禁数字(从 run 日志抄): Dart **1951 passed + 10 skipped** · golden **21 张金图零重出**(`golden_pages_test` 32 组,
> 含 10 组英文不溢出) · Rust workspace **660 passed**(17 个 bin,`ncm-service` 449) · `dart analyze` **0 issue** ·
> `cargo fmt --check` + `clippy -D warnings` **干净** · Kotlin `:app:testDebugUnitTest` + `lintDebug` **PASS** ·
> 七道 checker(design token / 浮层入口 / 文档 / 锁中毒 / 行留白 / 全局槽位 / 图标复现)+ write-guard **全 OK**。
> **产物层版本 `versionCode=2126`**(pubspec `0.49.1+126`,发布门 `aapt2` 已断言 ≥2000)。
> **资产 9 项**(8 产物 + `SHA256SUMS.txt`):`MiniNCM-0.49.1-android-arm64.apk` 34.85 MB ·
> `MiniNCM-0.49.1-linux-x64.tar.gz` 19.59 MB · `MiniNCM-0.49.1-linux-arm64.tar.gz` 18.91 MB ·
> `MiniNCM-0.49.1-linux-x86_64.AppImage` 18.70 MB · `MiniNCM-0.49.1-windows-x64.zip` 22.08 MB ·
> `MiniNCM-0.49.1-windows-x64-setup.exe` 17.13 MB · `minincm_0.49.1_amd64.deb` 14.40 MB ·
> `minincm_0.49.1_arm64.deb` 13.17 MB · `SHA256SUMS.txt` 782 B。
> **真机验收(P40 Pro `MDX5T20730009849`)**: 用户复测 2/3/4/5 通过,1 与 6 的修复随后合入 ⇒ v0.49.1 需**再复测 1 与 6**
> (清单 `.pi/plans/order-lazy-ia-20261209/TEST-CHECKLIST.md`)。
>
> **2026-12-10 已发 v0.49.2（3 条用户反馈，tag → `761345d`）** ——
> 关注页三个症状，两个根因同源于 `c75a698`(v0.28.0)：
> ① **艺人动态翻不出历史**：UI 用「返回条数 ≥ 30」猜满页，而 `/api/event/get/{uid}` 会把自己过滤掉的条目
> 也算进 limit 窗口 ⇒ 页内常为 `limit−1`（实测 limit=30→29、limit=100→98）而 `more` 仍 true ⇒ 判据假阴性、
> footer 永不渲染。新增 FFI `user_events_page`（复用 `parse_feed_page`）只认服务端 `more`+`lastTime`；
> 探针 `tools/probe-feed-paging.sh`（`NCM_NET=1`）把「条数≠limit、more 才权威」变成可观测量。
> ② **选艺人后整块空**：「已关注」区块把 artistId 当 userId（两套 id），改为懒查 `artistDetail.userId`，
> 无绑定账号就提示并进艺人页。
> ③ **全部艺人面板不能搜**：加内存过滤搜索框 + `isScrollControlled` 面板缺的键盘避让，高度按过滤后行数算。
> 另含**搜索联想点单曲立刻起播**（`playSuggestSong` 四态 + 单曲队列，刻意不走 `PlaybackBridge`，否
> 则会切进「正在播放」列表态）。
> **门禁**：本计划门 `.pi/plans/feed-search-fix-20261210/gate.sh all` PASS（10 条静态判据自证 + 负控）；
> 本机 `flutter test --exclude-tags network` **1984 全绿**（golden 零重出）· Rust workspace 全绿 ·
> `dart analyze` 0 issue · `cargo fmt/clippy` 干净 · 六道 checker OK。
> **CI `48548073938` success 8m27s**（`ca4a2b9`；Flutter 4m57s / Rust 1m14s / Android JVM 3m34s /
> Debug APK 8m43s / Linux x64 3m27s · arm64 3m09s）。
> **复核**：reviewer 五项反向控制查出门禁 3 条 P1 不诚实（dart-format 红 / 翻页判据无用例守 / 服务层 more 零覆盖），
> 已返工：A5 用例（第二页 5 条 + more=true 仍要翻）、`user_events_page_from_body` 纯函数 + 单测、5 文件格式化。
> **发版结果**：main CI `48548073938` success 13m47s（`ca4a2b9`）；`chore(release): v0.49.2`（`761345d`，pubspec `0.49.2+127`）
> 双推后 **tag Release `48551628789` success 22m40s**（tests gate → Android+Linux / Linux arm64 / Windows x64 → publish），
> **9 项资产**：android-arm64.apk 34.89 MB · linux-arm64.tar.gz 18.93 MB · linux-x64.tar.gz 19.62 MB ·
> linux-x86_64.AppImage 18.72 MB · windows-x64.zip 22.11 MB · windows-x64-setup.exe 17.15 MB ·
> minincm_0.49.2_amd64.deb 14.41 MB · minincm_0.49.2_arm64.deb 13.19 MB · SHA256SUMS.txt；
> 产物层 **`versionCode=2127`**（release 的 aapt2 校验步骤实测打印）。
> **这次踩的是基础设施**：tag 的 main CI 首跑两个 Android job 红在
> `Could not GET .../kotlin-stdlib:2.4.20.pom → 429 Too Many Requests`（Maven Central 对共享 runner IP 限流，
> 第 5 次同族；日志里 `ci-gradle-mirror: 已安装` 但零命中镜像 URL）。判据：**同一 commit 的 Release tests gate 同一条腿绿**
> ⇒ 基础设施 flake，`gh run rerun --failed` 后 CI `48551628322` success 9m3s。§ 不要因这类红回头改提交。
> **待办**：真机三步验收（翻历史 / 面板搜艺人 / 联想点歌出声），清单 `.pi/plans/feed-search-fix-20261210/PLAN.md` §7。
>
> **2026-12-11 已发 v0.49.3（5 条用户反馈，tag → `6283268`）** —— 全部是 UI 问题，未动 Rust/FFI/生成代码：
> ① **「全部动态」行下「不按艺人筛选」读不懂**：与标题同义重复 ⇒ 删 subtitle + 死键；面板高度改按真实单行算
> （行高 72→56，2 位本页 + 1 位已关注时面板 486→**470**，不留 16dp 死白）。
> ② **两艺人时「艺人信息」被禁用**：上游对 `Someday (feat. Kiri)` 回 `ar:[{id:0,Lvndr},{id:0,Kiri}]`
> （`ncm raw cloudsearch` 实测）⇒ 旧判据只看 `artistId` 把入口灰掉。现在「有 id 或 有名字」可点：多艺人先弹
> 「选择艺人」，选到**非第一位**才按名字解析 id（不会错用第一位的 artistId）。
> ③ **专辑简介不能展开（回归）**：换全仓统一 `ExpandableText`（3 行 + 展开/收起）；同时给头部加
> `0.45 屏高`限高 + 内部滚动 —— 否则 1200 字简介展开就 `RenderFlex overflowed` 且曲目表被挤没（复核探针实测）。
> ④ **专辑艺人行弹「没有找到艺人」**：**不是**把专辑名当歌手（专辑 artist 确实是 `Diverse System`，真实 id 19185），
> 是名字→id 只走 multimatch 而 `search_multimatch` 对该署名返回 `orders:[]`。新增公共解析层
> `ui/lib/src/artist_lookup.dart`：multimatch 同名 → 综合搜索艺人板块**大小写不敏感**同名兜底；仍不做 `.first`
> 兜底（解析不出只提示，不跳错人）。
> ⑤ **精确匹配艺人卡片过高**：条高按分区实际内容（有无副标题）算 —— 无副标题 **116.5→100.0**（2.0 字号 151→118），
> 有副标题几何逐 dp 不变。根因是 `exactViewOf` 不传 subtitle（multimatch 的 occupation 在 Rust `Artist` 里没保留）。
> **门禁**：`tools/ci.sh` 本地全量 rc=0（rust tests/fmt/clippy + vendor smoke + 八道 checker + `dart format` 0 changed +
> `dart analyze` 0 issue + flutter 全量含 golden **1997** + bridge + linux debug 构建 + android debug 双 ABI 出包）；
> 本批门 `.pi/plans/feedback-20261211/gate.sh` **87 passed / 0 failed**；复核（产出方之外）**verdict OK**，
> 独立复跑全量 **2010 passed / 0 failed**、`check-tokens` OK，并用探针反证 P1（未修版 625 字即溢出 130px）。
> **真问题被复核抓住 1 条 P1**：我这边 worker 的 200 字用例测不出「展开后曲目列表消失」，返工后补 1200 字用例 + 反证。
> **发版结果**：`chore(release): v0.49.3`（`6283268`，pubspec `0.49.3+128`）双推后 main CI `48710239655`
> success **12m**（Flutter 5m20s / Android JVM 3m50s / Rust 1m49s / Debug APK 6m51s / Linux x64 2m55s · arm64 2m57s）；
> tag Release `48710239584` success **23m**（tests gate 10m25s → Android+Linux 11m6s / Linux arm64 3m38s / Windows x64 12m49s
> → publish 30s），**9 项资产**：android-arm64.apk 34.89 MB · linux-arm64.tar.gz 18.93 MB · linux-x64.tar.gz 19.62 MB ·
> linux-x86_64.AppImage 18.72 MB · windows-x64.zip 22.11 MB · windows-x64-setup.exe 17.15 MB ·
> minincm_0.49.3_amd64.deb 14.42 MB · minincm_0.49.3_arm64.deb 13.19 MB · SHA256SUMS.txt；产物层 **`versionCode=2128`**。
> **待办**：真机验收这 5 条（截图 4 项 + 多艺人选择）；**存量已收敛（2026-12-11 第二批）**：全部艺人面板在 2.0 字号下
> `rowExtent(56)` 会把「头像外壳」也乘 2 ⇒ 底部 ~56dp 死白。修法 = `layout.dart` 新增
> `avatarTileRowExtentFor(context, lines: [(字号,行高系数,行数)], minExtent:)`（口径同 `avatarStripHeightFor`：
> **只放大文字段**，40dp 头像与 16dp 内边距固定）与 `smallLabelLineHeightFor(context)`（11sp 小标题行，1.0 下仍 16），
> 面板高度算式全部改用它们 ⇒ 实测底部空隙 **1.625: 89→16 / 2.0: 71.8→16**（列表自身 padding），1.0 几何逐 dp 不变
> （B10 仍是 398）。回归 `feed_all_artists_search_test` **B11**（两档字号；`git stash` 阴性对照实测红 89.0 / 71.75）。
> 同族未处理：`comment/replies_sheet.dart` 的 `metrics.rowExtent(64)`（dense 双行 ListTile + 头像）同类放大，留待单独收敛。

> 上一版 **v0.48.2(2026-12-08 已发)**(patch: 两个安卓用户反馈) —— ① **0.47.1 老用户升级被判「更老」**:
> 根因是**同一版本两条构建链的 versionCode 不一致** —— GitHub Release/GitLab 发布件用
> `flutter build apk --release --target-platform android-arm64`（不带 `--split-per-abi`）⇒ versionCode = pubspec 的 build 号
> （实测 0.47.1=120、0.47.2=121），而 `tools/build-android.sh` 用 `--split-per-abi` ⇒ Flutter 加 `1000*ABI` 偏移
> （arm64=+2000，实测本地 0.47.1=2120）；装过本地/CI split 包的用户去装官方包就是降级 ⇒ 系统拒绝安装。
> 修法 = 发布构建也加 `--split-per-abi`（产物 `app-arm64-v8a-release.apk`，资产名不变），并加发布门
> `aapt2` 断言 versionCode >= 2000（以后谁去掉 split 直接红）；实测本地产物 **2123**（arm64）/ 4123（x64）。
> ② **没被注册为安卓音频播放器**：调研结论是系统当前**没有 `ROLE_MUSIC` 这类「默认音乐应用」角色**
> （AOSP roles.xml / RoleManager 常量都没有 MUSIC），成为某类型默认处理者靠 `ACTION_VIEW`。
> 落地 = MainActivity 加 `ACTION_VIEW + CATEGORY_DEFAULT + audio/* + content/file`（不声明 BROWSABLE），
> `content://` 先落盘到 `cache/opened_audio`（文件名抹路径分隔符防穿越）、`file://` 直接用路径，复用「排队 → 等 Dart 就绪 +
> MediaController 连上 → 交 Dart」的既有模式（TTL 5min）；`PlaybackService.buildDataSourceFactory` 改
> `DefaultDataSource(remote)`（file/content 走本地源，http 仍走 SimpleCache）；Dart 新增 `local_audio.dart`
> （哨兵 `trackId=-1`）与 `PlaybackCoordinator.playLocalAudio`（换单曲队列，跳过取直链/歌词/历史/红心/响度/主色/现场记忆，
> 播完即停）。模拟器实测 `ACTION_VIEW file://` 冷启动 → ExoPlayer 播完 3s wav、media_session 显示文件名。
> **门禁（编排者独立跑）**：`dart analyze` 0 issue · `dart format` 干净 · 全量 Dart **1910 passed** ·
> `local_audio_intent_test`（清单断言 + 意图解析 + 起播参数）6 passed · `tools/build-android.sh release` 出包 ·
> 两份 YAML `safe_load` OK。**真机待验**：厂商文件管理器 `content://`、系统「默认应用」列表、大文件 flac/m4a、
> 后台/锁屏打开。
> **发版结果(2026-12-08)**: 提交 `664c3b7`(fix) + `c395317`(feat) + `9016e98`(chore(release)), tag `v0.48.2`, 双推
> GitHub/USTC; GitHub **CI success** · **Release success**(2026-12-08T11:45:07Z, 8 资产 + SHA256SUMS) ——
> 中途撞过一次 Maven Central 429(`repo.maven.apache.org` 对 `kotlin-stdlib` / `io.flutter:arm64_v8a_release`
> 限流, 12 条同因), `gh run rerun --failed` 后绿, 与本版改动无关。**产物层验收**: 发布运行自己的
> `Verify APK versionCode (ABI offset)` 步骤打印 **versionCode=2124**(≥2000) ⇒ 0.47.x 官方包(120/121)与本地
> split 包(2120)都能升到 2124; `releases/latest` 已翻到 **v0.48.2**。
>
> 上一版 **v0.48.1(2026-12-08 已发)**(patch: 英文界面实测收口 + 稳定性/CI 去重) —— 起因是拿**真产物**验收
> v0.48.0 的英文界面（方法：`vscreen exec geom-ci`（裸 X，无 WM）+ `LANG=C.UTF-8` 启动 + `ffmpeg x11grab` 截图；
> **别用 sway profile 的 x11grab**，合成器画面不在 X root，抓出来是黑屏），截图抓到 3 个静态门禁看不见的缺陷：
> ① 首启「集成到应用菜单」弹窗**正文仍是中文** —— 根因是源码为排版写成相邻字面量拼接
> `tr('甲\n' '乙')`，运行时键是整句而表里只登了前半截，`i18n_coverage_test` 又只扫单字面量 ⇒ 源码与表「错得一致」，
> 门禁失明；修法 = `extractKeys` 重建拼接后的运行时键 + fixture 阴性对照，并补全 18 条被换行拆开的键；
> ② 英文 `Recommended` 在 80dp 侧栏折成 `Recomme/nded`、420dp 底栏折成 `Recommende/d`（随包字体实测该词单行需 >84dp，
> 底栏 label 是 String 无 maxLines 可调）⇒ `'推荐' => 'For you'`，中文几何零变化、`kRailWidth` 仍 80，
> 新增真字体回归 `nav_rail_label_test.dart`（单行 16dp / 两行 32dp，判据 ≤20）；
> ③ `'关闭'` 一键三义（设置值 Off / 弹层 tooltip / 区块收起按钮）⇒ owner 同意**拆键**：`关闭弹层`/`关闭图片`=Close、
> 诊断弹窗左键复用`知道了`、热门搜索`隐藏/显示`=Hide/Show、插件宿主`启用/停用`=Turn on/Turn off，设置值仍是 Off。
> 顺带修 `lyricSourceOptions`/`fadeOptions` 的 `static final ... tr()`（首次访问钉死语言，同 12-08 顶层 final 事故类型），
> 以及日推保留天数=0 时拼出「删除早于关闭的记录」的别扭句。
> **同批非 UI 改动**：④ **测试稳定性**（`d39a911`）—— 功能用例不再共用 300ms `call_timeout`（只留超时语义用例），
> `worker_limits` 的「立即拒绝」从 `elapsed < 200ms` 改成相对判据（被拒耗时 < 同次运行最快被受理调用，实测 58µs vs 249ms），
> `cover_art_test` 的 `runAsync(50ms)` 改有界轮询；⑤ **CI/工具去重**（`400cc9d`）—— libclang apt 块 ×3 改走
> `tools/apt-install.sh`、`.gitlab-ci.yml` 6 条手抄门禁命令与 3 处版本 sed 改调 `ci-gates.sh`、`windows.yml` 版本解析去重、
> gradle 镜像载荷内联（渲染产物逐字 diff 一致）、删 `lan_proxy_forward.py` 改 socat；⑥ **仓库精简审计**
> （`.pi/plans/continue-20261208/SLIM-CANDIDATES.md`）：`tools/` 已无零引用脚本，11 篇 plan 移入 `archive/`。
> **中文文案变化**（用户可见）：弹层提示「关闭弹层」、看图提示「关闭图片」、诊断弹窗「知道了」、热门搜索「隐藏/显示」、
> 插件宿主「启用/停用」、日推清理「不自动清理旧记录」。
> **门禁（编排者独立跑）**：Dart **1917 passed + 1 skipped**（全量）· golden 32 张（仅 search_landing 两张按文案重出，
> 其余零重出）· `dart analyze` 0 issue · `dart format` 干净 · `ci-gates.sh version` = 0.48.1 · docs-gate PASS ·
> 4 份 YAML `safe_load` OK · Rust `cargo test -p ncm-plugin` 80 passed。**真产物复验**：新构建 bundle 的 420x800 底栏
> 显示 `For you` 单行、搜索页按钮显示 `Hide`、侧栏 `For you`（截图在 `.pi/plans/continue-20261208/fin*.png`）。
>
> 上一版 **v0.48.0(2026-12-08 已发)**(minor: 界面中/英双语) —— 起因是 AppImage 目录
> (AppImage/appimage.github.io#13239)只收录「默认英文界面」的应用, 审阅者希望非中文系统能用英文。
> **做法(全部在 `ui/`)**: 新增 `ui/lib/src/i18n/`(`i18n.dart` = 语言解析 + `tr()`/`trArgs()` 唯一入口,
> `strings_en.dart` = 中文原文→英文的 `const` 表, 现 **1120 条**); **键就是中文原文**, 漏翻回落到中文
> (不会出现裸 key), 插值写成 `{0}`/`{1}`, 数量文案用 `单数|复数` 两支(按第一个数字参数选)。
> 语言选择顺序 = 环境变量 `NCM_LANG`(冒烟/测试) > 设置项(新增「外观与布局 → 界面语言: 跟随系统 / 中文 / English」,
> 持久化字段 `language`, 进 `settings.json` 键面门) > `flutter test` 进程默认中文 > 系统 `zh*` 用中文、其余英文。
> 接线 = `MaterialApp` 显式 `locale` + 复用 material_ui 自带的 `GlobalMaterialLocalizations.delegates`
> (不额外引 `flutter_localizations`), 并用语言码当 `MaterialApp.key` → 切语言重建整棵树(const 子树不会自己重跑 build)。
> **改造方式**: 一次性 codemod 把 `lib/` 下 127 个手写文件里的中文界面字面量包成 `tr()`/`trArgs()`
> (共 1121 处, 跳过 `debugPrint`/命令行/`.desktop` 文件内容等 7 处数据串), 再按 analyzer 反馈去掉
> 不再成立的 `const`(枚举常量参数改成「存中文原文 + getter 查表」); **门禁**: `ui/test/i18n_coverage_test.dart`
> 三条(源码每个键都在表里或白名单 / 表里无死键 / 值里无残留中文) + `ui/test/i18n_test.dart` 11 条(解析顺序/回落/占位符/复数)
> + `golden_pages_test.dart` 新增 9 条**英文渲染不溢出**用例(300dp@1.25 字号, 9 个高价值页面)。
> 文案翻译由 4 个子代理分批产出 + 编排者校验(键逐字一致、占位符集合一致、`|` 只做复数分隔)。
> 已知不翻: 歌名/歌词/评论等用户内容、Rust 侧错误的 `detail` 文案。
> **门禁(编排者独立跑)**: `dart analyze` 0 issue · `dart format` 干净 · Dart **1894 passed**(golden 22 张零重出) ·
> tokens/row-padding/sheet-entry/global-slots/lock-poison/write-guard/docs 七道 checker OK · Rust 未改(未跑)。
> **发版结果(2026-12-08)**: 提交 `708bf01`(feat) + `5d97879`/`fa2c2b2`(fix, 顶层 final 改 getter / 枚举与默认值补翻) +
> `97c1a6f`(chore(release)), tag `v0.48.0`, 双推 GitHub/USTC; GitHub **CI success**(12m29s) ·
> **Release success**(2026-12-08 07:52:27Z, **8 资产 + SHA256SUMS**: Android arm64 APK · Linux x64/arm64 tar.gz ·
> AppImage · deb amd64/arm64 · Windows zip + setup.exe)。**目录那边已回帖**(AppImage/appimage.github.io#13239),
> 说明「跟随系统语言、非中文默认英文」的口径与已知不翻范围。**遗留**: 发布后追加了 `7ebc331`(语言判定抽纯函数 + 5 组单测 +
> AGENTS 文案纪律), 只影响仓库、行为不变, 随下一版进产物。
>
> 上一版 **v0.47.2(2026-12-07 已发)**(patch: 日推跨天不刷新 + 历史日推「存储错位」, 全部只动 Dart)。**v0.47.2 =** 用户现场(2026-12-07, vivo V2454A 真机截图): 历史日推里 `2026-12-07` 显示**68 首**(= 34 + 34, 点进去前 34 首全是 12-06 的歌), `2026-12-06` 那行有「本地」标记与「含缓存曲目」副标题却只列 **2 首**。三条根因(全在 `daily_cache.dart` / `history_tab.dart`): ① **可信度只看时间窗口** —— `fetchedAt` 落在零点后 10 分钟内才算可疑, 上游翻篇延迟超过 10 分钟时昨天那份被当成「今天的可信缓存」锁一整天 ⇒ 用户说的「每日推荐不刷新」; ② **下拉刷新是「并」不是「换」** —— `replace` 只按 `staleBoundary` 判定, `force`/`requestFreshFetch` 拿到今天真正的清单后仍走 `_growById` 单调合并 ⇒ 34 + 34 = 68, 且错日子的条目永远留在当天索引里; ③ **历史日推「某一天」只信在线** —— 该接口会截断(这天只回 2 首), 本地缓存的 34 首被整个丢掉, 与列表行的「含缓存曲目」自相矛盾。修法: 新增 `kMaxPlausibleSongs`(60, 超过 ⇒ 两天叠加, 不可信且必须替换) 与 `_repeatsPreviousDay()`(今天这份与**昨天逐 id 相同** ⇒ 仍未翻篇; 纯内容判据, 不依赖时间窗口也不依赖客户端时钟), 可疑类型决定方向(「太短」合并、「不是今天这份」替换), 主动刷新在响应不像截断(≥已落盘 80%)时同样以新清单为准(风控截断的短响应仍只做增量补充); 某一天改为**在线在前 + 本地缓存补缺**(按 id 去重, 副标题写明「本地缓存补 N 首」)。**回归**: `ui/test/daily_cache_test.dart` +5 条(force 替换 / 与昨天相同 / 超量替换 / 截断仍合并 / 清理用例改每天不同 id) + 新文件 `ui/test/daily_history_day_merge_test.dart` 3 条; **阴性对照**: 旧代码上新增断言全红(`git stash` 实测), 新代码 57 条全绿。**门禁(编排者独立跑)**: `dart analyze` 0 issue · `dart format` 干净 · Dart **1873 passed** · 七道 checker 全 OK(Rust 未改, 未跑)。**真机验收(vivo `10AF5J0FHQ0039G`, 同签名 in-place 升级, 登录态与缓存未丢)**: `2026-12-07` **68 → 34 首**(>60 自愈)且首曲与「推荐歌曲」页签一致(嘘喰らいの怪物 / fpd ff7 botsu 8 / DIG), `2026-12-06` **2 → 34 首（本地缓存补 32 首）**。**发版结果**: 提交 `d9d46af`(fix) + `f387080`(chore(release)) + tag `v0.47.2`, 双推 GitHub/USTC; GitHub **CI success** · **Release success**(2026-12-07 08:31:45Z, **8 个资产 + SHA256SUMS**: Android arm64 APK 34.1MB · Linux x64/arm64 tar.gz · AppImage · deb amd64/arm64 · Windows zip 21.7MB + setup.exe); 官方 APK 已按 `SHA256SUMS.txt` 校验通过(sha256 `31701380…5191`)。
>
> 上一版 **v0.47.1(2026-12-03 已发)**(patch: 5 条用户反馈 + 面板内容驱动 + 仓库/文档精简, 全部只动 Dart)。**v0.47.1 =** ① 歌单/专辑的评论数不再挂右上角红色角标(红色只留给未读沟通信息, 计数进 tooltip, `playlist_detail_test` 三档字号锁住); ② 日推本地存储**只存曲目**(`daily_cache.dart` 重写为 v3 `{version,fetchedAt,songs}`, `DailyPlaylistCache` → `DailySongsCache`, 歌单改每次现取; `history_tab.dart` 的条目化简成「日期 + 曲目 + 本地标记」); ③ **日推「留档只有两三首 / 隔天重复 / 刷新不是最新 / 刷新闪烁」四处根因**: 缓存可信度模型(曲目数 < 5 或 `fetchedAt` 落在零点后 10 分钟内 ⇒ 重取并单调合并) + `requestFreshFetch()` 一次性绕开缓存(推荐页/日推页下拉都发) + 推荐页下拉不再重挂载整棵 body(信号广播给各 `AsyncView`, 旧内容保留到新结果到达); ④ 歌词/歌曲详情页背景: 铺到 AppBar 与状态栏(详情面在场时 `extendBodyBehindAppBar` + 透明 AppBar)、取色亮度/饱和度抬高(0.30→0.34 / 0.42→0.58 / 0.15→0.24, 新增亮度下限 0.16)、底部 96dp 渐隐过渡到常驻播放条; ⑤ 底部导航高度 80→64(`kBottomNavHeight`) + 手势区让出 `min(inset,4)`(`bottomChromeInset`, 三键导航仍整条让出) + 播放条 elevation 8→4。另出**紧凑度只读审计**(`.pi/plans/archive/layout-compact-audit-2026-12-03.md`, P0 = 3 个按屏高百分比定高的面板未迁 `AppMetrics.sheetHeightFor`)。**第二轮(同日晚)**: ⑥ 上述 3 个面板改成**内容驱动**(`comment/replies_sheet.dart` 0.6H、`similar_sheet.dart` 0.8H、`feed/artist_filter_bar.dart` 0.75H → `AppMetrics.sheetHeightFor`, **比例上限逐处保持原值** ⇒ 长内容几何逐 dp 不变, 短内容收身; 例: 3 条回复 478→~257dp); ⑦ 推荐页裸 `8/24/16` 接 `AppMetrics.pageInsets/sectionGap`、歌单详情两处尾部 24 接 `listBottomBreathing`(**800dp 锚点零像素变化**); ⑧ **仓库/文档精简审计**(`.pi/plans/repo-doc-slim-2026-12-03.md`: 1173 tracked · 代码≈21.8 万行 · docs 根 7/archive 48 · `.pi/plans` 35 篇 · 零风险项 8 条), 已执行其中零风险三项(`docs/README.md` 不再抄 api-coverage 数字 · 两条旧类名加注 · 6 篇 0 引用过期稿移入 `.pi/plans/archive/`), 未删任何仓库文件。⑨ **归档瘦身**: 删除 13 个 0 引用过程记录(`docs/archive/` 12 篇 md + `b8-dumps/` 120KB; 旧路径映射行保留并标注已删除), `docs/archive/README.md` 新增精简批次; `.pi/plans` 35→33 篇。**保留** 3 个审计列为候选的脚本 —— `apt-install.sh`(CI 在用)/`install-android.sh`(CONTRIBUTING 入口)/`verify-ui-resolutions.sh`(唯一的分辨率截图矩阵)。门禁(编排者独立跑): `dart analyze` 0 · `dart format` 干净 · Dart **1866 passed**(golden 3 张按去角标重出, 其余零重出) · tokens/row-padding/global-slots/sheet-entry/docs/write-guard/lock-poison 全 OK · Rust 未改(未跑)。**发版后两次 CI 修复**(同日晚): `39ebd62` Maven GCS 镜像补进项目级 `buildscript.repositories`(v0.47.1 的 CI「Debug APK」红在 `buildscript of project ':rust_lib_minincm' → repo.maven.apache.org 429`, 根因是 rust_builder 自带 buildscript 仓库不吃 settings 级镜像) · `d09aa49` actions 升级到 Node24 运行时(checkout v5 / setup-java v5 / cache v5 / upload-artifact v6 / download-artifact v7 / action-gh-release v3, 消 7 条 Node20 与 setup-java v4 废弃 warning)。**发版结果**: GitHub Release v0.47.1 = success, **8 个资产 + SHA256SUMS**(Android arm64 APK 34.1MB · Linux x64/arm64 tar.gz · AppImage · deb amd64/arm64 · Windows zip 21.7MB + setup.exe)。
>
> **上一版 v0.47.0(2026-12-02 已发)**: (**8 条 UI 回归一次收口, 含一轮浮层栈/留白审计**; v0.47.0 = ① **浮层在场时的内页切换「点了没反应」**(`home_page.dart` 新增 `_revealHomeView()` = 退全屏页 + `dismissAllPopups()`; 根因 = 「浮层不算一层」只写进了 `pageDepth`, 而详情面/歌词面是首页内换页不是 route, 换页发生在 modal 遮罩底下; 同族另修「点当前 tab 不收浮层」与「浮层开着时叠第二层面板」); ② **队列面板整屏 + 下方空带 + 拖拽条顶到前摄像头**(定高盒从 Scaffold 的 body 里挪到**外面** —— Scaffold 按 `constraints.biggest` 撑满 sheet 的 loose 约束; 拖拽条是 route 自己画的, 只有 route 级 `useSafeArea: true` 能管到); ③ **新增 `AppMetrics`**(面板高度改**内容驱动** + 呼吸量 sqrt/clamp 曲线, 锚点 800dp ⇒ 1.0 字号小屏与 golden 逐字节不变): 6 处 `size.height*0.6/0.75` 全换掉 —— 6 首队列的黑带在 362x797 上是 129dp、在 800x1280 上是 **419dp(屏高 33%)**; 参考项目 PiliPlus 读码结论是「面板=滚动体 + `min(可用, 固定上限)`」, **不是**按分辨率缩放 padding; ④ 分享卡长标题改多行(曲名 4 行/艺人·专辑 2 行, 40 字中文与 40 字符无空格英文实测不 overflow)、封面 88→**300×300 铺满内容宽**、二维码 84→56(比例 0.92×→**4.4×**); ⑤ deb **装前预览**图标走 AppStream `<icon type="remote">`(规范: 未安装组件只有 remote 图标可消费; metainfo 里 `local`/`cached` 会被 `appstreamcli` 判非法) + `DEBIAN/postinst` 幂等刷图标缓存, 并加两条一致性硬断言; ⑥ 音符 `NOTE_SCALE=0.90`(墨迹外接框 123×125→111×112, 底色方块 bbox 不变); ⑦ 新增 `tools/verify-ui-resolutions.sh`(5 组分辨率截图矩阵, 只接受 emulator serial, trap 还原 wm); ⑧ **更新提示不再压在面板上**(审计 P3-6: `onUpdatePrompt` 原只查 `isMounted`, 现在 `modalRouteOpen.value` 为真就推迟 —— 槽位保持原值不丢, `modalRouteOpen` 挂一条一次性监听等浮层收干净再补弹)。 **判据文档**: `.pi/plans/ui-regressions-20261202.md` + 三篇审计(浮层栈同型 / 18 条回归考古与 7 个模式 / 自适应留白设计); **新增用例 4 个文件**(`queue_sheet_regressions` / `popup_stack` / `app_metrics` / `sheet_height`) + 分享卡 4 条; **门禁(编排者独立跑 `verify`, 非 worker 自报)= ALL GATES OK**: Rust **640** · Dart **1842 passed / 0 failed**(golden 零重出) · clippy 0 · `dart analyze` 0 issue · `dart format` 干净 · android-unit/lint PASS · `gen-icon.py --check` 15/15 · 七道 checker OK)。
>
> 上一版 **v0.46.1**(**两处 Linux 修复**; v0.46.1 = ① **arm64 Linux 的「检查更新」改指 deb**: `pickDownloadUrl` 在 `Platform.isLinux && Abi.linuxArm64 && /etc/debian_version` 时优先 `minincm_<ver>_arm64.deb`(无 deb 资产回退 tar.gz, x64 与 Arch/Fedora 不变), 用例 +2/改 1; ② **修 Linux 平板(phosh/phoc)上点图标毫无反应**: runner 在窗口尚未映射时调 `gtk_window_maximize()`, 该平台上窗口于是永远收不到首帧(而我们的窗口正是「首帧到才 show」) ⇒ 进程活着但屏幕无窗口; 改为首帧回调里先 `show` 再最大化。判据链(平板 elden 实测): 同一包 `MININCM_WINDOW=windowed` 正常 / 同机 Bettbox(Flutter)正常 ⇒ 定位到 maximize; 修复后 `gtk-launch`(等司点图标)窗口最大化出现, 日志 `window-state: ... maximized=是`; 门禁 = `dart analyze` 0 issue · `flutter test` 1815 passed)。
>
> 上一版 **v0.46.0**(**图标椭圆角 + 一轮内部瘦身**; v0.46.0 = ① 应用图标改「留白 + 30% 圆角」并修掉桌面分支一直没有圆角遮罩的缺陷(`tools/gen-icon.py` 的 `ICON_SCALE`/`CORNER_R`); ② ncm-cli 的 1818 行 `main.rs` 按域拆成 `cmd/<域>.rs`(最深一层 ≤183 行, 对拍判据 = 二进制字面量多重集 509=509 + 63 条子命令 + 三条运行时输出逐字一致); ③ 归并两个真实零调用的重复 FFI 导出 `feed_events`/`follow_counts`(导出 185 → 183, provider 能力保留); ④ CLI `search-mv` → `searchall --mv`、`url`/`play` 抽共用取链、UI 去掉重复回落; ⑤ 文档/记忆去重与纠错(含 2 篇 audit 归档、`tools/api-coverage.sh` 不再被注释骗过); 门禁 = `verify` ALL GATES OK(Rust 640 · Dart 1800 · clippy -D warnings 0 · android-lint 0 error/10 warning))。
>
> 上一版 **v0.45.7**(**Android 自适应图标接进 CI/Release**; v0.45.7 = v0.45.6 内容 + `e205476` Android 自适应图标(API 26+, 圆形/方形/水滴形启动器都正常裁切)与 `tools/gen-icon.py --check` 图标复现门进 CI/Release; 增量明细见下方「版本时间线」)。
>
> 上一版 **v0.45.5**(**Android 工具链补齐到 Flutter 3.50.1 的模板三元组**; v0.45.5 增量 = rust_builder 模块的 AGP 也与根工程统一 7.3.0 → 9.3.1, 冷 CI runner 不再额外现拉 7.3.0 的 UTP/grpc 依赖链, 治 v0.45.4 的 CI「Debug APK」在 Maven Central 429 下配置阶段报 `'kotlin-android' plugin requires one of the Android Gradle plugins`): AGP 9.1.1 → **9.3.1**、Gradle wrapper 9.3.1 → **9.5.0**、Kotlin 2.4.0 → **2.4.20**; 昨晚「追新线挂死」本轮**六组矩阵重跑不复现**(含完全相同的 AGP 9.3.2 + Gradle 9.5.0 + KGP 2.4.21), 根因未定, 证据 `.pi/plans/toolchain-matrix-20261202.md`; AGP 9.4.x 因要求 Gradle ≥9.6.0(超 3.50.1 已知上限 9.5.0)不可达, KGP 2.4.21 超 Flutter 已知上限 2.4.20 ⇒ 取模板值; 冷 build 验收(`./gradlew clean` 后) = `build-android.sh debug` 双 ABI **62s** 出包 · `android-unit` **19s PASS** · `android-lint` **43s PASS**(0 error / 10 warning, 与改前一致); Rust/Dart 代码零改动。无用户可感知变化, 故 `release_notes.dart` 未加条目。
>
> 上一版 **v0.45.3**(**工具链现代化: Flutter 3.50.1 / Rust 1.100.1 / Material 迁 pub 包 + 文档精简**): ① **Flutter 3.47.9 → 3.50.1**, 治 arm64 Linux 桌面引擎漏 `--enable-fontconfig` 的上游缺陷(CJK 全空/拉丁豆腐块, flutter/flutter#180235); 实测对照 3.47.9 引擎 `89c39edf` 的 linux-arm64 `libflutter_linux_gtk.so` 无 `libfontconfig.so.1`、3.50.1 引擎 `4d357148` 有; ② **Android 工具链**: Flutter 3.50.1 的 `DependencyVersionChecker.errorAGPVersion = 9.1.1` 是硬门槛(原 9.1.0 直接 throw) ⇒ AGP **9.1.1**; Gradle 保持 **9.3.1**、Kotlin **2.4.0** —— 追新线(AGP 9.3.2 + Gradle 9.5.0 + KGP 2.4.21)在 `:app:compileDebugKotlin` 出现死锁/单次 daemon 起不来的客户端无限等, 已回退; ③ **Rust 1.99.1 → 1.100.1**, 仓库根 `rust-toolchain.toml` 钉版本(clippy/rustfmt + Android×4/linux-arm64/windows-msvc); ④ **306 文件 307 处 `import package:flutter/material.dart|cupertino.dart` → `material_ui`/`cupertino_ui`**(3.50.1 下 307 条 deprecated_member_use 归零), 零业务代码改动; ⑤ 文档精简: `PROGRESS` 历史段裁入 `archive/PROGRESS-versions-2026-11.md`、根 README 门禁数字表换指针、6 处代码注释死链修正、`.pi/plans` 29→19 篇; **门禁(编排者独立跑, 非 worker 自报)**: Rust **640** passed · `flutter test --exclude-tags network` **1787 passed / 0 failed** · golden **22 张零重出** · clippy **0** · `dart analyze` **0 issue**(info 由 307 归零) · `dart format` 干净 · `android-unit` **1m11s PASS** / `android-lint` **46s PASS** / `build-android.sh debug` 双 ABI 出包(x86_64 127 MB · arm64 139 MB, debug) · `flutter build linux --debug` 出 x64 bundle · 七道 checker OK)
>
> 上一版 **v0.45.1**(= v0.45.0 内容首发 + 一个测试门竞态修复): **v0.45.0 的 tag 没有 Release 产物** —— Release 的「Tests gate」红在 `playback_coordinator_test` 的 teardown 竞态(`Directory.delete(recursive: true)` 撞在飞的异步落盘 ⇒ `Directory not empty (errno = 39)`), 该修复(`d68d135`, 新增 `test/support/temp_dir.dart` 有界重试清理)只动测试, 业务内容随 v0.45.1 一起首次发布。内容: **下载续传 + 曲目层账号缓存**: ① **音频下载断点续传**(a10): `<part>.meta` sidecar 记这次下载的身份(总长 + ETag + md5), 续传前比对新响应, 不一致就丢残片重下; 状态机覆盖 206 正常续 / 200 忽略 Range 截断重写 / 416 清空重下 / 起点不符; 收尾校总长与整文件 md5, 不冒充满分。② **「我喜欢的音乐」曲目详情按 uid 键缓存**(a9 方案 B): 32 批 / 32MB / TTL 10min, `set_like` 与 `update_session` 即失效, 未登录不启用; 配合方案 A 的单飞, 两个入口并发进页 7→4 请求、再次进页不再重打 `song_detail`。门禁 = ALL GATES OK(Rust **640** · Dart **1769** · Kotlin 35 · clippy 0 · golden 21 零重出)。
>
> 上一版 **v0.44.0**(**round2 剩余项收口**): ① `lyric_new` 内嵌 `lrc` 复用(C7②, 老歌不再多打一次 `/api/song/lyric`); ② 只读缓存按端点分档 TTL(C8: 歌词 6h / 详情类 1h, 未声明仍 300s); ③ 响度表 2000 条上限 + `cached_path` 不再全目录扫描(C11); ④ 封面请求像素吸附固定档位 + 原图独立 4MB 小池(C9); ⑤ 端点请求三连收成 `authed_query`(P0-1, 50 处, 净减 157 行, 58 处用户可见文案逐字不变); ⑥ 底部 inset 归属唯一化(P2-7: `listBottomPadding` + 根布局 `removePadding`)与播客详情 `embedded` 闸门(P2-11)。
> **v0.44.0 增量明细(2026-11-29, 4 个提交)**: `3c91ab4` **P0-1 端点请求三连收口** —— 50 处 `snapshot → cookie 含 MUSIC_U 检查 → make_query` 收进 `NeteaseProvider::authed_query`(净减 157 行; 6 处保留: cloud 上传/comment 404 回退/vip_overview 未登录返 Ok/user_medals 需原样三元组/account 两处非请求; 58 处用户可见文案脚本比对多重集差集为空); `913f64d` **C8 + C11** —— `ENDPOINT_TTLS` 按端点分档 TTL(歌词 6h / 详情类 1h, 未声明的仍 300s, 守卫用例要求声明端点必在白名单)+ `loudness.json` 2000 条上限(按 `measured_at_ms` 淘汰最旧)+ `cached_path` 不再 `read_dir` 全扫而按命名规则直拼候选路径(判据 `cached_path_matches_directory_scan_result` / `cached_path_does_not_scan_directory`), Rust 用例 +6; `41fb283` **C9** —— 封面请求像素吸附固定档位 `kCoverRequestTiers`(64…1600 向上吸附, 相邻比 ≤1.5; 矩形横幅与降级次档不吸附)+ 原图独立 4MB / 4 条小池(不再挤掉主池 16MB 里的缩略图), Dart 用例 +12 / −4。**门禁表数字仍是 v0.43.0 基线(Rust 605 · Dart 1754)**, 这 3 个提交之后的下一次 `verify` 由编排者重跑后刷新本节与下表。
> **同一轮继续的第二批(3 条)**: `lyric_new` 内嵌 `lrc` 复用(C7②) —— `WordLyric.line_level` 由 provider 解析 `lrc`/`tlyric` 带回, FFI DTO 与 Dart 编排直接用内嵌行级歌词, 老歌不再多打 `/api/song/lyric`(codegen 三步已走完); P2-7 **底部 inset 归属** —— `layout.dart` 的 `listBottomPadding(context)` = 呼吸量 24 + 本页**还没被吃掉的** `viewPadding.bottom`, `app_shell` 在底部条在场时对 body `removePadding(removeBottom: true)`, 13 处手写 `24 + viewPadding` 自动收敛(不再与播放条双算), 5 个固定 `kPageInsets` 的整页列表改用该函数; P2-11 **播客详情 `embedded` 闸门** —— 与歌单详情同形(`openDetail` 传 `embedded`, 嵌入形态无 AppBar + 强制单列 + 动作行上移), 独立页逐像素不变, `ui/lib/src/podcast.dart`(单集弹层)未动。
> **合并后门禁(2026-11-29, 编排者独立跑; 即 v0.44.0 发版口径)**: `tools/ci-gates.sh verify` = **ALL GATES OK** —— Rust **613** · Dart **1769 passed** · Kotlin JVM **35** · clippy 0 · `dart analyze` 0 · `lintDebug` 0 error / 10 warning · 七道 checker OK · golden **21** 张零重出(`dart format` 三处由编排者补齐后重跑)。
>
> 更早版本(v0.37.0–v0.43.0 共 12 段)的逐字原文 → [`archive/PROGRESS-versions-2026-11.md`](archive/PROGRESS-versions-2026-11.md)。
> 速览在下一节;**按日的批次记录已归档**(本文件只保留门禁基线 + 版本时间线, 批次明细见 `docs/archive/README.md`)。
> **门禁重跑史(第3~19+次, 2026-11-18~11-21)**: 每次(车道合并/发版前)编排者独立重跑 `tools/ci-gates.sh verify` 均 **EXIT=0 ALL GATES OK**; 数字演进 Rust 313→570 / Dart 1106→1554 / golden 18→21, 明细看 git 历史(本表只留最近一次)与环境坑注记(notes-wip.md)。
> 下一轮做什么: [`docs/remaining-batches.md`](remaining-batches.md) **§11**(功能, 余项均需人眼/真机) / **§12**(结构性债务, 主体已清) / **§13**(平台层审计剩余, 余项需真人);
> 2026-11-18 起的批次拆解与三条只读审计车道(文档/死代码/UI 浮层·返回栈·生命周期)见 `docs/archive/plans-2026-11/2026-11-18-next-batch.md`;文档总索引: [`docs/README.md`](README.md);
> 架构决策: [`docs/archive/architecture-restart.md`](archive/architecture-restart.md);
> 历史批次:v1(WebView 版) → [`docs/archive/PROGRESS-v1.md`](archive/PROGRESS-v1.md),
> 2026-11-03~11-12 批次与专题小节 → [`docs/archive/PROGRESS-2026-11-03-11-12.md`](archive/PROGRESS-2026-11-03-11-12.md)。
> **本文件只保留 v0.20.0 起的活跃批次**(v0.8.0–v0.19.0 按日明细见 [`archive/PROGRESS-2026-11-13-11-19.md`](archive/PROGRESS-2026-11-13-11-19.md), 一行摘要仍在下面的版本时间线表)。

## 进度总览(2026-12-01 复核)

**2026-12-14 复核(最优线后续批: 静态不变量门 + 夹具四象限 + 两份只读审计, 编排者独立跑 + 产出方之外的 reviewer 独立重跑)**: 计划与判据 `.pi/plans/golden-line-next-20261214/{PLAN.md,gate.sh,REVIEW.md}`, reviewer **PASS 33 / FAIL 0 / SKIP 0**(基线只收紧 / 接线无孤儿 / 5 次就地变异均能为真回归变红)。
- **新门 `static-invariants`**(`tools/check-static-invariants.sh`, 已进 verify + ci.sh + ci.yml + release.yml): R1 static 遮蔽(**同 crate 与祖先模块同名才红**, 兄弟同名放行 —— 真仓 `WRITE_LOCK` 那对即此类, 裁定见 PLAN §6 D1)· R2 `gtk_window_maximize` 只在 `first_frame_cb` · R3 每条 `flutter build apk` 必须同带 `--split-per-abi`/`--target-platform`; `--selftest` = **12 类夹具 / 18 条负控**(含「兄弟同名必须绿」这条放宽面自身的判据, 以及字符串里 `{` 的解析器回归夹具)。
- **夹具四象限**: `ui/test/support/pump_scaffold.dart` + `ui/test/inset_quadrant_test.dart` = 3 骨架页 × inset{0,37} × 字号{1.0,1.625} **12 例**, 判据是正向几何(inset 只算一次 / 1.625 文本真的变高); 阴性对照两组实测(去掉 `removePadding` ⇒ 2 例红且差值 = 37; `noScaling` ⇒ 6 例红), 产品代码零改动。
- **verify 自动触发点**: ci.yml 加 `workflow_dispatch` + `schedule: 30 16 * * *`(北京 00:30), 定时只跑静态/单测腿(`build-android-debug`/`build-linux` 用 `if: event_name != 'schedule'` 收掉)。
- **golden 去留定论(run 级)**: 192 run(CI 最近 40 + Release 全部 152)里 `golden_pages_test` 作为失败原因 **0 次** ⇒ 与提交级回扫一致, **保留但降级为人工复核网**, 另加第二判据(重出纪律已写进 `.pi/memory/notes-ui-rules.md`); 同构表 `.pi/plans/golden-line-next-20261214/HOMOGENEITY.md` 给出缺口(播客详情无手机档 golden 且不在窄屏审计、专辑 0 张、底部留白 6 种口径)。

**2026-11-29 复核(v0.43.0 发布后, 缓存第二轮 + 同构收敛 + 页面内 UI 相互作用 + round2 剩余项 P0-1/C8/C9/C11/C7②/P2-7/P2-11, 编排者独立跑非 worker 自报)**: `bash tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**
(Rust **613** · Dart **1769 passed**(`--exclude-tags network`, 0 失败)· golden **21** 张零重出 · Kotlin JVM **35** · clippy 0 warning · `dart analyze` 0 · `lintDebug` 0 error / 10 warning(依赖版本提示)· 七道 checker OK),
即本表下方数字。历史复核条目保留作进化对照(v0.42.x 与 v0.41.x 发版轮的存量记录在下面两个小节)。

**2026-11-26 复核(v0.41.8 发版后, Linux UI 交互审查 + 两端交互审计批量落地, 编排者独立跑非 worker 自报)**: `bash tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**
(Rust **581** · Dart **1686 passed**(`--exclude-tags network`)· golden **21** 张零重出 · Kotlin JVM **35** · clippy 0 warning · `dart analyze` 0 · `lintDebug` 0 error · 七道 checker OK),
与头部 v0.41.8 条目宣称的数字一致。**v0.41.6/v0.41.7 因为没有 Release 产物(CI 门可重复失败, 见 notes-build.md 2026-11-26 段), 其内容随 v0.41.8 一起首次发布。**

**2026-11-25 复核(v0.40.0 发版后, 审计批次 13 个 P1 落地, 编排者独立跑非 worker 自报)**: `bash tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**
(Rust **564** · Dart **1588 passed / 10 skipped** · golden **21** 张零重出 · Kotlin JVM 单测 **32** · clippy 0 warning · `dart analyze` 0 · `lintDebug` 0 error · 七道 checker OK),
与头部 v0.40.0 条目宣称的数字**完全一致, 无分叉**。**旧口径数字(Rust 572 · Dart 1550)属 v0.39.0 之前那一版, 已作废**。

**2026-11-22 收尾核实(v0.38.0 之后无代码改动, 独立复跑)**: `bash tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**
(Rust **545** · 全量 `flutter test` **1528 通过 / 0 失败** · golden **21** 张零重出 · clippy 0 · `dart analyze` 0 · android-unit/lint · 七道 checker OK),
与头部 v0.38.0 条目宣称的数字**完全一致, 无分叉**。同轮文档核实: `remaining-batches.md` §15 标题去「待开工」、§11 入口加「待办已清零」口径; `docs/health` FAIL 只剩 `~/hw-stability/.pi/memory/MEMORY.md` 超 50 KB(非本项目)。

**当前门禁**(本机实测, 离线口径; **权威口径只在本表**, README/README.en/remaining-batches 都是指针)。
复核口径: **2026-12-02, v0.45.7 之后(图标/清理轮)** —— 编排者独立跑 `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**
(Rust **640** · Dart **1800** passed · golden 21 张零重出 · clippy 0 · analyze 0 · lintDebug 0 error / 10 warning · icons `--check` 15/15);
下表的 Rust/Dart 数字仍是 **2026-11-29(v0.45.0 发版前)** 的实测基线(保留作对照)。
- 2026-11-29 口径: 编排者独立跑 `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK**(Rust 640 · Dart 1769 passed · golden 21 零重出 · Kotlin JVM 35 · clippy 0 · analyze 0 · lintDebug 0 error / 10 warning)。
历史复核口径(留痕, 数字已过期): **2026-11-17 晚在 main 上合并 p18/uib-c/p10/p11 四条车道后逐门重跑**(编排者独立跑, 不采信 worker 自报);
**v0.21.0 发版后(2026-11-17)再次独立重跑复核**: Rust 313 · Dart 1106 · golden 18 张 · 四道 checker 全 OK。
(Rust **313** · Dart **1128** · golden 18 张 · clippy 0 · analyze 0 · 四道 checker OK · **android-lint 已 0 error 并进 verify**)。
全量 `flutter test` **1148 / 0 失败** · `dart analyze` **0** · 三门 checker OK · `api-coverage` 161 导出 / 9 无入口。
全量 `flutter test` **1148 通过 / 0 失败**(golden 18 未重出) · `dart format` 干净 · token / row-padding / write-guard 三门 OK;
Rust 侧本批未动(仍 313, 未重跑)。
Rust **325** 通过 / 0 失败 · clippy **0** · 格式门干净 · 全量 `flutter test` **1293 通过 / 0 失败**(golden **20** 张) ·
`dart analyze` **0** · Kotlin 单测 **10** 通过 / 0 失败 · `lintDebug` **0 error / 9 warning** · `docs`/`tokens`/`row-padding`/`sheet-entry`/`write-guard` 五道 checker OK。
**2026-11-21(Android 插件宿主接线, v0.34.0 发版前)重跑**: `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK** · Rust **505→503**(删掉 2 例只测「Android 空视图」构造函数的用例, 其余不动) · 全量 `flutter test` **1480 通过 / 0 跳 / 0 失败**(golden 21 零重出; 首跑因全量 `cargo clean` 后没重建 `libncm_ffi.so` 而有 10 例 skip, 重建后 0 skip) · `dart analyze` 0 · clippy 0 · `lintDebug` 0 error · Kotlin 单测 10 · 七道 checker OK。**环境注**: 本轮同窗口连遇三次产物损坏 —— `libm-*.rlib sh_addralign` / rust-lld `X86_64::relocate` SIGSEGV(全量 `cargo clean` 后消失) / cargokit 目标目录里 `.rcgu.o` 的 `unknown relocation (1977)`(清 `ui/build/rust_lib_minincm` 后消失) + Gradle JVM `SIGBUS BUS_ADRERR`;证据全部交 `~/hw-stability/evidence/inbox/20261121-netease-mini-player-*`(AGENTS 规则 12, 不在项目里深挖)。
**2026-11-21(插件平台自报, v0.33.4 发版前)重跑**: `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK** · Rust **505**(plugin provider +2 平台自报/空声明, service `sources_report_what_script_declared` +1) · 全量 `flutter test` **1480 通过 / 0 失败**(golden 21 零重出) · `dart analyze` 0 · clippy 0 · 七道 checker OK。**环境注**: 本轮首跑 `cargo test` 链接报 `rust-lld: ... libm-*.rlib: section sh_addralign is too large` = 产物损坏, `cargo clean -p libm` 后即绿(证据已交 `~/hw-stability/evidence/inbox/20261121-netease-mini-player-libm-rlib-addralign/`)。
**2026-11-21(插件日志通道, v0.33.3 发版前)重跑**: `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK** · Rust **502**(service `take_logs_groups_by_plugin_and_drains` +1) · 全量 `flutter test` **1479 通过 / 0 失败**(golden 21 零重出, `plugin_page_test` 日志段 +1) · `dart analyze` 0 · clippy 0 · 七道 checker OK。
**2026-11-21(取链歌曲上下文, v0.33.2 发版前)重跑**: `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK** · Rust **501**(plugin 65→67: `music_info_echo` 两例锁 musicInfo 字段口径) · 全量 `flutter test` **1478 通过 / 0 失败**(golden 21 零重出) · `dart analyze` 0 · clippy 0 · 七道 checker OK。
**同轮补记(2026-11-21, 插件页音源路由段落地后, v0.33.1 发版前)**: 只动 Dart ⇒ 未重跑 Rust 门; 全量 `flutter test --exclude-tags network` = **1478 通过 / 0 失败**(golden **21** 张零重出) · `dart analyze` **No issues found** · `dart format` 只格式化改动文件(干净) · 七道 checker 全 OK。
**同轮环境注**: 上一轮本车道因宿主机 ENOSPC(hw-stability 的 `pcache-guard` 把 `/proc/*/maps` 写成 154 GB)失败, 非代码问题; 本轮复跑即全绿, 磁盘 78%。
Rust **325** 通过 / 0 失败 · clippy **0** · 格式门干净 · 全量 `flutter test` **1289 通过 / 0 失败**(golden **20** 张) ·
`dart analyze` **0** · Kotlin 单测 **10** 通过 / 0 失败 · `lintDebug` **0 error / 9 warning** · 四道 checker(含 `sheet-entry` 待迁 0) OK。
(删掉「存为歌单」面板 5 例 + controller 2 例, 新增提示/live-sync/定位/行高 7 例)。
本批数字变化: v0.21.0 之后 Dart **1106→1124**(托盘关闭 lane `desktop_close_behavior_test.dart` 18 例) → **1124→1128**
(settings codec 4 例) → **1128→1130**(播放条 seek 排队 8 例重写, +2); Rust 未动(仍 313)。
golden 只重出 recommend 2 张(8/12 二分取消后日推预览行左移 4dp、行矮 8dp) · 新增设备级门 `androidTest`(模拟器, 手工)。




| 门 | 结果 |
|---|---|
| `cargo test --offline --workspace --exclude ncm-api-rs` | **640** 通过 / 0 失败(2026-11-29 实测; domain **50** + playback **62** + **plugin 80**(lib 28 + integration 51: sandbox 20 + provider 16 + storage_file 7 + policy_public_api 4 + worker_limits 4) + plugin doctest 1 + provider **1** + service **433** + ffi **14** = 640; 564→613 = v0.41.9~v0.43.0 各轮判据用例: 缓存写后失效/TTML 裁剪节流/ThreadedSource/首帧主题/`_none` 目录补建/TTL 分档/响度上限/`cached_path`/端点三连归并/内嵌 lrc; 旧口径 564 = 2026-11-25 审计批次 13 个 P1 的判据用例(R1 并发写/2 响度表/3 下载单飞/5 渐进起播 5 例 + service/plugin/ffi 各若干) + L2 的 LRC 对等; 历史演进: 467→499 = 插件路由层(service +23 路由/回落判定, ffi +3 路由模式导出, plugin +2) + LX 兼容层(plugin +4: sandbox 17→20 / provider 6→7) → 501 = 取链上下文(plugin +2: `music_info_echo` 锁 musicInfo 字段口径) → 542 = 切片 A2 判定快照 + 桌面淡入包络 |
| `ncm-plugin` 门禁归属(§7.9) | **已并回主门禁**(2026-11-20 切片 2 第一步起 `rust-lint`/`rust-test` 不再 `--exclude`; 独立门 `rust-plugin` 删除, 口径只留一份)。**平台范围**: `service -> plugin` 依赖只在 `cfg(not(target_os = "android"))` 生效(rquickjs-sys 0.12.2 无 Android bindings), Android 构建不含插件 |
| `cargo clippy --workspace --all-targets -- -D warnings` | **0 warning** |
| `cargo fmt --all -- --check` · `dart format --set-exit-if-changed lib test` | 干净(两道格式门) |
| `flutter test --exclude-tags network`(全量, 含 golden) | **1769** 通过 / 0 失败(golden **21** 张零重出; 2026-11-29 实测; 1588→1769 = v0.41.9~v0.43.0 各轮用例, 主要为封面档位/图片缓存预算/歌词来源与内嵌 lrc/日推清理/横滑条实测高/对话框键盘避让/面板提示可见性/底部 inset 归属/播客嵌入闸门; 2026-11-25 旧口径; 历史上 10 skip 全是 `ui/test/lyric_source_rust_parity_test.dart` —— 拿不到 `core/target/debug/libncm_ffi.so` 时整组 skip, 不是失败)  演进: 1123 → 1148 → 1163 → 1205 → 1243 → 1289(v0.26.0 夜间三车道) → 1293(v0.26.1 补测) → 1299(§12.6 按域 diff 通知 6 例) → 1320(S4 主从分栏 +21 例) → 1322(U-08 真壳首帧回归 +2 例) → 1372(v0.28.0 四车道) → 1401(用户反馈三提交) → 1464(v0.29.0) → 1467(v0.30.0) → 1467(v0.31.0: 纯重构/迁移, 零新增用例) → **1475**(v0.32.0 插件管理页 +8) → **1478**(v0.33.1 音源路由 +3) → **1479**(v0.33.3 日志段 +1) → **1480**(v0.33.4 平台自报 +1) → **1482**(v0.34.4 插件导入 +2) → **1550**(v0.39.0) → **1588**(v0.40.0: 13 个 P1 判据 + 歌词对等 7 例 + D06 回流, 见 [`audit/2026-11-25-full-audit.md`](audit/2026-11-25-full-audit.md)) |
| `./gradlew :app:testDebugUnitTest`(`ci-gates.sh android-unit`, 已进 `verify`) | **35** 通过 / 0 失败(2026-11-29 实测; `LoginCookiePolicyTest` 5 + `AudioFocusPolicyTest` 7 + `AudioBufferPolicyTest` 3 + `VolumeHandoffPolicyTest` 3 + `EqProfileParserFixtureTest` 3 + `FadePolicyTest` 7 + `MvAudioFocusPolicyTest` 4; EQ 三端共享夹具 + MV 音频焦点 + 缓冲水位 + 登录 cookie + 淡入曲线, 均不碰设备) |
| `ci-gates.sh android-instrumented`(`connectedDebugAndroidTest`, 需模拟器; `NCM_INSTRUMENTED=1` 才进 `verify`) / 可选 `android-test-emu`(钉 emulator-5554, 必须显式调用) | **6 例 → 5 通过 / 1 skip**(`NotificationSlotsTest` 3: 渠道 + 5 个 action 槽位 + 状态回推; `NotificationClickTest` 3, 其中 1 例 assume-skip —— 通知点击被 BAL 拦, 需真人开 App 才补执行)。**2026-11-19 复核**: a34(emulator-5554, SDK 34)连跑两轮均 **0 失败**, 用例 **15.9s** / 任务 **23–25s** |
| `./gradlew :app:lintDebug`(`ci-gates.sh android-lint`, **已进 `verify` + GitHub CI 阻塞门**) | **0 error / 10 warning**(全是依赖版本提示)。2026-11-18 清零: 66×media3 `UnstableApi` 收口到类级 `@OptIn`/`@UnstableApi` + 1×`GestureBackNavigation` 迁到 `OnBackPressedDispatcher`; 仍未用 baseline 掩盖 |
| `ci-gates.sh desktop-smoke`(`NCM_DESKTOP_SMOKE=1` 才进 `verify`; 需现成 release bundle) | **PASS / 0 FAIL / 0 SKIP, 26 项 OK, 61s**(2026-11-18 本机实测): 启动+数据目录+`identity.json`+WM_CLASS+几何+单实例+SIGTERM · **⑦ 关闭行为三例**(默认退出 / 托盘降级 / 有宿主时 unmap + SecondaryActivate 恢复) · **⑧ 交互级**(windowfocus 回读 + XTEST 按键 4 次 + 播放条 4 次点击 + 缩窗 640x480/320x240/还原, 每步断言存活且几何·标题·Map State 不变, 主窗口仍 1 个, 日志无崩溃痕迹) |
| `dart analyze` | **0 issue**(error / warning / info 全清) |
| `ci-gates.sh golden-line`(**2026-12-13 新门**, 已进 verify / ci.yml / release.yml / pre-push) | **PASS 11 项指标 · FAIL 0 · WARN 4**(`python3 tools/golden-line.py check`; 计数是静态可数的代理值): 接线完整性(门禁子命令必须有真调用方 / FFI 导出必须有 UI 入口或白名单带理由 / docs 根索引完整) + **回归棘轮**(Rust #[test] 666 · Dart 用例 1943 · Kotlin @Test 35 · golden png 21 · 已接入 endpoint 136 · 死出口 ≤9 · token 例外 ≤19 只许跌)。基线 `tools/golden-line.baseline.json` 由 git 审; 改基线必须写理由。历史回放: `python3 tools/golden-line.py history` 逐 release tag 打表并标 `↓`(2026-12-13 实测 v0.49.4→v0.49.6 两处掉数 + 死出口 6→7→9) |
| `ci-gates.sh static-invariants`(**2026-12-14 新门**, 已进 verify / ci.sh / ci.yml / release.yml) | **OK + `--selftest` 12 类夹具 / 18 条负控**(`bash tools/check-static-invariants.sh`; 全仓 ≈1s): R1 同 crate **祖先同名** static(遮蔽, b0a8778 的 `DATA_DIR` 形态; 兄弟同名放行 —— 真仓 `WRITE_LOCK`×2 即此类)· R2 `gtk_window_maximize` 只在 `first_frame_cb`(phosh 永不出首帧)· R3 `flutter build apk` 必须同带 `--split-per-abi`/`--target-platform`(ABI versionCode 偏移); 三条都是「只在对的机器/产物上暴露」的历史回归, x64 CI 以前全绿 |
| `tools/check-write-guard.sh` | OK(测试不触网/不直连写接口) |
| `tools/check-tokens.sh --strict` | **OK**(间距/圆角/字号 0 越界, 例外必须写 `// token-ok: 理由`) |
| `tools/check-row-padding.sh --strict`(`ci-gates.sh row-padding`, 已进 `verify`) | **OK**(25 处行留白 / **3 个**具名口径 + 纵向只允许 0/6; 具名工厂 `SongRow.xxx(` 也计入 —— 数量比 C 步前少 2 处是因为同构参数收进了工厂, 见 2026-11-17 两个小节) |
| `tools/check-docs.sh`(`ci-gates.sh docs`, 2026-11-19 新门, 已进 `verify`) | **PASS**: 相对链接死链 **0** · `docs/` 根未进索引 **0** · 白名单命中 **0/0**。扫描范围 = `docs/**/*.md` + 仓库根所有 `*.md`(锚点丢弃, 只校验文件部分); `docs/archive/**` 只查链接不强制进索引 |
| 接口覆盖 | **136/137**(`bash tools/api-coverage.sh` **2026-12-13 复算**; 唯一未接入 `vip_sign_info` 是**有意弃用**, 见 v0.12.5 小节)。FFI 导出 **186** 里 **6 个**无 UI 入口, **全是有意保留**的宿主口(cache_stats / cloud_song_url / consent_plaintext_storage / eq_profile_normalize / player_tuning / local_recent_songs)。同日 `golden-line` 查出并删掉 3 个 v0.49.x 起就零 UI 调用的重复导出(comments_sorted / podcast_programs / song_like_state, provider 能力保留), **189→186 / 9→6**。**2026-12-13 修了口径漂移**: 脚本此前读 `src/netease.rs`(v0.49.0 R2 后只剩兼容层), 静默统计成 **0/137** 而文档一直照抄历史数字; 现在扫整个 `ncm-service/src` + 自带非空性自检(endpoint 有货而命中 0 ⇒ 退 3), 并新增 `--json`/`--root`。历史: 2026-11-20 修 FFI 侧只收 `api/*.rs`(曾退化成「2」); 2026-11-18 修入口判定(类型名顶替)并删 3 条真死出口(161→158 / 9→6)。逐条去留见 `docs/api-coverage.md` |

凭据落盘 0600 文件骨架 + 系统钥匙串(Android Keystore / Linux secret-service / Windows DPAPI)。

**版本时间线**:

| 版本 | 日期 | 里程碑 |
|---|---|---|
| **v0.46.0** | **2026-12-02** | **图标椭圆角 + 内部瘦身**: ① `tools/gen-icon.py` 新增 `ICON_SCALE=0.86`(图标本体占画布 86%, 四周透明留白) 与 `CORNER_R` 210→300(30% 设计网格); 桌面/`.ico` 之前走 `opaque_corner=False` 分支**完全没有圆角遮罩**(Linux/Windows 一直是贴边方片), 现两条分支共用同一遮罩, 桌面保留抗锯齿 alpha; 自适应图标(API 26+)保持全幅 —— 形状归 launcher 遮罩, 留白会被裁掉; ② **ncm-cli 拆分**: `core/crates/ncm-cli/src/main.rs` 1818 行 → 122 行(usage + 分派表 + main), 新增 `cmd/{auth,search,song,lyric,comment,playlist,radio,user,cloud,vip,misc}.rs`, `song/` 与 `search/` 再各拆成 5 个与 3 个文件(单文件 ≤183 行); 纯搬移判据: 二进制字符串字面量多重集 509=509 零增零减、`fn` 名集合零丢失、64 条子命令名 diff 为空、usage/未知命令/参数错误三条输出逐字一致; 顺手收敛三处逐字重复的 `ApiClient`+cookie+device_id 注入块为 `cmd::vendor_client()`; ③ **FFI 归并**: `feed_events`(与 `feed_page` 服务端实现逐字相同)与 `follow_counts`(与 `ProfileDetail.follows/followeds` 同义, UI 零真实调用)两个导出删除, 185 → 183; codegen 复核 = 生成 wire 函数 177→175 且丢失项正好是这两个; `follow_counts` 的 provider 能力与 `FollowCount` DTO 保留; ④ **CLI 命令面**: `search-mv` 并入 `searchall --mv`(两者原本调同一个 `p.search_all`), 64 → 63 条; `url`/`play` 抽 `cmd::song::fetch_stream`; `cmd/mod.rs` 登记三处 `vendor_client()` 直连是故意的排障通道; ⑤ **UI**: `mine_view::_loadRecent` 删掉重复的 `catch→localRecentSongs`(Rust 侧 `recent_songs` 内部已回落); ⑥ **文档/工具**: `tools/api-coverage.sh` 统计前剥离 Dart 注释(此前注释里的 `rust.feedEvents)` 把死导出算成有入口), `docs/api-coverage.md` 数字与不存在的 `song_url_v1` 一并改正; PROGRESS/README 版本与用例数刷到实测值, THIRD_PARTY 补随包字体与 `material_ui`/`cupertino_ui`, `docs/audit` 两篇零引用报告归档; 删 `tools/diag-worker/node_modules`(228 MB)、`.pi/memory/fabric-runs/`、`ui/test/failures/`(3.4 MB); **门禁(编排者独立跑)**: `tools/ci-gates.sh verify` = **EXIT=0 ALL GATES OK** —— Rust **640** · Dart **1800** · golden 零重出 · clippy `-D warnings` 0 · `dart analyze` 0 · `dart format` 干净 · android-unit/android-lint 绿(0 error/10 warning) · 六道 checker + icons `--check` 15/15 · docs-gate PASS |
| **v0.45.6(已发 2026-12-02)** | **2026-12-02** | **播放条三处排版 + 原创音乐图标 + 虚拟屏迁移**: ① 手机窄档播放条改为 **7 个等宽槽位**(封面/红心/上一首/播放/下一首/播放顺序/队列), 槽内居中 ⇒ 均匀等距且播放键是第 4/7 个、与条中心偏差 ≤1.5dp(用户口径「播放键居中, 左右是切歌, 最右是播放列表」; 多出来的红心/播放顺序拆到播放键两侧); ② 进度条盒高 `kProgressHitHeight` **48 → 32**(轨道仍 2dp+10dp 拇指, 上下各 15dp 仍是真命中带), 播放条总高 98 → 82; ③ 换掉 Flutter 默认 logo: 新增 `tools/gen-icon.py`(Pillow 自绘原创音符标, 4× 超采样), 重出 Android 5 档 mipmap / Windows `.ico`(7 帧) / packaging 两处 256px, `--check` 可复现; ④ 桌面 GUI 测试腿从 `xvfb-run` 迁到 `~/bin/vscreen` 的 **`ncm-ui`**(headless sway + Xwayland): `smoke-desktop-headless` 与 `smoke-appimage.sh` 的运行期改走它, 窗口几何回归仍走 `geom-ci`(无 WM 裸 X, 按能力选后端) 并顺带修掉 `pkill -f`; 实测: `smoke-desktop-headless` **PASS 58s**(0 SKIP)、`verify-window-geometry.sh` **PASS 5/5**、`flutter test test/player_bar_*` **80 passed**、`dart analyze` 0 issue、`check-tokens --strict` OK、`gen-icon.py --check` 8/8 |
| **v0.45.2** | **2026-12-01** | **第二轮复查**(一个 UI 负责一件事 + 缓存时效): 推荐页下拉刷新真取数 / 切号串号(`accountEpoch`)/ 历史日推跟 `DailyRefresh.tick` / `AsyncView` 失败不丢内容; 缓存上限与清凭据文案补准 |
| **v0.45.1** | **2026-11-29** | **= v0.45.0 内容首发**(v0.45.0 的 tag 因 Release Tests gate 的 teardown 竞态无产物) + 测试临时目录清理改有界重试 |
| **v0.45.0** | **2026-11-29** | **下载续传 + 曲目层账号缓存**: `<part>.meta` 身份门(总长+ETag+md5)+ 206/200/416 状态机 + 收尾校验(a10); 「我喜欢的音乐」按 uid 键缓存 32 批/32MB/10min, 红心与切号即失效(a9 方案 B) |
| **v0.44.0** | **2026-11-29** | **round2 剩余项收口**: 内嵌 lrc 复用(C7②)/TTL 分档(C8)/响度上限+`cached_path`(C11)/封面档位+原图分池(C9)/端点三连归并(P0-1)/底部 inset 归属(P2-7)/播客 `embedded`(P2-11) |
| **v0.43.0** | **2026-11-29** | **缓存第二轮 + 重复逻辑归并 + 页面内 UI 相互作用**: 写后失效(C1)/LRU 淘汰(C2 C4)/图片缓存上限(C3)/封面负缓存(C10)/日推清理(C12)/歌词来源入键(C7①); `InlineError`+`MessageUserRow`+`SettingsPageList` 三处同构收敛; 面板内提示宿主、私信键盘避让、头卡几何、横滑条实测高、评论徽标 |
| **v0.42.2** | **2026-11-28** | **启动首帧不再闪默认主题**: `AppSettings.load` 前移到 `runApp` 之前(取目录走平台通道兜底 `dataDirDefault()`); 判据是首帧构建日志 `settingsLoaded=true` 而不是肉眼 |
| **v0.42.1** | **2026-11-28** | **R8 + 资源压缩**: 同代码 apk 37.76→34.23 MB、`classes.dex` 12.80→2.78 MB(−78.3%), 两端实机/桌面冒烟验收 |
| **v0.42.0** | **2026-11-28** | **播放线程模型**: `ThreadedSource` 把解码/读盘/等下载移出 cpal 回调线程(`sync_channel(4)` 推 1024 帧块, 弱网切歌不再像卡住); 请求层 `cached_body` 白名单入口 |
| **v0.41.11** | **2026-11-28** | **锁/性能收口**: 锁争用审计 14 条(Dart/Kotlin 5 条全落) + Flutter 5 项 + ABI 拆分/LTO/三道门; 明确「Core 锁内不做钥匙串/fsync」纪律 |
| **v0.41.10** | **2026-11-28** | **只读缓存命中不再深拷贝**: `ReadCache` 存 `Arc<Value>` + 条数/字节双预算(24MB) |
| **v0.41.9** | **2026-11-28** | **详情页封面几何成组 + 切面淡入 + 缓存审计 5 项**(取色缩略图/字节上限/白名单扩容/直链复用/歌词 LRU) |
| **v0.41.8** | **2026-11-26** | **Linux 二级页不再闪**: 导航常驻 + FadeForwards 220ms + 播放条按实测宽; 两端交互审计 10 条; Release 首次全绿(8 产物) |
| **v0.41.7** | **2026-11-26** | 宽屏播放条音量入口(与精细音量同一份状态) + MV 旋转重算画面 |
| **v0.41.6** | **2026-11-26** | 两端交互审计批修复: 系统栏图标随主题/edge-to-edge insets/通知权限出路/窗口几何记忆/播放条热区 48dp/未登录出路 |
| **v0.41.5** | **2026-11-26** | 审计 P1 两条: 二级页点歌单没反应(闭包握首页 context) + 搜索页返回直接退 App |
| **v0.41.4** | **2026-11-26** | 桌面键: 空格=播放暂停(不翻页) + Ctrl+F / `/` 聚焦搜索 |
| **v0.41.3** | **2026-11-26** | 桌面 Esc 退一层(与安卓返回键同一套优先级) |
| **v0.41.2** | **2026-11-26** | 桌面推进二级页不再闪一下/重排(导航常驻 + 页转场换 FadeForwards) |
| **v0.41.1** | **2026-11-25** | 上一首跳过 VIP 时方向也往回退, 不再被弹回刚离开那首 |
| **v0.41.0** | **2026-11-25** | 官方 MV 入口 + 搜索 MV 相关性(1034) + 音频焦点语义收口 |
| **v0.40.0** | **2026-11-25** | 全仓功能审计收口: 并发写/切歌竞态/显示口径/文案 13 个 P1 全修(`audit/2026-11-25-full-audit.md`) |
| **v0.39.0** | **2026-11-24** | 日推缓存「只增不减」+ 历史日推跨天去重 + 特性公告 + 「被抢占时」三档策略 |
| **v0.38.8** | **2026-11-23** | 审计 P1 三条: vendor HTTP200+非 JSON 不再静默当成功 / friendlyError 补中性文案 / 云盘 resourceId 缺失显式报错 |
| **v0.38.7** | **2026-11-23** | 风控错误给用户可执行的出路, 不再露出 `[riskControl]` 原文 |
| **v0.38.6** | **2026-11-23** | 桌面移动形态(去应用名横栏) + 封面背景发灰修正 |
| **v0.38.5** | **2026-11-23** | -462 风控不再被吞成「服务端异常」 |
| **v0.38.4** | **2026-11-23** | 评论区补「时间」排序, 去掉单条「热门」标签 |
| **v0.38.3** | **2026-11-23** | arm64 Linux 可用(DATA_DIR 遮蔽/淡入只在恢复/随包 CJK 字体) |
| **v0.38.2** | **2026-11-23** | 安卓淡出状态面 F6/F7 修正 + 续播位置健壮化 |
| **v0.38.1** | **2026-11-22** | 安卓淡入淡出重做 + 歌单/播客详情入口收口 |
| **v0.38.0** | **2026-11-21** | 二级入口菜单/长按右键 + 详情页常驻搜索 + 他人常听如实展示 |
| **v0.37.0** | **2026-11-21** | 他人主页「常听」+ 设置页 IA 拆二级页面 |
| **v0.36.4** | **2026-11-21** | 登录面三条(登录页只清凭据 / Cookie 教程 / 假占位) |
| **v0.36.3** | **2026-11-21** | 安卓淡入被随后的 configure 打断修复 |
| **v0.36.2** | **2026-11-21** | 猜你想搜只保留上游默认词(不再用联想词扩池) |
| **v0.36.1** | **2026-11-21** | 插件隔离二期 A2: 路由判定改用快照 |
| **v0.36.0** | **2026-11-21** | 插件隔离二期 A: 宿主锁面收敛(FFI 不持 Core 锁做装载) |
| **v0.35.0** | **2026-11-21** | 插件调用面加固(有界队列 + 同曲取链合并 + 取链独立 4s 预算) |
| **v0.34.4** | **2026-11-21** | **插件导入(粘贴脚本文本)**(README §4 第 2 项的第一步):…(明细见 git 历史与本文件归档) |
| **v0.34.3** | **2026-11-21** | **Android 插件宿主设备侧验收**:…(明细见 git 历史与本文件归档) |
| **v0.34.2** | **2026-11-21** | **Release 构建 job 的 libclang 修正**: `release.yml` 的「Build Android + Linux assets」/「Build Linux arm64」两处 apt 列表由 `clang` 改为 `clang libclang-dev` —— `clang` 包不带 `libclang.so`, 而 Android 目标的 bindgen 必须有它(`android-bindgen-env.sh` 会明确报「找不到 libclan…(明细见 git 历史与本文件归档) |
| **v0.34.1** | **2026-11-21** | **Android 接线的 CI 修正**:…(明细见 git 历史与本文件归档) |
| **v0.34.0** | **2026-11-21** | **Android 插件宿主(四端统一)**(用户拍板走评估文档推荐路径 b):…(明细见 git 历史与本文件归档) |
| **v0.33.4** | **2026-11-21** | **插件平台自报(上游 LX `inited` 握手回传)**(审计补齐清单 #8): `ScriptEngine::declared_sources()` 从 `__lxSends()` 抽 `inited.data.sources` 的 key(去重+字典序, 形状不对给空不报错) → `Provider::declared_sources()` 默认空方法 + `ScriptProvider` 覆盖 → `PluginHost::sources()`(BTreeMap<…(明细见 git 历史与本文件归档) |
| **v0.33.3** | **2026-11-21** | **插件日志通道到 UI**(切片 3 波次 2 G): `ncm_provider::Provider` 新增默认 `take_logs() -> Vec<String>`(内置 provider 恒空) + `ScriptProvider` 覆盖(取走语义, 原 inherent 方法迁到 trait impl); `PluginHost::take_logs()` 遍历注册表按插件 id 分组、空组丢弃, `Core::plugin_take_logs()` 转发; F…(明细见 git 历史与本文件归档) |
| **v0.33.2** | **2026-11-21** | **取链带上歌曲上下文**(切片 3 波次 2 F): 新 `ncm_provider::SongUrlMeta{name,singer,album_name,album_id,interval,song_mid}` + `SongUrlRequest::with_meta`(`SongUrlRequest` 由 Copy 改 Clone; 取链闭包改影子引用捕获); `ncm-ffi::song_url` 加 `name/singer/album_name/interval…(明细见 git 历史与本文件归档) |
| **v0.33.1** | **2026-11-21** | **插件页「音源路由」段**(切片 3 波次 2 E): 设置 → 关于 → 插件里新增路由选择 —— `auto`(只有一个可用插件时用它, 多候选不一致回落内置)/ `builtin`(只用官方接口)/ `plugin:<id>`(优先某插件); 每能力两条只读判定行(`songUrl`/`search` 的 target · reason · detail, 来自 `plugin_route_plan` 纯判定); 写操作复用页内 `_run`(串行 + 重取数 + t…(明细见 git 历史与本文件归档) |
| **v0.33.0** | **2026-11-21** | **插件路由层接进产品链路 + 插件 LX 兼容层核心**(两车道):…(明细见 git 历史与本文件归档) |
| **v0.32.0** | **2026-11-20** | **插件宿主切片 2 收口 + §7.8 全收口**(两车道并行后合并):…(明细见 git 历史与本文件归档) |
| **v0.31.0** | **2026-11-20** | **审计 §7.7 第二刀 + §7.8 第一批 + 插件宿主切片 2 第一步**(三车道并行):…(明细见 git 历史与本文件归档) |
| **v0.30.0** | **2026-11-20** | **审计 §7.7 第一步 + 扫码登录口径**:…(明细见 git 历史与本文件归档) |
| **v0.29.0** | **2026-11-20** | **用户 8 条反馈 + 架构审计 §7 落地批**(9 条并行车道):…(明细见 git 历史与本文件归档) |
| **v0.28.0** | **2026-11-19** | **用户 12 条反馈批**(四车道):…(明细见 git 历史与本文件归档) |
| **v0.27.1** | **2026-11-19** | **U-08 收口**: 真壳首帧不再 `setState() called during build` —— `HomeWiring` 的两个 `ValueNotifier` 槽位(动作宿主/播放条回调)**一律帧后投递**(壳层 `ContentWidthLimit` 是 LayoutBuilder, 页面建树落在 layout 阶段), `_clearSlots` 对称帧后再清; 回归 `test/app_shell_first_frame_test.dart` 2 例…(明细见 git 历史与本文件归档) |
| **v0.27.0** | **2026-11-19** | **横屏双列 S4(方案 B 主从分栏)**: `detailPaneSlot` + `openDetail` 统一入口(**右栏不是路由**, 故 `pageDepth`/`modalRouteOpen`/`dismissAllPopups` 登记面零改动, 不加嵌套 Navigator); 歌单详情 `embedded` 形态; 返回键新层级 `closeDetailPane`(宽档只清右栏 / 窄档 pop, 两语义各有用例); 选中态用外框而非第二套行高亮; 840 …(明细见 git 历史与本文件归档) |
| **v0.26.4** | **2026-11-19** | **音源插件宿主切片 1(不接产品)**: 新 crate `ncm-plugin` —— rquickjs 0.12.2 宿主 + lx 兼容层(`lx.on/request/log/storage/utils`)+ 沙箱预算(8s interrupt / 32MB / 512KB 栈 / 8 请求)+ 逃逸面断言 + `ScriptProvider` 实现既有 `Provider`(未注册路由, 不进 `ncm_ffi`/APK)。红→绿实证(死循环与内存炸弹先红后绿)。Rust **347→368** |
| **v0.26.3** | **2026-11-19** | **云盘上传 400 修复**(用户报「安卓端上传任意音频都是上传识别失败, internal code 400, songid=0」): 根因 `/api/nos/token/alloc` 的 `resourceId` 是**数字**(如 84382086772), 旧代码用 `str_of` 只认字符串 ⇒ 传给 info/v2 的 resourceId 是空串 ⇒ 服务端回 `{"code":400,"songId":"0"}`; 顺带修 check 的 `songId…(明细见 git 历史与本文件归档) |
| **v0.26.2** | **2026-11-19** | `tools/smoke-appimage.sh` 修相对路径假 FAIL(`APPIMAGE=dist/xxx.AppImage` 文档写法在 cd 之后失效); 用真产物 v0.26.1 AppImage 实测 PASS/39s |
| **v0.26.1** | **2026-11-19** | 补播放条取链提示的渲染级回归(4 例) —— 纯测试提交, 产物与 v0.26.0 等价; Dart **1293** |
| **v0.26.0** | **2026-11-19** | **夜间三车道发版**:…(明细见 git 历史与本文件归档) |
| **v0.25.0** | **2026-11-18** | 双列 **S2**(播客详情 300-12-528 + 1280x720 golden) · **U-03** 统一浮层入口 `showAppSheet`(31 处 + `check-sheet-entry` 门) · 生命周期守卫 **U-05/06/07**; Dart 1243 |
| **v0.24.0** | **2026-11-18** | 用户 4 条反馈(桌面播放条去队列排位 / 关注页横条按可用宽自适应 + 点击语义统一 / 刷新合并 / 桌面滚轮到顶刷新) + **AppImage 冒烟脚本** + 双列 **S0/S1**(歌单详情双列) |
| **v0.23.0** | **2026-11-18** | 用户 10 条反馈: 播放条三档文案 / EQ 导入先走 Rust 校验 + 图表 +15% / **Linux 托盘 7 项播放控制** / **定时关闭**(立刻·播完这首) / 字号滑块落点对齐 / Android 省略「关闭主窗口时」 |
| **v0.22.1** | **2026-11-18** | **U-01** 切页收起全部浮层(单一入口 `dismissAllPopups`) + **U-02** 队列面板不再误关确认框 + **U-04** MV 双音源(暂停歌曲 + 音频焦点) + FFI 死导出 -3(161→158) |
| **v0.22.0** | **2026-11-18** | 宽屏三档响应式(断点 + 内容限宽 + 宽档 NavigationRail, 弹层留白随遮罩压暗) + `api-coverage` 门假绿修复(6→9) + 死码清账 51 行 + 删 `cupertino_icons` |
| **v0.21.0** | **2026-11-17** | **用户 6 项反馈批**: ① Android 逐字歌词高光行贴左(`TextPainter` 只给 maxWidth) ② Linux 播放条宽屏留白/控件间隔 ③ 未登录时推荐页不再暴露 `[auth] Unknown error`(登录态门 + `friendlyError` auth 分支) ④ Linux 登录弹层切 tab 自动收起 ⑤ PC 网页登录风控**静态分析报告**(5 条差异, 未改登录码) ⑥ 超长当前行歌词横向自动滚动(复用唯一跑马灯内核); Dart **1089→1106**, golden 未变 |
| **v0.20.1** | **2026-11-17** | **反馈批**(两条用户反馈 + 两处平台缺口): ① 歌词高光行 18→16sp 且两种行都居中(修「换行时左右瞬移」) ② 冷启动恢复/进详情页**主动预取**歌词(不再干等「信息不可用」) ③ **AppImage 首启集成到应用菜单** ④ `ci-gates.sh` 新增 `android-instrumented`(a34 3/3) 与 `desktop-smoke`(xvfb+dbus 无头冒烟); Dart **1075→1089** |
| **v0.20.0** | **2026-11-17** | **四车道批**: P-18 后半(application-id 统一 + 数据目录一次性迁移)· P-10 方案 B(渐进期 seek 登记 + 下载完成换源重建解码器)· 列表行 C 级收尾(8/12 二分取消 + 纵向 pitch + SongRow 工厂)· P-11 第一步(首个 `androidTest` + `notif-slots` 断言脚本); Rust **300→313** / Dart **1061→1075** |