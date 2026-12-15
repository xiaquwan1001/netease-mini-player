import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'async_view.dart';
import 'artist_lookup.dart';
import 'artist_page.dart';
import 'cover_art.dart';
import 'detail/playlist_detail_parts.dart' show PlaylistActionRow;
import 'error_views.dart' show InlineError;
import 'expandable_text.dart';
import 'layout.dart'
    show kTwoColumnGap, kTwoColumnListWidth, listBottomPadding, twoColumnFor;
import 'net_retry.dart';
import 'playback_bridge.dart';
import 'rust/api_all.dart' as rust;
import 'song_actions.dart';
import 'song_tile.dart' show SongRow, SongRowLayout, SongRowSubtitle;
import 'detail/detail_shared.dart' show showResourceShareSheet;
import 'state_views.dart';
import 'toast.dart' show showToast;
import 'i18n/i18n.dart';

typedef AlbumLoader = Future<rust.AlbumDetailDto> Function(BigInt albumId);

/// 专辑详情: 大图 + 专辑信息 + 曲目列表.
/// 点曲目 → 关闭本页, 用整张专辑重置播放队列并从这首开始.
/// loadAlbum 可注入(测试用), 默认走 Rust 接口.
///
/// 审查 P1-7.5: 原本是 [showDialog] 弹层(无 AppBar/无返回键, insetPadding 上下 32,
/// 小屏大字号把内容挤在圈里), 与同重量的歌单详情(全页 Scaffold)不一致;
/// 现改为全页 [Scaffold], 语义/注入点/回调整批曲目的行为完全保留。
Future<void> showAlbumPreview(
  BuildContext context, {
  required BigInt albumId,
  String? albumName,
  String? coverUrl,
  AlbumLoader? loadAlbum,

  /// 从"收藏的专辑"进来时已知已收藏, 直接显示"已收藏"
  bool initiallySubscribed = false,

  /// 测试注入: 收藏/取消收藏
  Future<bool> Function(BigInt albumId, bool subscribed)? setSubscribed,

  /// 测试注入: 按艺人名解析 id(默认走 [resolveArtistIdByName])
  Future<BigInt> Function(String name)? resolveArtistId,

  /// 测试注入: 打开艺人主页(默认 showArtistDetail)
  void Function(BigInt artistId, String name)? onOpenArtist,
}) {
  // 记录"最近一次交互"(我的页收藏专辑按它排序; 见 recent_order.dart)。
  // 放在入口处而不是各调用点: 专辑入口有 10 处(推荐/我的/搜索/艺人页…),
  // 漏一个就会出现"我明明刚点过却排后面"。
  if (albumId > BigInt.zero) {
    unawaited(AppSettings.instance.touchInteraction('album', albumId));
  }
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => AlbumPreviewPage(
        albumId: albumId,
        albumName: albumName,
        coverUrl: coverUrl,
        load: loadAlbum ?? (id) => rust.albumDetail(albumId: id),
        initiallySubscribed: initiallySubscribed,
        setSubscribed:
            setSubscribed ??
            (id, subscribed) =>
                rust.setAlbumSubscribed(albumId: id, subscribed: subscribed),
        resolveArtistId: resolveArtistId,
        onOpenArtist: onOpenArtist,
      ),
    ),
  );
}

/// 专辑详情全页(原 _AlbumPreviewDialog).
class AlbumPreviewPage extends StatefulWidget {
  const AlbumPreviewPage({
    super.key,
    required this.albumId,
    required this.albumName,
    required this.coverUrl,
    required this.load,
    required this.initiallySubscribed,
    required this.setSubscribed,
    this.resolveArtistId,
    this.onOpenArtist,
  });

  final BigInt albumId;
  final String? albumName;
  final String? coverUrl;
  final AlbumLoader load;
  final bool initiallySubscribed;
  final Future<bool> Function(BigInt albumId, bool subscribed) setSubscribed;

  /// 按艺人名解析 id(测试注入; 默认 [resolveArtistIdByName])
  final Future<BigInt> Function(String name)? resolveArtistId;

  /// 打开艺人主页(测试注入; 默认 showArtistDetail)
  final void Function(BigInt artistId, String name)? onOpenArtist;

  @override
  State<AlbumPreviewPage> createState() => _AlbumPreviewPageState();
}

class _AlbumPreviewPageState extends State<AlbumPreviewPage> {
  /// AppBar 标题要用"取到的专辑名", 而四态内容在 body 的 AsyncView 里 ——
  /// 这里只留一份专辑引用给标题用, 四态判定仍在 AsyncView(见 _buildBody)。
  rust.AlbumDetailDto? _album;

