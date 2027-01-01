/// 关注动态流的实现: 页面本体 + 状态机 + 数据工具 + 末尾 footer.
///
/// 拆分(2026-11-15): 卡片 → `feed_card.dart`, 艺人分类栏与「全部艺人」弹层 →
/// `artist_filter_bar.dart`; 三个文件同属一个库(part), 私有 `_` 符号不外泄。
library;

import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../artist_nav.dart';
import '../async_view.dart';
import '../cover_art.dart';
import '../feed_media.dart';
import '../feed_share.dart';
import '../error_views.dart';
import '../feed_detail_page.dart';
import '../layout.dart'
    show
        AppMetrics,
        avatarStripHeightFor,
        avatarTileRowExtentFor,
        kPagePadding,
        smallLabelLineHeightFor;
import '../nav_autohide.dart' show AutoHideHeader;
import '../net_retry.dart';
import '../rust/api_all.dart' as rust;
import '../toast.dart' show showToast;
import '../user_nav.dart';
import 'feed_actions.dart';
import 'feed_merge.dart';
import '../sheet_header.dart';
import '../state_views.dart';
import '../wheel_refresh.dart';
import '../i18n/i18n.dart';

part 'artist_filter_bar.dart';
part 'feed_card.dart';

/// 动态分页加载器: limit = 每页条数, lastTime = 上一页最后一条的 time_ms(unix 毫秒;
/// -1 表示"最新一页", 见 ncm-api 的 lasttime 语义)。
typedef FeedPageLoader = Future<List<rust.FeedEventDto>> Function({
  required int limit,
  required int lastTime,
});

/// 单个艺人的动态加载器: uid = 艺人账号 uid, lastTime = 服务端游标
/// (-1 = 最新一页)。与关注流共用 lasttime 语义, 但端点不同
/// (/api/event/get/{uid}), 所以单独一个 typedef 便于测试注入。
///
/// 返回**一页**(事件 + 游标 + `more`)而不是裸列表: 上游会把被自己过滤掉的
/// 条目也算进 limit 窗口, 页内条数经常是 `limit−1`, 所以"够不够满页"说明不了
/// 还有没有更早的, 只有顶层的 `more` 是权威终止信号。
typedef ArtistFeedLoader = Future<rust.FeedPageDto> Function({
  required BigInt uid,
  required int limit,
  required int lastTime,
});

/// 关注动态流: 未登录引导 + 登录后的动态列表.
///
/// 顶部是一行"艺人分类"(全部 + 本页出现过的发布者), 默认按时间顺序(接口顺序)
/// 展示全部动态, 选中某个艺人只看 ta 的动态; 卡片点进去是详情页
/// (完整正文 / 配图 / 视频 / 单曲卡 / 点赞转发 / 评论区)。
class FeedView extends StatefulWidget {
  const FeedView({
    super.key,
    required this.loggedIn,
    required this.onLogin,
    required this.onOpenUrl, // Future<void> Function(String url) —— 视频交给系统打开
    this.loadFeed, // 测试注入
    this.loadSubscribedArtists, // 测试注入(关注艺人, 用于"全部艺人"面板)
    this.likeEvent, // 测试注入(点赞, 默认 rust.likeEvent)
    this.forwardEvent, // 测试注入(转发, 默认 rust.forwardEvent)
    this.loadOlder, // 测试注入(滚动到底加载更早一页, 默认 rust.feedPage)
    this.loadArtistEvents, // 测试注入(选中艺人后的历史流, 默认 rust.userEventsPage)
    this.loadArtistUserId, // 测试注入(artistId → 绑定账号 uid, 默认 rust.artistDetail)
  });

  final bool loggedIn;
  final VoidCallback onLogin;
  final Future<void> Function(String url) onOpenUrl;
  final Future<List<rust.FeedEventDto>> Function()? loadFeed;
  final Future<List<rust.Artist>> Function()? loadSubscribedArtists;

  /// 列表与详情共用的点赞和转发动作。
  final FeedLikeHook? likeEvent;
  final FeedForwardHook? forwardEvent;

