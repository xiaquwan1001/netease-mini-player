import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import '../app_settings.dart';
import '../async_view.dart';
import '../comment_thread.dart';
import '../copy_title.dart';
import '../cover_palette.dart';
import '../detail_pane.dart' show closeDetailPane, detailPaneSlot, openDetail;
import '../error_views.dart' show InlineError;
import '../library_view.dart';
import '../layout.dart'
    show
        AppMetrics,
        kCardRowPadding,
        kPagePadding,
        kTwoColumnGap,
        kTwoColumnListWidth,
        rowExtentFor,
        twoColumnFor;
import '../list_order.dart' show ListOrder;
import '../net_retry.dart';
import '../now_playing.dart' show nowPlayingSongId;
import '../playback_bridge.dart';
import '../popup_routes.dart' show dismissPopupRoute;
import '../rust/api_all.dart' as rust;
import '../song_actions.dart' show AppActions;
import '../state_views.dart' show LoadingView;
import '../toast.dart' show showToast;
import '../user/user_page.dart' show showUserPage;
import 'detail_shared.dart'
    show DetailSubscription, detailQueueContinuation, showResourceShareSheet;
import 'playlist_dialogs.dart'
    show confirmDeletePlaylist, confirmRemoveTrack, showEditPlaylistInfoSheet;
import 'playlist_detail_parts.dart'
    show
        PlaylistActionRow,
        PlaylistEditingBanner,
        PlaylistFilterBar,
        PlaylistHeaderCard,
        PlaylistHiddenNote;
import 'playlist_search.dart';
import 'playlist_songs_sliver.dart' show PlaylistSongsSliver;
import '../i18n/i18n.dart';

/// 切换来源时可能仍播同一首。宿主通知来源变化，切歌另由全局播放样本通知。
typedef PlaylistPlayback = ({
  Listenable changes,
  BigInt? Function() trackId,
  BigInt? Function() playlistId,
});

/// 打开歌单详情(主从分栏的右栏 **或** 全屏路由). special=true 表示"我喜欢的音乐"
/// (曲目走 likedSongs)。
///
/// 走向由 [openDetail] 统一决定(方案 B · S4):
///   · 宽档 + 根路由 + 有右栏宿主 ⇒ 填右栏(此时用 [embedded] 形态: 去 AppBar /
///     去返回箭头 / 保留内容与滚动);
///   · 窄/中档, 或从"已经压上来的全屏页"里点 ⇒ 照旧 push 一整页(几何零变化)。
Future<void> showPlaylistDetail(
  BuildContext context, {
  required BigInt playlistId,
  required String name,
  String? dataDir,
  String? coverUrl,
  bool special = false,
  bool loggedIn = false,
  Set<BigInt> likedIds = const {},

  /// 红心实时真相(D06): 传访问器时, 本页每次 build 都把宿主的当前状态同步进
  /// 页内副本 —— 从播放条/歌曲菜单改的同曲红心也能立刻反映到详情页。
  /// 只给 [likedIds] 快照的旧调用方仍按快照工作(行为不变)。
  bool Function(BigInt id)? likedOf,
  PlaylistPlayback? playback,
  // 无宿主时用作初始快照。
  BigInt? currentTrackId,
  BigInt? currentPlaylistId,
  void Function(BigInt id, bool liked)? onLikeChanged,
}) {
  Widget build({required bool embedded}) => _PlaylistDetailPage(
    playlistId: playlistId,
    dataDir: dataDir,
    name: name,
    coverUrl: coverUrl,
    special: special,
    loggedIn: loggedIn,
    likedIds: likedIds,
    likedOf: likedOf,
    playback: playback,
    currentTrackId: currentTrackId,
    currentPlaylistId: currentPlaylistId,
    onLikeChanged: onLikeChanged,
    embedded: embedded,
  );
  return openDetail(
    context,
    key: playlistId,
    pane: (_) => build(embedded: true),
    route: () =>
        MaterialPageRoute<void>(builder: (_) => build(embedded: false)),
  );
}

class _PlaylistDetailPage extends StatefulWidget {
  const _PlaylistDetailPage({
    required this.playlistId,
    this.dataDir,
    required this.name,
    this.coverUrl,
    this.special = false,
    this.loggedIn = false,
    this.likedIds = const {},
    this.likedOf,
    this.playback,
    this.currentTrackId,
    this.currentPlaylistId,
    this.onLikeChanged,
    this.embedded = false,
  });

  /// 内嵌形态(主从分栏右栏): 没有 AppBar、没有返回箭头, 双列判据让位(右栏只有
  /// 420 宽, 按窗口宽切 300+12+528 会竖排溢出), 其余内容/滚动/四态全部照旧。
  final bool embedded;

  final BigInt playlistId;
  final String? dataDir;
  final String name;
  final String? coverUrl;
  final bool special;
  final bool loggedIn;
  final Set<BigInt> likedIds;

  /// 红心实时访问器(见 [showPlaylistDetail] 的同名参数); null = 只认 [likedIds] 快照.
  final bool Function(BigInt id)? likedOf;
  final PlaylistPlayback? playback;
  final BigInt? currentTrackId;
  final BigInt? currentPlaylistId;
  final void Function(BigInt id, bool liked)? onLikeChanged;

  @override
  State<_PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<_PlaylistDetailPage>
    with DetailSubscription<_PlaylistDetailPage> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _listKey = GlobalKey();
  final TextEditingController _filterController = TextEditingController();

  /// 筛选框焦点: 更多▾ 里的「搜索本页」请求它(筛选条已滚出视野时先滚回来)
  final FocusNode _filterFocus = FocusNode();

  /// 筛选条位置: 用它把筛选条滚进视野(单列/双列右栏都挂在同一个 sliver 里)
  final GlobalKey _toolbarKey = GlobalKey();

  /// 内联评论区锚点: AppBar 的评论入口经它把评论区滚进视野
  final GlobalKey _commentsKey = GlobalKey();
  String _filter = '';
  Timer? _searchTimer;
  int _searchGen = 0;
  bool _searching = false;
  String? _searchError;
  PlaylistSearch? _search;
  List<rust.SongDto>? _searchRows;
  final _removing = <BigInt>{};
  late final Future<BigInt> _openingUid;
  bool get _filtering => _filter.trim().isNotEmpty;
  List<rust.SongDto> get _rows => _filtering ? _searchRows ?? _songs : _songs;

  /// 曲目列表的展示顺序(视图层状态, 不持久化: 每进一次页面从正序开始).
  /// 倒序只改展示与"从本页起播"的灌队顺序, 不重排已在播的队列(PLAN §2).
  ListOrder _order = ListOrder.asc;

  rust.PlaylistDetail? _detail;

  /// 头部详情由本层持有 future 交给 [AsyncView]: 编辑歌单信息后的静默刷新
  /// 要把新数据包成"已完成的 future"换进去, 才不闪回整块加载态。
  late Future<rust.PlaylistDetail> _detailFuture;