  /// 收藏状态: 由入参决定初值, 点按钮后本地翻转(没有可靠的"是否已收藏"查询接口)
  late bool _subscribed = widget.initiallySubscribed;
  bool _subBusy = false;
  String? _subError;

  /// 取数(**不要**再套 retryNetwork: AsyncView 的 load 形态已套了一层,
  /// 双层会变成 3x3 = 9 次重试); 顺手记下专辑给 AppBar 标题用。
  Future<rust.AlbumDetailDto> _loadAlbum() async {
    final album = await widget.load(widget.albumId);
    if (mounted && !identical(_album, album)) {
      setState(() {
        _album = album;
      });
    }
    return album;
  }

  Future<void> _toggleSubscribe() async {
    final target = !_subscribed;
    setState(() {
      _subBusy = true;
      _subError = null;
    });
    try {
      final ok = await widget.setSubscribed(widget.albumId, target);
      if (!mounted) return;
      setState(() => _subscribed = ok ? target : _subscribed);
    } catch (e) {
      if (!mounted) return;
      setState(() => _subError = friendlyError(e));
    } finally {
      if (mounted) setState(() => _subBusy = false);
    }
  }

  /// 分享专辑: 与歌单/播客同一个资源分享面板(分享到动态 / 复制链接)
  void _showShareSheet() {
    showResourceShareSheet(
      context,
      kind: 'album',
      resourceId: widget.albumId,
      message: _album?.name ?? widget.albumName ?? tr('专辑'),
      link: 'https://music.163.com/#/album?id=${widget.albumId}',
    );
  }