  /// 仅测试注入；生产路径通过 FeedPageDto 使用服务端的分页游标。
  final FeedPageLoader? loadOlder;

  /// 选中某个艺人后的动态加载器: 默认 rust.userEventsPage(uid, limit, lastTime)。
  /// 关注流的最近一页里某个艺人常常只有 1 条, 想看 ta 的历史必须换数据源。
  /// 要求带游标的 `FeedPageDto` 而不是裸列表: 分页判据只能看服务端 `more`
  /// (见 [ArtistFeedLoader] 的注释)。
  final ArtistFeedLoader? loadArtistEvents;

  /// 已关注艺人(只有 artistId) → 它**绑定的用户账号** uid; null = 没有绑定账号。
  ///
  /// 「全部艺人」面板的已关注区块只有 artistId, 而动态流要的是账号 uid(两套 id
  /// 不同, 见 [defaultArtistUserId]); 默认实现走 `rust.artistDetail`。
  /// 注入口子只给测试用: 默认实现会真的打一次接口。
  final Future<BigInt?> Function(BigInt artistId)? loadArtistUserId;

  @override
  State<FeedView> createState() => _FeedViewState();
}

/// 关注流和艺人流各持有一份历史，共用合并与翻页规则。
class _FeedHistory {
  // AsyncView 也持有这个实例，必须原地更新，空态刷新才会跟着切换。
  final events = <rust.FeedEventDto>[];
  int? cursor;
  bool loadingMore = false;
  bool refreshing = false;
  String? olderError;

  void merge(rust.FeedPageDto page, {bool older = false}) {
    final before = events.length;
    final merged = older
        ? mergeFeedEvents(events, page.events)
        : mergeFeedEvents(page.events, events);
    events
      ..clear()
      ..addAll(merged);
    // 刷新不能把已翻过的历史游标拨回首页；空态第一次有内容时才建立游标。
    if (!older && before != 0) return;
    // 服务端会过滤部分条目，短页也可能有历史，只认 more。无新增或游标
    // 不往更早的时间推进时停止，避免 footer 无限重取。
    final next = page.lastTime > 0
        ? page.lastTime
        : events.lastOrNull?.timeMs.toInt();
    final advanced =
        next != null && next > 0 && (cursor == null || next < cursor!);
    cursor = page.more && events.length > before && advanced ? next : null;
  }
}

class _FeedViewState extends State<FeedView> {
  static const int _pageSize = 30;
  final _feed = _FeedHistory();
  _FeedHistory _artistFeed = _FeedHistory();
  _FeedHistory get _visible => _authorFilter == null ? _feed : _artistFeed;

  late final _actions = FeedActions(
    like: widget.likeEvent,
    forward: widget.forwardEvent,
  );

  @override
  void dispose() {
    _actions.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // IndexedStack 保活，离开时作废待解析的选择，切回来也不能让旧请求复活。
    if (!TickerMode.valuesOf(context).enabled) ++_selectionEpoch;
  }

  /// 当前选中的艺人(按 userId 过滤), null = 全部
  BigInt? _authorFilter;

  // 绑定查询先于动态请求。另记选择代次, 避免等待绑定时作废仍在显示的流的请求。
  int _selectionEpoch = 0;
  late final _bindings = _ArtistBindings(
    widget.loadArtistUserId ?? defaultArtistUserId,
  );

  /// 选中艺人的名字/头像快照: 该艺人可能不在当前关注流这一页里,
  /// 靠它把 chip 钉在横条上, 否则横条会把「全部」误标成选中。
  _Author? _pinnedAuthor;

  /// 请求代号: 切艺人/重试时 +1, 回包代号不一致就丢弃(慢请求不能覆盖新选择)
  int _artistEpoch = 0;

  /// 该艺人首屏是否在途
  bool _artistLoading = false;

  /// 该艺人首屏错误的文案(只在列表为空时整块展示; 有数据时按下拉刷新口径只提示)
  String? _artistError;

