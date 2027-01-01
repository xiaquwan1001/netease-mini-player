/// 评论线程: 列表 + 点赞 + 楼层回复 + 发回复.
///
/// 两种入口共用一套 UI:
/// - 歌曲/歌单/专辑/播客: 传 [kind] + [resourceId](内部走 rust.comments)
/// - 动态: 传 [threadId](内部走 rust.eventComments)
/// 点赞/回复统一用 CommentPage.threadId。
///
/// 拆分(2026-11-15): 状态机与入口留本文件; 行 widget → `comment_tile.dart`,
/// 楼层 → `replies_sheet.dart`, 输入区 → `composer.dart`, typedef →
/// `comment_types.dart`。五个文件是同一个库(part), 私有 `_` 符号不外泄。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../async_view.dart';
import '../comment_stats_bar.dart';
import '../cover_art.dart';
import '../error_views.dart' show InlineError;
import '../feed_share.dart' show showCommentShareSheet;
import '../format.dart' show relativeTime;
import '../layout.dart' show AppMetrics;
import '../net_retry.dart';
import '../popup_routes.dart' show dismissPopupRoute;
import '../sheet_header.dart';
import '../rust/api_all.dart' as rust;
import '../toast.dart' show showToast;
import '../state_views.dart';
import '../user_nav.dart';
import '../i18n/i18n.dart';

part 'comment_types.dart';
part 'comment_tile.dart';
part 'replies_sheet.dart';
part 'composer.dart';

/// 评论宿主类型 → 分享卡片上的类型词(用户反馈 10: 卡片要写清评论来自哪).
///
/// 与 [Comment.kind] 的取值同源: song / album / playlist / podcast / mv / dj,
/// 动态(threadId)那条路不传 kind, 由 feed_detail_page 显式给「动态」。
String commentSourceKindLabel(String kind) => switch (kind) {
  'song' => tr('歌曲'),
  'album' => tr('专辑'),
  'playlist' => tr('歌单'),
  'podcast' || 'dj' => tr('播客'),
  'mv' => 'MV',
  _ => tr('动态'),
};

class _CommentNotApplied implements Exception {
  @override
  String toString() => tr('操作未生效, 请稍后重试');
}

class CommentThread extends StatefulWidget {
  const CommentThread({
    super.key,
    this.kind,
    this.resourceId,
    this.threadId,
    this.totalHint = 0,
    this.trackCountChange,
    this.title = '评论',
    this.pageSize = 10,
    this.loadPage,
    this.loadHot,
    this.loadLatest,
    this.like,
    this.loadReplies,
    this.reply,
    this.send,
    this.delete,
    this.myUid,
    this.inset = const EdgeInsets.fromLTRB(12, 16, 12, 8),
    this.shareSourceTitle = '',
    this.shareSourceKind = '',
  });

  /// song | playlist | album | podcast
  final String? kind;
  final BigInt? resourceId;

  /// 动态评论的 threadId(给了它就不看 kind/resourceId)
  final String? threadId;
  final int totalHint;

  /// 宿主跟踪已发出的写请求：在途刷新不能重复计数，成功后才应用增量。
  /// 返回原写入结果，即使详情已退回列表，宿主也能完成回写。
  final Future<bool> Function(Future<bool> write, int delta)? trackCountChange;

  final String title;
  final int pageSize;

  final CommentPageLoader? loadPage;

  /// 热门评论加载器(不传就走 rust.hotComments). 动态评论不支持热门, 传空即可
  final CommentPageLoader? loadHot;

  /// 「时间」页签加载器(不传就走 rust.commentsNew(sort: 2)).
  ///
  /// 这条是 pageNo + cursor 两参数的分页(见 [CommentLatestLoader]);
  /// 第二页起必须带上一页末条的 time 作 cursor。动态评论不支持, 传空即可。
  final CommentLatestLoader? loadLatest;
  final CommentLikeHook? like;
  final CommentRepliesLoader? loadReplies;
  final CommentReplyHook? reply;

  /// 发表顶层评论(不传则复用 [reply] / rust.replyComment, commentId = 0)
  final CommentSendHook? send;

  /// 删除自己的评论(不传就走 rust.deleteComment)
  final CommentDeleteHook? delete;

  /// 当前账号 uid(测试注入); 不传就向 Rust 要. 决定哪些评论显示"删除".
  final BigInt? myUid;

  /// 评论区外框留白. 默认 12dp 对齐歌单详情页的曲目行(kPageRowPadding);
  /// 嵌在已有 16dp 页面边距的页面里(如动态详情)时应传 0, 否则评论每行会
  /// 比正文多缩进 12dp(用户反馈"评论区每一行前面依然有空白").
  final EdgeInsetsGeometry inset;

  /// 评论分享卡片上的出处(原动态标题, 没有标题就传正文摘要)。
  /// 长按评论打开分享面板时写进卡片与「复制评论」的文本里。
  final String shareSourceTitle;

