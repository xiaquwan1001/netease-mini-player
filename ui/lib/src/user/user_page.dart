import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../app_settings.dart';
import '../artist_nav.dart';
import '../async_view.dart';
import '../cover_row.dart';
import '../detail_page.dart';
import '../error_views.dart';
import '../feed/feed_merge.dart' show mergeFeedEvents;
import '../feed_detail_page.dart'
    show feedKindLabels, feedRelativeTime, showFeedDetail;
import '../feed_media.dart'
    show FeedImageGrid, FeedSongMiniCard, FeedVideoThumb, feedAttachedImages;
import '../format.dart' show formatFanCount;
import '../layout.dart';
import '../net_retry.dart';
import '../now_playing.dart';
import '../platform.dart';
import '../playback_bridge.dart';
import '../profile_banner.dart';
import '../profile_scaffold.dart';
import '../ranking_view.dart'
    show PlayRankingView, RankingLoader, showPlayRanking;
import '../rust/api_all.dart' as rust;
import '../section_header.dart';
import '../song_tile.dart' show SongRow;
import '../state_views.dart';
import '../toast.dart';
import 'user_list_page.dart';
import '../wheel_refresh.dart';
import '../i18n/i18n.dart';

/// 他人主页: 与艺人页共用 [ProfileScaffold] 骨架(横幅 + 身份卡 + 统计 chip +
/// 分区 + pinned TabBar), 内容分 tab: 歌单 / 关注(有才显示) / 粉丝(有才显示).
///
/// 为什么需要它: 听众列表(radio_subscribers_page)与关注/粉丝列表(user_list_page)
/// 早就能列出用户, 但点不动 —— 没有"用户主页"这个目的地. 数据面用
/// `user_profile`(user/detail, 匿名可用) + `user_playlists_of`(user/playlist)
/// + `user_follows`/`user_followeds`(关注/粉丝列表).
///
/// 只读边界: 不在本页做关注/取关、不发私信、不进对方"我喜欢的音乐"(私密歌单,
/// 服务端也不会回); 关注/粉丝 chip 只是入口(切 tab, 或退到关注与粉丝列表页).
class UserPage extends StatefulWidget {
  const UserPage({
    super.key,
    required this.userId,
    this.fallbackNickname,
    this.loadProfile,
    this.loadPlaylists,
    this.loadFollows,
    this.loadFolloweds,
    this.onOpenFollows,
    this.onOpenFolloweds,
    this.loadEvents,
    this.loadLikedSongs,
    this.loadRanking,
    this.loggedIn,
    this.onOpenUrl,
    this.initialTab,
  });

  final BigInt userId;
  final String? fallbackNickname;

  /// 测试注入
  final Future<rust.ProfileDetail> Function(BigInt uid)? loadProfile;
  final Future<List<rust.Playlist>> Function(BigInt uid)? loadPlaylists;

  /// 关注/粉丝列表 loader(测试注入; 默认走 rust.userFollows/userFolloweds)
  final UserListLoader? loadFollows;
  final UserListLoader? loadFolloweds;

  /// 关注/粉丝 chip 的处理器(宿主可覆盖导航目标; 不传则切自身 tab)
  final VoidCallback? onOpenFollows;
  final VoidCallback? onOpenFolloweds;

  /// 动态 loader(测试注入; 默认 rust.userEvents 取第一页 30 条)
  final Future<List<rust.FeedEventDto>> Function(BigInt uid)? loadEvents;

  /// 「我喜欢」栏的曲目 loader(测试注入; 默认 rust.playlistSongs)
  final Future<List<rust.SongDto>> Function(BigInt playlistId)? loadLikedSongs;

  /// 「常听」栏的排行 loader("all"/"week" 为参数; 默认 rust.userPlayRanking)。
  /// 这是**对方**的排行, 与「我的」页的 rust.playRanking 是两个上游参数。
  final RankingLoader? loadRanking;

  /// 登录态(测试注入; 默认同步读 rust.loggedIn 的会话快照)。
  /// 别人的听歌排行上游要求带 MUSIC_U: 匿名请求同一个端点只回 200 + 空数组
  /// (实测 code=200 且 allData=[]), 所以"未登录"和"对方没记录"只能靠它分开。
  final bool? loggedIn;

  /// 动态详情里打开外链/视频(默认交给系统, 见 [PlatformBridge.openUrl])
  final Future<void> Function(String url)? onOpenUrl;

  /// 打开时定位到哪条 tab(按 label 匹配, 如「动态」); 不存在则落在第一条
  final String? initialTab;