  /// 两种数据源都返回服务端游标。裸 List 仅为旧测试注入保留。
  Future<rust.FeedPageDto> _fetchFeed(int lastTime) async {
    final load = widget.loadFeed;
    final older = widget.loadOlder;
    final List<rust.FeedEventDto> events;
    if (lastTime == -1 && load != null) {
      events = await load();
    } else if (lastTime != -1 && older != null) {
      events = await older(limit: _pageSize, lastTime: lastTime);
    } else {
      return rust.feedPage(limit: _pageSize, lastTime: lastTime);
    }
    return rust.FeedPageDto(
      events: events,
      lastTime: events.lastOrNull?.timeMs.toInt() ?? 0,
      more: events.length >= _pageSize,
    );
  }

  Future<List<rust.FeedEventDto>> _loadInitial() async {
    final page = await _fetchFeed(-1);
    if (mounted) _feed.merge(page);
    return _feed.events;
  }

  /// 下拉刷新: 只重取最新页并与历史合并, 不经过 AsyncView(免得整页闪回加载态);
  /// 失败保留已渲染的列表只弹提示, 不把已翻出来的历史打成整页错误。
  Future<void> _refresh() async {
    final history = _visible;
    if (history.refreshing || _artistLoading) return;
    history.refreshing = true;
    final uid = _authorFilter;
    final epoch = _artistEpoch;
    final revision = _actions.beginRefresh();
    try {
      final page = await retryNetwork(() => _fetchPage(uid, -1));
      if (!mounted || epoch != _artistEpoch) return;
      _actions.acceptRefresh(page.events, revision);
      setState(() {
        history.merge(page);
        _artistError = null;
      });
    } catch (e) {
      if (!mounted || epoch != _artistEpoch) return;
      _snack(trArgs('刷新失败: {0}', <Object?>[friendlyError(e)]));
    } finally {
      history.refreshing = false;
    }
  }

  Future<void> _loadOlder() async {
    final history = _visible;
    final uid = _authorFilter;
    final cursor = history.cursor;
    if (cursor == null || history.loadingMore) return;
    setState(() {
      history.loadingMore = true;
      history.olderError = null;
    });
    try {
      final page = await retryNetwork(() => _fetchPage(uid, cursor));
      if (!mounted || (uid != null && history != _artistFeed)) return;
      setState(() {
        history.merge(page, older: true);
        history.loadingMore = false;
      });
    } catch (e) {
      if (!mounted || (uid != null && history != _artistFeed)) return;
      setState(() {
        history.loadingMore = false;
        history.olderError = friendlyError(e);
      });
    }
  }

  Future<rust.FeedPageDto> _fetchPage(BigInt? uid, int lastTime) {
    if (uid == null) return _fetchFeed(lastTime);
    final load = widget.loadArtistEvents ?? _defaultArtistEvents;
    return load(uid: uid, limit: _pageSize, lastTime: lastTime);
  }

  Future<rust.FeedPageDto> _defaultArtistEvents({
    required BigInt uid,
    required int limit,
    required int lastTime,
  }) => rust.userEventsPage(uid: uid, limit: limit, lastTime: lastTime);

  /// 选中/取消选中某个艺人: 切换时重置游标与列表(不串号), 选中就取最新一页。
  void _selectAuthor(_Author? author) {
    ++_selectionEpoch; // 即使重选当前作者或「全部」, 也要撤销上一次待解析的选择
    final id = author?.userId;
    if (id == _authorFilter) {
      if (id != null && author != null) {
        setState(() => _pinnedAuthor = author);
      }
      return;
    }
    final epoch = ++_artistEpoch;
    setState(() {
      _authorFilter = id;
      _pinnedAuthor = author;
      _artistFeed = _FeedHistory();
      _artistError = null;
      _artistLoading = id != null;
    });
    if (id != null) _loadArtistLatest(id, epoch);
  }