  /// 当前歌单封面的取色结果(头部卡片主色调背景), null/回退时透明直通主题
  CoverPalette? _palette;
  bool get _subscribed =>
      optimisticSubscription ?? _detail?.subscribed ?? false;

  /// 歌单是不是自己的(创建者 uid == 当前账号 uid) —— 决定能否改名/删除/移出曲目
  bool _canEdit = false;
  bool _editingInfo = false;

  /// "移出曲目"模式: 开着的时候点曲目行 = 从歌单移除
  bool _editingTracks = false;

  String? _songsError;

  /// 分页: 已加载的曲目(展示序) + 页边界状态。
  ///
  /// 排序**不再本地翻转**(那样只能翻到已加载的那几页, 且与 offset 打架):
  /// 切序 = 清空 + 从第 0 页按新 `descending` 重取(PLAN §2.1-1)。
  static const int _pageSize = playlistPageSize;

  /// 与 PagedListView 同口径的触底预取距离
  static const double _prefetchDistance = 300;

  /// 「定位正在播放」最多顺序补拉的页数(不无限拉)
  static const int _locateMaxPages = 10;

  /// 已加载的曲目(展示序: 服务端已按 `_order` 排好)
  List<rust.SongDto> _songs = <rust.SongDto>[];

  /// 第一页是否已落地(false = 曲目区画骨架)
  bool _songsReady = false;

  /// 可枚举总数(回包 `total` = trackIds.length); null = 还没拿到。
  /// 回包 total 与它不同 ⇒ 整表 reset 一次(不做局部拼接)。
  int? _total;
  bool _hasMore = false;

  /// 下一页的**请求 offset**: 前进量恒为请求的 limit(上游丢条目也不变)
  int _nextOffset = 0;
  bool _loadingMore = false;

  /// 分页代际: 换序 / total 漂移 / 移出成功都会 ++, 让仍在飞的旧页作废
  int _pageGen = 0;

  /// 正在飞的翻页(并发 1): 滚动触底与队列续页共用同一份结果
  Future<List<rust.SongDto>>? _moreFuture;

  /// 内联评论区是否已挂载(点评论入口 / 滚到底附近才挂, 挂上后保留)
  bool _commentsMounted = false;
  int _commentCount = 0;

  /// 红心状态的页面内副本(渲染用)。
  ///
  /// 唯一真相在主页([AppActions.host] 的 `isLiked`, 即主页的"我喜欢的音乐"id 集合);
  /// 本副本承担三件事: 初值快照、本页红心点击的乐观翻转、"我喜欢的音乐"从
  /// `likedSongs` 学到的补齐。
  ///
  /// **实时回流(D06)**: 调用方传了 [likedOf] 时, [build] 开头会先把宿主当前状态
  /// 同步进来([_syncLikedFromHost]), 因此从播放条/歌曲菜单改的同曲红心也会反映到本页
  /// (分栏同屏时最多晚一帧)。没传访问器的旧调用方仍然只认入参快照。
  Set<BigInt> _liked = <BigInt>{};

  /// 正在等待宿主落定的乐观翻转(本页点了红心但请求还没回)。同步宿主真相时
  /// 跳过这些 id, 否则旧宿主快照会把乐观点亮立即抹掉(等回调完成后再对账)。
  final Set<BigInt> _pendingLikes = <BigInt>{};