  /// 出处的类型词(歌曲/歌单/专辑/播客/动态)。分享卡片与「复制评论」里
  /// 写成「来自{kind}《标题》」; 歌曲等宿主页面接线时传入, 动态保持默认。
  final String shareSourceKind;

  @override
  State<CommentThread> createState() => CommentThreadState();
}

/// 评论区的排序页签(2026-11-23 用户口径: 原来只有「全部/热门」, 缺时间排序)。
///
/// - [all]: 接口默认页 = 精彩评论在前 + 其后是最新评论(推荐排序, 什么都不传, 老行为);
/// - [hot]: 单独的热门评论接口(`comment_hot`), 可独立翻页;
/// - [latest]: 新版评论端点 + `sortType=3`(纯时间倒序, 不夹带精彩评论).
enum CommentSortTab { all, hot, latest }

/// State 对外公开: 详情页用 `GlobalKey<CommentThreadState>.focusComposer()`
/// 触发「去写评论」(滚到评论区 + 聚焦输入框), 见 [focusComposer]。
class CommentThreadState extends State<CommentThread> {
  final List<rust.Comment> _items = <rust.Comment>[];
  BigInt _total = BigInt.zero;
  bool _hasMore = false;
  bool _loadingMore = false;
  String? _moreError;

  /// 第一页是否已经成功落进 [_items]: 只用来决定标题旁的评论数显示
  /// (改造前这里读 _loading/_error, 那份信息现在在 AsyncView 里)
  bool _firstPageLoaded = false;

  /// 「全部/热门」页签代际: 切页签要换 [AsyncView] 的 key 重挂载重新取数
  int _modeGen = 0;

  /// 点赞/回复/删除都要用它(来自第一页)
  String _threadId = '';

  /// 评论/分享/点赞统计(comment_info_list; 动态评论接口不支持, 保持 null)
  rust.CommentStats? _stats;

  /// 发表后静默重取时，统计接口可能还没更新。保留已确认的增减，直到切换排序重新取数。
  BigInt? _confirmedCount;

  /// 当前排序页签: 全部(推荐) / 热门(只看精彩评论) / 时间(最新在前)
  CommentSortTab _tab = CommentSortTab.all;

  /// 当前账号 uid(0 = 未登录): 只有自己发的评论才给"删除"
  BigInt _myUid = BigInt.zero;

  // ---------------- 发表后定位 ----------------

  /// 刚发表成功的评论 id: 高亮一下就褪(用户找不到自己的评论会以为没发出去)
  BigInt? _highlightId;
  Timer? _highlightTimer;

  /// 每个列表项的 key: 发表后要把它滚进视野(ensureVisible 需要 context)
  final Map<BigInt, GlobalKey> _tileKeys = <BigInt, GlobalKey>{};

  final _liking = <BigInt>{};
  final _deleting = <BigInt>{};

  // ---------------- 楼层回复行内预览 ----------------

  /// 每个父评论只预取 1 页(够按点赞选出前 K 条), 并发上限 [_previewMaxConcurrent],
  /// 失败静默: 预览缺席不影响主列表, 「展开全部 N 条回复」仍可看全量。
  static const _previewLimit = 4;
  static const _previewMaxConcurrent = 2;

  final Map<BigInt, List<rust.Comment>> _replyPreviews =
      <BigInt, List<rust.Comment>>{};

  /// 预览拉取失败的楼层: 静默跳过不再排队(整页重载后清空重来)
  final Set<BigInt> _previewFailed = <BigInt>{};
  final Set<BigInt> _previewActive = <BigInt>{};
  final List<BigInt> _previewQueue = <BigInt>[];
  int _previewInFlight = 0;

  /// 换排序或整页重载时自增。翻页、预览和点赞回滚不能再写入新列表。
  int _listGen = 0;

  /// 用户刚回复过的楼层: 预览兜底带上 timeMs 最新的一条(通常就是刚发的回复,
  /// 避免"发了看不见"; 按赞排序时新回复是 0 赞会被挤掉)
  final Set<BigInt> _justReplied = <BigInt>{};

  CommentPageLoader get _loadPage =>
      widget.loadPage ??
      (limit, offset) {
        final tid = widget.threadId;
        if (tid != null) {
          return rust.eventComments(
            threadId: tid,
            limit: limit,
            offset: offset,
          );
        }
        return rust.comments(
          kind: widget.kind!,
          resourceId: widget.resourceId!,
          limit: limit,
          offset: offset,
        );
      };

  CommentPageLoader get _loadHotPage =>
      widget.loadHot ??
      (limit, offset) =>
          rust.hotComments(threadId: _threadId, limit: limit, offset: offset);

