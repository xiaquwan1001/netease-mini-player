import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';

import 'app_sheet.dart';
import 'artist_lookup.dart' show splitArtistLine;
import 'copy_title.dart';
import 'cover_art.dart';
import 'layout.dart' show AppMetrics, kPagePadding, kSectionTitleGap;
import 'local_audio.dart' show isLocalAudioTrackId;
import 'net_retry.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'toast.dart' show showToastWith;
import 'rust/api_all.dart' as rust;
import 'section_header.dart' show SectionTitle;
import 'sheet_header.dart';
import 'i18n/i18n.dart';

/// 歌曲菜单打开时所处的"来源"场景。
/// 只有 [SongActionSource.dailyRecommend] 与 [SongActionSource.personalFm]
/// 允许显示"不感兴趣"(后端只有这两个入口接受该写操作, 其它来源会报错)。
enum SongActionSource {
  search,
  dailyRecommend,
  personalFm,
  playlist,
  album,
  artist,
  radio,
  other;

  /// 该来源是否允许"不感兴趣"
  bool get allowsDislike => this == dailyRecommend || this == personalFm;
}

/// 歌曲的三项社区计数(喜欢人数 / 评论数 / 分享数), 已格式化成量级文案
/// ("999"/"3k+"/"1w+")。null = 这一项没取到或不该显示。
///
/// 为什么由 UI 层格式化: 上游对同一件事给了两套数据(评论有官方文案
/// `commentCountDesc`="100w+", 喜欢数只有裸数字), 展示口径必须在一处统一。
class SongActionCounts {
  const SongActionCounts({this.liked, this.comments, this.shares});

  final String? liked;
  final String? comments;
  final String? shares;

  bool get isEmpty => liked == null && comments == null && shares == null;
}

/// 计数加载器(生产实现由 main.dart 注入; 单测可传假的, 不联网)
typedef SongCountsLoader = Future<SongActionCounts> Function(rust.SongDto song);

/// 官方 MV id 加载器(生产实现由 song_action_wiring 注入并带缓存; 单测传假的)。
/// `null` = 这首歌没有官方 MV(空态, 不是错误)。
typedef SongMvIdLoader = Future<BigInt?> Function(rust.SongDto song);

/// 动作回调集合(由 main.dart 组装, 行组件通过 AppActions 取)
class SongActionHost {
  const SongActionHost({
    required this.loggedIn,
    required this.isLiked,
    required this.toggleLike,
    required this.playNext,
    required this.addToPlaylist,
    required this.share,
    this.isCurrentSession,
    required this.comments,
    required this.openArtist,
    required this.openAlbum,
    required this.download,
    this.similarSongs,
    this.dislike,
    this.songWiki,
    this.counts,
    this.mvId,
    this.openMv,
  });

  /// 是否已登录(收藏/喜欢仍会回调, 未登录由调用方提示)
  final bool loggedIn;

  /// 该歌曲当前是否已喜欢
  final bool Function(BigInt? trackId) isLiked;

  /// 喜欢/取消喜欢
  final Future<void> Function(rust.SongDto song) toggleLike;

  /// 下一首播放
  final Future<void> Function(rust.SongDto song) playNext;

  /// 收藏到歌单
  final Future<void> Function(rust.SongDto song) addToPlaylist;

  /// 供独立路由在异步回包或二次确认前核对打开时的账号。
  final bool Function()? isCurrentSession;

  /// 分享
  final Future<void> Function(rust.SongDto song) share;

  /// 查看评论
  final Future<void> Function(rust.SongDto song) comments;

  /// 艺人信息
  final Future<void> Function(rust.SongDto song) openArtist;

  /// 专辑信息
  final Future<void> Function(rust.SongDto song) openAlbum;

  /// 下载
  final Future<void> Function(rust.SongDto song) download;

  /// 相似歌曲(不传就不显示这一项)
  final Future<void> Function(rust.SongDto song)? similarSongs;

  /// 必须使用打开面板时的来源, 不能从正在播放的另一份队列反推。
  final Future<void> Function(rust.SongDto song, SongActionSource source)?
  dislike;

  /// 歌曲百科(曲风/语种/BPM/获奖; 不传就不显示这一项)
  final Future<void> Function(rust.SongDto song)? songWiki;

  /// 喜欢/评论/分享的数量级(不传 = 菜单里不显示计数)
  final SongCountsLoader? counts;

  /// 该曲目的官方 MV id(不传 = 菜单里不显示「官方 MV」项)。
  ///
  /// 菜单打开时立即预取(不等用户点); 返回 `null` 或抛错都当作"没有 MV" ——
  /// 这一项就不出现, 不留灰条也不 toast(与计数同一口径)。缓存归装配侧管。
  final SongMvIdLoader? mvId;