  /// 艺人流首屏与重试，历史合并规则同下拉刷新。
  Future<void> _loadArtistLatest(BigInt uid, int epoch) async {
    try {
      final page = await retryNetwork(() => _fetchPage(uid, -1));
      if (!mounted || epoch != _artistEpoch) return;
      setState(() {
        _artistFeed.merge(page);
        _artistLoading = false;
        _artistError = null;
      });
    } catch (e) {
      if (!mounted || epoch != _artistEpoch) return;
      setState(() {
        _artistLoading = false;
        _artistError = friendlyError(e);
      });
    }
  }

  /// 首屏失败后重试: 重新从最新一页取(游标归零)
  void _retryArtist() {
    final uid = _authorFilter;
    if (uid == null) return;
    final epoch = ++_artistEpoch;
    setState(() {
      _artistError = null;
      _artistLoading = true;
      _artistFeed = _FeedHistory();
    });
    _loadArtistLatest(uid, epoch);
  }

  /// 横条要展示的作者: 关注流里的作者 + 被钉住的选中艺人(可能不在本页)
  List<_Author> _barAuthors(List<_Author> authors) {
    final pinned = _pinnedAuthor;
    if (pinned == null) return authors;
    if (authors.any((a) => a.userId == pinned.userId)) return authors;
    return [pinned, ...authors];
  }