  /// 把宿主红心真相同步进页内副本(D06)。
  ///
  /// 为什么在 build 里做: 宿主变更(主页 `_markLiked` 的 setState)会重建分栏, 本页作为
  /// 子节点跟着 build —— 这是唯一能拿到"最新真相"的时机; 本页没有被重建时也就没有
  /// 新的一帧要画。只对本页已知 id 求值(曲目 + 副本已有条目), 不重建全量集合。
  /// 纯派生缓存刷新, 不发通知/不 setState。
  void _syncLikedFromHost([bool Function(BigInt id)? hostLiked]) {
    // 显式访问器优先; 不会有访问器时退回全局动作宿主的 isLiked (pushed route
    // 与非首页调用点缺省接线也拿得到红心真相, 2026-12-14 回归修复)。
    final live = widget.likedOf ?? hostLiked;
    if (live == null) return;
    final loaded = _likedFromSongs;
    final ids = <BigInt>{...loaded, ..._liked};
    for (final id in ids) {
      if (_pendingLikes.contains(id)) continue;
      final liked = live(id) || (widget.special && loaded.contains(id));
      if (liked) {
        _liked.add(id);
      } else {
        _liked.remove(id);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _initialTrackId = nowPlayingSongId.value ?? widget.currentTrackId;
    nowPlayingSongId.addListener(_onTrackChanged);
    widget.playback?.changes.addListener(_onPlaybackChanged);
    _liked = Set<BigInt>.of(widget.likedIds);
    _openingUid = _currentUid();
    _detailFuture = _loadDetail();
    // 头部详情与第一页并行(互不 await): 头部先出, 曲目区先骨架再分段填充
    unawaited(_loadFirstPage());
  }

  @override
  void didUpdateWidget(_PlaylistDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playback?.changes != oldWidget.playback?.changes) {
      oldWidget.playback?.changes.removeListener(_onPlaybackChanged);
      widget.playback?.changes.addListener(_onPlaybackChanged);
    }
    if (widget.currentTrackId != oldWidget.currentTrackId) {
      _initialTrackId = nowPlayingSongId.value ?? widget.currentTrackId;
    }
    // 入参红心集合换了(例如还停在分栏里又被重新选中: openDetail 会拿新的
    // `likedIds` 重建本页) ⇒ 快照跟上, 不要留两份互不通知的状态(D06)。
    // 不需要 setState: didUpdateWidget 之后紧跟一次 build。
    // 有 [likedOf] 访问器时这份快照只是初值, build 里还会按宿主真相刷新。
    if (!setEquals(oldWidget.likedIds, widget.likedIds)) {
      _liked = Set<BigInt>.of(widget.likedIds);
      // "我喜欢的音乐"里已加载的曲目天然都在喜欢列表(与 initState 同口径补齐)
      if (widget.special) _liked.addAll(_likedFromSongs);
    }
  }

  @override
  void dispose() {
    nowPlayingSongId.removeListener(_onTrackChanged);
    widget.playback?.changes.removeListener(_onPlaybackChanged);
    _searchTimer?.cancel();
    _scroll.dispose();
    _filterController.dispose();
    _filterFocus.dispose();
    super.dispose();
  }

  // ---------- 数据 ----------

  /// 头部详情的取数入口(四态交给 [AsyncView]; 网络错误自动退避重试)。
  /// 顺带把封面取色 / 收藏态 / 可编辑态同步进页面 —— 失败不整页报错,
  /// 头部用入参兜底, 卡片里给一个小重试链接。
  Future<rust.PlaylistDetail> _loadDetail() async {
    final d = await retryNetwork(
      () => rust.playlistDetail(playlistId: widget.playlistId),
    );
    if (!mounted) return d;
    // 封面取色: 决定头部卡片的主色调背景(失败/灰白封面 → 回退主题, 不闪黑)
    paletteFromUrl(d.coverUrl ?? widget.coverUrl).then((palette) {
      if (!mounted) return;
      setState(() => _palette = palette);
    });
    final myUid = await _openingUid;
    if (!mounted) return d;
    setState(() {
      _detail = d;
      _commentCount = d.commentCount.toInt();
      _canEdit =
          widget.loggedIn &&
          !widget.special &&
          d.creatorId > BigInt.zero &&
          d.creatorId == myUid;
    });
    return d;
  }

  /// 重试(AsyncView 的 onRetry): 换 future 重取, 头部回到"入参兜底"形态
  void _retryDetail() {
    setState(() {
      _detailFuture = _loadDetail();
    });
  }

  /// 静默刷新(编辑歌单信息 / 改名成功后): 拿到新数据再换 future,
  /// 已渲染的卡片不闪回加载态; 失败保留旧内容(保存动作本身已有提示)。
  Future<void> _refreshDetailSilently() async {
    try {
      final d = await _loadDetail();
      if (!mounted) return;
      setState(() {
        _detailFuture = Future<rust.PlaylistDetail>.value(d);
      });
    } catch (_) {
      // 静默刷新失败: 不覆盖已渲染的头部
    }
  }

  /// 当前账号 uid(同步接口, 未登录返回 0). 用来判断歌单归属
  Future<BigInt> _currentUid() async {
    try {
      return await rust.myUid();
    } catch (_) {
      return BigInt.zero;
    }
  }

  /// "我喜欢的音乐"加载回来的曲目 id(含义见 `_liked` 的补齐注释)
  Set<BigInt> get _likedFromSongs => {for (final s in _rows) s.id};

  /// 取一页曲目: `offset` 是**当前展示序**里的下标, `descending` = 倒序。
  /// 「我喜欢的音乐」走 `likedSongsPage`(正序 = 最新在前), 其余逻辑相同。
  Future<rust.PlaylistSongPageDto> _fetchPage(int offset) {
    final descending = _order == ListOrder.desc;
    return retryNetwork(
      () => widget.special
          ? rust.likedSongsPage(
              offset: offset,
              limit: _pageSize,
              descending: descending,
            )
          : rust.playlistSongsPage(
              playlistId: widget.playlistId,
              offset: offset,
              limit: _pageSize,
              descending: descending,
            ),
    );
  }

  /// 本页没凑满一屏(上游丢了条目 / 末页刚好整除)且还有下一页 ⇒ 自动补拉一页。
  bool _shouldTopUp(int received, bool hasMore) =>
      hasMore && received < _pageSize;

  /// 回到列表顶部(切序 / total 漂移后的整表 reset)
  void _jumpToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// 取第 0 页(首屏 / 换序 / total 漂移 / 移出成功后的整表 reset 共用)。
  ///
  /// [silent] = 保留当前已渲染的列表直到新页落地(不闪骨架);
  /// [scrollToTop] = 重置后回到列表顶部。
  Future<void> _loadFirstPage({
    bool silent = false,
    bool scrollToTop = false,
  }) async {
    final gen = ++_pageGen;
    _searchTimer?.cancel();
    ++_searchGen;
    _search = null;
    _searchRows = null;
    _searchError = null;
    _searching = false;
    _moreFuture = null;
    setState(() {
      _songsError = null;
      _hasMore = false;
      _nextOffset = 0;
      _loadingMore = false;
      if (!silent) {
        _songs = <rust.SongDto>[];
        _songsReady = false;
        _total = null;
      }
    });
    if (scrollToTop) _jumpToTop();
    try {
      final page = await _fetchPage(0);
      if (!mounted || gen != _pageGen) return;
      setState(() {
        _songs = List<rust.SongDto>.of(page.songs);
        _songsReady = true;
        _total = page.total;
        _hasMore = page.hasMore;
        _nextOffset = _pageSize;
        // "我喜欢的音乐"里的曲目天然都在我喜欢列表, 并进红心集合
        // (主页的 likedIds 可能还没拉完, 以加载结果补齐)
        if (widget.special) _liked.addAll(_likedFromSongs);
      });
      if (_filtering && _hasMore) {
        _setFilter(_filter);
      } else if (_shouldTopUp(page.songs.length, page.hasMore)) {
        await _loadMorePage();
      }
    } catch (e) {
      if (!mounted || gen != _pageGen) return;
      setState(() {
        _songsError = friendlyError(e);
        // 已加载的页不动; 首屏失败则直接展示错误行(骨架退场)
        _songsReady = true;
      });
    }
  }

  /// 触底加载下一页(并发 1)。返回本次**新增**到列表里的曲目 —— 队列续页也用它。
  Future<List<rust.SongDto>> _loadMorePage() {
    final inflight = _moreFuture;
    if (inflight != null) return inflight;
    if (!_hasMore) {
      return Future<List<rust.SongDto>>.value(const <rust.SongDto>[]);
    }
    final future = _doLoadMore(topUp: true);
    _moreFuture = future;
    // 成功/失败都要释放闸门, 否则一次失败会把这个页面的翻页永久卡住
    future.then(
      (_) => _releaseMoreFuture(future),
      onError: (_) => _releaseMoreFuture(future),
    );
    return future;
  }

  void _releaseMoreFuture(Future<List<rust.SongDto>> f) {
    if (identical(_moreFuture, f)) _moreFuture = null;
  }

  /// 真翻页:
  /// - offset 前进量 = **请求的 limit**(不是返回条数);
  /// - 回包 total 与本地记录不同 ⇒ 整表 reset 一次(不做局部拼接);
  /// - [topUp] 只允许自动补一页, 不递归成“一直拉到满屏”。
  Future<List<rust.SongDto>> _doLoadMore({required bool topUp}) async {
    // 队列续页可能在页面已经关掉之后才回调: 已卸载就什么都不做
    if (!mounted) return const <rust.SongDto>[];
    final gen = _pageGen;
    final offset = _nextOffset;
    setState(() {
      _songsError = null;
      _loadingMore = true;
    });
    try {
      final page = await _fetchPage(offset);
      if (!mounted || gen != _pageGen) return const <rust.SongDto>[];
      final total = _total;
      if (total != null && page.total != total) {
        // total 漂移: 页边界全变了, 局部拼接会重复/漏条 ⇒ 整表从第 0 页重取
        // (先释放闸门, 否则 reset 里的补页会被自己这份 future 挡住)
        _moreFuture = null;
        await _loadFirstPage(silent: true);
        return const <rust.SongDto>[];
      }
      setState(() {
        _songs = <rust.SongDto>[..._songs, ...page.songs];
        _total = page.total;
        _hasMore = page.hasMore;
        // 前进量 = 请求 limit: 上游丢了条目(missing>0)时页边界也不变
        _nextOffset = offset + _pageSize;
        if (widget.special) _liked.addAll(_likedFromSongs);
      });
      if (topUp && _shouldTopUp(page.songs.length, page.hasMore)) {
        final extra = await _doLoadMore(topUp: false);
        return <rust.SongDto>[...page.songs, ...extra];
      }
      return page.songs;
    } catch (e) {
      if (!mounted || gen != _pageGen) return const <rust.SongDto>[];
      // 页级错误: 保留已加载页, 只把错误挂到列表尾部(可重试)
      setState(() => _songsError = friendlyError(e));
      return const <rust.SongDto>[];
    } finally {
      if (mounted && gen == _pageGen) {
        setState(() => _loadingMore = false);
      }
    }
  }

  LoadMoreSongs _queueContinuation() {
    final gen = _pageGen;
    return detailQueueContinuation(
      loaded: () => mounted && gen == _pageGen ? _songs : null,
      pageSize: _pageSize,
      loadMore: _loadMorePage,
      songsOf: (songs) => visibleSongs(songs, _liked),
    );
  }

  // ---------- 派生数据 ----------

  /// 统一的无版权可见性规则(与搜索/歌单列表一致)
  List<rust.SongDto> get _visible => visibleSongs(_rows, _liked);

  /// 搜索框本地过滤: 歌名、艺人或专辑, 大小写不敏感。
  ///
  /// **顺序完全来自服务端**(`_order` 已随分页请求下发), 本层不再翻转:
  /// 否则只能翻已加载的那页, 且倒序下序号/定位/队列三者口径不一。
  List<rust.SongDto> get _display {
    final q = _filter.trim().toLowerCase();
    if (q.isEmpty) {
      if (_removing.isEmpty) return _visible;
      return _visible.where((s) => !_removing.contains(s.id)).toList();
    }
    return [
      for (final s in _visible)
        if (!_removing.contains(s.id) && matchesPlaylistSong(s, q)) s,
    ];
  }

  int get _hiddenCount => hiddenUnplayableCount(_rows, _liked);

  // 无宿主时，第一份全局通知（包括清空）取代进页快照。
  BigInt? _initialTrackId;

  void _onTrackChanged() {
    _initialTrackId = nowPlayingSongId.value;
    _onPlaybackChanged();
  }

  void _onPlaybackChanged() => setState(() {});

  // 点行、播放全部和随机播放都由宿主更新队列。只追加、取消或跳曲时
  // 不能把用户点过的行当成正在播放，更不能和全局高亮取并集。
  BigInt? get _playingId {
    final live = widget.playback;
    return live == null ? _initialTrackId : live.trackId();
  }

  bool get _canLocate {
    final live = widget.playback;
    final source = live == null ? widget.currentPlaylistId : live.playlistId();
    return source == widget.playlistId && _playingId != null;
  }

  // ---------- 动作 ----------

  void _toast(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  Future<void> _toggleLike(rust.SongDto song) async {
    if (!widget.loggedIn) {
      _toast(tr('收藏需要先登录'));
      return;
    }
    // 走主页注入的动作宿主(`SongActionWiring.toggleLikeFor`): 同一行上红心与
    // "..."菜单里的喜欢因此是**同一个实现** —— 乐观翻转、失败回滚、通知栏红心
    // 同步、取消喜欢那条 3 秒提示都在那边(D05; 改造前这里是"先请求后改", 有网络
    // 延迟且从不同步通知栏)。
    final host = AppActions.maybeOf(context);
    final wasLiked = _liked.contains(song.id);
    setState(() {
      _applyLiked(song.id, !wasLiked);
      _pendingLikes.add(song.id);
    });
    try {
      if (host != null) {
        // onLikeChanged 已由宿主的 markLiked 完成, 这里不再重复回调
        await host.toggleLike(song);
      } else {
        // 没有动作宿主(单测/独立路由): 直接请求, 提示文案与宿主路径一致
        requireApplied(await rust.setLiked(trackId: song.id, liked: !wasLiked));
        widget.onLikeChanged?.call(song.id, !wasLiked);
        if (wasLiked) _toast(trArgs('已取消喜欢《{0}》', <Object?>[song.name]));
      }
    } catch (e) {
      if (!mounted) return;
      if (host == null) setState(() => _applyLiked(song.id, wasLiked));
      _toast(trArgs('收藏失败: {0}', <Object?>[friendlyWriteError(e)]));
    }
    _pendingLikes.remove(song.id);
    if (!mounted) return;
    // 宿主是唯一真相(成功时已翻转、失败时已回滚), 用它给本页副本对账
    final truth = host?.isLiked(song.id);
    if (truth != null && truth != _liked.contains(song.id)) {
      setState(() => _applyLiked(song.id, truth));
    }
  }

  void _applyLiked(BigInt id, bool liked) {
    if (liked) {
      _liked.add(id);
    } else {
      _liked.remove(id);
    }
  }

  Future<void> _toggleSubscribe() async {
    if (_detail == null) return;
    await setSubscription(
      target: !_subscribed,
      write: (target) => rust.setPlaylistSubscribed(
        playlistId: widget.playlistId,
        subscribed: target,
      ),
      addedMessage: tr('已收藏歌单'),
      removedMessage: tr('已取消收藏歌单'),
    );
  }

  /// 改名和简介是两笔独立写入。第二笔失败也要展示已生效的名称。
  Future<void> _showEditSheet() async {
    final d = _detail;
    if (d == null || _editingInfo) return;
    final current = AppActions.maybeOf(context)?.isCurrentSession;
    final edited = await showEditPlaylistInfoSheet(
      context,
      name: d.name,
      description: d.description,
    );
    if (edited == null || !mounted || current?.call() == false) return;
    final rename = edited.name.isNotEmpty && edited.name != d.name;
    final describe = edited.desc != d.description;
    if (!rename && !describe) return;
    setState(() => _editingInfo = true);
    var changed = false;
    try {
      if (rename) {
        requireApplied(
          await rust.renamePlaylist(playlistId: d.id, name: edited.name),
        );
        changed = true;
        if (!mounted || current?.call() == false) return;
      }
      if (describe) {
        requireApplied(
          await rust.updatePlaylistDesc(playlistId: d.id, desc: edited.desc),
        );
        changed = true;
      }
      if (current?.call() != false) _toast(tr('已保存'));
    } catch (e) {
      if (current?.call() != false) {
        _toast(trArgs('保存失败: {0}', <Object?>[friendlyWriteError(e)]));
      }
    } finally {
      if (changed && mounted && current?.call() != false) {
        await _refreshDetailSilently();
      }
      if (mounted) setState(() => _editingInfo = false);
    }
  }

  /// 右栏不是一条路由。删除回包只能关闭发起操作的详情，不能 pop 栈顶。
  Future<void> _confirmDelete() async {
    if (_editingInfo) return;
    final current = AppActions.maybeOf(context)?.isCurrentSession;
    final pane = widget.embedded ? detailPaneSlot.value : null;
    final route = widget.embedded ? null : ModalRoute.of(context);
    final ok = await confirmDeletePlaylist(
      context,
      _detail?.name ?? widget.name,
    );
    if (!ok || !mounted || current?.call() == false) return;
    setState(() => _editingInfo = true);
    try {
      requireApplied(await rust.deletePlaylist(playlistId: widget.playlistId));
      if (!mounted || current?.call() == false) return;
      if (widget.embedded) {
        if (!identical(pane, detailPaneSlot.value)) return;
        closeDetailPane();
      } else if (!dismissPopupRoute(route)) {
        return;
      }
      _toast(tr('歌单已删除'));
    } catch (e) {
      if (current?.call() != false) {
        _toast(trArgs('删除失败: {0}', <Object?>[friendlyWriteError(e)]));
      }
    } finally {
      if (mounted) setState(() => _editingInfo = false);
    }
  }

  /// 普通分页与索引命中都按 ID 乐观隐藏, 失败原位恢复。
  ///
  /// 成功后分页状态 reset 一次: 服务端的页边界与 offset 都因少了一首而漂移,
  /// 不 reset 下一次“加载更多”会跳过/重复一首。
  Future<void> _removeTrack(rust.SongDto song) async {
    final ok = await confirmRemoveTrack(context, song.name);
    if (!ok || !mounted) return;
    if (_removing.contains(song.id)) return;
    final gen = _pageGen;
    setState(() => _removing.add(song.id));
    try {
      requireApplied(
        await rust.removeFromPlaylist(
          playlistId: widget.playlistId,
          trackId: song.id,
        ),
      );
      if (!mounted) return;
      _toast(trArgs('已移出《{0}》', <Object?>[song.name]));
      await _loadFirstPage(silent: gen == _pageGen);
    } catch (e) {
      _toast(trArgs('移出失败: {0}', <Object?>[friendlyWriteError(e)]));
    } finally {
      if (mounted) setState(() => _removing.remove(song.id));
    }
  }

  void _showShareSheet() {
    showResourceShareSheet(
      context,
      kind: 'playlist',
      resourceId: widget.playlistId,
      message: _detail?.name ?? widget.name,
      link: 'https://music.163.com/#/playlist?id=${widget.playlistId}',
    );
  }

  /// 播放全部: 队列与「点行起播」同源 —— 都是当前展示列表(`_display`, 含排序/
  /// 筛选之后的顺序), 从第一首开始。续页闭包只在未筛选时注册(筛选态队列只是
  /// 子集, 续页会把未匹配的曲目混进来, 与 [_handleSongTap] 同口径)。
  void _playAll() {
    final display = _display;
    if (display.isEmpty) return;
    final filtering = _filter.trim().isNotEmpty;
    PlaybackBridge.instance.playSongs(
      display,
      0,
      playlistId: widget.playlistId,
      loadMore: filtering ? null : _queueContinuation(),
    );
  }

  /// 随机播放: 只随机**已加载**的展示列表(未加载的页不在本地, 无从随机), 结果是
  /// 同一批曲目的一个排列(多重集不变)。不注册续页闭包 —— 续页按原序追加, 与
  /// "随机"矛盾。toast 把口径说清, 免得被当成"整个歌单都打乱了"。
  void _shufflePlay() {
    final display = _display;
    if (display.isEmpty) return;
    final shuffled = List<rust.SongDto>.of(display);
    final rnd = Random();
    for (var i = shuffled.length - 1; i > 0; i--) {
      final j = rnd.nextInt(i + 1);
      final tmp = shuffled[i];
      shuffled[i] = shuffled[j];
      shuffled[j] = tmp;
    }
    PlaybackBridge.instance.playSongs(
      shuffled,
      0,
      playlistId: widget.playlistId,
    );
    _toast(trArgs('仅随机已加载的 {0} 首', <Object?>[shuffled.length]));
  }

  /// 点曲目行: 移出模式下 = 移出歌单; 否则按设置决定起播范围
  void _handleSongTap(rust.SongDto song, int index) {
    // 移出模式下点行 = 移出歌单(不动播放队列)
    if (_editingTracks) {
      _removeTrack(song);
      return;
    }
    // 已收藏的灰歌仍可移出，但点播和搜索追加都不能改变队列。
    if (!song.playable) {
      _toast(trArgs('《{0}》暂无版权, 无法播放', <Object?>[song.name]));
      return;
    }
    // 用户设置: 歌单内搜索后点歌, 是"只加当前歌"还是"切回完整列表"。
    // 没在筛选(或没有追加回调)时保持原行为: 按当前展示的列表起播。
    final filtering = _filter.trim().isNotEmpty;
    final action = AppSettings.instance.librarySearchPlayAction;
    // 播放能力走全局 PlaybackBridge 单入口; playlistId 是歌单队列的来源标记
    // (详情页"定位正在播放"据此判断当前队列是不是本歌单)
    final bridge = PlaybackBridge.instance;
    if (filtering &&
        action == LibrarySearchPlayAction.appendCurrent &&
        bridge.canAppendNext) {
      bridge.appendNext(song);
    } else if (filtering && action == LibrarySearchPlayAction.fullList) {
      final search = _search;
      if (search != null && search.ready && !search.complete) {
        // 命中可能在第 1400 首, 此时只掌握稀疏的结果。先播选中曲, 后台按原序补全。
        final liked = Set<BigInt>.of(_liked);
        final special = widget.special;
        bridge.playSongs(
          [song],
          0,
          playlistId: widget.playlistId,
          expand: (current) async {
            final songs = await search.expand(current);
            return special ? songs : visibleSongs(songs, liked);
          },
        );
      } else {
        final all = search?.complete == true
            ? (widget.special
                  ? search!.ordered
                  : visibleSongs(search!.ordered, _liked))
            : _visible;
        final idx = all.indexWhere((s) => s.id == song.id);
        if (idx < 0) return;
        bridge.playSongs(
          all,
          idx,
          playlistId: widget.playlistId,
          loadMore: search?.complete == true ? null : _queueContinuation(),
        );
      }
    } else {
      bridge.playSongs(
        _display,
        index,
        playlistId: widget.playlistId,
        // 筛选态下队列只是子集: 续页会把未匹配的曲目混进来, 所以不注册
        loadMore: filtering ? null : _queueContinuation(),
      );
    }
  }

  /// 切正序/倒序: **清空已加载并从第 0 页按新 `descending` 重取**。
  ///
  /// 不能只翻本地已加载的那几页 —— 那样页边界会与 offset 打架 (PLAN §2.1-1)。
  /// 正在播的队列不重排(PLAN §2), 所以队列正是本歌单且正在播时给一次提示;
  /// toast 语义与 S1 一致。
  void _toggleOrder() {
    setState(() {
      _order = _order == ListOrder.asc ? ListOrder.desc : ListOrder.asc;
    });
    unawaited(_loadFirstPage(scrollToTop: true));
    if (_canLocate) {
      _toast(tr('顺序已切换，下次起播生效'));
    }
  }

  /// "定位正在播放": 把正在播放的曲目滚进可视区。
  ///
  /// 当前曲目还没加载到时, 按顺序补拉(最多 [_locateMaxPages] 页)再找;
  /// 找不到给 toast, 不无限拉。行高恒定(= 列表的 itemExtent, 即 [rowExtentFor]),
  /// 实际偏移 = 曲目列表起点 + 行数 × 行高 (起点用 getOffsetToReveal 现场量,
  /// 因为头部/搜索框高度是动态的); 量不到就只保留行内高亮。
  Future<void> _locateCurrent() async {
    final trackId = _playingId;
    if (trackId == null || !_canLocate) return;
    final generation = _searchGen;
    bool sameTarget() =>
        generation == _searchGen && _canLocate && trackId == _playingId;
    var index = _display.indexWhere((s) => s.id == trackId);
    var pulled = 0;
    while (!_filtering && index < 0 && _hasMore && pulled < _locateMaxPages) {
      await _loadMorePage();
      if (!mounted || !sameTarget()) return;
      pulled += 1;
      index = _display.indexWhere((s) => s.id == trackId);
      // 补页失败时游标没前进，不能把同一页重试到定位上限，也不能误报缺歌。
      final error = _songsError;
      if (index < 0 && error != null) {
        _toast(error);
        return;
      }
    }
    if (index < 0) {
      _toast(tr('正在播放的曲目不在当前列表里'));
      return;
    }
    if (!_scroll.hasClients) return;
    var base = 0.0;
    final listRo = _listKey.currentContext?.findRenderObject();
    if (listRo != null && listRo.attached) {
      final viewport = RenderAbstractViewport.maybeOf(listRo);
      if (viewport != null) {
        base = viewport.getOffsetToReveal(listRo, 0).offset;
      }
    }
    // 行高恒定 ⇒ 目标是确定的; 但刚补进来的页可能晚一帧才进布局, 此刻的
    // maxScrollExtent 还是旧的 —— 第一次会被夹住, 之后再补一次到真实位置。
    final target = base + index * rowExtentFor(context);
    await _scroll.animateTo(
      target.clamp(0.0, _scroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
    if (pulled > 0 && mounted && sameTarget() && _scroll.hasClients) {
      final corrected = target.clamp(0.0, _scroll.position.maxScrollExtent);
      if ((corrected - _scroll.offset).abs() > 1) {
        await _scroll.animateTo(
          corrected,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeInOut,
        );
      }
    }
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    // 订阅动作宿主: host 身份变化(_markLiked/setLiked 后重投)时, pushed route
    // 也会重建本页并同步红心副本(否则分栏之外的行红心永远停在打开时快照)。
    final host = AppActions.maybeOf(context);
    // D06: 先拿宿主真相刷新红心副本, 再渲染(见 [_syncLikedFromHost])
    _syncLikedFromHost(host?.isLiked);
    final display = _display;
    // 内嵌形态(主从分栏右栏): 没有 AppBar/返回箭头 —— 否则右栏里会出现一条
    // "返回箭头退整页"的错语义。AppBar 的那 2 个动作(评论/更多▾)挪到顶部一行;
    // 播放全部/随机/收藏/移出曲目 在内容里的主行动区, 两种形态完全一致;
    // 双列判据必须让位: 右栏 420 宽按窗口尺寸(1280)判会切出 300+12+528 ⇒ 溢出。
    if (widget.embedded) {
      final actions = _buildActions();
      return Scaffold(
        body: Column(
          children: [
            if (actions.isNotEmpty)
              Padding(
                padding: kCardRowPadding,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: actions,
                ),
              ),
            Expanded(child: _buildSingleColumnBody(display)),
          ],
        ),
      );
    }
    return Scaffold(
      // 标题只在头部卡片里(用户反馈: 固定栏里的长歌名挤到只剩两个字);
      // 固定栏只放 2 个动作 —— 评论 + 更多▾(搜索本页/复制歌单名/分享/编辑/删除)。
      appBar: AppBar(actions: _buildActions()),
      // 双列判据用**窗口逻辑尺寸**(MediaQuery.sizeOf), 不是 body 的实测宽:
      // 壳层 ContentWidthLimit 把 body 限到 840, 拿它比 900 永远为假。
      // 窗口 >= 900 时 body 恰好 840 = 300 + 12 + 528, 两栏不挤压。
      body: twoColumnFor(MediaQuery.sizeOf(context))
          ? _buildTwoColumnBody(display)
          : _buildSingleColumnBody(display),
    );
  }

  /// 更多▾ 里的「搜索本页」: 筛选条滚出视野后也能一步回到筛选框 —— 先把筛选条
  /// 滚进视野, 再聚焦弹键盘。
  Future<void> _focusFilter() async {
    final toolbarContext = _toolbarKey.currentContext;
    if (toolbarContext != null) {
      await Scrollable.ensureVisible(
        toolbarContext,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeInOut,
      );
    }
    if (!mounted) return;
    _filterFocus.requestFocus();
  }

  /// AppBar(内嵌形态里是顶部动作行)的评论入口: 把末尾的内联评论区滚进视野。
  ///
  /// 评论区是**懒挂载**的(与曲目列表解耦): 先挂上, 等一帧布局完再把锚点滚进视野;
  /// 挂上后保留。
  Future<void> _scrollToComments() async {
    if (!_commentsMounted) {
      setState(() => _commentsMounted = true);
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    final anchor = _commentsKey.currentContext;
    if (anchor == null || !anchor.mounted) return;
    await Scrollable.ensureVisible(
      anchor,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  /// 评论入口的图标与 tooltip: **不挂数字徽标**。
  ///
  /// 2026-12-03 用户口径: 歌单/专辑等页面的评论数不能再以右上角红色数字徽标
  /// 常驻 —— 红色角标只用于与用户直接相关的沟通信息(未读消息/回复)。评论数
  /// 仍然保留在 tooltip 里(读屏/悬停/长按都拿得到), 信息不丢。
  ({Widget icon, String tooltip}) _commentsEntry() {
    const icon = Icon(Icons.mode_comment_outlined);
    final count = _commentCount;
    if (count <= 0) {
      return (icon: icon, tooltip: tr('查看评论'));
    }
    return (icon: icon, tooltip: trArgs('查看评论({0})', <Object?>[count]));
  }

  /// AppBar 动作(内嵌形态里挪到顶部一行): **只留 2 个** —— 评论 + 更多▾。
  ///
  /// 2026-12-09 收敛(审计 c-ia P1): 之前是 5 个图标平铺(评论/搜索/收藏/管理/分享),
  /// 300dp 屏只剩 4dp 余量、且把"播放全部"这个核心动作完全挤没了。现在:
  ///   · 收藏、移出曲目 = 主行动区([_buildActionRow])的按钮, 语义更直白;
  ///   · 搜索本页 / 复制歌单名 / 分享 / 编辑歌单信息 / 删除歌单 = 更多▾ 里的具名项(≤2 次点击)。
  List<Widget> _buildActions() {
    final comments = _commentsEntry();
    final name = _detail?.name ?? widget.name;
    return [
      IconButton(
        tooltip: comments.tooltip,
        icon: comments.icon,
        onPressed: _scrollToComments,
      ),
      PopupMenuButton<String>(
        tooltip: tr('更多'),
        icon: const Icon(Icons.more_vert),
        onSelected: (value) {
          switch (value) {
            case 'search':
              _focusFilter();
            case 'edit':
              _showEditSheet();
            case 'delete':
              _confirmDelete();
            case 'copy':
              copyTitle(context, name);
            case 'share':
              _showShareSheet();
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: 'search', child: Text(tr('搜索本页'))),
          if (name.trim().isNotEmpty)
            PopupMenuItem(value: 'copy', child: Text(tr('复制歌单名'))),
          PopupMenuItem(value: 'share', child: Text(tr('分享'))),
          // 自己的歌单才能改名/删除; 破坏性项排最后(移出曲目在主行动区, 不在这里)
          if (_canEdit && !_editingInfo) ...[
            PopupMenuItem(value: 'edit', child: Text(tr('编辑歌单信息'))),
            PopupMenuItem(value: 'delete', child: Text(tr('删除歌单'))),
          ],
        ],
      ),
    ];
  }

  /// 主行动区(头部卡片下沿): 播放全部 / 随机播放 / 收藏 / 移出曲目。
  ///
  /// 收藏在这里而不是 AppBar: 同一语义只留一份入口(审计 c-ia §2 的"订阅统一形态"
  /// 在专辑页是 AppBar 图标, 本页由头部下沿承担; 不再两份)。
  Widget _buildActionRow() {
    final canPlay = _display.isNotEmpty;
    return PlaylistActionRow(
      onPlayAll: canPlay ? _playAll : null,
      onShuffle: canPlay ? _shufflePlay : null,
      onToggleSubscribe: _toggleSubscribe,
      // "我喜欢的音乐"不提供收藏; 未登录/详情没拉到时也不知道收藏状态
      subscribeLabel: (!widget.special && widget.loggedIn && _detail != null)
          ? tr('收藏歌单')
          : null,
      subscribed: _subscribed,
      subscribeBusy: subscriptionBusy,
      // 自己的歌单才能进入"点行 = 移出"的模式(入口显式化, 不再藏在菜单第二项)
      onManage: _canEdit
          ? () => setState(() => _editingTracks = !_editingTracks)
          : null,
      managing: _editingTracks,
    );
  }

  /// 单列 body(窄/中档): 与双列改造前**逐像素一致** —— 同一棵 sliver 树、同一顺序,
  /// 双列分支只是把它一分为二, 这里一行几何都没有动。
  Widget _buildSingleColumnBody(List<rust.SongDto> display) => _withPaging(
    CustomScrollView(
      controller: _scroll,
      slivers: [
        _buildHeaderCard(),
        SliverToBoxAdapter(child: _buildActionRow()),
        if (_editingTracks) SliverToBoxAdapter(child: _editingBanner()),
        SliverToBoxAdapter(child: _buildToolbar()),
        if (_hiddenCount > 0) SliverToBoxAdapter(child: _buildHiddenNote()),
        _buildSongs(display),
        _buildSongsFooter(),
        if (_commentsMounted) _buildComments(),
        // 尾部呼吸量跟屏高走: 800dp 锚点上 listBottomBreathing 恰好是旧常量 24 ⇒
        // 这一页几何逐像素不变, 1280 高的屏才涨到 30(高屏下单栏不再显得尾巴被裁)。
        // **不叠 `viewPaddingOf().bottom`**: 屏幕底边的系统手势区由壳层底部条吃
        // (app_shell 已 removePadding), 叠上去就是双算 —— 口径见 layout.dart 的
        // listBottomPadding 注释。横向/顶部留白本页由头部卡片自理, 不动。
        SliverToBoxAdapter(
          child: SizedBox(height: AppMetrics.of(context).listBottomBreathing),
        ),
      ],
    ),
  );

  /// 双列 body(窗口 >= [kTwoColumnMinWidth] 且 >= [kTwoColumnMinHeight])。
  ///
  /// 切分点取「头部卡片 / 其余」: 左栏只有歌单信息(封面/标题/创建者/统计/简介),
  /// 右栏是曲目相关的一切(移出模式横幅 / 筛选条 / 无版权提示 / 曲目 / 评论) ——
  /// 窄档里这些块的相对顺序原样保留(横幅 -> 筛选 -> 提示 -> 曲目 -> 评论)。
  ///
  /// 滚动口径: **两列各自滚动**, 理由三点:
  ///   · 头部卡片在 300 宽下高度随简介展开/系统字号变化, 与曲目列表没有"同步滚动"
  ///     的语义关系; 绑在一起会让"定位正在播放"把左栏一起滚出视野;
  ///   · 右栏继续用 _scroll ⇒ [_locateCurrent] 的"量曲目列表起点"语义原样成立
  ///     (左栏不设 controller, 两列互不影响);
  ///   · 左栏内容比右栏短时, 右栏仍能滚满整个 body 高度, 不浪费。
  Widget _buildTwoColumnBody(List<rust.SongDto> display) {
    final info = ListView(
      key: const Key('playlist-detail-info-column'),
      padding: EdgeInsets.zero,
      children: [_buildHeaderContent(), _buildActionRow()],
    );
    final songs = _withPaging(
      CustomScrollView(
        key: const Key('playlist-detail-songs-column'),
        controller: _scroll,
        slivers: [
          if (_editingTracks) SliverToBoxAdapter(child: _editingBanner()),
          SliverToBoxAdapter(child: _buildToolbar()),
          if (_hiddenCount > 0) SliverToBoxAdapter(child: _buildHiddenNote()),
          _buildSongs(display),
          _buildSongsFooter(),
          if (_commentsMounted) _buildComments(),
          // 与单列分支同一口径(理由见 _buildSingleColumnBody 的注释)
          SliverToBoxAdapter(
            child: SizedBox(height: AppMetrics.of(context).listBottomBreathing),
          ),
        ],
      ),
    );
    return Row(
      // stretch: 两列同高, 顶部/底部严格对齐(顶部对齐是双列的第一条几何断言)
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: kTwoColumnListWidth, child: info),
        const SizedBox(width: kTwoColumnGap),
        Expanded(child: songs),
      ],
    );
  }

  Widget _editingBanner() => PlaylistEditingBanner(
    onDone: () => setState(() => _editingTracks = false),
  );

  /// 滚动监听: 触底前 [_prefetchDistance] 预取下一页(与 [PagedListView] 同口径),
  /// 并在这里把懒挂载的内联评论区挂上(滚到底附近 = 用户要看评论了)。
  Widget _withPaging(Widget scrollView) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: scrollView,
      );

  bool _onScrollNotification(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - _prefetchDistance) {
      if (!_filtering) unawaited(_loadMorePage());
      if (!_commentsMounted) setState(() => _commentsMounted = true);
    }
    return false;
  }

  /// 即时过滤已有行, 停止输入后再补索引。清空、换序和离页都阻止后续批次。
  void _setFilter(String value) {
    final gen = ++_searchGen;
    _searchTimer?.cancel();
    setState(() {
      _filter = value;
      _searchError = null;
      _searching = _filtering && _hasMore && _search?.complete != true;
      if (!_hasMore) {
        _searchRows = null;
      } else if (_filtering && _search?.ready == true) {
        _searchRows = _search!.ordered;
        if (widget.special) _liked.addAll(_likedFromSongs);
      }
    });
    if (!_searching) return;
    _searchTimer = Timer(const Duration(milliseconds: 220), () {
      unawaited(_scan(gen));
    });
  }

  Future<void> _scan(int gen) async {
    bool current() => mounted && gen == _searchGen;
    try {
      final uid = await _openingUid;
      if (!current()) return;
      final search = _search ??= PlaylistSearch(
        playlistId: widget.playlistId,
        special: widget.special,
        descending: _order == ListOrder.desc,
        dataDir: widget.dataDir,
        uid: uid,
      );
      await search.scan(
        query: _filter.trim().toLowerCase(),
        loaded: _songs,
        expectedTotal: _total!,
        current: current,
        changed: () {
          if (!current()) return;
          setState(() {
            _searchRows = search.ordered;
            if (widget.special) _liked.addAll(_likedFromSongs);
          });
        },
      );
    } on PlaylistChanged {
      if (current()) {
        setState(() => _searchError = tr('歌单或账号已变更，请重新打开歌单'));
      }
    } catch (e) {
      if (current()) setState(() => _searchError = friendlyError(e));
    } finally {
      if (current()) setState(() => _searching = false);
    }
  }

  /// 曲目列表尾部: 加载中 / 加载更多失败(可重试) / 到底文案。
  ///
  /// 页级错误只挂在尾部(**不清已加载页**); 首屏错误/空态仍由
  /// [PlaylistSongsSliver] 负责。
  Widget _buildSongsFooter() {
    if (_songs.isEmpty && !(_filtering && _hasMore)) {
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final theme = Theme.of(context);
    Widget box(Widget child) => SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kPagePadding,
          vertical: 16,
        ),
        child: child,
      ),
    );
    if (_filtering && _hasMore) {
      final error = _searchError;
      if (error != null) {
        return box(
          InlineError(message: error, onRetry: () => _setFilter(_filter)),
        );
      }
      if (_searching) {
        return box(Center(child: Text(tr('正在搜索…'))));
      }
      return const SliverToBoxAdapter(child: SizedBox.shrink());
    }
    final error = _songsError;
    if (error != null) {
      return box(
        InlineError(message: error, onRetry: () => unawaited(_loadMorePage())),
      );
    }
    if (_loadingMore) {
      return box(const Center(child: LoadingView.inline(size: 20)));
    }
    if (!_hasMore) {
      return box(
        Center(
          child: Text(
            trArgs('已加载全部 {0} 首', <Object?>[_songs.length]),
            style: theme.textTheme.labelSmall,
          ),
        ),
      );
    }
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  Widget _buildComments() => SliverToBoxAdapter(
    child: CommentThread(
      key: _commentsKey,
      kind: 'playlist',
      resourceId: widget.playlistId,
      totalHint: _commentCount,
      trackCountChange: (write, delta) async {
        final ok = await write;
        if (ok && mounted) {
          setState(() {
            _commentCount += delta;
            if (_commentCount < 0) _commentCount = 0;
          });
        }
        return ok;
      },
      // 评论分享卡片的语境(需求 10): 来自哪个歌单
      shareSourceTitle: widget.name,
      shareSourceKind: commentSourceKindLabel('playlist'),
    ),
  );

  /// 头部卡片: 四态收敛到 [AsyncView] —— 加载中/出错都用"入参兜底"的卡片
  /// (改造前也是立刻渲染兜底卡片, 不转圈), 出错时卡片右下角给"点击重试";
  /// 有数据时换成完整卡片。
  Widget _buildHeaderCard() => SliverToBoxAdapter(child: _buildHeaderContent());

  /// 头部卡片本体: 单列进 sliver, 双列直接进左栏 ListView(不再套 sliver)。
  Widget _buildHeaderContent() => AsyncView<rust.PlaylistDetail>(
    future: _detailFuture,
    onRetry: _retryDetail,
    // detail 是对象(不是 List/String), 不会落到空态; 文案只为断言/兜底
    emptyText: tr('歌单详情暂无数据'),
    loadingBuilder: (_) => _headerCard(null, null, null),
    errorBuilder: (_, error, retry) =>
        _headerCard(null, friendlyError(error), retry),
    builder: (_, detail, _) => _headerCard(detail, null, null),
  );

  /// 头部卡片「创建者」的点击: 进他人主页。uid = 0(官方/系统歌单)不可点。
  VoidCallback? _openCreatorOf(rust.PlaylistDetail? d) {
    if (d == null || d.creatorId <= BigInt.zero) return null;
    return () => showUserPage(
      context,
      userId: d.creatorId,
      fallbackNickname: d.creatorName,
    );
  }

  Widget _headerCard(
    rust.PlaylistDetail? detail,
    String? error,
    VoidCallback? retry,
  ) => PlaylistHeaderCard(
    detail: detail,
    name: widget.name,
    fallbackCoverUrl: widget.coverUrl,
    palette: _palette,
    detailError: error,
    onRetry: retry ?? _retryDetail,
    onOpenCreator: _openCreatorOf(detail),
  );

  Widget _buildToolbar() => PlaylistFilterBar(
    key: _toolbarKey,
    controller: _filterController,
    focusNode: _filterFocus,
    filter: _filter,
    onChanged: _setFilter,
    onClear: () {
      _filterController.clear();
      _setFilter('');
    },
    order: _order,
    onToggleOrder: _toggleOrder,
    canLocate: _canLocate,
    onLocate: _locateCurrent,
  );

  Widget _buildHiddenNote() => PlaylistHiddenNote(count: _hiddenCount);

  Widget _buildSongs(List<rust.SongDto> display) => PlaylistSongsSliver(
    // null = 骨架(第一页还没落地)
    songs: _songsReady ? _rows : null,
    error: _songs.isEmpty && !_hasMore ? _songsError : null,
    pendingSearch: _filtering && (_searching || _searchError != null),
    display: display,
    filter: _filter,
    special: widget.special,
    hiddenCount: _hiddenCount,
    playingId: _playingId,
    liked: _liked,
    listKey: _listKey,
    onRetry: () => unawaited(_loadFirstPage()),
    onToggleLike: _toggleLike,
    onTapSong: _handleSongTap,
  );
}
