import 'package:material_ui/material_ui.dart';

import 'app_settings.dart';
import 'async_view.dart';
import 'cover_art.dart';
import 'cover_row.dart';
import 'daily_refresh.dart' show DailyRefresh;
import 'section_header.dart';
import 'net_retry.dart';
import 'playback_bridge.dart';
import 'playlist_square_page.dart';
import 'radio_explore_page.dart';
import 'queue_guide.dart' show kFmBatchesPerFill, loadFmBatches;
import 'rust/api_all.dart' as rust;
import 'toast.dart' show showToast;
import 'song_actions.dart';
import 'song_tile.dart' show SongRow;
import 'style_page.dart';

/// 推荐页: 系统推荐的乐曲风格 + 每日推荐(歌曲/歌单) + 推荐播客 + 私人 FM + 心动模式.
///
/// 所有数据源独立加载(某块失败不影响其它块), 登录态变化时由上层换 key 重建.
class RecommendView extends StatefulWidget {
  const RecommendView({
    super.key,
    required this.loggedIn,
    required this.onOpenPlaylist,
    required this.onOpenPodcast,
    required this.onHeartMode,
    required this.onOpenDaily,
    this.loadDailySongs,
    this.loadDailyPlaylists,
    this.loadPodcasts,
    this.loadFm,
    this.loadStyles,
    this.loadNewSongs,
    this.loadNewAlbums,
    this.onOpenAlbum,
    this.onOpenNewRelease,
    this.onOpenRanking,
    this.onOpenDailyHistory,
  });

  final bool loggedIn;
  final void Function(rust.Playlist playlist) onOpenPlaylist;
  final void Function(rust.PodcastRadio radio) onOpenPodcast;
  final VoidCallback onHeartMode;
  final VoidCallback onOpenDaily;

  final Future<List<rust.SongDto>> Function()? loadDailySongs;
  final Future<List<rust.Playlist>> Function()? loadDailyPlaylists;
  final Future<List<rust.PodcastRadio>> Function()? loadPodcasts;
  final Future<List<rust.SongDto>> Function()? loadFm;

  /// 系统推荐的曲风(我的曲风偏好; 未登录时后端退化成通用曲风表)
  final Future<List<rust.StyleTag>> Function()? loadStyles;

  /// 新歌速递 / 新碟上架
  final Future<List<rust.SongDto>> Function()? loadNewSongs;
  final Future<List<rust.AlbumItem>> Function()? loadNewAlbums;

  /// 点专辑卡片(不传就不显示"新碟上架")
  final void Function(rust.AlbumItem album)? onOpenAlbum;

  /// 打开"新歌 / 新碟 / 艺人"分类页(不传就不显示"全部"入口)
  final VoidCallback? onOpenNewRelease;

  /// 保留字段, **当前没有消费者**: 顶栏第一格已固定为「歌单广场」(2026-11-20
  /// 用户口径, 删掉「自定义选择」)。home_page 仍在传这两个回调, 为避免越界改动
  /// 那条车道, 这里先保留形参; 等 home_page 侧清理时一并删除。
  final VoidCallback? onOpenRanking;

  /// 见 [onOpenRanking](原「自定义」卡的历史日推动作, 现同样无人消费)。
  final VoidCallback? onOpenDailyHistory;

  @override
  State<RecommendView> createState() => _RecommendViewState();
}

/// 页面横向留白 0 之后, 非歌曲类区块自己补回的 12dp。
Widget _hPad(Widget child) =>
    Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: child);

class _RecommendViewState extends State<RecommendView> {
  /// 手动刷新的代数(只有下拉刷新会 +1); 见 [_buildBody] 里的 KeyedSubtree。
  int _refreshEpoch = 0;

  Future<List<rust.SongDto>> Function() get _dailySongs =>
      widget.loadDailySongs ?? rust.dailyRecommendSongs;
  Future<List<rust.Playlist>> Function() get _dailyPlaylists =>
      widget.loadDailyPlaylists ?? rust.dailyRecommendPlaylists;
  Future<List<rust.PodcastRadio>> Function() get _podcasts =>
      widget.loadPodcasts ?? (() => rust.podcastHot(limit: 10));
  Future<List<rust.SongDto>> Function() get _fm =>
      widget.loadFm ?? (() => rust.personalFm(limit: 30));
  Future<List<rust.StyleTag>> Function() get _styles =>
      widget.loadStyles ?? rust.stylePreference;
  Future<List<rust.SongDto>> Function() get _newSongs =>
      widget.loadNewSongs ?? (() => rust.newSongs(limit: 20));
  Future<List<rust.AlbumItem>> Function() get _newAlbums =>
      widget.loadNewAlbums ?? (() => rust.newAlbums(limit: 20, offset: 0));

