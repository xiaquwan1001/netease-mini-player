part of 'comment_thread.dart';

typedef CommentPageLoader = Future<rust.CommentPage> Function(
  int limit,
  int offset,
);

/// 「时间」档加载器(新版评论端点, 可注入): 按 pageNo + cursor 翻页.
///
/// 与 [CommentPageLoader] 分开是因为这条路的翻页参数是**两个**: `page`(从 1 起)
/// 和 `cursorMs`(上一页最后一条的 time, 13 位毫秒; 第一页传 0)。服务端文档要求
/// sortType=3(时间)的非首屏带 cursor —— 用 offset 表达不了(且 u32 装不下毫秒)。
typedef CommentLatestLoader = Future<rust.CommentPage> Function(
  int limit,
  int page,
  BigInt cursorMs,
);
typedef CommentLikeHook = Future<bool> Function(BigInt commentId, bool liked);
typedef CommentRepliesLoader = Future<rust.CommentPage> Function(
  BigInt parentId,
  int limit,
);
typedef CommentReplyHook = Future<bool> Function(
  BigInt commentId,
  String content,
);
typedef CommentDeleteHook = Future<bool> Function(BigInt commentId);

/// 发表顶层评论: 完全复用 [CommentReplyHook] 的形态 —— commentId 传
/// [BigInt.zero] 表示"评论整个资源"(网易云 comment_reply 接口 commentId=0 即顶层评论),
/// 所以这条链路不需要新增任何 FFI。
typedef CommentSendHook = CommentReplyHook;
