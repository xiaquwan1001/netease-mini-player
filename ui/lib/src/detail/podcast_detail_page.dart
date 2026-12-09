import 'dart:async';
import 'dart:math' show Random;

import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../comment_thread.dart';
import '../cover_art.dart';
import '../error_views.dart' show InlineError;
import '../expandable_text.dart';
import '../layout.dart'
    show
        kCardRowPadding,
        kPagePadding,
        kTwoColumnGap,
        kTwoColumnListWidth,
        rowExtentFor,
        twoColumnFor;
import '../list_order.dart' show ListOrder;
import '../net_retry.dart';
import '../order_toggle.dart' show OrderToggle;
import '../playback_bridge.dart';
import '../podcast.dart' show ProgramDetailSheet, ProgramDetailLoader;
import '../radio_subscribers_page.dart';
import '../rust/api_all.dart' as rust;
import '../state_views.dart' show LoadingView;
import '../toast.dart' show showToast, showUndoToast;
import '../user/user_page.dart' show showUserPage;
import '../detail_pane.dart' show openDetail;
import 'detail_shared.dart' show DetailSkeletonList, showResourceShareSheet;
import 'playlist_detail_parts.dart' show PlaylistActionRow;
import 'podcast_program_row.dart' show PodcastProgramRow;
import '../i18n/i18n.dart';

/// 播客详情(拉完整详情): 测试可注入; 缺省走 FFI `podcastRadio`
typedef PodcastRadioLoader = Future<rust.PodcastRadio> Function(BigInt radioId);

/// 打开播客/电台详情(主从分栏的右栏 **或** 全屏路由)。
///
/// 走向由 [openDetail] 统一决定(与歌单详情同一个入口形状): 宽档 + 根路由 + 有右栏
/// 宿主 ⇒ 填右栏(此时用 [embedded] 形态); 否则照旧 push 一整页(几何零变化)。
///
/// [loggedIn] 只用于「未登录先提示」; null = 不知道, 由 FFI 的 auth 错误兼管。
/// [loadRadioDetail] 用于补齐列表通道没有的收藏态/主播 uid/收藏数(F5)。
Future<void> showPodcastDetail(
  BuildContext context, {
  required rust.PodcastRadio radio,
  ProgramDetailLoader? loadProgramDetail,
  PodcastRadioLoader? loadRadioDetail,
  bool? loggedIn,
}) {
  Widget build({required bool embedded}) => _PodcastDetailPage(
    radio: radio,
    loadProgramDetail:
        loadProgramDetail ?? (id) => rust.podcastProgram(programId: id),
    loadRadioDetail: loadRadioDetail ?? (id) => rust.podcastRadio(radioId: id),
    loggedIn: loggedIn,
    embedded: embedded,
  );
  return openDetail(
    context,
    key: radio.id,
    pane: (_) => build(embedded: true),
    route: () =>
        MaterialPageRoute<void>(builder: (_) => build(embedded: false)),
  );
}

class _PodcastDetailPage extends StatefulWidget {
  const _PodcastDetailPage({
    required this.radio,
    required this.loadProgramDetail,
    required this.loadRadioDetail,
    this.loggedIn,
    this.embedded = false,
  });

  final rust.PodcastRadio radio;

  /// 内嵌形态(主从分栏右栏): 没有 AppBar、没有返回箭头, 双列判据让位 ——
  /// 右栏只有 420 宽(kDetailPaneWidth), 按窗口尺寸(1280)判双列会切出
  /// 300 + 12 + 108, 节目列被压成 108dp。与歌单详情的 `embedded` 同口径:
  /// 强制单列, 动作(评论/搜索/收藏/分享)从 AppBar 挪到顶部一行。
  final bool embedded;

  /// 单集详情(podcast_program), 测试可注入 mock
  final ProgramDetailLoader loadProgramDetail;

  /// 电台完整详情(podcast_radio): 补收藏态/主播 uid/收藏数
  final PodcastRadioLoader loadRadioDetail;

  /// null = 登录态未知(不拦, 由 FFI 的 auth 错误提示)
  final bool? loggedIn;