  @override
  State<UserPage> createState() => _UserPageState();
}

class _UserPageState extends State<UserPage> with TickerProviderStateMixin {
  rust.ProfileDetail? _detail;
  List<rust.Playlist>? _playlists;
  String? _error;
  bool _loading = true;

  /// 首帧就要知道"要不要显示登录后可见", 所以同步读(纯内存判据);
  /// 拿不到 Rust 会话(如 widget 测试没初始化桥)时按未登录处理。
  bool _loggedIn = false;

  final ScrollController _scroll = ScrollController();
  bool _collapsed = false;

  /// 首帧就要与 [_tabSpecs] 的条数一致(「动态」是恒定 tab): 先用数据无关的
  /// 条数建 controller, 资料回来后再由 [_rebuildTabs] 按关注/粉丝补齐。
  late TabController _tabController;

  Future<rust.ProfileDetail> Function(BigInt uid) get _loadProfile =>
      widget.loadProfile ?? (uid) => rust.userProfile(userId: uid);

  Future<List<rust.Playlist>> Function(BigInt uid) get _loadPlaylists =>
      widget.loadPlaylists ??
      (uid) => rust.userPlaylistsOf(userId: uid, limit: 50);

  @override
  void initState() {
    super.initState();
    _loggedIn = widget.loggedIn ?? _sessionLoggedIn();
    _scroll.addListener(_onScroll);
    _tabController = TabController(length: _tabCount, vsync: this);
    _reload();
  }

  /// 会话登录态(不联网); 桥未初始化/出错一律当未登录。
  static bool _sessionLoggedIn() {
    try {
      return rust.loggedIn();
    } catch (_) {
      return false;
    }
  }

  /// 「常听」默认 loader: 目标用户的排行(周期口径与 Rust 的 RankingPeriod 一致)
  RankingLoader get _loadRanking =>
      widget.loadRanking ??
      (period) async =>
          rust.userPlayRanking(uid: widget.userId, period: period);

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onScroll() {
    final collapsed = profileCollapsedAt(_scroll);
    if (collapsed != _collapsed) setState(() => _collapsed = collapsed);
  }

  /// tab 数量以 [_tabSpecs] 为唯一来源(原来这里是第二份手写计数,
  /// 加一条 tab 就得同时改两处, 漏改会让 controller 与 TabBar 长度不一致)。
  int get _tabCount => _tabSpecs().length;

  /// [UserPage.initialTab] 只生效一次: 之后用户自己切 tab / 刷新重拉都不再抢回.
  bool _appliedInitialTab = false;

  int? _pendingTabIndex() {
    if (_appliedInitialTab) return null;
    final label = widget.initialTab;
    if (label == null) return null;
    final index = _tabSpecs().indexWhere((s) => s.label == label);
    return index < 0 ? null : index;
  }