  /// 「时间」页签的加载器(测试可注入). 默认走 `rust.commentsNew(sort: 2)` ——
  /// eapi 新版评论端点(sortType=3, 纯时间倒序, 不夹带精彩评论; 老端点的
  /// sortType 被服务端忽略, 见 ncm-service 的 comments_with_sort).
  /// 翻页参数是 pageNo + cursor(上一页末条 time), 用 [CommentLatestLoader] 而不是
  /// (limit, offset) —— offset 是 u32, 装不下 13 位毫秒时间戳。
  CommentLatestLoader get _loadLatestPage =>
      widget.loadLatest ??
      (limit, page, cursorMs) => rust.commentsNew(
        kind: widget.kind!,
        resourceId: widget.resourceId!,
        limit: limit,
        page: page,
        cursorMs: cursorMs,
        sort: 2,
      );

  /// 「全部/热门」两档的加载器(offset 分页); 时间档走 [CommentLatestLoader]
  CommentPageLoader get _fetchPage => switch (_tab) {
    CommentSortTab.all => _loadPage,
    CommentSortTab.hot => _loadHotPage,
    CommentSortTab.latest => _loadPage,
  };

  CommentLikeHook get _like =>
      widget.like ??
      (commentId, liked) => rust.likeComment(
        threadId: _threadId,
        commentId: commentId,
        liked: liked,
      );

  CommentRepliesLoader get _loadReplies =>
      widget.loadReplies ??
      (parentId, limit) => rust.commentReplies(
        threadId: _threadId,
        parentCommentId: parentId,
        limit: limit,
      );

  CommentReplyHook get _reply =>
      widget.reply ??
      (commentId, content) => rust.replyComment(
        threadId: _threadId,
        commentId: commentId,
        content: content,
      );

  CommentSendHook get _send => widget.send ?? _reply;

  CommentDeleteHook get _delete =>
      widget.delete ??
      (commentId) =>
          rust.deleteComment(threadId: _threadId, commentId: commentId);

  @override
  void initState() {
    super.initState();
    _threadId = widget.threadId ?? '';
    final injected = widget.myUid;
    if (injected != null && injected != BigInt.zero) _myUid = injected;
    // 第一页不在 initState 里取: 四态收敛到 AsyncView(挂载即取, 出错可重试)
    if (injected == null) _loadMyUid();
  }

  Future<void> _loadMyUid() async {
    try {
      final uid = await rust.myUid();
      if (!mounted || uid == BigInt.zero) return;
      setState(() => _myUid = uid);
    } catch (_) {
      // 未登录: 不显示删除入口
    }
  }

  /// [AsyncView] 的取数入口(组件自己套 [retryNetwork]): 取第一页并落进
  /// [_items]。返回值就是 [_items] 实例本身 —— 发表后的静默重取与「加载更多」
  /// 都是就地改这一份, AsyncView 的空态判定读同一实例才不会停在旧快照上
  /// (改造前这里靠 _loading/_error 两个字段自己判四态)。
  Future<List<rust.Comment>> _loadFirstPage(int mode) async {
    // AsyncView 在网络错误后可能延迟重试；必须仍是挂载这一页时的排序代次。
    if (!mounted || mode != _modeGen) return _items;
    final gen = _listGen;
    final page = await _firstPage(_tab);
    if (!mounted || gen != _listGen) return _items;
    _applyFirstPage(page);
    return _items;
  }

  /// 第一页: 「时间」档走 pageNo+cursor 的专用加载器, 其余两档走 offset 加载器
  Future<rust.CommentPage> _firstPage(CommentSortTab tab) =>
      tab == CommentSortTab.latest
      ? _loadLatestPage(widget.pageSize, 1, BigInt.zero)
      : _fetchPage(widget.pageSize, 0);

  void _invalidateList() {
    _listGen++;
    _replyPreviews.clear();
    _justReplied.clear();
    _previewFailed.clear();
    _previewQueue.clear();
    _moreError = null;
    _loadingMore = false;
  }

  /// 第一页落到 [_items] 上(整页重载的唯一落点): 作废旧代际的在途响应与预览缓存,
  /// 顺带补统计条与行内预览。
  void _applyFirstPage(rust.CommentPage page) {
    if (!mounted) return;
    setState(() {
      _invalidateList();
      _nextOffset = 0;
      _latestPage = 0;
      _advancePage(page);
      _items
        ..clear()
        ..addAll(page.comments);
      if (page.threadId.isNotEmpty) _threadId = page.threadId;
      // 列表换了就丢掉旧项的 key, 免得 _tileKeys 无限增长
      final ids = _items.map((c) => c.id).toSet();
      _tileKeys.removeWhere((k, _) => !ids.contains(k));
      _absorbOrphanReplies();
      _firstPageLoaded = true;
    });
    _loadStats();
    _schedulePreviews();
  }

