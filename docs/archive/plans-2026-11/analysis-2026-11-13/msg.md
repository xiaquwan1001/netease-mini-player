# 消息中心分析（角标/私信/@我/评论回复是否只读）

> 2026-12-09 校订: 下文路径按迁后位置书写（`ncm-service` 的 `netease` 模块 2026-11 已拆到 `content/netease/`, 评论/社区在 `social/`）, 行号仍是当时的读数。

日期: 2026-11-13  |  只读分析, 未改任何源码
范围: ui/lib/src/mine_view.dart、ui/lib/src/messages_page.dart、core/crates/ncm-ffi/src/api.rs、core/crates/ncm-service/src/social/community.rs / comment.rs、core/vendor/ncm-api

## 1. 「我的」页消息角标实现与文字化改造点

**现状**：MessageEntryCard（mine_view.dart:779-853）用 rust.messageCounts()（FFI: core/crates/ncm-ffi/src/api.rs:2694，DTO MessageCountsDto{private,notices,comments,forwards,total}，api.rs:2684）拉未读数。
- 红色数字角标 = Material Badge 包住图标（mine_view.dart:828-832）：
```dart
leading: Badge(
  isLabelVisible: (counts?.total ?? 0) > 0,
  label: Text('${counts?.total ?? 0}'),
  child: const Icon(Icons.forum_outlined),
),
```
- subtitle 已经是分项文字摘要（mine_view.dart:816-823）：`私信 n · 通知 n · 评论 n`（@我/forwards 目前**没进摘要**）。

**刷新时机 / 问题**：计数只在 initState 拉一次（mine_view.dart:802-804），widget 混入 AutomaticKeepAliveClientMixin（mine_view.dart:788），Tab 切走再切回**不会刷新**；从消息页返回也不刷新（main.dart:3176 的 onOpenMessages 只是 push，无返回后回调）。

**建议方案（改文字展示）**：
1. 数据来源不变（rust.messageCounts），只改 leading：去掉 Badge，换成 Icon(Icons.forum_outlined)；数字已由 subtitle 文字承担。
2. 若要「@我」也进文字摘要，在 mine_view.dart:819-822 数组补一行 `if (counts.forwards > 0) '@我 ${counts.forwards}'`。
3. 刷新时机：把 onOpenMessages 改成 async，`await showMessagesPage(...)` 返回后调用 state 的重拉方法（把 _load 提为 public / 用 GlobalKey），或改用路由返回值触发。
4. 测试注入点 load 参数已具备（mine_view.dart:782），改 UI 不影响测试。

**风险**：低。仅改展示层；注意 mine_view.dart:78 注释「未读计数(缺省走 rust.messageCounts)」需同步更新。

## 2. messages_page.dart 三类消息读写能力 + Rust API 现状

**结论：四类（私信/通知/评论/@我）全部只读**。文件头注释明确（messages_page.dart:24-26）：
```dart
/// 消息中心: 私信 / 通知 / 评论 / @我 四个页签(全部只读, 不在本 App 内回复).
```
私信聊天页底部也写死提示（messages_page.dart:361-363）：`'这里只读: 回复请到官方客户端'`。

**ncm-ffi 暴露的消息函数**（api.rs 2680-2790，均走 Capability::Message）：
| FFI 函数 | 行号 | 上游 vendor 接口 |
|---|---|---|
| message_counts() -> MessageCountsDto | 2694 | pl_count |
| private_sessions(limit, offset) | 2717 | msg_private |
| private_history(user_id, limit, before_ms) | 2735 | msg_private_history |
| message_notices(limit, last_time_ms) | ~2755 | msg_notices |
| comment_messages(limit) | 2767 | msg_comments |
| forward_messages(limit, last_time_ms) | ~2785 | msg_forwards（无游标，恒最新一页，见 community.rs:197-199 注释） |

service 实现：core/crates/ncm-service/src/social/community.rs:85-230（message_counts:85 / private_sessions:107 / private_history:127 / message_notices:150 / comment_messages:175 / forward_messages:197 / recent_contacts:~222），全部只调读接口、只做 parse_*。

**Rust 侧已有但消息页未用的写能力**（在评论线程 UI 已接入，messages_page 未接入）：
- reply_comment(thread_id, comment_id, content)（ncm-ffi api.rs:2518；service: comment.rs:58，eapi 老路 + weapi comment_reply 404 回退）
- delete_comment(thread_id, comment_id)（ncm-ffi api.rs:2631）