  /// 本页出现过的发布者, 按"互动频率"从高到低(详见 [_Author.score]).
  /// 同分保持首次出现顺序(≈ 最近一次发动态的时间), 避免分类行顺序乱跳.
  List<_Author> get _authors {
    final byKey = <BigInt, _Author>{};
    var firstSeen = 0;
    for (final e in _feed.events) {
      final key = e.userId != BigInt.zero
          ? e.userId
          : BigInt.from(-e.id.toInt());
      final existing = byKey[key];
      if (existing == null) {
        byKey[key] = _Author(
          userId: e.userId,
          name: e.userName.isEmpty ? tr('网易云用户') : e.userName,
          avatarUrl: e.avatarUrl,
          firstSeen: firstSeen++,
        ).addEvent(e, _actions.stats(e));
      } else {
        byKey[key] = existing.addEvent(e, _actions.stats(e));
      }
    }
    final out = byKey.values.toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0 ? byScore : a.firstSeen.compareTo(b.firstSeen);
      });
    return out;
  }

  /// 打开"全部艺人"面板: 本页发布者(按频率) + 关注但本页没发动态的艺人
  Future<void> _openAllArtists() async {
    final selection = ++_selectionEpoch;
    final route = ModalRoute.of(context);
    final tickers = TickerMode.getValuesNotifier(context);
    // 首页 IndexedStack 换 tab 不卸载 FeedView, 但会关闭对应 TickerMode。
    bool stale() =>
        selection != _selectionEpoch ||
        route?.isCurrent == false ||
        !tickers.value.enabled;

    final selected = await showAppSheet<_Author>(
      context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AllArtistsSheet(
        authors: _authors,
        selected: _authorFilter,
        bindings: _bindings,
        loadSubscribed:
            widget.loadSubscribedArtists ??
            () => rust.subscribedArtists(limit: 100),
      ),
    );
    if (selected == null || !mounted || stale()) return;
    final artistId = selected.artistId;
    // 「已关注」区块的行只带 artistId(userId 填 0 当哨兵); 没有绑定账号的艺人不该
    // 发一个注定为空的动态请求, 直接提示并进艺人页(那里有作品/专辑)。
    // 注意「全部动态」行也是 userId == 0, 两者只能靠 artistId != null 区分。
    if (artistId != null && selected.userId == BigInt.zero) {
      final BigInt? uid;
      try {
        uid = await _bindings.resolve(artistId);
      } catch (e) {
        if (!mounted || stale()) return;
        _snack(friendlyError(e));
        return;
      }
      if (!mounted || stale()) return;
      if (uid == null) {
        showToast(context, tr('这位艺人没有绑定的动态账号'));
        await ArtistNav.open(context, artistId, name: selected.name);
        return;
      }
      _selectAuthor(
        _Author(
          userId: uid,
          artistId: artistId,
          name: selected.name,
          avatarUrl: selected.avatarUrl,
        ),
      );
      return;
    }
    // null = 用户取消(不动筛选); userId == 0 = 面板里的"全部动态"(清筛选)
    _selectAuthor(selected.userId == BigInt.zero ? null : selected);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!widget.loggedIn) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.rss_feed_outlined,
              size: 48,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(tr('登录后查看关注的艺人/好友动态'), style: theme.textTheme.bodyMedium),
            const SizedBox(height: 16),
            FilledButton(onPressed: widget.onLogin, child: Text(tr('登录'))),
          ],
        ),
      );
    }
    // 整块四态收敛到 AsyncView: 加载中整块 LoadingView, 出错居中提示 + 重试,
    // 空态与数据态共用 _feedBody(空态也要保留艺人筛选条与下拉刷新)。
    return AsyncView<List<rust.FeedEventDto>>(
      load: _loadInitial,
      emptyText: tr('还没有动态'),
      loadingBuilder: (_) => const LoadingView(),
      emptyBuilder: (_) => _feedBody(),
      errorBuilder: (context, error, retry) =>
          _errorView(context, friendlyError(error), retry),
      builder: (_, _, _) => _feedBody(),
    );
  }

  /// 整块错误态(改造前就是这个形态: 居中错误文案 + 重试按钮)
  Widget _errorView(BuildContext context, String message, VoidCallback retry) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(onPressed: retry, child: Text(tr('重试'))),
        ],
      ),
    );
  }

  Widget _feedBody() => ListenableBuilder(
    listenable: _actions,
    builder: (context, _) => _buildFeed(),
  );

  Widget _buildFeed() {
    final history = _visible;
    final events = history.events;
    final authors = _authors;
    final artistMode = _authorFilter != null;
    final artistLoading = artistMode && _artistLoading && events.isEmpty;
    final artistFailed = artistMode && _artistError != null && events.isEmpty;
    return AutoHideHeader(
      resetKey: _authorFilter,
      // 放几个由横条自己的 LayoutBuilder 按实宽算(visibleAuthorCountFor),
      // 这里把**全部**作者交下去: 宽屏能多放, 窄屏仍可横滑。
      // 选中艺人可能不在关注流这一页里(ta 最近的动态是老的), 用
      // [_barAuthors] 把他钉在横条上, 否则"全部"会被误标成选中。
      header: _ArtistFilterBar(
        authors: _barAuthors(authors),
        totalAuthors: authors.length,
        selected: _authorFilter,
        onSelected: _selectAuthor,
        onOpenAll: _openAllArtists,
      ),
      // 分页: 下拉刷新只重取最新页并与历史按 id 合并; 滚动到底(末尾 footer
      // 被构建时)用对应流的游标拉更早一页。
      // 桌面(鼠标/触控板)没有手指下拉: 滚轮到顶继续上滚也算一次刷新,
      // 冷却期内只算一次(见 [WheelRefreshable])。
      child: WheelRefreshable(
        // 切换数据源时重置纵向列表和滚轮的到顶状态, 不动艺人横条的位置。
        key: ValueKey(_authorFilter),
        onRefresh: _refresh,
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: artistLoading
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: LoadingView(),
                    ),
                  ],
                )
              : artistFailed
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 32,
                      ),
                      child: InlineError(
                        message: _artistError!,
                        onRetry: _retryArtist,
                      ),
                    ),
                  ],
                )
              : events.isEmpty
              ? ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 64),
                      child: EmptyView(
                        padding: EdgeInsets.zero,
                        title: _authorFilter == null
                            ? tr('还没有动态')
                            : tr('ta 最近没有动态'),
                      ),
                    ),
                  ],
                )
              : ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  // 水平 = kPagePadding, 与顶部横条同一口径(左右边缘共线)
                  padding: const EdgeInsets.fromLTRB(
                    kPagePadding,
                    4,
                    kPagePadding,
                    24,
                  ),
                  // 末尾多一格 footer: 懒构建的 ListView 只在滚到底时构建它,
                  // footer 的 initState 就是"滚动到底加载更早"的触发器。
                  itemCount: events.length + (history.cursor != null ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i >= events.length) {
                      return _LoadOlderFooter(
                        busy: history.loadingMore,
                        error: history.olderError,
                        onLoad: _loadOlder,
                      );
                    }
                    return _FeedCard(
                      event: events[i],
                      onOpenUrl: widget.onOpenUrl,
                      actions: _actions,
                    );
                  },
                ),
        ),
      ),
    );
  }

  void _snack(String message) {
    if (!mounted) return;
    showToast(context, message);
  }
}