  @override
  State<_PodcastDetailPage> createState() => _PodcastDetailPageState();
}

class _PodcastDetailPageState extends State<_PodcastDetailPage> {
  final TextEditingController _filterController = TextEditingController();

  /// 筛选框焦点: 更多▾ 里的「搜索本页」请求它(筛选条已滚出视野时先滚回来)
  final FocusNode _filterFocus = FocusNode();

  /// 筛选条位置(AppBar 搜索按钮用 ensureVisible 把它滚进视野)
  final GlobalKey _toolbarKey = GlobalKey();

  /// 内联评论区锚点: AppBar 的评论入口经它把评论区滚进视野(F5-F2)
  final GlobalKey _commentsKey = GlobalKey();

  /// 单列 body / 双列右栏的滚动口(AppBar 搜索按钮靠它 ensureVisible;
  /// 左栏不挂 controller, 两列各自滚动互不影响)
  final ScrollController _scroll = ScrollController();
  String _filter = '';

  String? _programsError;

  /// 分页: 已加载的节目 + 页边界状态。
  ///
  /// 倒序**走服务端 `asc`**(不是把本地 100 条翻转 —— 那样只能翻到已加载的那页):
  /// 切序 = 清空 + 从第 0 页按新 `ascending` 重取(PLAN §2.1-5)。
  static const int _pageSize = 100;
  static const double _prefetchDistance = 300;

  /// 已加载的节目(展示序: 服务端已按 `_order` 排好)
  List<rust.PodcastProgramDto> _programs = <rust.PodcastProgramDto>[];

  /// 第一页是否已落地(false = 节目区画骨架)
  bool _programsReady = false;
  bool _hasMore = false;

  /// 下一页的**请求 offset**(前进量恒为请求的 limit)
  int _nextOffset = 0;
  bool _loadingMore = false;

  /// 分页代际: 换序会让仍在飞的旧页作废
  int _pageGen = 0;
  Future<List<rust.PodcastProgramDto>>? _moreFuture;

  /// 节目列表的展示顺序(视图层状态, 不持久化: 每次进页从正序开始)
  ListOrder _order = ListOrder.asc;

  /// 内联评论区是否已挂载(点评论入口 / 滚到底附近才挂, 挂上后保留)
  bool _commentsMounted = false;

  /// 列表通道不带收藏态/主播 uid/收藏数 ⇒ 进页时用 podcast_radio 补一次。
  /// 失败不影响页面(就用在列表里拿到的那份), 所以不报错。
  late rust.PodcastRadio _radio = widget.radio;

  /// 收藏态: 先用列表里的(可能 null = 未知), 详情回来后以详情为准
  bool? _subed;

  /// 收藏数(头部「N 人收藏」+ 听众列表入口)
  late int _subCount = widget.radio.subCount.toInt();
  bool _subBusy = false;

  @override
  void initState() {
    super.initState();
    _subed = widget.radio.subed;
    unawaited(_loadFirstPage());
    _loadRadioDetail();
  }

  Future<void> _loadRadioDetail() async {
    try {
      final detail = await widget.loadRadioDetail(widget.radio.id);
      if (!mounted) return;
      setState(() {
        _radio = detail;
        _subed = detail.subed ?? _subed;
        _subCount = detail.subCount.toInt();
      });
    } catch (_) {
      // 详情拉不到不影响节目列表: 页面仍用入参那份(收藏按钮保持未知态)
    }
  }