  /// 打开官方 MV(MV 播放页现成入口见 mv_page.dart 的 showMvPage)。
  /// 与 [mvId] 成对挂上才显示「官方 MV」项。
  final Future<void> Function(rust.SongDto song, BigInt mvId)? openMv;
}

/// InheritedWidget: 任一子树里的 SongOverflowButton 自动拿到 host
class AppActions extends InheritedWidget {
  const AppActions({super.key, required this.host, required super.child});

  final SongActionHost host;

  /// 从子树取 host, 不存在时返回 null
  static SongActionHost? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppActions>()?.host;

  @override
  bool updateShouldNotify(AppActions oldWidget) => host != oldWidget.host;
}

/// 手写歌曲行与 SongRow 复用同一菜单入口。没有宿主时不抢外层手势。
VoidCallback? songMenuAction(
  BuildContext context,
  rust.SongDto song, {
  SongActionSource source = SongActionSource.other,
}) {
  final host = AppActions.maybeOf(context);
  if (host == null) return null;
  return () => showSongActionsSheet(context, song, host, source: source);
}

/// Android 只在长按时补触感, 鼠标右键不振动。
VoidCallback? songMenuLongPress(VoidCallback? action) {
  if (action == null) return null;
  return () {
    if (isAndroidPlatform) HapticFeedback.selectionClick();
    action();
  };
}

/// ListTile 没有右键回调。两种手势始终成对装配, 点击/水波纹仍交给行本身。
Widget songMenuTile({
  required VoidCallback? onMenu,
  required ListTile Function(VoidCallback? onLongPress) builder,
}) => GestureDetector(
  onSecondaryTap: onMenu,
  child: builder(songMenuLongPress(onMenu)),
);

/// 行尾 "..." 按钮; host 为空(只从参数/Inherited 取)时渲染 SizedBox.shrink()
class SongOverflowButton extends StatelessWidget {
  const SongOverflowButton({
    super.key,
    required this.song,
    this.host,
    this.size = 20,
    this.source = SongActionSource.other,
  });

  final rust.SongDto song;

  /// 显式传入时优先于 InheritedWidget
  final SongActionHost? host;
  final double size;

  /// 菜单来源(决定"不感兴趣"是否显示), 各调用点必须传真实来源
  final SongActionSource source;

  @override
  Widget build(BuildContext context) {
    // 没有任何 host(参数与 Inherited 都没有)时干脆不占位
    final SongActionHost? h = host ?? AppActions.maybeOf(context);
    if (h == null) return const SizedBox.shrink();
    return IconButton(
      icon: Icon(Icons.more_vert, size: size),
      tooltip: tr('更多操作'),
      onPressed: () => showSongActionsSheet(context, song, h, source: source),
    );
  }
}

/// 底部动作面板
Future<void> showSongActionsSheet(
  BuildContext context,
  rust.SongDto song,
  SongActionHost host, {
  SongActionSource source = SongActionSource.other,
}) {
  // 本地文件没有云端曲目。不要用哨兵 ID 预取计数、MV 或执行收藏/分享等操作。
  if (isLocalAudioTrackId(song.id)) {
    return showAppSheet<void>(
      context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(title: tr('歌曲操作'), subtitle: song.name),
            _copySongName(context, song),
          ],
        ),
      ),
    );
  }
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) =>
        _SongActionsSheet(song: song, host: host, source: source),
  );
}

Widget _copySongName(BuildContext context, rust.SongDto song) => ListTile(
  leading: const Icon(Icons.copy_outlined),
  title: Text(tr('复制歌曲名')),
  onTap: () {
    copyTitle(context, song.name);
    Navigator.pop(context);
  },
);

/// 面板本体: 打开时异步补上"喜欢/评论/分享"的数量级(与原版行为对齐),
/// 取不到就保持没有计数, 不影响任何菜单项可用性。
class _SongActionsSheet extends StatefulWidget {
  const _SongActionsSheet({
    required this.song,
    required this.host,
    required this.source,
  });

  final rust.SongDto song;
  final SongActionHost host;
  final SongActionSource source;

  @override
  State<_SongActionsSheet> createState() => _SongActionsSheetState();
}

class _SongActionsSheetState extends State<_SongActionsSheet> {
  SongActionCounts? _counts;
  BigInt? _mvId;

  @override
  void initState() {
    super.initState();
    _load();
    _loadMvId();
  }

  Future<void> _load() async {
    final loader = widget.host.counts;
    if (loader == null) return;
    try {
      final counts = await loader(widget.song);
      if (mounted) setState(() => _counts = counts);
    } catch (_) {
      // 计数是装饰信息: 失败就静默不显示(不能因此让菜单报错)
    }
  }