class _Author {
  const _Author({
    required this.userId,
    required this.name,
    this.avatarUrl,
    this.artistId,
    this.firstSeen = 0,
    this.postCount = 0,
    this.likes = 0,
    this.comments = 0,
    this.shares = 0,
  });

  final BigInt userId;
  final String name;
  final String? avatarUrl;

  /// 已关注区块的行只带 artistId: 那份列表来自关注列表(rust.Artist), 没有绑定账号
  /// 的 uid, 另由 [_ArtistBindings] 解析; 本页作者为 null。
  final BigInt? artistId;

  /// 在本页动态流里首次出现的位置(同分时的次序 + "全部艺人"里的展示顺序)
  final int firstSeen;

  /// 本页动态条数(≈ 发动态的频率)
  final int postCount;
  final int likes;
  final int comments;
  final int shares;

  /// "互动频率"分数: 发动态本身权重最高, 其次是被人点赞/评论/转发.
  /// 只统计当前这页动态(30 条窗口), 因此反映的是"最近谁最活跃/最被互动",
  /// 不是历史总量 —— 与"当前互动频率较高"的语义一致.
  int get score => postCount * 6 + likes + comments * 2 + shares * 2;

  _Author addEvent(rust.FeedEventDto e, FeedStats stats) => _Author(
    userId: userId,
    name: name,
    avatarUrl: avatarUrl ?? e.avatarUrl,
    artistId: artistId,
    firstSeen: firstSeen,
    postCount: postCount + 1,
    likes: likes + stats.likes.toInt(),
    comments: comments + stats.comments.toInt(),
    shares: shares + stats.shares.toInt(),
  );

  /// "3 条动态 · 120 互动"
  String get subtitle {
    final interactions = likes + comments + shares;
    final parts = <String>[
      trArgs('{0} 条动态', <Object?>[postCount]),
    ];
    if (interactions > 0) parts.add(trArgs('{0} 互动', <Object?>[interactions]));
    return parts.join(' · ');
  }
}

/// 列表末尾的"更早"footer: 懒构建的 ListView 只在滚到接近底部时构建它,
/// 因此 initState 就是"滚动到底自动加载更早一页"的触发器; 失败时给重试按钮。
class _LoadOlderFooter extends StatefulWidget {
  const _LoadOlderFooter({
    required this.busy,
    required this.error,
    required this.onLoad,
  });

  final bool busy;
  final String? error;
  final Future<void> Function() onLoad;

  @override
  State<_LoadOlderFooter> createState() => _LoadOlderFooterState();
}

class _LoadOlderFooterState extends State<_LoadOlderFooter> {
  @override
  void initState() {
    super.initState();
    _trigger();
  }

  @override
  void didUpdateWidget(covariant _LoadOlderFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 上一页回来后又滚到底(或失败后重试成功): footer 还在树上时补一次触发
    if (oldWidget.busy && !widget.busy && widget.error == null) _trigger();
  }

  void _trigger() {
    if (widget.busy || widget.error != null) return;
    // 不能在 build/initState 里直接 setState 父级: 推到微任务后再触发
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.busy || widget.error != null) return;
      widget.onLoad();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.error != null) {
      return Center(
        child: TextButton(
          onPressed: () => widget.onLoad(),
          child: Text(trArgs('{0} (重试)', <Object?>[widget.error!])),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: widget.busy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(
                tr('加载更早的动态'),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
      ),
    );
  }
}