  /// 收藏/取消收藏电台(与歌单收藏同款口径: 成功后本地切换, 取消给 5 秒撤销;
  /// 未登录先提示而不发请求)。
  Future<void> _toggleSubscribe() async {
    if (_subBusy) return;
    if (widget.loggedIn == false) {
      _toast(tr('收藏需要先登录'));
      return;
    }
    final target = !(_subed ?? false);
    setState(() => _subBusy = true);
    try {
      final ok = await rust.setPodcastSubscribed(
        radioId: _radio.id,
        subscribed: target,
      );
      if (!mounted) return;
      if (ok) {
        setState(() {
          _subed = target;
          _subCount = target
              ? _subCount + 1
              : (_subCount > 0 ? _subCount - 1 : 0);
        });
        if (target) {
          _toast(tr('已收藏播客'));
        } else {
          showUndoToast(
            context,
            message: tr('已取消收藏播客'),
            onUndo: () => _toggleSubscribe(),
          );
        }
      } else {
        _toast(tr('操作未生效, 请稍后重试'));
      }
    } catch (e) {
      _toast(friendlyError(e));
    } finally {
      if (mounted) setState(() => _subBusy = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  @override
  void dispose() {
    _filterController.dispose();
    _filterFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 取一页节目: `ascending = false` = 服务端默认顺序(最新在前), `true` = 最早在前。
  /// 倒序是 `ListOrder.desc` ⇒ `ascending: true`(服务端 `asc`, 不是本地翻转)。
  Future<List<rust.PodcastProgramDto>> _fetchPage(int offset) => retryNetwork(
    () => rust.podcastProgramsOrdered(
      radioId: widget.radio.id,
      limit: _pageSize,
      offset: offset,
      ascending: _order == ListOrder.desc,
    ),
  );

  /// 本页没凑满一屏且还有下一页 ⇒ 自动补拉一页
  bool _shouldTopUp(int received, bool hasMore) =>
      hasMore && received < _pageSize;

  /// 取第 0 页(首屏 / 换序后的整表 reset)
  Future<void> _loadFirstPage({bool scrollToTop = false}) async {
    final gen = ++_pageGen;
    _moreFuture = null;
    setState(() {
      _programsError = null;
      _programs = <rust.PodcastProgramDto>[];
      _programsReady = false;
      _hasMore = false;
      _nextOffset = 0;
      _loadingMore = false;
    });
    if (scrollToTop && _scroll.hasClients) _scroll.jumpTo(0);
    try {
      final programs = await _fetchPage(0);
      if (!mounted || gen != _pageGen) return;
      setState(() {
        _programs = _playable(programs);
        _programsReady = true;
        // hasMore 只看**回包条数**(过滤掉的无音频节目不算进去)
        _hasMore = programs.length >= _pageSize;
        _nextOffset = _pageSize;
      });
      if (_shouldTopUp(programs.length, _hasMore)) {
        await _loadMorePage();
      }
    } catch (e) {
      if (!mounted || gen != _pageGen) return;
      setState(() {
        _programsError = friendlyError(e);
        _programsReady = true;
      });
    }
  }

  /// 触底加载下一页(并发 1)。返回本次**新增**到列表里的节目 —— 队列续页也用它。
  Future<List<rust.PodcastProgramDto>> _loadMorePage() {
    final inflight = _moreFuture;
    if (inflight != null) return inflight;
    if (!_hasMore) {
      return Future<List<rust.PodcastProgramDto>>.value(
        const <rust.PodcastProgramDto>[],
      );
    }
    final future = _doLoadMore(topUp: true);
    _moreFuture = future;
    future.then(
      (_) => _releaseMoreFuture(future),
      onError: (_) => _releaseMoreFuture(future),
    );
    return future;
  }

  void _releaseMoreFuture(Future<List<rust.PodcastProgramDto>> f) {
    if (identical(_moreFuture, f)) _moreFuture = null;
  }

  Future<List<rust.PodcastProgramDto>> _doLoadMore({
    required bool topUp,
  }) async {
    // 队列续页可能在页面已经关掉之后才回调: 已卸载就什么都不做
    if (!mounted) return const <rust.PodcastProgramDto>[];
    final gen = _pageGen;
    final offset = _nextOffset;
    setState(() {
      _programsError = null;
      _loadingMore = true;
    });
    try {
      final programs = await _fetchPage(offset);
      if (!mounted || gen != _pageGen) {
        return const <rust.PodcastProgramDto>[];
      }
      setState(() {
        _programs = <rust.PodcastProgramDto>[
          ..._programs,
          ..._playable(programs),
        ];
        _hasMore = programs.length >= _pageSize;
        // 前进量 = 请求 limit(不是回包条数): 上游丢条目时页边界也不变
        _nextOffset = offset + _pageSize;
      });
      if (topUp && _shouldTopUp(programs.length, _hasMore)) {
        final extra = await _doLoadMore(topUp: false);
        return <rust.PodcastProgramDto>[...programs, ...extra];
      }
      return programs;
    } catch (e) {
      if (!mounted || gen != _pageGen) {
        return const <rust.PodcastProgramDto>[];
      }
      setState(() => _programsError = friendlyError(e));
      return const <rust.PodcastProgramDto>[];
    } finally {
      if (mounted && gen == _pageGen) {
        setState(() => _loadingMore = false);
      }
    }
  }

  /// song 为空的节目没有音频本体, 不进列表(点了也没法播)
  List<rust.PodcastProgramDto> _playable(List<rust.PodcastProgramDto> list) => [
    for (final p in list)
      if (p.song != null) p,
  ];

  /// 队列续页闭包: 播到队尾时补齐页节目(与滚动触底共用同一个并发闸)
  Future<List<rust.SongDto>> _loadMoreQueueSongs() async {
    final page = await _loadMorePage();
    return [
      for (final p in page)
        if (p.song != null) p.song!,
    ];
  }

  /// 搜索框本地过滤: 节目名 contains, 大小写不敏感。
  /// 顺序完全来自服务端(`_order` 已随分页请求下发), 本层不再翻转。
  List<rust.PodcastProgramDto> get _display {
    final q = _filter.trim().toLowerCase();
    if (q.isEmpty) return _programs;
    return [
      for (final p in _programs)
        if (p.name.toLowerCase().contains(q)) p,
    ];
  }

  void _showShareSheet() {
    showResourceShareSheet(
      context,
      kind: 'djradio',
      resourceId: widget.radio.id,
      message: widget.radio.name,
      link: 'https://music.163.com/#/djradio?id=${widget.radio.id}',
    );
  }

  /// 更多▾ 里的「搜索本页」: 把筛选条滚进视野后聚焦弹键盘(节目列表滚下去时也能
  /// 一步回到筛选框)。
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

  /// AppBar 的评论入口: 把末尾的内联评论区滚进视野(与歌单详情同一套模式)。
  /// 评论区是懒挂载的: 先挂上, 等一帧布局完再滚。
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

  /// 展示列表里的可播曲目(节目播放的就是它对应的曲目, 没有音频本体的节目
  /// 已经在 [_playable] 里被过滤掉)。行序 = 队列序, 三种起播入口同源。
  List<rust.SongDto> _songsOf(List<rust.PodcastProgramDto> display) => [
    for (final p in display)
      if (p.song != null) p.song!,
  ];

  /// 播放全部: 从第一期的曲目起播整份展示列表; 续页闭包只在未筛选时注册
  /// (筛选态队列只是子集, 与 [_playProgram] 同口径)。
  void _playAll() {
    final songs = _songsOf(_display);
    if (songs.isEmpty) return;
    PlaybackBridge.instance.playSongs(
      songs,
      0,
      loadMore: _filter.trim().isEmpty ? _loadMoreQueueSongs : null,
    );
  }

  /// 随机播放: 只随机**已加载**的展示列表, 结果是同一批曲目的一个排列。
  /// 不注册续页闭包(续页按原序追加, 与"随机"矛盾); toast 说明口径。
  void _shufflePlay() {
    final songs = List<rust.SongDto>.of(_songsOf(_display));
    if (songs.isEmpty) return;
    final rnd = Random();
    for (var i = songs.length - 1; i > 0; i--) {
      final j = rnd.nextInt(i + 1);
      final tmp = songs[i];
      songs[i] = songs[j];
      songs[j] = tmp;
    }
    PlaybackBridge.instance.playSongs(songs, 0);
    _toast(trArgs('仅随机已加载的 {0} 首', <Object?>[songs.length]));
  }

  /// display 已经过滤掉 song 为空的节目, 行序即可播队列序; index 与 list 同源。
  void _playProgram(int index) {
    final display = _display;
    if (index < 0 || index >= display.length) return;
    final p = display[index];
    final songs = _songsOf(display);
    if (songs.isEmpty || p.song == null) return;
    final songIndex = songs.indexWhere((s) => s.id == p.song!.id);
    PlaybackBridge.instance.playSongs(
      songs,
      songIndex < 0 ? 0 : songIndex,
      // 筛选态下队列只是子集: 续页会把未匹配的节目混进来, 所以不注册
      loadMore: _filter.trim().isEmpty ? _loadMoreQueueSongs : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final radio = _radio;
    final actions = _buildActions();
    // 内嵌形态(主从分栏右栏): 没有 AppBar/返回箭头 —— 否则右栏里会出现一条
    // "返回箭头退整页"的错语义。动作一个不少, 挪到顶部一行; 双列判据必须让位
    // (右栏 420 宽按窗口判会切出 300 + 12 + 108)。与歌单详情同形状。
    if (widget.embedded) {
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
            Expanded(child: _buildSingleColumnBody(radio)),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(actions: actions),
      // 双列判据用**窗口逻辑尺寸**(MediaQuery.sizeOf), 不是 body 的实测宽:
      // 壳层 ContentWidthLimit 把 body 限到 840, 拿它比 900 永远为假。
      // 窗口 >= 900 时 body 恰好 840 = 300 + 12 + 528, 两栏不挤压。
      // 内嵌形态(右栏)已在上面拦下, 不走这个判据。
      // 与歌单详情(detail/playlist_detail_page.dart)共用同一个判据与切分口径。
      body: twoColumnFor(MediaQuery.sizeOf(context))
          ? _buildTwoColumnBody(radio)
          : _buildSingleColumnBody(radio),
    );
  }

  /// AppBar(内嵌形态里是顶部动作行)的动作: **只留 2 个** —— 评论 + 更多▾。
  ///
  /// 2026-12-09 收敛(审计 c-ia P1): 之前是 4 个图标平铺(评论/搜索/收藏/分享)且
  /// 完全没有"播放全部"。现在收藏进主行动区, 搜索本页/分享进更多▾ 的具名项。
  /// 电台名只在头部卡片里(用户反馈 F5-F3: 固定栏里的长名挤成两个字)。
  List<Widget> _buildActions() => [
    IconButton(
      tooltip: tr('查看评论'),
      icon: const Icon(Icons.mode_comment_outlined),
      onPressed: _scrollToComments,
    ),
    PopupMenuButton<String>(
      tooltip: tr('更多'),
      icon: const Icon(Icons.more_vert),
      onSelected: (value) {
        switch (value) {
          case 'search':
            _focusFilter();
          case 'share':
            _showShareSheet();
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: 'search', child: Text(tr('搜索本页'))),
        PopupMenuItem(value: 'share', child: Text(tr('分享'))),
      ],
    ),
  ];

  /// 主行动区(头部卡片下沿): 播放全部 / 随机播放 / 收藏。
  ///
  /// 听众入口仍在头部卡片的「N 人收藏」(用户反馈 F5: 不要两个 icon 堆在 AppBar 上)。
  Widget _buildActionRow() => PlaylistActionRow(
    onPlayAll: _songsOf(_display).isEmpty ? null : _playAll,
    onShuffle: _songsOf(_display).isEmpty ? null : _shufflePlay,
    onToggleSubscribe: _toggleSubscribe,
    subscribeLabel: tr('收藏播客'),
    subscribed: _subed ?? false,
    subscribeBusy: _subBusy,
  );

  /// 单列 body(窄/中档): 与双列改造前**逐像素一致** —— 同一棵 sliver 树、同一顺序。
  Widget _buildSingleColumnBody(rust.PodcastRadio radio) => _withPaging(
    CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(child: _buildHeaderCard(radio)),
        SliverToBoxAdapter(child: _buildActionRow()),
        SliverToBoxAdapter(child: _buildToolbar()),
        _buildPrograms(_display),
        _buildProgramsFooter(),
        if (_commentsMounted) _buildComments(radio),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    ),
  );

  /// 双列 body(窗口 >= [kTwoColumnMinWidth] 且 >= [kTwoColumnMinHeight])。
  ///
  /// 切分点取「播客信息 / 节目相关的一切」: 左栏只有电台信息卡(封面/标题/主播/统计/
  /// 简介), 右栏是筛选框 + 节目列表 + 评论 —— 与歌单详情同构, 窄档里这些块的相对
  /// 顺序原样保留(信息卡 -> 筛选 -> 节目 -> 评论)。
  ///
  /// 滚动口径与歌单详情双列一致: **两列各自滚动**。
  /// 右栏挂 [_scroll] —— AppBar 常驻搜索按钮靠 ensureVisible 把筛选条滚回视野;
  /// 左栏保持无 controller, 两列互不影响。
  Widget _buildTwoColumnBody(rust.PodcastRadio radio) {
    final info = ListView(
      key: const Key('podcast-detail-info-column'),
      padding: EdgeInsets.zero,
      children: [_buildHeaderCard(radio), _buildActionRow()],
    );
    final programs = _withPaging(
      CustomScrollView(
        key: const Key('podcast-detail-programs-column'),
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(child: _buildToolbar()),
          _buildPrograms(_display),
          _buildProgramsFooter(),
          if (_commentsMounted) _buildComments(radio),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
    return Row(
      // stretch: 两列同高, 顶部/底部严格对齐(顶部对齐是双列的第一条几何断言)
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: kTwoColumnListWidth, child: info),
        const SizedBox(width: kTwoColumnGap),
        Expanded(child: programs),
      ],
    );
  }

  /// 滚动监听: 触底前 [_prefetchDistance] 预取下一页; 并在滚到底附近时
  /// 把懒挂载的内联评论区挂上。
  Widget _withPaging(Widget scrollView) =>
      NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: scrollView,
      );

  bool _onScrollNotification(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    if (n.metrics.pixels >= n.metrics.maxScrollExtent - _prefetchDistance) {
      unawaited(_loadMorePage());
      if (!_commentsMounted) setState(() => _commentsMounted = true);
    }
    return false;
  }

  /// 节目列表尾部: 加载中 / 加载更多失败(可重试) / 到底文案。
  /// 页级错误只挂在尾部(**不清已加载页**)。
  Widget _buildProgramsFooter() {
    if (_programs.isEmpty) {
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
    final error = _programsError;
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
            trArgs('已加载全部 {0} 期', <Object?>[_programs.length]),
            style: theme.textTheme.labelSmall,
          ),
        ),
      );
    }
    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }

  Widget _buildComments(rust.PodcastRadio radio) => SliverToBoxAdapter(
    child: CommentThread(
      key: _commentsKey,
      kind: 'podcast',
      resourceId: radio.id,
      // 评论分享卡片的语境(需求 10): 来自哪个播客
      shareSourceTitle: radio.name,
      shareSourceKind: commentSourceKindLabel('podcast'),
    ),
  );

  Widget _buildHeaderCard(rust.PodcastRadio radio) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        radio.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (radio.djName.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: _DjLine(
                            djName: radio.djName,
                            onTap: radio.djId > BigInt.zero
                                ? () => showUserPage(
                                    context,
                                    userId: radio.djId,
                                    fallbackNickname: radio.djName,
                                  )
                                : null,
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          trArgs('{0} 个节目 · 播放 {1} 次', <Object?>[
                            radio.programCount,
                            radio.playCount,
                          ]),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      // 「N 人收藏」可点 = 原来的「听众」入口(用户反馈 F5: 不要两个 icon 堆在
                      // AppBar 上)。收藏数未知(0)时不渲染这一行, 不留一个空的 0。
                      if (_subCount > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: InkWell(
                            onTap: () => showRadioSubscribers(
                              context,
                              radioId: radio.id,
                              radioName: radio.name,
                            ),
                            child: Text(
                              trArgs('{0} 人收藏', <Object?>[_subCount]),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.primary,
                                decoration: TextDecoration.underline,
                                decorationColor: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                CoverArt(url: radio.coverUrl, size: 120, radius: 8),
              ],
            ),
            if (radio.description.trim().isNotEmpty)
              ExpandableText(text: radio.description, topPadding: 8),
          ],
        ),
      ),
    );
  }

  /// 筛选框 + 正序/倒序开关(与歌单详情的筛选条同构: 筛选框占满, 排序键 40dp)
  Widget _buildToolbar() {
    return Padding(
      key: _toolbarKey,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _filterController,
              focusNode: _filterFocus,
              onChanged: (value) => setState(() => _filter = value),
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('筛选节目'),
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _filter.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _filterController.clear();
                          setState(() => _filter = '');
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OrderToggle(order: _order, onPressed: _toggleOrder),
        ],
      ),
    );
  }

  /// 切正序/倒序: **清空已加载并从第 0 页按新 `ascending` 重取**(服务端翻页)。
  /// 正在播的队列不重排(PLAN §2), 行为与歌单详情同一口径。
  void _toggleOrder() {
    setState(() {
      _order = _order == ListOrder.asc ? ListOrder.desc : ListOrder.asc;
    });
    unawaited(_loadFirstPage(scrollToTop: true));
  }

  /// 单集详情: 列表数据先占位, 弹层自己再拉一次完整简介(podcast_program)
  Future<void> _openProgramDetail(int index) async {
    final display = _display;
    if (index < 0 || index >= display.length) return;
    final p = display[index];
    // isScrollControlled / showDragHandle 迁移前就是 true(= 入口默认), 省略
    await showAppSheet<void>(
      context,
      builder: (_) => ProgramDetailSheet(
        program: p,
        loadDetail: widget.loadProgramDetail,
        onPlay: p.song == null
            ? null
            : () {
                Navigator.pop(context);
                _playProgram(index);
              },
      ),
    );
  }

  Widget _buildPrograms(List<rust.PodcastProgramDto> display) {
    if (!_programsReady && _programsError == null) {
      return const SliverToBoxAdapter(child: DetailSkeletonList());
    }
    // 首屏错误(骨架退场后还没有任何节目)整段给错误行; 已加载页之后的翻页错误
    // 由尾部 [_buildProgramsFooter] 负责(与歌单详情同口径)
    if (_programsError != null && _programs.isEmpty) {
      // 错误行统一走 InlineError(与歌单曲目列表同一份实现)
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kPagePadding,
            vertical: 20,
          ),
          child: InlineError(
            message: _programsError!,
            onRetry: () => unawaited(_loadFirstPage()),
          ),
        ),
      );
    }
    if (display.isEmpty) {
      final message = _filter.trim().isNotEmpty
          ? trArgs('没有匹配 "{0}" 的节目', <Object?>[_filter.trim()])
          : tr('这个播客还没有节目');
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: kPagePadding,
            vertical: 32,
          ),
          child: Center(
            child: Text(message, style: Theme.of(context).textTheme.bodySmall),
          ),
        ),
      );
    }
    return SliverFixedExtentList(
      itemExtent: rowExtentFor(context),
      delegate: SliverChildBuilderDelegate((context, i) {
        final p = display[i];
        return PodcastProgramRow(
          program: p,
          onTap: () => _playProgram(i),
          onInfo: () => _openProgramDetail(i),
        );
      }, childCount: display.length),
    );
  }
}

/// 「主播: xxx」一行: 有 uid 时是链接(主色 + 下划线, 点进他人主页), 没有就普通文字。
class _DjLine extends StatelessWidget {
  const _DjLine({required this.djName, this.onTap});

  final String djName;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final label = Text(
      trArgs('主播: {0}', <Object?>[djName]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: onTap == null
          ? style
          : style?.copyWith(
              color: theme.colorScheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: theme.colorScheme.primary,
            ),
    );
    if (onTap == null) return label;
    return InkWell(onTap: onTap, child: label);
  }
}

// ---------------- 共用件 ----------------

/// 简介: 默认 3 行 + 展开/收起(歌单/播客头部共用)
// 长文本展开/收起已收敛到 expandable_text.dart(与 artist_page 合并为一份)