  /// 官方 MV 是否存在只能现查(song/detail 里才有 mv 字段), 所以**面板打开就预取**,
  /// 命中才插入这一项 —— 菜单本体仍是同步构建的一串 ListTile, 不等这个请求:
  /// 与上面的计数一个路子(将来若再加异步项, 照这个写法加, 不要另起一个子 widget)。
  ///
  /// 没有 MV / 查询失败 ⇒ 这一项不出现: 不留灰条、不 toast(MV 与播放权限无关,
  /// 未登录也照常显示)。
  Future<void> _loadMvId() async {
    final loader = widget.host.mvId;
    if (loader == null || widget.host.openMv == null) return;
    try {
      final id = await loader(widget.song);
      if (mounted && id != null) setState(() => _mvId = id);
    } catch (_) {
      // 入口只在真的查到 MV 时出现; 失败就是没查到(不打扰用户)
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      // 固定 0.6 屏高的**上限**(与“收藏到歌单”/播放队列面板一致): 之前是 maxHeight 0.8,
      // 内容多的歌单会把面板顶到接近状态栏, 顶部拖拽条几乎贴着手机顶边,
      // 想下拉收起容易误触成系统状态栏(用户反馈)。内容超过高度就在面板内滚动。
      //
      // 2026-12-02 自适应留白: 这里是**唯一保留比例上限**的面板 —— 菜单项数随歌单/评论/
      // MV 解锁变化(7~14 行), 行高由 ListTile 的 dense/visualDensity 隐式规则决定, 本轮
      // 没有可靠的内容高(传 double.infinity 即“比例上限与可用高取小”)。可接受的理由:
      // 13 行 × 56 + 标题 52 ≈ 780dp, 在 362x797(0.6H=478)与 1280x800 上本来就超过上限
      // ⇒ 比例上限本身就是内容驱动的结果, 不是凭空多出的黑带。新增的只有“不超过
      // 可用高”这道夹取(3 键导航 / 键盘 / 横屏)。
      child: SizedBox(
        height: AppMetrics.of(context)
            .sheetHeightFor(contentHeight: double.infinity, ratio: 0.6),
        child: Column(
          children: [
            SheetHeader(title: tr('歌曲操作')),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: _menu(
                    context,
                    widget.song,
                    widget.host,
                    widget.source,
                    _counts,
                    _mvId,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 计数文案(量级). null 时不渲染, 保持行内空间不变。
Widget? _countLabel(BuildContext context, String? text) {
  if (text == null || text.isEmpty) return null;
  return Text(
    text,
    style: Theme.of(context).textTheme.labelMedium
        ?.copyWith(color: Theme.of(context).colorScheme.outline),
  );
}

/// 面板菜单项列表, 按 4 组排列(组标题见 [SectionTitle]):
/// 播放与收藏 / 社区 / 跳转 / 更多。
///
/// 菜单项与顺序由 song_actions_test 锁定, 「不感兴趣」额外受来源门控。
List<Widget> _menu(
  BuildContext context,
  rust.SongDto song,
  SongActionHost host,
  SongActionSource source,
  SongActionCounts? counts,
  BigInt? mvId,
) {
  final colorScheme = Theme.of(context).colorScheme;
  final liked = host.isLiked(song.id);

  // 点击统一流程: 先关面板, 再执行回调; 失败时用 ScaffoldMessenger 提示
  // 先取 messenger 再关面板: 面板 pop 后 context 可能已失效
  final messenger = ScaffoldMessenger.maybeOf(context);
  Future<void> run(
    Future<void> Function() action, {
    String Function(Object) describe = friendlyError,
  }) async {
    Navigator.pop(context);
    try {
      await action();
    } catch (e) {
      if (messenger != null &&
          messenger.mounted &&
          host.isCurrentSession?.call() != false) {
        showToastWith(
          messenger,
          trArgs('操作失败: {0}', <Object?>[describe(e)]),
          isError: true,
        );
      }
    }
  }

  // artistId/albumId 为 0 表示未知, 对应入口禁用(文案灰色)。
  // 艺人例外: 上游 `ar[]` 有时只给名字(`Someday (feat. Kiri)` 两个艺人 id 全是 0),
  // 只要还有名字就让入口可点, 由 wiring 拆名字/让用户选一位再按名字解析 id。
  //
  // 判据必须与 wiring 同口径([splitArtistLine] 而非 `trim`), 否则 `artist: "/"`
  // 这类只有分隔符的值会"入口可点 → 点开立即 toast"。代价: 每首歌建菜单时多一次
  // 纯字符串切分(无 I/O、无分配外副作用), 可以忽略。
  final artistEnabled =
      song.artistId != BigInt.zero || splitArtistLine(song.artist).isNotEmpty;
  final albumEnabled = song.albumId != BigInt.zero;

  final groups = <({String title, List<Widget> items})>[
    (
      title: tr('播放与收藏'),
      items: [
        ListTile(
          leading: const Icon(Icons.queue_play_next),
          title: Text(tr('下一首播放')),
          onTap: () => run(() => host.playNext(song)),
        ),
        ListTile(
          leading: Icon(liked ? Icons.favorite : Icons.favorite_border),
          title: Text(liked ? tr('取消喜欢') : tr('喜欢')),
          // 喜欢人数(与原版对齐): 未登录/接口不可用时为 null, 行照常可点
          trailing: _countLabel(context, counts?.liked),
          // 未登录也显示, 由 host 回调方提示登录
          onTap: () =>
              run(() => host.toggleLike(song), describe: friendlyWriteError),
        ),
        ListTile(
          leading: const Icon(Icons.playlist_add),
          title: Text(tr('收藏到歌单')),
          onTap: () => run(() => host.addToPlaylist(song)),
        ),
      ],
    ),
    (
      title: tr('社区'),
      items: [
        ListTile(
          leading: const Icon(Icons.share_outlined),
          title: Text(tr('分享')),
          trailing: _countLabel(context, counts?.shares),
          onTap: () => run(() => host.share(song)),
        ),
        if (song.name.trim().isNotEmpty) _copySongName(context, song),
        ListTile(
          leading: const Icon(Icons.comment_outlined),
          title: Text(tr('查看评论')),
          trailing: _countLabel(context, counts?.comments),
          onTap: () => run(() => host.comments(song)),
        ),
      ],
    ),
    (
      title: tr('跳转'),
      items: [
        ListTile(
          leading: const Icon(Icons.person_outline),
          title: Text(
            tr('艺人信息'),
            style: artistEnabled ? null : TextStyle(color: colorScheme.outline),
          ),
          onTap: artistEnabled ? () => run(() => host.openArtist(song)) : null,
        ),
        ListTile(
          leading: const Icon(Icons.album_outlined),
          title: Text(
            tr('专辑信息'),
            style: albumEnabled ? null : TextStyle(color: colorScheme.outline),
          ),
          onTap: albumEnabled ? () => run(() => host.openAlbum(song)) : null,
        ),
        if (host.similarSongs != null)
          ListTile(
            leading: const Icon(Icons.auto_awesome_motion_outlined),
            title: Text(tr('相似歌曲')),
            onTap: () => run(() => host.similarSongs!(song)),
          ),
        // 只有真的查到官方 MV 才出现(异步预取; 没有 MV/查询失败时不出现这一行)
        if (mvId != null)
          ListTile(
            leading: const Icon(Icons.smart_display_outlined),
            title: Text(tr('官方 MV')),
            subtitle: Text(tr('这首歌的官方 MV')),
            onTap: () => run(() => host.openMv!(song, mvId)),
          ),
        if (host.songWiki != null)
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: Text(tr('歌曲百科')),
            subtitle: Text(tr('曲风/语种/BPM/获奖成就')),
            onTap: () => run(() => host.songWiki!(song)),
          ),
      ],
    ),
    (
      title: tr('更多'),
      items: [
        ListTile(
          leading: const Icon(Icons.download_outlined),
          title: Text(tr('下载')),
          onTap: () => run(() => host.download(song)),
        ),
        // 后门保留: host.dislike == null 时任何来源都不显示;
        // 来源不是日推/FM 时也不显示(后端只接受这两个来源的写操作)。
        if (host.dislike != null && source.allowsDislike)
          ListTile(
            leading: const Icon(Icons.do_not_disturb_on_outlined),
            title: Text(tr('不感兴趣')),
            subtitle: Text(tr('少推这类歌(日推/FM)')),
            onTap: () => run(() => host.dislike!(song, source)),
          ),
      ],
    ),
  ];

  return [
    // 顶部: 封面 + 歌名 + 艺人(曲目本身, 不属于任何动作组)
    ListTile(
      leading: CoverArt(url: song.coverUrl, size: 40, radius: 4),
      title: Text(song.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
    // 组标题: 首组紧接头部行, 其余组靠上间距与上一组分隔(水平与 SheetHeader 同线)
    for (var i = 0; i < groups.length; i++) ...[
      SectionTitle(
        groups[i].title,
        padding: EdgeInsets.only(
          left: kPagePadding,
          right: kPagePadding,
          top: i == 0 ? 0 : kSectionTitleGap,
          bottom: kSectionTitleGap,
        ),
      ),
      ...groups[i].items,
    ],
  ];
}