  @override
  Widget build(BuildContext context) {
    // 卡片排列(一排/两排)是用户设置, 改了要立刻反映到已渲染的区块。
    // 只订阅外观域: 音量滑块/交互记录这类全量通知不该让推荐页重建。
    return AppSettingsScopedBuilder(
      domains: const {AppSettingsDomain.appearance},
      builder: (context) => _buildBody(),
    );
  }

  Widget _buildBody() {
    return RefreshIndicator(
      // 下拉刷新必须**真的重新取数**。以前这里只 `setState(() {})`: 重新 build 只
      // 会生成新闭包, 而 `AsyncView` 的 future 活到组件销毁为止(它刻意不比 load 的
      // 函数身份, 否则每帧都重取) ⇒ 手指下拉只是转了个圈, 一个请求都没发。
      // 现在换掉整块 body 的 key: 各区块重挂载 = 重新走一次四态, 语义就是"刷新整页"。
      // (跨天与"不感兴趣"不走这条: 它们只换日推区块的 future, 不动滚动位置。)
      onRefresh: () async => setState(() => _refreshEpoch += 1),
      // 2026-11 用户反馈: 推荐页歌曲行左右仍有空隙。页面横向留白改为 0,
      // 歌曲卡片直接铺满屏宽(行内只留 kPageRowPadding); 其它区块各自补 12dp。
      child: KeyedSubtree(
        // 只在手动刷新时变化: 手动刷新本来就发生在列表顶部, 重挂载不丢"阅读位置"。
        key: ValueKey<String>('recommend-body-$_refreshEpoch'),
        child: ListView(
          padding: const EdgeInsets.only(top: 8, bottom: 24),
          // 审查 P1-7.8 / §5.5: 首屏平级模块 8 个 + 1 个游离按钮 → 5 个。
          //  - 每日推荐歌曲 + 每日推荐歌单      → 合并为「每日推荐」(歌单在落地页第二个 tab)
          //  - 新歌速递 + 新碟上架              → 合并为「新歌新碟」(同一个「全部」)
          //  - 风格推荐                        → 排行榜区块内一行配图窗格(不再独占区块)
          //  - 歌单广场(游离按钮)              → 提升为「推荐歌单」标题右侧的「全部」
          //  - 推荐播客                        → 保留, 降到最底(第 2 屏)
          // 每个模块的落地页/回调都保持原样, 可达性零损失(见 test/ui_batch_c_ia_test.dart)。
          children: [
            _hPad(
              _QuickActions(
                onOpenPlaylist: widget.onOpenPlaylist,
                onPlayFm: _playFm,
                onHeartMode: widget.onHeartMode,
              ),
            ),
            const SizedBox(height: 16),
            _DailySongsSection(
              load: _dailySongs,
              onOpenAll: widget.onOpenDaily,
            ),
            const SizedBox(height: 16),
            // 排行榜(含「全部榜单」)已按用户要求移到搜索页;
            // 风格推荐留在推荐页, 现在是排行榜搬走后的独立单元。
            _hPad(
              _StylesSection(
                load: _styles,
                onOpenPlaylist: widget.onOpenPlaylist,
              ),
            ),
            const SizedBox(height: 16),
            _hPad(
              _DailyPlaylistsSection(
                load: _dailyPlaylists,
                loggedIn: widget.loggedIn,
                onOpen: widget.onOpenPlaylist,
                onOpenAll: () => showPlaylistSquare(
                  context,
                  onOpenPlaylist: widget.onOpenPlaylist,
                ),
              ),
            ),
            const SizedBox(height: 16),
            _NewReleaseSection(
              loadSongs: _newSongs,
              loadAlbums: widget.onOpenAlbum == null ? null : _newAlbums,
              loggedIn: widget.loggedIn,
              onOpenAlbum: widget.onOpenAlbum,
              onMore: widget.onOpenNewRelease,
            ),
            const SizedBox(height: 16),
            _hPad(
              _PodcastSection(
                load: _podcasts,
                loggedIn: widget.loggedIn,
                onOpen: widget.onOpenPodcast,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _playFm() async {
    if (!widget.loggedIn) {
      _snack('私人 FM 需要先登录');
      return;
    }
    try {
      // 私人FM 的 /api/v1/radio/get 实测**一次只回 2 首**(2026-11-19 CLI 取证)。
      // 只取一批 ⇒ 队列面板里永远只有两首歌, 播完就被 PlayMode 接管(用户反馈)。
      // 这里连取 3 批拼成一段队列(6 首起步), 之后由引导态续播接着追加。
      final playable = await loadFmBatches(
        () => retryNetwork(_fm),
        batches: kFmBatchesPerFill,
      );
      if (playable.isEmpty) {
        _snack('暂时没有可播放的 FM 曲目');
        return;
      }
      // 队列来源标记为私人FM: 歌曲菜单里的"不感兴趣"据此走 fm_trash 而不是日推 dislike
      await PlaybackBridge.instance.playSongs(
        playable,
        0,
        source: SongActionSource.personalFm,
      );
    } catch (e) {
      _snack(friendlyError(e));
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    showToast(context, message);
  }
}

// ---------------- 快捷入口 ----------------

/// 顶栏三格: 歌单广场 / 心动模式 / 私人FM。
///
/// 2026-11-20 用户口径: 第一格**固定**为「歌单广场」, 与「推荐歌单」区块标题右侧
/// 的「全部」同一个落地页([showPlaylistSquare])。原「自定义选择」机制(右上角设置
/// 角标 + 长按换绑浮层 + AppSettings.customQuickAction 持久化)已整体删除。
class _QuickActions extends StatelessWidget {
  const _QuickActions({
    required this.onOpenPlaylist,
    required this.onPlayFm,
    required this.onHeartMode,
  });

  final void Function(rust.Playlist playlist) onOpenPlaylist;
  final VoidCallback onPlayFm;
  final VoidCallback onHeartMode;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _ActionCard(
            icon: Icons.grid_view,
            label: '歌单广场',
            onTap: () =>
                showPlaylistSquare(context, onOpenPlaylist: onOpenPlaylist),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _ActionCard(
            // 与播放条心动档同一图标(local_fire_department), 全 App 唯一
            icon: Icons.local_fire_department,
            label: '心动模式',
            onTap: onHeartMode,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _ActionCard(icon: Icons.radio, label: '私人FM', onTap: onPlayFm),
        ),
      ],
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  /// 主图标尺寸: 原 24 按用户口径 B8 放大 10% (=26.4, 写具体值便于测试锁定)。
  static const double iconSize = 26.4;

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: iconSize, color: scheme.primary),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------- 新歌速递 / 新碟上架 ----------------

/// 新歌速递: 一排歌曲(点任意一首按这个列表起播)
class _NewSongsSection extends StatelessWidget {
  const _NewSongsSection({required this.load});

  final Future<List<rust.SongDto>> Function() load;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 「全部」入口由外层 _NewReleaseSection 统一提供(合并后全屏只有一个)
        _hPad(const _Caption('新歌速递', icon: Icons.new_releases_outlined)),
        AsyncView<List<rust.SongDto>>(
          load: load,
          emptyText: '暂时没有新歌',
          // 收敛: 原来这里有一份私有 _AsyncSection + _InlineError, 现统一到 AsyncView。
          // 加载留白沿用它原来的 24(「我的」页那份是 20)。
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          builder: (context, songs, reload) {
            final playable = [
              for (final s in songs)
                if (s.playable) s,
            ];
            final preview = songs.take(6).toList();
            return Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final s in preview)
                    // 卡片内的紧凑预览行见 SongRow.cardPreview(行距/封面/副标题同构)
                    SongRow.cardPreview(
                      song: s,
                      // 行尾 "..." = 统一歌曲菜单(本区块历史来源是 other)
                      menuSource: SongActionSource.other,
                      // 无版权曲目灰显且点了没反应
                      tapOnlyWhenPlayable: true,
                      onTap: () {
                        final index = playable.indexWhere((x) => x.id == s.id);
                        PlaybackBridge.instance.playSongs(
                          playable,
                          index < 0 ? 0 : index,
                        );
                      },
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

/// 新碟上架: 横向封面卡片
class _NewAlbumsSection extends StatelessWidget {
  const _NewAlbumsSection({
    required this.load,
    required this.onOpen,
    required this.loggedIn,
  });

  final Future<List<rust.AlbumItem>> Function() load;
  final void Function(rust.AlbumItem album) onOpen;
  final bool loggedIn;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 「全部」入口由外层 _NewReleaseSection 统一提供(合并后全屏只有一个)
        const _Caption('新碟上架', icon: Icons.album_outlined),
        AsyncView<List<rust.AlbumItem>>(
          load: load,
          emptyText: loggedIn ? '暂时没有新碟' : '暂时没有新碟',
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          builder: (context, albums, reload) => CoverRow(
            height: kCoverCardHeight,
            rows: AppSettings.instance.coverRows,
            children: [
              for (final a in albums)
                CoverCard(
                  coverUrl: a.coverUrl,
                  title: a.name,
                  subtitle: [
                    if (a.artist.isNotEmpty) a.artist,
                    if (a.trackCount > BigInt.zero) '${a.trackCount} 首',
                  ].join(' · '),
                  onTap: () => onOpen(a),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 小标题: 合并区块内部的次级分类名(不是平级区块, 没有自己的「全部」出口)。
class _Caption extends StatelessWidget {
  const _Caption(this.text, {this.icon});

  final String text;

  /// 次级分类的小图标(可选, 口径同 SectionHeader.icon: 内置 Material Icons)
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.outline,
    );
    final text0 = Text(text, style: style);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, top: 2),
      child: icon == null
          ? text0
          : Row(
              children: [
                Icon(
                  icon,
                  size: MediaQuery.textScalerOf(context).scale(14),
                  color: theme.colorScheme.outline,
                ),
                const SizedBox(width: 4),
                Flexible(child: text0),
              ],
            ),
    );
  }
}

/// 新歌新碟: 新歌速递 + 新碟上架 合并成一格(审查 §5.5: 两者原本各自有一个
/// 「全部」且都指向同一个 NewReleasePage, 重复入口让人以为内容不同)。
/// 一个标题 + 一个「全部」, 内部用两个小标题区分; 两个列表仍各自独立加载。
class _NewReleaseSection extends StatelessWidget {
  const _NewReleaseSection({
    required this.loadSongs,
    required this.loadAlbums,
    required this.loggedIn,
    this.onOpenAlbum,
    this.onMore,
  });

  final Future<List<rust.SongDto>> Function() loadSongs;

  /// 为 null 表示不显示新碟(上层没给 onOpenAlbum)
  final Future<List<rust.AlbumItem>> Function()? loadAlbums;
  final bool loggedIn;
  final void Function(rust.AlbumItem album)? onOpenAlbum;

  /// "全部"入口(新歌/新碟/艺人分类页)
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final albums = loadAlbums;
    final open = onOpenAlbum;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _hPad(
          SectionHeader(
            title: '新歌新碟',
            icon: Icons.fiber_new_outlined,
            trailing: onMore == null
                ? null
                : TextButton(onPressed: onMore, child: const Text('全部')),
          ),
        ),
        _NewSongsSection(load: loadSongs),
        if (albums != null && open != null) ...[
          const SizedBox(height: 10),
          _hPad(
            _NewAlbumsSection(load: albums, onOpen: open, loggedIn: loggedIn),
          ),
        ],
      ],
    );
  }
}

// ---------------- 风格推荐 ----------------

/// 风格推荐区块(排行榜搬到搜索页之后独立成块)。
class _StylesSection extends StatelessWidget {
  const _StylesSection({required this.load, required this.onOpenPlaylist});

  final Future<List<rust.StyleTag>> Function() load;
  final void Function(rust.Playlist playlist) onOpenPlaylist;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: '风格推荐', icon: Icons.category_outlined),
        _StyleTiles(load: load, onOpenPlaylist: onOpenPlaylist),
      ],
    );
  }
}

// ---------------- 风格推荐(排行榜区块内的一行配图窗格) ----------------

/// 系统按听歌口味算出来的曲风(网易云"风格推荐").
/// 点一个风格进风格详情页: 该曲风下的歌单 + 歌曲.
///
/// 历史: 审查 §5.5 把它从平级区块压成一行纯文字 chips(只留关键词),
/// 配图只在点进详情页后才看得到; 现在把配图搬回推荐页 ——
/// 每个风格是一块「配图 + 名字」的窗格(与详情页头部的同一张图),
/// 仍然是排行榜下方的次级内容, 不新起平级区块。
class _StyleTiles extends StatelessWidget {
  const _StyleTiles({required this.load, required this.onOpenPlaylist});

  final Future<List<rust.StyleTag>> Function() load;
  final void Function(rust.Playlist playlist) onOpenPlaylist;

  /// 窗格边长: 比歌单封面(118)小一档, 一行能看 3~4 个, 不把排行榜区块撑太高。
  static const double _tileSize = 88;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AsyncView<List<rust.StyleTag>>(
          load: load,
          emptyText: '暂时没有风格推荐',
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          // 横滑而不是 Wrap: 窗格高度(图 + 名字)本来就不固定, 交给 Row 自己撑,
          // 大字号下不会像定高列表那样溢出。
          builder: (context, tags, reload) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < tags.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  SizedBox(width: _tileSize, child: _tile(context, tags[i])),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 一块风格窗格: 配图(没有就退回钢琴图标占位) + 名字, 点开进风格详情。
  Widget _tile(BuildContext context, rust.StyleTag tag) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cover = tag.coverUrl;
    return InkWell(
      onTap: () =>
          showStyleDetail(context, tag: tag, onOpenPlaylist: onOpenPlaylist),
      borderRadius: BorderRadius.circular(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (cover == null || cover.isEmpty)
            // 匿名/旧版本接口的 picUrl 是 yyimgs 相对路径(Rust 侧已丢掉),
            // 这时退回钢琴图标占位: 保证离线/图挂了也有同样大小的可点入口。
            Container(
              width: _tileSize,
              height: _tileSize,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.piano, size: 30, color: scheme.primary),
            )
          else
            CoverArt(url: cover, size: _tileSize, radius: 8),
          const SizedBox(height: 4),
          Text(
            tag.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

// ---------------- 每日推荐歌曲 ----------------

class _DailySongsSection extends StatelessWidget {
  const _DailySongsSection({required this.load, required this.onOpenAll});

  final Future<List<rust.SongDto>> Function() load;
  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 审查 §5.5: 「每日推荐歌曲」+「每日推荐歌单」合并成一格「每日推荐」,
        // 歌单落在落地页的第二个 tab; 同屏不再出现第二个「查看全部」。
        _hPad(
          SectionHeader(
            title: '每日推荐',
            icon: Icons.wb_sunny_outlined,
            // 同一语义(看完整列表)全页统一叫「全部」, 放区块标题右侧(审查 P1-7.13)
            trailing: TextButton(onPressed: onOpenAll, child: const Text('全部')),
          ),
        ),
        AsyncView<List<rust.SongDto>>(
          load: load,
          // 跨天/「不感兴趣」后自动重取(见 daily_refresh.dart)
          refreshOn: DailyRefresh.tick,
          emptyText: '今天没有推荐歌曲',
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          builder: (context, songs, reload) {
            final playable = [
              for (final s in songs)
                if (s.playable) s,
            ];
            final preview = songs.take(6).toList();
            return Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final s in preview)
                    SongRow.cardPreview(
                      song: s,
                      // 行尾 "..." 菜单(下一首播放/收藏/分享/不感兴趣等);
                      // 无版权曲目不给菜单, 改由歌名后的「无版权」徽标说明
                      menuSource: s.playable
                          ? SongActionSource.dailyRecommend
                          : null,
                      tapOnlyWhenPlayable: true,
                      onTap: () {
                        final index = playable.indexWhere((x) => x.id == s.id);
                        // 推荐页的日推预览行按普通队列起播(与 main 注入的口径一致)
                        PlaybackBridge.instance.playSongs(
                          playable,
                          index < 0 ? 0 : index,
                        );
                      },
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------- 推荐歌单 / 播客 ----------------

class _DailyPlaylistsSection extends StatelessWidget {
  const _DailyPlaylistsSection({
    required this.load,
    required this.loggedIn,
    required this.onOpen,
    this.onOpenAll,
  });

  final Future<List<rust.Playlist>> Function() load;
  final bool loggedIn;
  final void Function(rust.Playlist playlist) onOpen;

  /// 「全部」出口: 歌单广场(原先是区块下方一枚游离的「歌单广场」按钮,
  /// 审查 §5.5 要求提到标题右侧, 与其它区块一致)
  final VoidCallback? onOpenAll;

  @override
  Widget build(BuildContext context) {
    // 未登录: 这个区块的数据源(RecommendResource / "原版推荐歌单")**需要登录**,
    // 匿名请求会直接抛 `[auth] Unknown error`。以前照发请求, 于是推荐页在
    // 「推荐歌单」位置把后端内部错误原文留给用户看(2026-11-18 用户反馈)。
    // 现在按**登录态**决定: 未登录干脆不发请求, 换成中性引导(与 mine_view /
    // feed_view_body 的未登录态同一口径); 判断依据是 [loggedIn], 不靠匹配错误文案。
    if (!loggedIn) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: '推荐歌单',
            icon: Icons.queue_music_outlined,
            trailing: onOpenAll == null
                ? null
                : TextButton(onPressed: onOpenAll, child: const Text('全部')),
          ),
          const _LoginHint('登录后显示每日推荐歌单'),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '推荐歌单',
          icon: Icons.queue_music_outlined,
          trailing: onOpenAll == null
              ? null
              : TextButton(onPressed: onOpenAll, child: const Text('全部')),
        ),
        AsyncView<List<rust.Playlist>>(
          load: load,
          refreshOn: DailyRefresh.tick,
          emptyText: '今天没有推荐歌单',
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          builder: (context, lists, reload) => CoverRow(
            height: kCoverCardHeight,
            rows: AppSettings.instance.coverRows,
            children: [
              for (final pl in lists)
                CoverCard(
                  coverUrl: pl.coverUrl,
                  title: pl.name,
                  subtitle: '${pl.trackCount} 首',
                  onTap: () => onOpen(pl),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PodcastSection extends StatelessWidget {
  const _PodcastSection({
    required this.load,
    required this.loggedIn,
    required this.onOpen,
  });

  final Future<List<rust.PodcastRadio>> Function() load;
  final bool loggedIn;
  final void Function(rust.PodcastRadio radio) onOpen;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: '推荐播客',
          icon: Icons.podcasts_outlined,
          trailing: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => RadioExplorePage(
                  onOpenRadio: (ctx, radio) {
                    onOpen(radio);
                  },
                ),
              ),
            ),
            child: const Text('全部'),
          ),
        ),
        AsyncView<List<rust.PodcastRadio>>(
          load: load,
          emptyText: '暂无推荐播客',
          loadingPadding: const EdgeInsets.symmetric(vertical: 24),
          // 播客卡副标题是「作者 · 集数」, 窄屏(300dp/1.25)一行放不下 ⇒
          // 允许两行; 容器高度必须同步传 subtitleMaxLines, 否则按 1 行预留会溢出。
          builder: (context, radios, reload) => CoverRow(
            height: kCoverCardHeight,
            rows: AppSettings.instance.coverRows,
            subtitleMaxLines: 2,
            children: [
              for (final radio in radios)
                CoverCard(
                  coverUrl: radio.coverUrl,
                  title: radio.name,
                  subtitleMaxLines: 2,
                  subtitle: [
                    if (radio.djName.isNotEmpty) radio.djName,
                    if (radio.programCount > BigInt.zero)
                      '${radio.programCount} 集',
                  ].join(' · '),
                  onTap: () => onOpen(radio),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 需要登录才有内容的区块, 在**未登录**时的中性占位。
///
/// 视觉与 [AsyncView] 的空态一致(行内 bodySmall), 但语义不同: 空态是「登录了、
/// 今天没数据」, 这里是「没登录, 登录后才有」。判据是登录态, 不是错误文本 ——
/// 未登录时压根不发请求, 后端那串 `[auth] ...` 不会走到 InlineError。
class _LoginHint extends StatelessWidget {
  const _LoginHint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
  }
}

/// 歌单/播客卡片行. rows=1 是单行横向滑动, rows=2 拆成两行横滑
/// (每行仍横滑, 只是把内容对半分, 一屏能多看到一倍).