  Future<void> _openArtist(
    BuildContext context,
    rust.AlbumDetailDto album,
  ) async {
    final names = splitArtistLine(album.artist);
    if (names.isEmpty) return;
    var name = names.first;
    if (names.length > 1) {
      final picked = await pickArtistName(context, names);
      if (picked == null || !context.mounted) return;
      name = picked;
    }
    // 单艺人且曲目里有 artistId: 不用联网解析
    var id = BigInt.zero;
    if (names.length == 1) {
      for (final s in album.songs) {
        if (s.artistId > BigInt.zero &&
            (s.artist == name || s.artist.contains(name))) {
          id = s.artistId;
          break;
        }
      }
    }
    if (id == BigInt.zero) {
      final resolve = widget.resolveArtistId;
      try {
        id = resolve != null
            ? await resolve(name)
            : await resolveArtistIdByName(name);
      } catch (_) {
        id = BigInt.zero;
      }
    }
    if (!context.mounted) return;
    if (id == BigInt.zero) {
      showToast(context, trArgs('没有找到艺人「{0}」', <Object?>[name]));
      return;
    }
    final open = widget.onOpenArtist;
    if (open != null) {
      open(id, name);
      return;
    }
    await showArtistDetail(
      context,
      artistId: id,
      name: name,
      // 从专辑进艺人页后再点「专辑」tab 要能回到专辑详情(之前漏传 ⇒ 卡片不可点)
      onOpenAlbum: (albumId, albumName, cover) => showAlbumPreview(
        context,
        albumId: albumId,
        albumName: albumName,
        coverUrl: cover,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = _album?.name ?? widget.albumName ?? tr('专辑');
    return Scaffold(
      // 全页骨架对齐歌单详情: AppBar 自带返回键, 破坏性/长内容不再挤在 Dialog 圈里。
      // 动作(2026-12-09 审计 c-ia P4): [收藏] [更多▾(分享)] —— 与歌单/播客详情
      // 的"订阅在图标位"统一形态; 头部卡片里那枚文字收藏按钮同时下线(不留两份)。
      appBar: AppBar(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          // 收藏已收进头部下沿的主行动区(与歌单/播客统一: 三个动作同处一行),
          // AppBar 只留「更多」；没有专辑 id 的预览态连分享也不给(会复制出
          // `#/album?id=0` 的失效链接), 菜单里没有第二项可留。
          if (widget.albumId > BigInt.zero)
            PopupMenuButton<String>(
              tooltip: tr('更多'),
              icon: const Icon(Icons.more_vert),
              onSelected: (_) => _showShareSheet(),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'share', child: Text(tr('分享'))),
              ],
            ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  /// 整页四态: 加载 / 出错交给 [AsyncView], 数据态(含"详情有返回但曲目为空"
  /// 的空态, 以及 albumId 为 0 的无 id 兜底)在 [_content] 里给。
  ///
  /// 取舍: AsyncView 的空判定只看 null / 空集合, 而"空专辑"是"详情非空、曲目为空",
  /// 且头部(封面/艺人/收藏按钮)要照常显示 —— 所以空态留在内容里用统一的
  /// [EmptyView], 不为了套 AsyncView 编造一份空数据。
  Widget _buildBody(BuildContext context) {
    if (widget.albumId <= BigInt.zero) {
      // 没有专辑 id: 无可取数据(与改前一致, 一个请求都不发), 直接骨架 + 空态
      return _content(context, null);
    }
    return AsyncView<rust.AlbumDetailDto>(
      load: _loadAlbum,
      emptyText: tr('这张专辑暂无曲目, 先去听听别的吧'),
      // 整页只有"头部 + 曲目表"两块, 加载/出错沿用改前视觉:
      // 加载 = 整页 LoadingView; 出错 = 行内一行 + 右侧重试。
      loadingBuilder: (_) => const LoadingView(),
      errorBuilder: (_, error, retry) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: InlineError(
          message: trArgs('专辑加载失败: {0}', <Object?>[friendlyError(error)]),
          onRetry: retry,
        ),
      ),
      builder: (context, album, _) => _content(context, album),
    );
  }

  /// 内容态入口: 宽档双列 / 窄中档单列。
  ///
  /// 两档共用 [_buildHeaderCard] / [_buildActionRow] / [_songsSliver] 三个构造器,
  /// 双列只是把同一棵树一分为二, 排版没有第二份(与歌单/播客详情同一拆法)。
  Widget _content(BuildContext context, rust.AlbumDetailDto? album) {
    final songs = album?.songs ?? const <rust.SongDto>[];
    return twoColumnFor(MediaQuery.sizeOf(context))
        ? _buildTwoColumnBody(context, album, songs)
        : _buildSingleColumnBody(context, album, songs);
  }

  /// 单列 body(窄/中档): 与双列改造前**逐像素一致** —— 同一棵 sliver 树、同一顺序。
  ///
  /// 整页只有三段: 头部 / 主行动区 / 曲目表, **全部是 sliver** ⇒ 往下翻时
  /// 封面行与三个动作一起滚出视口(2026-12-13 用户反馈: 常驻头部浪费视野),
  /// 上滑滚回顶部则原样回来。
  ///
  /// 2026-12-13 之前这里是 Column 固定子项 + 「头部限高 45% 屏高 + 头部自己滚」
  /// 的补丁, 因为非滚动 Column 里简介展开会撞 RenderFlex overflow; 改成整页
  /// 滚动后补丁不再需要: 简介(含展开)只是把这个 sliver 撑长, 曲目表跟着往后,
  /// 高度无上限也不会溢出。
  Widget _buildSingleColumnBody(
    BuildContext context,
    rust.AlbumDetailDto? album,
    List<rust.SongDto> songs,
  ) => CustomScrollView(
    slivers: [
      SliverToBoxAdapter(child: _buildHeaderCard(context, album, songs)),
      // 主行动区同行滚走(不再是常驻的固定高一格)
      SliverToBoxAdapter(child: _buildActionRow(songs)),
      if (songs.isEmpty) _buildEmptySliver() else _songsSliver(context, songs),
    ],
  );

  /// 双列 body(窗口 >= [kTwoColumnMinWidth] 且 >= [kTwoColumnMinHeight])。
  ///
  /// 切分点取「专辑信息 / 曲目」: 左栏只有头部卡片(封面/艺人/曲数/简介)与主行动区,
  /// 右栏是曲目表(或空态) —— 与歌单/播客详情同构, 窄档里这三块的相对顺序
  /// (头部 -> 动作行 -> 曲目)原样保留。
  ///
  /// 滚动口径与歌单/播客详情双列一致: **两列各自滚动**。左栏内容随简介展开/
  /// 系统字号变高, 与曲目列表没有「同步滚动」的语义关系; 绑在一起会让
  /// 「往下翻曲目」把左栏一起带走。左栏不设 controller, 两列互不影响。
  Widget _buildTwoColumnBody(
    BuildContext context,
    rust.AlbumDetailDto? album,
    List<rust.SongDto> songs,
  ) {
    final info = ListView(
      key: const Key('album-preview-info-column'),
      padding: EdgeInsets.zero,
      children: [
        _buildHeaderCard(context, album, songs),
        _buildActionRow(songs),
      ],
    );
    final tracks = CustomScrollView(
      key: const Key('album-preview-songs-column'),
      slivers: [
        if (songs.isEmpty)
          _buildEmptySliver()
        else
          _songsSliver(context, songs),
      ],
    );
    return Row(
      // stretch: 两列同高, 顶部/底部严格对齐(顶部对齐是双列的第一条几何断言)
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: kTwoColumnListWidth, child: info),
        const SizedBox(width: kTwoColumnGap),
        Expanded(child: tracks),
      ],
    );
  }

  /// 头部卡片(封面 / 艺人 / 曲数 / 简介 / 收藏错误行), 两档共用。
  Widget _buildHeaderCard(
    BuildContext context,
    rust.AlbumDetailDto? album,
    List<rust.SongDto> songs,
  ) {
    final cover = album?.coverUrl ?? widget.coverUrl;
    // 封面边长跟着窗口宽走(审查 P1-5): 固定 120 在 300dp 屏上只给正文留 152dp,
    // 大字号下艺人/计数/收藏行轮流挤。0.32×宽 在 300/360/420 上 = 96/115/120。
    // 双列左栏固定 300 宽, 但封面边仍按**屏宽**算: 窄档的观感是这套尺寸的来源,
    // 宽档 clamp 到 120 正好等于左栏的既有封面尺寸。
    final coverSide = (MediaQuery.sizeOf(context).width * 0.32).clamp(
      96.0,
      120.0,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CoverArt(url: cover, size: coverSide, radius: 10),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 专辑名只在 AppBar 出现一次(全页后正文不再重复标题)
                    // 艺人可点: 单艺人直接进主页, 多艺人先弹窗选择(用户要求)
                    InkWell(
                      onTap: album == null
                          ? null
                          : () => _openArtist(context, album),
                      borderRadius: BorderRadius.circular(4),
                      child: Text(
                        album?.artist ?? tr('未知艺人'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: album == null
                              ? null
                              : Theme.of(context).colorScheme.primary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (songs.isNotEmpty)
                      Text(
                        trArgs('共 {0} 首', <Object?>[songs.length]),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    // 简介 3 行截断 + 「展开」(与歌单/播客/艺人页同一个组件);
                    // 原来只截断不展开, 长简介永远看不全。与上文的 6dp 间距
                    // 改成组件的 topPadding, 不再额外摆一行 SizedBox。
                    if (album != null && album.description.isNotEmpty)
                      ExpandableText(text: album.description, topPadding: 6),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_subError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              _subError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        const Divider(height: 16),
      ],
    );
  }

  /// 主行动区(播放全部 / 随机播放 / 收藏), 两档共用。
  Widget _buildActionRow(List<rust.SongDto> songs) => PlaylistActionRow(
    onPlayAll: songs.isEmpty
        ? null
        : () => PlaybackBridge.instance.playSongs(songs, 0),
    onShuffle: songs.isEmpty
        ? null
        : () {
            final shuffled = List<rust.SongDto>.of(songs)..shuffle();
            PlaybackBridge.instance.playSongs(shuffled, 0);
          },
    onToggleSubscribe: widget.albumId > BigInt.zero ? _toggleSubscribe : null,
    subscribeLabel: tr('收藏专辑'),
    subscribed: _subscribed,
    subscribeBusy: _subBusy,
  );

  /// 空态吃掉剩余视口(hasScrollBody: false ⇒ 不满屏时正常停在中间);
  /// 单列的第三段与双列右栏共用。
  Widget _buildEmptySliver() => SliverFillRemaining(
    hasScrollBody: false,
    child: EmptyView(
      icon: Icons.music_note_outlined,
      title: tr('这张专辑暂无曲目, 先去听听别的吧'),
    ),
  );

  /// 曲目表(非分页: 专辑曲目随专辑详情一次全量返回)
  Widget _songsSliver(BuildContext context, List<rust.SongDto> songs) {
    return SliverPadding(
      // 手势条留白(审查 P1-7.15: 全页滚动列表要算底部 inset); 曲目表(单列整页 /
      // 双列右栏)是唯一滚到底的滚动区, viewPadding 由 [listBottomPadding] 统一算,
      // 不再手抄; 双列左栏只滚头部+动作行, 不需要额外底部留白。
      padding: EdgeInsets.only(bottom: listBottomPadding(context)),
      sliver: SliverList.builder(
        itemCount: songs.length,
        itemBuilder: (context, i) {
          final s = songs[i];
          // 正在播放的那首在曲目表里要高亮(与歌单详情/日推同一语汇) ——
          // 播放态由 SongRow 自己读全局 nowPlayingSongId, 页面不再各自接线。
          return SongRow(
            song: s,
            layout: SongRowLayout.tile,
            // 序号列(正在播放时换成喇叭); 专辑曲目没有封面
            indexText: '${i + 1}',
            subtitle: SongRowSubtitle.artist,
            // 行尾 "..." = 统一歌曲菜单(专辑来源)
            menuSource: SongActionSource.album,
            // 无版权曲目灰显且点了没反应(官方同款)
            tapOnlyWhenPlayable: true,
            // 点播不退出专辑页(与歌单详情/日推一致): 换队列, 页面留在原地
            onTap: () => PlaybackBridge.instance.playSongs(songs, i),
          );
        },
      ),
    );
  }
}