**缺口**：
- **发私信：vendor 无任何发送 API**。core/vendor/ncm-api/src/api/ 只有 msg_private / msg_private_history / msg_recentcontact / msg_notices / msg_comments / msg_forwards / comment_reply，没有 send/write 私信接口 → 要补需自己逆协议（weapi /api/msg/web/send 一类），vendor 锁定 commit 下属新增协议封装，风险较高。
- **私信删除会话 / 标记已读**：无对应 vendor API，未实现。
- **消息已读清除**：pl_count 是服务端计数，无清除接口。

**可填的能力与建议新函数签名**（前两个 service 已有现成方法，只差消息页 UI 接线）：
```rust
// ncm-ffi (已存在, 消息页可直接接“去回复”跳转)
pub async fn reply_comment(thread_id: String, comment_id: u64, content: String) -> Result<bool, String>;   // api.rs:2518
pub async fn delete_comment(thread_id: String, comment_id: u64) -> Result<bool, String>;                    // api.rs:2631

// 需 vendor 新增协议后再 ffi_forward：
/// 发送私信(需登录)
pub async fn private_send(user_id: u64, content: String) -> Result<bool, String>;
/// 删除一个私信会话(需登录)
pub async fn private_session_delete(user_id: u64) -> Result<bool, String>;
```

（§3 §4 见下，追加写入中）

## 3. 页面点击行为

**私信项**：ListTile onTap 走 showPrivateChat（messages_page.dart:270-275），弹出底部 Sheet 只读聊天记录（messages_page.dart:331-372）；**不再进一步跳转**。

**@我项 / 评论项 / 通知项**：_InboxTab 与 _ForwardsTab 的 ListTile **没有任何 onTap**（messages_page.dart:576-605、668-694 的 ListTile 无 onTap 字段）→ 点击无反应。复现依据：_InboxTabState.build 的 ListTile 只有 leading/title/subtitle/trailing；_ForwardsTabState.build 同样。评论回复消息里 InboxItem 也没有携带 thread_id/comment_id（api.rs:2748-2760 _InboxItem 只有 id/kind/actor/avatar_url/text/detail/time_ms），因此**想跳到被回复的评论处也没有数据**——这是 UI 之外的结构性缺口。

**点头像进个人主页：不支持**。
- 全页所有 CircleCover（会话头像 messages_page.dart:247、联系人横滑 306、InboxTab 577、ForwardsTab 672、聊天页头 349）均无手势/点击回调。
- 而项目里已有现成能力：showUserPage（user_page.dart:425，走 rust.userProfile，FFI user_profile api.rs:457）与 UserNav（user_nav.dart:19-37）。评论/动态等页面已在用（user_page.dart:413、user_list_page.dart:172）。
- 建议方案：把各处 CircleCover 包 GestureDetector/InkWell，私信与 @我 用 userId（PrivateSession.user_id / ForwardItem.user_id 已有字段），InboxTab 因 InboxItem 无 userId 需先补 parse 字段。风险低，纯 UI。

## 4. 与 .pi/memory/notes-api.md 对照：文档已写但 UI 未接入

notes-api.md 未覆盖消息域（全文无 msg/私信/未读条目），不存在「文档写了但 UI 没接」的消息类能力；反向缺口更大——**消息域协议语义完全没有沉淀进 notes-api.md**（msg_forwards 无游标、msg_recentcontact limit 客户端截断、msg_private_history before 游标等目前只写在 community.rs 源码注释里，建议补文档）。

与消息间接相关、文档已有但消息页未复用的：
- 「评论回复语义」（comment.rs eapi add/reply + 404 回退 weapi）：reply_comment/delete_comment FFI 已有，消息页评论 tab 无法直达回复（缺 thread_id），见 §3。
- 「他人主页匿名可取 user/detail/<uid>」：user_page 已接，消息页头像未接（§3）。

## 未覆盖清单
- ui/test/ 下消息相关 widget 测试未逐一核对（改动后需同步）。
- Android 端是否有通知/角标（系统层 badge）未查，本报告限 Flutter UI 层。
- pl_count 具体响应字段风控行为未实测（仅读 community.rs:85-105 实现）。