  void _rebuildTabs() {
    final target = _pendingTabIndex();
    _tabController = syncProfileTabs(
      vsync: this,
      current: _tabController,
      length: _tabCount,
      onChanged: () => setState(() {}),
      initialIndex: target,
    );
    if (target == null) return;
    // syncProfileTabs 在页数没变时返回原 controller(不带 initialIndex) ⇒ 补一次跳转
    if (_tabController.index != target) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tabController.index != target) {
          _tabController.animateTo(target);
        }
      });
    }
    _appliedInitialTab = true;
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 资料与歌单互不阻塞: 任一失败不该让另一块空白
      final results = await Future.wait<Object?>([
        retryNetwork(() => _loadProfile(widget.userId)),
        retryNetwork(() => _loadPlaylists(widget.userId)),
      ]);
      if (!mounted) return;
      setState(() {
        _detail = results[0] as rust.ProfileDetail?;
        _playlists = results[1] as List<rust.Playlist>?;
        _loading = false;
      });
      _rebuildTabs();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = friendlyError(e);
      });
    }
  }

  /// 当前打开的用户主页是不是自己(只有自己的「我喜欢的音乐」才走 likedSongsPage;
  /// 对方的 specialType=5 是对方的公开歌单, 走普通歌单分页)。
  Future<bool> _isOwnProfile() async {
    if (!_loggedIn) return false;
    try {
      return await rust.myUid() == widget.userId;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openPlaylist(rust.Playlist playlist) async {
    // 播放能力统一走 PlaybackBridge(单入口); 未绑定时歌单只展示不可播
    if (!PlaybackBridge.instance.canPlaySongs) {
      showToast(context, tr('当前页面不支持播放'));
      return;
    }
    final special = playlist.special && await _isOwnProfile();
    if (!mounted) return;
    final as = _withSpecial(playlist, special);
    // 首页绑定的 openPlaylist 会带上当前队列来源 currentPlaylistId(详情页定位用)。
    if (PlaybackBridge.instance.canOpenPlaylist) {
      await PlaybackBridge.instance.openPlaylist(as);
      return;
    }
    await showPlaylistDetail(
      context,
      playlistId: as.id,
      name: as.name,
      coverUrl: as.coverUrl,
      special: as.special,
      loggedIn: _loggedIn,
      currentTrackId: nowPlayingSongId.value,
      // 兜底路径拿不到队列来源, 显式 null(勿误改)。
      currentPlaylistId: null,
    );
  }

  /// 以 [special] 覆盖歌单的「我喜欢」标记(仅改变时新建 DTO, 否则原样复用)。
  static rust.Playlist _withSpecial(rust.Playlist p, bool special) =>
      p.special == special
      ? p
      : rust.Playlist(
          id: p.id,
          name: p.name,
          coverUrl: p.coverUrl,
          trackCount: p.trackCount,
          special: special,
          subscribed: p.subscribed,
        );

  /// 关注/粉丝 chip 入口: 宿主有钩子就交给宿主, 否则打开关注/粉丝列表页.
  ///
  /// 用户反馈 8 之后本页不再有「关注 / 粉丝」tab(chip 是唯一入口),
  /// 所以这里不做 tab 跳转, 直接进列表页。
  Future<void> _openRelationship({required bool fans}) async {
    final hook = fans ? widget.onOpenFolloweds : widget.onOpenFollows;
    if (hook != null) {
      hook();
      return;
    }
    await showUserList(
      context,
      uid: widget.userId,
      startOnFans: fans,
      loadFollows: widget.loadFollows,
      loadFolloweds: widget.loadFolloweds,
    );
  }

  String get _nickname {
    final d = _detail;
    if (d != null && d.nickname.isNotEmpty) return d.nickname;
    return widget.fallbackNickname ?? tr('用户');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nickname = _nickname;
    // 首屏失败(资料与歌单都拿不到): 整页错误 + 重试(与艺人页同一形态)
    if (_detail == null && _error != null) {
      return ProfileLoadError(
        title: nickname,
        message: _error!,
        onRetry: _reload,
      );
    }
    return ProfileScaffold(
      scrollController: _scroll,
      collapsedTitle: _collapsed ? nickname : null,
      banner: ProfileBannerImage(url: _detail?.backgroundUrl),
      identity: _buildIdentity(theme, nickname),
      // 与艺人页同一骨架的同一批「可选区块」: 有数据才渲染, 缺数据整块不出现
      sections: _buildInfoSections(theme),
      tabs: _tabSpecs(),
      controller: _tabController,
    );
  }

  /// 信息区(横幅与 TabBar 之间): **不再放简介**。
  ///
  /// 用户反馈 6: 简介要并进身份卡(昵称下方、关注/粉丝/等级上方)做成普通文字,
  /// 不要独立区块。艺人页的「简介」是长篇 briefDesc, 仍留在信息区。
  List<Widget> _buildInfoSections(ThemeData theme) => const <Widget>[];

  /// 身份卡: 头像/昵称/VIP/签名 + 统一统计 chip(关注/粉丝可点, 等级只展示)
  Widget _buildIdentity(ThemeData theme, String nickname) {
    final d = _detail;
    final loading = _loading && d == null;
    final signature = d?.signature.trim() ?? '';
    return ProfileIdentity(
      title: nickname,
      // 简介在昵称下方、统计行上方(用户反馈 6), 3 行内不截断
      subtitle: signature.isEmpty ? null : signature,
      subtitleMaxLines: 3,
      avatarUrl: d?.avatarUrl,
      vip: d?.vip ?? false,
      // 需求 11: 关注/粉丝/等级**单独一行**, 落在头像右侧、昵称下方(meta 槽位),
      // 不再占整卡底部的一行 —— 后者与头像左边缘对齐, 视觉上像另一段内容.
      // 加载中不塞「加载中…」占位 chip, 也不先给一套 0 值: 缺的条目不显示,
      // 数据到了再出现(与艺人页"作品数为 0 不渲染统计行"同一口径)
      meta: loading ? null : ProfileStatRow(chips: _statChips(d, nickname)),
    );
  }

  /// 统计 chip 组: 关注 / 粉丝(可点) / 等级 / 歌手页入口。
  ///
  /// 需求 12: Lv 数值来自 rust.ProfileDetail.level(user/detail 的 level);
  /// **0 / 缺失一律不渲染徽标** —— 之前缺数据时会掉出「Lv.0」, 比不显示更像 bug。
  List<Widget> _statChips(rust.ProfileDetail? d, String nickname) {
    final artistId = d?.artistId;
    final level = d?.level ?? BigInt.zero;
    return [
      // 数字口径与艺人页同一套(万/亿一位小数): 之前是「关注 1234567」原样铺出.
      ProfileStatChip(
        icon: Icons.people_outline,
        label: trArgs('关注 {0}', <Object?>[
          formatFanCount(d?.follows ?? BigInt.zero),
        ]),
        onTap: () => _openRelationship(fans: false),
      ),
      ProfileStatChip(
        icon: Icons.person_outline,
        label: trArgs('粉丝 {0}', <Object?>[
          formatFanCount(d?.followeds ?? BigInt.zero),
        ]),
        onTap: () => _openRelationship(fans: true),
      ),
      if (level > BigInt.zero)
        ProfileStatChip(icon: Icons.military_tech_outlined, label: 'Lv.$level'),
      // 有歌手身份(= user_detail 带回 artistId)才给「歌手页」入口:
      // 音乐人的用户主页与艺人主页是两份数据, 这里补上另一个入口
      // (动态头像点击则由 UserNav 直接进艺人页)。
      if (artistId != null)
        ProfileStatChip(
          icon: Icons.mic_none,
          label: tr('歌手页'),
          onTap: () => ArtistNav.open(context, artistId, name: nickname),
        ),
    ];
  }

  Future<List<rust.FeedEventDto>> Function(BigInt uid) get _loadEvents =>
      widget.loadEvents ?? _defaultEvents;

  /// 默认 loader 必须是 async 函数: 直接写成箭头闭包时, FFI 缺失/同步抛错会在
  /// AsyncView 的 initState 里同步冒出来(整棵子树建不出来), 而不是变成 Future 错误。
  static Future<List<rust.FeedEventDto>> _defaultEvents(BigInt uid) async =>
      rust.userEvents(uid: uid, limit: 30, lastTime: -1);

  /// 动态 tab: 与「我的」页「我的动态」区块同一份列表(见 [UserEventsList]),
  /// 自带下拉刷新 —— 动态是唯一会「新内容随时出现」的 tab。
  Widget _eventsTab(BuildContext context) {
    final bottom = 24 + MediaQuery.viewPaddingOf(context).bottom;
    return _RefreshableEvents(
      load: () => _loadEvents(widget.userId),
      padding: EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, bottom),
      onOpenUrl: widget.onOpenUrl,
    );
  }

  /// 声明式 tab 集合(与艺人页同一机制: 按数据可用性生成)。
  ///
  /// 「动态」固定第一条(用户主页的主内容)。
  ///
  /// 用户反馈 8: **去掉「关注 / 粉丝」两个 tab** —— 身份卡上两个 chip 已经能点开
  /// 列表, 纵向 tab 留给内容分类。
  /// 用户反馈 9: 「我喜欢的音乐」(specialType=5) 单独一栏并展示最近喜欢的若干首,
  /// 其余歌单放「歌单」栏。他人主页拿不到播客/专辑收藏(上游只允许取自己),
  /// 因此不生成那两栏 —— 宁可没有, 也不给一个永远空的 tab。
  List<ProfileTabSpec> _tabSpecs() {
    final liked = _likedPlaylist;
    return [
      ProfileTabSpec(tr('动态'), builder: _eventsTab),
      if (liked != null)
        ProfileTabSpec(
          tr('我喜欢'),
          builder: (context) => _likedTab(context, liked),
        ),
      // 常听: 与他人主页的其它栏一样**恒在**(未登录时栏内给「登录后可见」)。
      // 上游对匿名请求只回 200 + 空数组, 所以不能靠"有没有数据"决定这一栏在不在。
      ProfileTabSpec(tr('常听'), builder: _rankingTab),
      // 歌单栏在资料加载完成后恒在(空时由 tab 内给空态): 「没有公开歌单」本身
      // 是有用信息, 而不是"没有这条数据"。
      if (_playlists != null) ProfileTabSpec(tr('歌单'), builder: _playlistsTab),
    ];
  }

  /// 「我喜欢的音乐」歌单(specialType=5, 上游 user/playlist 会带上)
  rust.Playlist? get _likedPlaylist {
    for (final p in _playlists ?? const <rust.Playlist>[]) {
      if (p.special) return p;
    }
    return null;
  }

  /// 其余歌单/收藏(去掉「我喜欢的音乐」)
  List<rust.Playlist> get _otherPlaylists => [
    for (final p in _playlists ?? const <rust.Playlist>[])
      if (!p.special) p,
  ];

  /// 「我喜欢」栏: 最近喜欢的若干首 + 查看全部(完整歌单页)
  Widget _likedTab(BuildContext context, rust.Playlist liked) {
    final theme = Theme.of(context);
    final bottom = 24 + MediaQuery.viewPaddingOf(context).bottom;
    return _LikedPreview(
      playlist: liked,
      load: widget.loadLikedSongs,
      padding: EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, bottom),
      header: Row(
        children: [
          Text(
            trArgs('共 {0} 首', <Object?>[liked.trackCount]),
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: () => _openPlaylist(liked),
            icon: const Icon(Icons.queue_music, size: 18),
            label: Text(tr('查看全部')),
          ),
        ],
      ),
    );
  }

  /// 把 loader 的非网络错误吞成空列表(双保险)。
  ///
  /// Rust 侧 `play_ranking_of` 已按 kind 分流成空列表, 但桥仍可能抛
  /// internal/forbidden(加密、序列化、风控变体)。网络错误照旧抛给四态 UI
  /// 重试, 其余一律当"对方没公开记录"—— 别人主页上绝不铺 `[internal error]`
  /// 这种内部文案(用户反馈 3)。
  static RankingLoader _rankingLoaderSansInternalError(RankingLoader raw) {
    return (period) async {
      try {
        return await raw(period);
      } catch (e) {
        if (isNetworkError(e)) rethrow;
        return <rust.PlayRankEntryDto>[];
      }
    };
  }

  /// 「常听」栏: 对方的听歌排行(所有时间 / 最近一周)。
  ///
  /// 复用「我的」页同一份 [PlayRankingView](compact): 只画前
  /// [PlayRankingView.previewLimit] 条(这里传 20) + 「查看全部」,
  /// 完整排行进 [showPlayRanking] 整页 —— 主页不一次铺满对方上百条排行。
  /// tab 内容是懒构建的(见 [ProfileTabSpec]), 没点进这一栏就不会发请求,
  /// 与同页「我喜欢」预览一个口径。
  ///
  /// 登录态是硬前提: 匿名请求同一个端点, 上游只回 200 + 空数组(实测
  /// code=200 且 allData=[]), 与"对方真的没记录"长得一模一样; 所以未登录时
  /// 给「登录后可见」, 而不是画一个会误导人的空列表。
  Widget _rankingTab(BuildContext context) {
    final bottom = 24 + MediaQuery.viewPaddingOf(context).bottom;
    if (!_loggedIn) {
      return ListView(
        padding: EdgeInsets.fromLTRB(kPagePadding, 24, kPagePadding, bottom),
        children: [
          EmptyView(
            icon: Icons.lock_outline,
            title: tr('登录后可见'),
            hint: tr('听歌排行需要登录: 登录后能看到 Ta 最近常听的歌'),
          ),
        ],
      );
    }
    final load = _rankingLoaderSansInternalError(_loadRanking);
    return ListView(
      padding: EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, bottom),
      children: [
        PlayRankingView(
          load: load,
          compact: true,
          // 预览 20 条: 5 条会让人以为 Ta 只听过这么几首(反馈 4)
          previewLimit: 20,
          // 官方页面上的原话是「所有时间 / 最近一周」(「我的」页沿用总排行/当周)
          periods: [('all', tr('所有时间')), ('week', tr('最近一周'))],
          // 别人的页面不能说"登录后听几首歌就有了"
          emptyText: tr('Ta 还没有公开的听歌记录'),
          onOpenAll: () => showPlayRanking(context, load: load),
        ),
      ],
    );
  }

  /// 歌单 tab: 横滑卡片(CoverRow/CoverCard), 标题允许 2 行。
  Widget _playlistsTab(BuildContext context) {
    final lists = _playlists == null ? null : _otherPlaylists;
    final bottom = 24 + MediaQuery.viewPaddingOf(context).bottom;
    if (_error != null && lists == null) {
      // 与艺人页 tab 内错误同一形态(行内文案 + 重试), 不再塞一张 Card
      return ListView(
        padding: EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, bottom),
        children: [InlineError(message: _error!, onRetry: _reload)],
      );
    }
    if (lists == null) {
      return LoadingView(message: tr('正在加载歌单…'));
    }
    if (lists.isEmpty) {
      return RefreshIndicator(
        onRefresh: _reload,
        child: ListView(
          padding: EdgeInsets.fromLTRB(kPagePadding, 24, kPagePadding, bottom),
          children: [
            EmptyView(
              icon: Icons.queue_music,
              title: tr('没有公开歌单'),
              hint: tr('对方可能没建过歌单, 或歌单都设为私密'),
            ),
          ],
        ),
      );
    }
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        // 右侧不留白: 横滑轨道要能滚到屏幕边缘
        padding: EdgeInsets.fromLTRB(kPagePadding, 8, 0, bottom),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: kPagePadding),
            child: SectionHeader(
              title: tr('TA 的歌单'),
              icon: Icons.queue_music_outlined,
              trailing: Text(
                trArgs('{0} 个', <Object?>[lists.length]),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          CoverRow(
            // 用户反馈 16: 设置里的「一排 / 两排」也作用于他人主页的歌单横滑
            rows: AppSettings.instance.coverRows,
            children: [
              for (final p in lists.take(30))
                CoverCard(
                  coverUrl: p.coverUrl,
                  title: p.name,
                  subtitle: trArgs('{0} 首', <Object?>[p.trackCount]),
                  onTap: () => _openPlaylist(p),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 「我喜欢」预览: 最近喜欢的若干首(specialType=5 的歌单前 N 首).
///
/// 他人主页的「我喜欢的音乐」由用户歌单接口带回(对方公开时才有);
/// 曲目按歌单顺序(上游是收藏时间从新到旧)取前 [maxItems] 首,
/// 「查看全部」打开完整歌单页。
class _LikedPreview extends StatelessWidget {
  const _LikedPreview({
    required this.playlist,
    required this.header,
    required this.padding,
    this.load,
  });

  final rust.Playlist playlist;
  final Widget header;
  final EdgeInsetsGeometry padding;

  /// 测试注入(默认 rust.playlistSongs)
  final Future<List<rust.SongDto>> Function(BigInt playlistId)? load;

  /// 预览条数(「最近喜欢的若干首」)
  static const int maxItems = 20;

  Future<List<rust.SongDto>> _loadSongs() async {
    final fn = load ?? (id) => rust.playlistSongs(playlistId: id);
    return fn(playlist.id);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: padding,
      children: [
        header,
        AsyncView<List<rust.SongDto>>(
          load: _loadSongs,
          emptyText: tr('还没有喜欢的歌曲'),
          builder: (context, all, reload) {
            final songs = all.length > maxItems
                ? all.sublist(0, maxItems)
                : all;
            if (songs.isEmpty) {
              return EmptyView(
                icon: Icons.favorite_border,
                title: tr('还没有喜欢的歌曲'),
                hint: tr('对方可能把「我喜欢的音乐」设为私密'),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < songs.length; i++)
                  // 序号/封面/副标题/预览留白见 SongRow.cardIndexed(与艺人页预览同构)
                  SongRow.cardIndexed(
                    song: songs[i],
                    indexText: '${i + 1}',
                    // 「我喜欢」预览：曲目天然已喜欢，不画红心标记
                    showLike: false,
                    tapOnlyWhenPlayable: true,
                    onTap: () => PlaybackBridge.instance.playSongs(songs, i),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _RefreshableEvents extends StatefulWidget {
  const _RefreshableEvents({
    required this.load,
    required this.padding,
    this.onOpenUrl,
  });

  final Future<List<rust.FeedEventDto>> Function() load;
  final EdgeInsetsGeometry padding;
  final Future<void> Function(String url)? onOpenUrl;

  @override
  State<_RefreshableEvents> createState() => _RefreshableEventsState();
}

class _RefreshableEventsState extends State<_RefreshableEvents> {
  int _generation = 0;

  /// 刷新前已经拿到的完整列表(跨"换 key 重挂载"保留在 State 里)。
  ///
  /// 下拉刷新原来只是 `setState(_generation += 1)` 让 [UserEventsList] 重挂载、
  /// 用新页**整体替换** —— 而"最新页"(lastTime=-1)常常只回 1 条, 于是列表从
  /// 3 条掉到 1 条(用户 2026-11-18: "歌手个人空间展示三条, 下拉刷新只有一条")。
  /// 现在每次取数都按 id 并进这份快照: 新内容进得来, 已展示的不消失。
  List<rust.FeedEventDto> _kept = <rust.FeedEventDto>[];

  Future<List<rust.FeedEventDto>> _loadMerged() async {
    final latest = await widget.load();
    final merged = mergeFeedEvents(latest, _kept);
    _kept = merged;
    return merged;
  }

  @override
  Widget build(BuildContext context) {
    return WheelRefreshable(
      onRefresh: () async => setState(() => _generation += 1),
      child: RefreshIndicator(
        onRefresh: () async => setState(() => _generation += 1),
        // AlwaysScrollable: 只有一两张卡(或空态)时也要能下拉
        child: ListView(
          physics: AlwaysScrollableScrollPhysics(),
          padding: widget.padding,
          children: [
            UserEventsList(
              key: ValueKey('user-events-$_generation'),
              load: _loadMerged,
              onOpenUrl: widget.onOpenUrl,
              emptyText: tr('TA 还没有发布动态'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 用户动态列表(用户主页「动态」tab 与「我的」页「我的动态」区块**共用**)。
///
/// 只渲染"卡片 + 四态"(走 [AsyncView]), 不自带滚动容器:
/// · tab 里外层是 [_RefreshableEvents](下拉刷新);
/// · 「我的」页嵌在整页 ListView 里, 由整页的下拉刷新代际换 key 重拉。
class UserEventsList extends StatefulWidget {
  const UserEventsList({
    super.key,
    required this.load,
    this.onOpenUrl,
    this.emptyText,
    this.maxItems,
  });

  /// 取数(不含重试, 重试由 [AsyncView] 套 retryNetwork)
  final Future<List<rust.FeedEventDto>> Function() load;

  final Future<void> Function(String url)? onOpenUrl;

  /// 空态文案; null = 用内置的「还没有发布动态」。值存中文原文, 展示处过 [tr]。
  final String? emptyText;

  /// 只展示前 N 条(「我的」页只放 3 条预览, 查看全部进用户主页)
  final int? maxItems;

  @override
  State<UserEventsList> createState() => _UserEventsListState();
}

class _UserEventsListState extends State<UserEventsList> {
  /// 详情页点赞回写后的本地覆盖(按事件 id): 返回列表时卡片赞数/状态跟着更新。
  ///
  /// 下拉刷新会换 ValueKey 重挂载本列表(覆盖自然清空), 与重新取数的快照一致。
  final Map<BigInt, rust.FeedEventDto> _likedOverride =
      <BigInt, rust.FeedEventDto>{};

  void _applyLike(
    rust.FeedEventDto base,
    BigInt eventId,
    bool liked,
    BigInt likedCount,
  ) {
    setState(() {
      _likedOverride[eventId] = _copyEventWithLike(
        _likedOverride[eventId] ?? base,
        liked: liked,
        likedCount: likedCount,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AsyncView<List<rust.FeedEventDto>>(
      load: widget.load,
      emptyText: widget.emptyText ?? tr('还没有发布动态'),
      keepAlive: true,
      builder: (context, events, reload) {
        final limit = widget.maxItems;
        final shown = limit == null || events.length <= limit
            ? events
            : events.sublist(0, limit);
        final effective = [for (final e in shown) _likedOverride[e.id] ?? e];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < effective.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _EventSummaryCard(
                event: effective[i],
                onOpenUrl: widget.onOpenUrl,
                onLikeChanged: (id, liked, likedCount) =>
                    _applyLike(effective[i], id, liked, likedCount),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 复制一条动态并替换点赞状态(详情页点赞回传后回写列表卡片, 与关注流同构)。
rust.FeedEventDto _copyEventWithLike(
  rust.FeedEventDto e, {
  required bool liked,
  required BigInt likedCount,
}) => rust.FeedEventDto(
  id: e.id,
  threadId: e.threadId,
  userId: e.userId,
  kind: e.kind,
  userName: e.userName,
  avatarUrl: e.avatarUrl,
  text: e.text,
  song: e.song,
  coverUrl: e.coverUrl,
  images: e.images,
  videoUrl: e.videoUrl,
  title: e.title,
  timeMs: e.timeMs,
  liked: liked,
  likedCount: likedCount,
  shareCount: e.shareCount,
  commentCount: e.commentCount,
);

/// 一条动态的列表摘要(卡片): 类型 + 时间 / 正文或标题 / 互动计数.
///
/// 关注流里的完整卡片(feed_view 的 _FeedCard)带配图/视频/点赞按钮, 体量大且是
/// 私有实现; 用户主页/「我的」页只要"看得见有什么动态 + 点进详情", 所以这里用一份
/// 摘要版, 点击统一进 [showFeedDetail]。
class _EventSummaryCard extends StatelessWidget {
  const _EventSummaryCard({
    required this.event,
    this.onOpenUrl,
    this.onLikeChanged,
  });

  final rust.FeedEventDto event;
  final Future<void> Function(String url)? onOpenUrl;

  /// 详情页点赞/取消后回写列表(与关注流 _FeedCard 的 onLikeChanged 同构)
  final void Function(BigInt eventId, bool liked, BigInt likedCount)?
  onLikeChanged;

  static const Map<String, IconData> _kindIcons = {
    'song': Icons.music_note,
    'playlist': Icons.queue_music,
    'album': Icons.album_outlined,
    'program': Icons.podcasts,
    'text': Icons.article_outlined,
  };

  String get _body {
    final title = event.title.trim();
    if (title.isNotEmpty) return title;
    final text = event.text.trim();
    if (text.isNotEmpty) return text;
    return event.song?.name ?? '';
  }

  String get _counts => [
    if (event.likedCount > BigInt.zero)
      trArgs('赞 {0}', <Object?>[event.likedCount]),
    if (event.commentCount > BigInt.zero)
      trArgs('评论 {0}', <Object?>[event.commentCount]),
    if (event.shareCount > BigInt.zero)
      trArgs('转发 {0}', <Object?>[event.shareCount]),
  ].join(' · ');

  Future<void> _openDetail(BuildContext context) => showFeedDetail(
    context,
    event: event,
    onOpenUrl: onOpenUrl ?? PlatformBridge.openUrl,
    onLikeChanged: onLikeChanged,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final body = _body;
    final counts = _counts;
    return Card(
      margin: kCardMargin,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetail(context),
        child: Padding(
          padding: const EdgeInsets.all(kPagePadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    _kindIcons[event.kind] ?? Icons.article_outlined,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    feedKindLabels[event.kind] ?? tr('动态'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    feedRelativeTime(event.timeMs),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (body.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  // 长正文走统一长文字组件(需求 5): 3 行截断, 详情页看全文
                  child: AdaptiveText(
                    body,
                    mode: AdaptiveTextMode.wrap,
                    maxLines: 3,
                  ),
                ),
              // 附图预览(用户反馈 7: 他人主页的动态「无法加载图片」——
              // 摘要卡此前根本没渲染图片; 现在与列表卡片/详情页共用同一份排版)
              if (feedAttachedImages(event).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FeedImageGrid(images: feedAttachedImages(event)),
                ),
              // 分享的单曲/视频(需求: 与关注动态流同一口径, 除文字外的内容
              // 都自动展示, 不必点进详情): 与 feed_view 列表卡片共用同一份组件
              if (event.song != null)
                FeedSongMiniCard(song: event.song!, coverUrl: event.coverUrl),
              if (event.videoUrl != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: FeedVideoThumb(
                    url: event.videoUrl!,
                    coverUrl: event.coverUrl,
                    onOpenUrl: onOpenUrl ?? PlatformBridge.openUrl,
                  ),
                ),
              if (counts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    counts,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 打开他人主页(签名保持兼容: 只新增可选参数)。
Future<void> showUserPage(
  BuildContext context, {
  required BigInt userId,
  String? fallbackNickname,
  Future<rust.ProfileDetail> Function(BigInt uid)? loadProfile,
  Future<List<rust.Playlist>> Function(BigInt uid)? loadPlaylists,
  UserListLoader? loadFollows,
  UserListLoader? loadFolloweds,
  VoidCallback? onOpenFollows,
  VoidCallback? onOpenFolloweds,
  Future<List<rust.FeedEventDto>> Function(BigInt uid)? loadEvents,
  RankingLoader? loadRanking,
  bool? loggedIn,
  Future<void> Function(String url)? onOpenUrl,
  String? initialTab,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => UserPage(
        userId: userId,
        fallbackNickname: fallbackNickname,
        loadProfile: loadProfile,
        loadPlaylists: loadPlaylists,
        loadFollows: loadFollows,
        loadFolloweds: loadFolloweds,
        onOpenFollows: onOpenFollows,
        onOpenFolloweds: onOpenFolloweds,
        loadEvents: loadEvents,
        loadRanking: loadRanking,
        loggedIn: loggedIn,
        onOpenUrl: onOpenUrl,
        initialTab: initialTab,
      ),
    ),
  );
}