  /// 发表后的静默重取: 不经过 AsyncView(整块不闪回加载态), 失败保留现状
  /// (乐观项还在), 不把整页打成错误。
  Future<void> _reloadSilently() async {
    final mode = _modeGen;
    try {
      final page = await retryNetwork(() async {
        if (!mounted || mode != _modeGen) return null;
        return _firstPage(_tab);
      });
      if (!mounted || mode != _modeGen || page == null) return;
      _applyFirstPage(page);
    } catch (_) {
      // 静默重载失败: 保留现状
    }
  }

  /// 统计条: 只有资源类评论有(动态评论 threadId 带 uid, 接口不认), 失败静默.
  ///
  /// 第三项是**评论线程的被点赞数**(comment_info_list 的 likedCount, 即「抱一抱」),
  /// 不是单曲红心总数 —— 后者服务端没有任何公开接口给(2026-12-12 实测:
  /// `/api/song/like/get` 只回"当前账号的红心歌曲 id 列表", 与传哪个 id 无关),
  /// 所以这里不要拿它假装红心数。
  Future<void> _loadStats() async {
    final tid = _threadId;
    final gen = _listGen;
    if (tid.isEmpty || widget.threadId != null) return;
    try {
      final s = await rust.commentStats(threadId: tid);
      if (!mounted || gen != _listGen || _threadId != tid) return;
      setState(() => _stats = s);
    } catch (_) {
      // 统计是锦上添花, 失败不打扰用户
    }
  }

  // 翻页位置属于接口页，不能从插入草稿、折叠楼中楼以后的可见行反推。
  int _nextOffset = 0;
  int _latestPage = 0;
  BigInt _latestCursor = BigInt.zero;

  void _advancePage(rust.CommentPage page) {
    _total = page.total;
    if (_tab == CommentSortTab.latest) {
      _latestPage++;
      _latestCursor = page.comments.lastOrNull?.timeMs ?? BigInt.zero;
      _hasMore = page.hasMore && _latestCursor > BigInt.zero;
      return;
    }
    // 全部档的热评会在每页重复出现，只有最新评论占用 offset；热门档全算。
    final consumed = _tab == CommentSortTab.all
        ? page.comments.where((c) => !c.hot).length
        : page.comments.length;
    _nextOffset += consumed;
    _hasMore = consumed > 0 && page.hasMore;
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    final gen = _listGen;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    try {
      final page = await retryNetwork(() async {
        if (!mounted || gen != _listGen) return null;
        return _tab == CommentSortTab.latest
            ? _loadLatestPage(widget.pageSize, _latestPage + 1, _latestCursor)
            : _fetchPage(widget.pageSize, _nextOffset);
      });
      if (!mounted || gen != _listGen || page == null) return;
      setState(() {
        // 兜底去重: 同一页里热评可能再次出现
        final seen = _items.map((c) => c.id).toSet();
        _items.addAll(page.comments.where((c) => seen.add(c.id)));
        _advancePage(page);
        _loadingMore = false;
        _absorbOrphanReplies();
      });
      _schedulePreviews();
    } catch (e) {
      if (!mounted || gen != _listGen) return;
      setState(() {
        _loadingMore = false;
        _moreError = friendlyError(e);
      });
    }
  }

  /// 行内预览懒加载调度: 只给 replyCount > 0、还没数据、没在拉、没失败过的楼层排队。
  void _schedulePreviews() {
    for (final c in _items) {
      if (c.replyCount <= BigInt.zero) continue;
      if (_replyPreviews.containsKey(c.id) ||
          _previewFailed.contains(c.id) ||
          _previewActive.contains(c.id) ||
          _previewQueue.contains(c.id)) {
        continue;
      }
      _previewQueue.add(c.id);
    }
    _pumpPreviews();
  }

  void _pumpPreviews() {
    while (_previewInFlight < _previewMaxConcurrent &&
        _previewQueue.isNotEmpty) {
      // 回复提交时同一楼层的旧预览可能还在飞；留下重取任务，先跑其他楼层。
      final index = _previewQueue.indexWhere(
        (id) => !_previewActive.contains(id),
      );
      if (index < 0) return;
      final id = _previewQueue.removeAt(index);
      _previewInFlight++;
      unawaited(_fetchPreview(id, _listGen));
    }
  }

  Future<void> _fetchPreview(BigInt parentId, int gen) async {
    _previewActive.add(parentId);
    bool stale() =>
        !mounted || gen != _listGen || _previewQueue.contains(parentId);
    try {
      // 预览是 best-effort: 不套 retryNetwork, 失败直接静默
      final page = await _loadReplies(parentId, _previewLimit);
      if (stale()) return;
      setState(() {
        // 合并而不是覆盖: 主列表里"吸收"进来的回复(parentId 指向本楼层)不能被顶掉
        final merged = <rust.Comment>[...?_replyPreviews[parentId]];
        for (final r in page.comments) {
          if (!merged.any((x) => x.id == r.id)) merged.add(r);
        }
        _replyPreviews[parentId] = merged;
        _previewFailed.remove(parentId);
      });
    } catch (_) {
      if (stale()) return;
      setState(() => _previewFailed.add(parentId));
    } finally {
      _previewActive.remove(parentId);
      _previewInFlight--;
      if (mounted) {
        if (gen != _listGen) {
          _schedulePreviews(); // 整页已重载, 给新 gen 重新排队
        } else {
          _pumpPreviews();
        }
      }
    }
  }

