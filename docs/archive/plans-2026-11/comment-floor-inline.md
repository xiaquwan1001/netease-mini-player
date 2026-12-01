# 评论区楼层内联回复预览

## 现状勘察（2026-11-11）

- `ui/lib/src/comment_thread.dart`（1157 行）：
  - `_CommentTile` 只有 `onOpenReplies`（一个入口干两件事：看回复 + 写回复），按钮文案「回复 N」。
  - `_RepliesSheet` 楼层面板：列表 + 底部输入框，`_send` 成功后 `Navigator.pop(true)`，外层 `_openReplies` 给父评论 replyCount+1。
  - `CommentRepliesLoader loadReplies(parentId, limit)` 已支持 limit。
  - `retryNetwork` 只对 `[network]` 前缀错误重试；预览拟不走它（best-effort 快速失败）。
- 测试波及面（改「回复 N」→「回复」必挂的断言）：
  - `comment_thread_test.dart:60` `expect(find.text('回复 2'))`、`:88` `tap(find.text('回复 1'))`；且该测试 `repliesLoaded==1` 断言会因预览先拉一次变 2。
  - 其余 CommentThread 测试（attribution/compose/delete/b2_keyboard）都注入了 loadReplies 或 replyCount==0，安全。
  - 窄屏测试范式：`MediaQuery(data: MediaQueryData(size:..., textScaler: TextScaler.linear(1.25)))` 套在 Scaffold 外（marquee/album_preview 已有先例）。

## 设计决策

- 预览调度：每个 replyCount>0 的父评论拉 1 页（limit=4），队列 + 并发上限 2，失败静默进 `_previewFailed`（不弹错不重试）；整页 `_reload` 用 gen 计数作废在途响应并清缓存。
- 选取规则（写进注释与测试）：名额 K = replyCount>=3 ? 2 : 1；候选按点赞降序、同赞保持接口时间序（index 稳定排序）；刚回复过的楼层兜底带 timeMs 最新一条（挤掉赞最低位次），保证「发了看得见」。
- 动作拆分：预览行点击 = 展开详情；「回复」按钮 = 打开面板且 autofocus 输入框（`focusComposer` 参数，不动 _send 发送逻辑）；「展开全部 N 条回复」独立入口，不依赖预览成功。
- 回复成功后：保留现有 replyCount+1 逻辑，追加 `_refreshPreview`（丢缓存重拉 + `_justReplied` 标记）。
- 测试文件：新增 `ui/test/comment_reply_preview_test.dart`（5 例：2 条预览+展开入口可见 / 点展开开面板 / 点回复进写回复含焦点 / 预览失败不报错 / 300dp+1.25 不溢出 + 发回复后预览立现）；分步 pump 不用 pumpAndSettle。
- 纪律：只改 comment_thread.dart + 新增测试 + comment_thread_test.dart 两处波及断言的最小修正；不动 Rust/FFI、feed_*、_send/_reply/_submitComment。

## 进度

- [x] 骨架落盘
- [x] 预览加载 + 前 K 条内联渲染 → 单测（comment_reply_preview_test 2/2 过）
- [x] 展开全部入口 + 回复/展开拆分 → 代码落盘，新测试 8/8 过（含展开/回复拆分/焦点/失败静默/发后立现/300dp+1.25）
- [x] 既有测试断言修正（comment_thread_test 回复 N 两处 + repliesLoaded 计数；评论相关 6 文件 20 例全过）
- [x] 全量门禁：flutter test --exclude-tags network **565 例 0 失败**；dart analyze **0 error / 0 warning / 42 info（=门禁上限，其中 7 条已从我的新文件修掉，其余全为存量）**

## 终稿要点（2026-11-11）

改动清单（只有 3 个文件，git status 已核实未碰 feed_* / Rust）：
- `ui/lib/src/comment_thread.dart`：预览调度（`_schedulePreviews/_pumpPreviews/_fetchPreview`，limit=4、并发 2、gen 作废、失败静默进 `_previewFailed`）；`_previewFor`（K=replyCount>=3?2:1，赞降序稳定排序，`_justReplied` 楼层兜底 timeMs 最新一条挤掉赞最低位次）；`_CommentTile` 增 `previewReplies/onExpandReplies/onReply`，删 `onOpenReplies`；「展开全部 N 条回复」独立入口（不依赖预览成功）；「回复」按钮=写回复（面板 `focusComposer` autofocus）；`_openReplies` 发送成功后 `_refreshPreview` 重拉。
- `ui/test/comment_reply_preview_test.dart`（新增，8 例）：top2/条数规则、点预览=详情、展开入口、回复直进写回复（焦点断言）、失败静默、发后立现、300dp+1.25 不溢出。
- `ui/test/comment_thread_test.dart`：仅 2 处断言适配（回复 2→回复+展开入口、回复 1→回复、repliesLoaded 1→2 注明预览消耗）。
- 未动：`_send/_reply/_submitComment` 发送逻辑一行未改；`_RepliesSheet` 只加 focusComposer/autofocus。

DONE

## 落盘记录

- 2026-11-11 小步1：comment_thread.dart 加预览调度（limit=4、并发2、gen 作废、失败静默）+ `_previewFor`（K=replyCount>=3?2:1，赞降序稳定）+ tile 行内渲染；新测试 2 例过。