  /// 楼层回复刚发成功: 丢掉旧预览重拉一次, 让新回复立刻出现在行内预览里。
  void _refreshPreview(BigInt parentId) {
    _previewFailed.remove(parentId);
    _justReplied.add(parentId);
    _replyPreviews.remove(parentId);
    if (!_previewQueue.contains(parentId)) _previewQueue.add(parentId);
    _pumpPreviews();
  }

  /// 把「被接口当顶层返回的回复」收进它所属楼层。
  ///
  /// 动态评论接口(`/api/v1/resource/comments/<threadId>`)会把一部分回复直接放在顶层
  /// 列表里返回, 它们带 `parentCommentId`(主评论 id) 与 `beReplied`。以前这些就和主评论
  /// 并排显示 —— 也就是用户说的"裸的单独成条"。这里按 parentId 归位:
  /// - 主评论在本页 → 从顶层列表摘掉, 塞进 `_replyPreviews[parentId]`, 由行内预览/展开入口展示;
  /// - 主评论不在本页(翻页边界或已删) → 留在顶层, 至少还有「回复 @某人」标识, 不做静默丢弃。
  void _absorbOrphanReplies() {
    if (_items.isEmpty) return;
    final ids = <BigInt>{for (final c in _items) c.id};
    final orphans = <BigInt, List<rust.Comment>>{};
    _items.removeWhere((c) {
      if (c.parentId == BigInt.zero) return false;
      final parentId = c.parentId;
      if (!ids.contains(parentId)) return false;
      orphans.putIfAbsent(parentId, () => <rust.Comment>[]).add(c);
      return true;
    });
    for (final entry in orphans.entries) {
      final merged = <rust.Comment>[...?_replyPreviews[entry.key]];
      for (final o in entry.value) {
        if (!merged.any((r) => r.id == o.id)) merged.add(o);
      }
      _replyPreviews[entry.key] = merged;
    }
  }

  /// 行内预览选取规则(简单可解释, 单测 comment_reply_preview_test.dart 固化):
  /// - 行内最多缩进展示 **3 条**: 回复 ≤3 条时全部展示, 不出现「展开」按钮;
  /// - 超过 3 条时按点赞数降序取前 3(互动优先), 同赞保持接口返回的时间序,
  ///   其余走「展开全部 N 条回复」入口;
  /// - 行宽放不下用 ellipsis 截断。
  List<rust.Comment> _previewFor(rust.Comment parent) {
    final replies = _replyPreviews[parent.id];
    if (replies == null || replies.isEmpty) return const [];
    const k = 3;
    final order = List<int>.generate(replies.length, (i) => i)
      ..sort((a, b) {
        final byLikes = replies[b].likedCount.compareTo(replies[a].likedCount);
        return byLikes != 0 ? byLikes : a.compareTo(b);
      });
    final picked = [for (final i in order.take(k)) replies[i]];
    if (_justReplied.contains(parent.id)) {
      var newest = replies.first;
      for (final r in replies) {
        if (r.timeMs > newest.timeMs) newest = r;
      }
      if (!picked.any((r) => r.id == newest.id)) {
        if (picked.length >= k) {
          picked[picked.length - 1] = newest;
        } else {
          picked.add(newest);
        }
      }
    }
    return picked;
  }

  /// 四种写操作统一判定返回值。只有发表、回复、删除改变评论数。
  Future<void> _commit(Future<bool> write, {int delta = 0}) async {
    final track = delta == 0 ? null : widget.trackCountChange;
    final ok = await (track?.call(write, delta) ?? write);
    if (!ok) throw _CommentNotApplied();
    if (delta == 0 || !mounted || widget.threadId != null) return;
    final count = _confirmedCount ?? _stats?.commentCount;
    if (count == null) return;
    setState(() {
      final next = count + BigInt.from(delta);
      _confirmedCount = next.isNegative ? BigInt.zero : next;
    });
  }

  Future<void> _toggleLike(BigInt id) async {
    final index = _items.indexWhere((c) => c.id == id);
    if (id == BigInt.zero || index < 0 || !_liking.add(id)) return;
    final gen = _listGen;
    final before = _items[index];
    final target = !before.liked;
    final count = before.likedCount + BigInt.from(target ? 1 : -1);
    setState(() {
      _items[index] = _copy(
        before,
        liked: target,
        likedCount: count.isNegative ? BigInt.zero : count,
      );
    });
    try {
      await _commit(_like(id, target));
    } catch (e) {
      if (!mounted || gen != _listGen) return;
      // 期间可以发评论、删除其他行或回复该楼层，不能用旧下标或整条旧快照。
      final at = _items.indexWhere((c) => c.id == id);
      if (at < 0) return;
      setState(() {
        _items[at] = _copy(
          _items[at],
          liked: before.liked,
          likedCount: before.likedCount,
        );
      });
      _snack(trArgs('点赞失败: {0}', <Object?>[friendlyError(e)]));
    } finally {
      _liking.remove(id);
    }
  }

  rust.Comment _copy(
    rust.Comment c, {
    bool? liked,
    BigInt? likedCount,
    BigInt? replyCount,
  }) => rust.Comment(
    id: c.id,
    userId: c.userId,
    userName: c.userName,
    avatarUrl: c.avatarUrl,
    content: c.content,
    timeMs: c.timeMs,
    likedCount: likedCount ?? c.likedCount,
    liked: liked ?? c.liked,
    replyCount: replyCount ?? c.replyCount,
    ipLocation: c.ipLocation,
    hot: c.hot,
    repliedTo: c.repliedTo,
    parentId: c.parentId,
  );

  /// [focusComposer] = 直接进写回复(「回复」按钮): 面板打开即聚焦输入框。
  /// 预览行/「展开全部」入口走默认 false = 浏览模式, 不抢输入框焦点。
  Future<void> _openReplies(
    rust.Comment comment, {
    bool focusComposer = false,
  }) async {
    if (comment.id == BigInt.zero) return;
    await showAppSheet<void>(
      context,
      builder: (_) => _RepliesSheet(
        parent: comment,
        load: _loadReplies,
        submit: (content) => _submitReply(comment.id, content),
        focusComposer: focusComposer,
      ),
    );
  }

  Future<void> _submitReply(BigInt id, String content) async {
    await _commit(_reply(id, content), delta: 1);
    if (!mounted) return;
    final index = _items.indexWhere((c) => c.id == id);
    if (index < 0) return;
    setState(() {
      final c = _items[index];
      _items[index] = _copy(c, replyCount: c.replyCount + BigInt.one);
      _total += BigInt.one;
    });
    _refreshPreview(id);
  }

  /// 删除自己发的评论: 先确认, 成功后按 ID 移除(不整页刷新)。
  Future<void> _deleteComment(rust.Comment comment) async {
    final id = comment.id;
    if (_deleting.contains(id)) return;
    final ok = await showAppDialog<bool>(
      context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tr('删除这条评论?')),
        content: Text(
          comment.content.length > 60
              ? '${comment.content.substring(0, 60)}...'
              : comment.content,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (ok != true ||
        !mounted ||
        !_items.any((c) => c.id == id) ||
        !_deleting.add(id)) {
      return;
    }
    final gen = _listGen;
    try {
      await _commit(_delete(id), delta: -1);
      if (!mounted) return;
      final index = _items.indexWhere((c) => c.id == id);
      if (index < 0) return;
      setState(() {
        final removed = _items.removeAt(index);
        if (_nextOffset > 0 && (_tab == CommentSortTab.hot || !removed.hot)) {
          _nextOffset--;
        }
        _tileKeys.remove(id);
        if (_total > BigInt.zero) _total -= BigInt.one;
      });
      _snack(tr('已删除'));
    } catch (e) {
      if (gen == _listGen) {
        _snack(trArgs('删除失败: {0}', <Object?>[friendlyError(e)]));
      }
    } finally {
      _deleting.remove(id);
    }
  }

  // ---------------- 发表顶层评论 ----------------

  /// 能不能发评论: 需要 threadId(评论列表第一页返回, 资源类/动态都有)
  bool get _canCompose => _threadId.isNotEmpty;

  /// 新评论插在热评之后(与接口"精彩评论 + 最新"的顺序一致)
  int get _draftIndex {
    final at = _items.indexWhere((c) => !c.hot);
    return at < 0 ? _items.length : at;
  }

  /// 打开"写评论"面板。面板负责输入/发送/失败重试, 这里负责本地插入与回滚。
  Future<void> _openCompose() async {
    if (!_canCompose) {
      _snack(tr('评论暂时不可用, 请先重试加载评论'));
      return;
    }
    await showAppSheet<void>(
      context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ComposeSheet(submit: _submitComment),
    );
  }

  /// 外部入口: 动态详情页的「评论」按钮经 `GlobalKey<CommentThreadState>` 调到这里。
  /// 先把评论区滚到可见, 再打开写评论面板 —— 面板里的 TextField 自带 autofocus,
  /// 所以「打开面板」就是「聚焦输入框」(本组件不常驻输入框, 见 _ComposerBar 注释)。
  void focusComposer() {
    Scrollable.ensureVisible(context);
    _openCompose();
  }

  /// 发顶层评论: 先乐观插入(无头像 / "刚刚"), 失败回滚并把异常抛回面板。
  /// 走 [CommentSendHook](= rust.replyComment + commentId 0), 没有新增 FFI。
  Future<void> _submitComment(String content) async {
    final mode = _modeGen;
    final at = _draftIndex;
    final draft = rust.Comment(
      // 尚无服务端 ID，不能对这行发点赞、回复或删除请求。
      id: BigInt.zero,
      userId: _myUid,
      userName: tr('我'),
      avatarUrl: null,
      content: content,
      timeMs: BigInt.from(DateTime.now().millisecondsSinceEpoch),
      likedCount: BigInt.zero,
      liked: false,
      replyCount: BigInt.zero,
      ipLocation: '',
      hot: false,
      parentId: BigInt.zero,
    );
    setState(() {
      _items.insert(at, draft);
      _total += BigInt.one;
    });
    try {
      await _commit(_send(BigInt.zero, content), delta: 1);
    } catch (e) {
      // 回滚乐观项: 用对象身份定位, 不受相同文案的其它评论影响
      if (mounted) {
        setState(() {
          final i = _items.indexWhere((c) => identical(c, draft));
          if (i < 0) return;
          _items.removeAt(i);
          if (_total > BigInt.zero) _total -= BigInt.one;
        });
      }
      rethrow; // 面板据此显示 friendlyError 并保留已输入文本
    }
    if (!mounted || mode != _modeGen) return;
    // 乐观项是「我 / 刚刚 / 无头像」: 发表成功后静默重取一页, 用服务端的真实
    // 昵称/头像/时间/评论 id 替换掉, 并把这条滚进视野 + 高亮一下。
    // 不做这一步, 用户看到的就是一条假头像的"我", 得退出重进才正常。
    final optimisticTotal = _total;
    await _reloadSilently();
    if (!mounted || mode != _modeGen) return;
    final posted = _items.where(
      (c) => c.id != BigInt.zero && c.userId == _myUid && c.content == content,
    );
    if (posted.isNotEmpty) {
      // 同文案的旧评论可能有多条, 取最新发的那条
      final newest = posted.reduce((a, b) => a.timeMs >= b.timeMs ? a : b);
      _revealComment(newest.id);
    } else {
      // 服务端偶尔还没把新评论带进第一页(缓存/延迟): 保留乐观项,
      // 否则用户会看到自己刚发的评论凭空消失
      setState(() {
        // 重载已经把列表换掉了(乐观项不在了)才补回去; 还在就别插第二次,
        // 否则同一个 draft 会有两个 key → "Duplicate keys found"
        if (!_items.any((c) => identical(c, draft))) {
          _items.insert(at.clamp(0, _items.length), draft);
          // 总数可能已经更新，但最新那条还没出现在当前排序中。
          if (_total < optimisticTotal) _total = optimisticTotal;
        }
      });
    }
    _snack(tr('已发表'));
  }

  /// 把某条评论滚进视野并高亮 ~1.8s.
  ///
  /// 用 Scrollable.ensureVisible(不假设外层是哪种滚动容器), 对齐到视口上部 1/4;
  /// 高亮用列表项的 key 定位, 拿不到 context(被虚拟化/已销毁)时静默跳过。
  void _revealComment(BigInt id) {
    setState(() => _highlightId = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _highlightId = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _tileKeys[id]?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.25,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOut,
      );
    });
  }

  /// 只有资源类评论(歌曲/歌单/专辑/播客)能查热门; 动态评论的 threadId 带 uid, 接口不认
  bool get _supportsHot => widget.kind != null || widget.loadHot != null;

  bool get _canHot => _threadId.isNotEmpty || widget.loadHot != null;

  /// 「时间」页签只在资源类评论上出现(动态评论没有 sortType), 且必须有 kind 或注入加载器
  bool get _supportsLatest => widget.kind != null || widget.loadLatest != null;

  /// 页签整行只在「全部」之上还有别的档位时才显示
  bool get _supportsSort => _supportsHot || _supportsLatest;

  /// 切页签: 换加载器并整页重载(换 AsyncView 的 key 重挂载)
  void _switchMode(CommentSortTab tab) {
    if (_tab == tab) return;
    setState(() {
      _tab = tab;
      _confirmedCount = null;
      _invalidateList();
      _items.clear();
      _total = BigInt.zero;
      _hasMore = false;
      _firstPageLoaded = false;
      _modeGen++;
    });
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 评论条数: 第一页回来之前先用外部给的 totalHint(改造前读 _loading/_error,
    // 那份信息现在由 AsyncView 持有, 这里用 _firstPageLoaded 等价表达)
    final count = _firstPageLoaded ? _total : BigInt.from(widget.totalHint);
    final mode = _modeGen;
    return Padding(
      padding: widget.inset,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                tr(widget.title),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              // 有统计条时不再重复显示裸评论数(统计条里已是紧凑格式)
              if (count > BigInt.zero && _stats == null) ...[
                const SizedBox(width: 6),
                Text(
                  '$count',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          if (_stats != null) ...[
            const SizedBox(height: 4),
            CommentStatsBar(
              view: CommentStatsView(
                commentCount: (_confirmedCount ?? _stats!.commentCount).toInt(),
                shareCount: _stats!.shareCount.toInt(),
                likedCount: _stats!.likedCount.toInt(),
              ),
            ),
          ],
          if (_supportsSort) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              children: [
                ChoiceChip(
                  label: Text(tr('全部')),
                  selected: _tab == CommentSortTab.all,
                  onSelected: (_) => _switchMode(CommentSortTab.all),
                ),
                if (_supportsHot)
                  ChoiceChip(
                    label: Text(tr('热门')),
                    selected: _tab == CommentSortTab.hot,
                    onSelected: _canHot
                        ? (_) => _switchMode(CommentSortTab.hot)
                        : null,
                  ),
                if (_supportsLatest)
                  ChoiceChip(
                    label: Text(tr('时间')),
                    selected: _tab == CommentSortTab.latest,
                    onSelected: (_) => _switchMode(CommentSortTab.latest),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          // 非分页: 评论面板嵌在详情页滚动体内(Column + 触底加载更多评论),
          // 换 PagedListView 需整页重构。四态收敛到 AsyncView:
          // 加载中 = 区块级 LoadingView, 出错 = InlineError(文案走 friendlyError,
          // 右侧「重试」), 空态 = EmptyView, 有数据 = 评论列表 + 翻页 footer。
          // key 按「全部/热门」页签换代: 切页签要重挂载才能重新取数。
          AsyncView<List<rust.Comment>>(
            key: ValueKey(mode),
            load: () => _loadFirstPage(mode),
            emptyText: tr('还没有评论'),
            loadingBuilder: (_) => const LoadingView(
              size: 22,
              padding: EdgeInsets.symmetric(vertical: 20),
            ),
            emptyBuilder: (_) => EmptyView(
              padding: EdgeInsets.symmetric(vertical: 8, horizontal: 16),
              title: tr('还没有评论'),
            ),
            errorBuilder: (_, error, retry) =>
                InlineError(message: friendlyError(error), onRetry: retry),
            builder: (context, _, _) => _buildList(context),
          ),
          // 底部"写评论"入口: 点开才是 TextField(见 _ComposeSheet)。
          // 不常驻输入框的两个理由: 楼层回复面板里已有一个 TextField,
          // 常驻会让"写评论/发回复"在语义与测试上互相歧义;
          // 且评论区常嵌在 75% 高的弹层里, 常驻输入框会被键盘压住。
          _ComposerBar(enabled: _canCompose, onTap: _openCompose),
        ],
      ),
    );
  }

  /// 评论列表本体 + 翻页 footer(四态已由 AsyncView 判完, 这里只画有数据的形态)。
  /// 列表非懒构建: 评论面板本身嵌在详情页滚动体内(见 build 里的注释)。
  Widget _buildList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in _items)
          _CommentTile(
            // 乐观项(id == 0)没有服务端 id, 按对象身份区分; 其余按 id 缓存
            key: item.id == BigInt.zero
                ? ObjectKey(item)
                : _tileKeys.putIfAbsent(item.id, () => GlobalKey()),
            highlight: _highlightId != null && _highlightId == item.id,
            comment: item,
            shareSourceTitle: widget.shareSourceTitle,
            shareSourceKind: widget.shareSourceKind,
            timeText: relativeTime(item.timeMs),
            onToggleLike: () => _toggleLike(item.id),
            previewReplies: _previewFor(item),
            onExpandReplies: () => _openReplies(item),
            onReply: () => _openReplies(item, focusComposer: true),
            // 刚发表的乐观项(id == 0)还没有服务端 id, 不给删除入口
            onDelete:
                _myUid != BigInt.zero &&
                    item.userId == _myUid &&
                    item.id != BigInt.zero
                ? () => _deleteComment(item)
                : null,
          ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_loadingMore)
              const LoadingView.inline(size: 20)
            else if (_moreError != null)
              TextButton(
                onPressed: _loadMore,
                child: Text(
                  trArgs('{0} (重试)', <Object?>[_moreError!]),
                  style: TextStyle(color: scheme.error, fontSize: 12),
                ),
              )
            else if (_hasMore)
              TextButton(onPressed: _loadMore, child: Text(tr('加载更多评论'))),
          ],
        ),
      ],
    );
  }
}
