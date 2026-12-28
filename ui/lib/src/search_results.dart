import 'package:material_ui/material_ui.dart';

import 'category_bar.dart';
import 'cover_art.dart';
import 'format.dart' show formatCountMagnitude;
import 'layout.dart';
import 'library_view.dart';
import 'mv_page.dart' show showMvPage;
import 'nav_autohide.dart';
import 'rust/api_all.dart' as rust;
import 'song_tile.dart';
import 'user_nav.dart';
import 'i18n/i18n.dart';

/// MV 分区条目(需求 10: 搜索结果与联想都要有 MV 分类)。
///
/// 契约与后端 lane 对齐 —— Rust 侧 `SearchBundleDto.mvs: List<MvItem>`,
/// 字段 `{id, name, coverUrl, artistName, playCount}`(cloudsearch type=1004)。
/// FFI 还没合入时由调用方传同构的 [SearchMv](main.dart 暂不传 ⇒ 分区为空,
/// 但 UI 的分组/图标/点击进播放页已经就位, 后端一接上就有内容)。
class SearchMv {
  const SearchMv({
    required this.id,
    required this.name,
    this.coverUrl,
    this.artistName = '',
    this.playCount,
  });

  final BigInt id;
  final String name;
  final String? coverUrl;
  final String artistName;

  /// 播放次数(Rust 侧 BigInt; 未知时 null)
  final BigInt? playCount;
}

/// 综合搜索结果: 单曲 / 艺人 / 专辑 / 歌单 / 播客 / 用户 / MV.
///
/// 分类**横向**排(可横滑的 ChoiceChip 条), 一次只渲染一个分类:
/// 之前五个分区纵向堆叠, 想找"艺人"要先划过整页单曲(用户反馈必须往下翻)。
/// 纵向浏览时分类条随正文滚动收起、反向滚动唤回。全部分类都为空时只显示居中提示。
///
/// 卡片型分区(艺人/专辑/歌单/播客/用户/MV)统一走 [CoverGrid]:
/// 每行正好 `AppSettings.gridColumns` 个, 格子宽均分可用宽度, 末行左对齐、
/// 右侧不再留一条固定空隙(需求 8/14)。
class SearchResultsView extends StatefulWidget {
  const SearchResultsView({
    super.key,
    required this.bundle,
    required this.liked,
    required this.currentTrackId,
    required this.onPlaySong,
    required this.onOpenArtist,
    required this.onOpenAlbum,
    required this.onOpenPlaylist,
    required this.onOpenPodcast,
    this.onOpenMv,
    this.mvs = const <SearchMv>[],
    this.onMenu,
    this.selectedPlaylistId,
  });

  final rust.SearchBundleDto bundle;
  final Set<BigInt> liked;
  final BigInt? currentTrackId;

  /// 点单曲: 用可见单曲列表重置队列后播放
  final void Function(rust.SongDto) onPlaySong;
  final void Function(rust.SearchArtist) onOpenArtist;
  final void Function(rust.SearchAlbum) onOpenAlbum;
  final void Function(rust.SearchPlaylistItem) onOpenPlaylist;
  final void Function(rust.SearchPodcast) onOpenPodcast;

  /// MV 分区数据(FFI 合入后由 main.dart 从 `bundle.mvs` 转过来)
  final List<SearchMv> mvs;

  /// 点 MV 卡片; 不传时默认打开 MV 播放页([showMvPage])
  final void Function(SearchMv mv)? onOpenMv;

  /// 行尾 "..." 菜单
  final void Function(rust.SongDto)? onMenu;

  /// 右栏正在看的歌单 id(主从分栏的"选中态"; null = 没有右栏)。
  ///
  /// 选中态用**外框**而不是行底色: 行底色已经是"正在播放"的词汇
  /// ([NowPlayingHighlight] 的 primary 底 + 图标), 再叠一套同款底色会让用户分不清
  /// "在播"与"在看"; 外框(2dp primary 描边 + 圆角)在视觉上与播放态正交, 也不需要
  /// 给 SongRow 加第二个高亮参数。
  final BigInt? selectedPlaylistId;

  @override
  State<SearchResultsView> createState() => _SearchResultsViewState();
}

/// 七个分类。**顺序即 chip 顺序**, 按"日用查找频率从高到低"排(用户 2026-11-14 口径:
/// 歌曲 → 艺人 → 专辑 → MV → 播客 → 歌单 → 用户), 分类条只有一排, 频率低的靠右、需要时横滑。
enum _Section { songs, artists, albums, mvs, podcasts, playlists, users }

extension on _Section {
  String get label => switch (this) {
    _Section.songs => tr('单曲'),
    _Section.artists => tr('艺人'),
    _Section.albums => tr('专辑'),
    _Section.playlists => tr('歌单'),
    _Section.podcasts => tr('播客'),
    _Section.users => tr('用户'),
    _Section.mvs => 'MV',
  };
}

class _SearchResultsViewState extends State<SearchResultsView> {
  /// 当前分类(null = 用第一个非空分类)
  _Section? _selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bundle = widget.bundle;
    final visible = visibleSongs(bundle.songs, widget.liked);
    final hidden = hiddenUnplayableCount(bundle.songs, widget.liked);

    // 分类条保留全部分类: 以前空分类直接隐藏 chip, 用户会以为
    // 「艺人/专辑分类被删了」或「被横向滚动裁掉看不见」(2026-11 反馈)。
    // 空分类点进去给明确提示, 而不是让分类自己消失。
    final available = _Section.values;
    if (!available.any((s) => _hasData(s, visible))) {
      return Center(
        child: Text(
          tr('没有找到相关内容'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    // 旧选择永远有效; 默认落在第一个有数据的分类上(通常是单曲)
    final selected =
        _selected ?? available.firstWhere((s) => _hasData(s, visible));

    // 一次搜索的 bundle 在播放重建时不变(visible 和 mvs 却会重新生成)。
    // 只重建纵向滚动体, 避免两个 CoverGrid 互相沿用位置, 分类条仍保留横滑位置。
    final scrollKey = (bundle, selected);
    return AutoHideHeader(
      resetKey: scrollKey,
      header: _sectionBar(context, available, selected),
      child: KeyedSubtree(
        key: ValueKey(scrollKey),
        child: _buildSection(context, selected, visible, hidden),
      ),
    );
  }

  /// 分类条: 与输入联想共用 [CategoryBar](**单排横滑**, 不换行)。
  ///
  /// 2026-11-14 第四轮用户口径: 就一排, 装不下的往后放、由用户拖拽查看, 且顺序按日用
  /// 查找频率从高到低(歌曲/艺人/专辑/MV 先露出来, 播客/歌单/用户靠右)。换行版会
  /// 在最后一排右边留空缺, 已废弃; 对齐/宽度的几何坑统一在 [CategoryBar] 里解决。
  Widget _sectionBar(
    BuildContext context,
    List<_Section> available,
    _Section selected,
  ) {
    return CategoryBar(
      labels: [for (final s in available) s.label],
      selected: available.indexOf(selected),
      onSelected: (i) {
        final next = available[i];
        if (_selected != next) setState(() => _selected = next);
      },
    );
  }

  /// 该分类当前是否有数据(单曲看的是「可见单曲」, 与列表一致)
  bool _hasData(_Section section, List<rust.SongDto> visible) {
    final bundle = widget.bundle;
    return switch (section) {
      _Section.songs => visible.isNotEmpty,
      _Section.artists => bundle.artists.isNotEmpty,
      _Section.albums => bundle.albums.isNotEmpty,
      _Section.playlists => bundle.playlists.isNotEmpty,
      _Section.podcasts => bundle.podcasts.isNotEmpty,
      _Section.users => bundle.users.isNotEmpty,
      _Section.mvs => widget.mvs.isNotEmpty,
    };
  }

  /// 空分类的占位: 说清「分类在, 只是这次没结果」, 而不是静默隐藏。
  Widget _emptySectionHint(BuildContext context, _Section section) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              trArgs('「{0}」没有匹配结果', <Object?>[section.label]),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            Text(
              tr('这一类仍然可用: 换更长/更准的关键词再搜一次'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(
    BuildContext context,
    _Section section,
    List<rust.SongDto> visible,
    int hidden,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final bundle = widget.bundle;
    if (!_hasData(section, visible)) {
      return _emptySectionHint(context, section);
    }
    switch (section) {
      case _Section.songs:
        // 懒建: 以前用 ListView(children: [...全部单曲...]) 一次性实例化所有行。
        final headerCount = hidden > 0 ? 1 : 0;
        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          // 单曲行是定高 SongTile(56 × 系统字号); 有隐藏提示行时高度不同,
          // 不把整张表按同一行高拉齐(只在该行存在时退回逐行实测)。
          itemExtent: headerCount == 0 ? rowExtentFor(context) : null,
          itemCount: visible.length + headerCount,
          itemBuilder: (context, i) {
            if (headerCount == 1 && i == 0) {
              // 单曲行要"左右占满": 不额外加水平留白, 提示行自己补
              return Padding(
                padding: const EdgeInsets.fromLTRB(
                  kPagePadding,
                  4,
                  kPagePadding,
                  4,
                ),
                child: Text(
                  trArgs('已隐藏 {0} 首无版权曲目', <Object?>[hidden]),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              );
            }
            final s = visible[i - headerCount];
            return SongTile(
              song: s,
              active: widget.currentTrackId == s.id,
              liked: widget.liked.contains(s.id),
              onTap: () => widget.onPlaySong(s),
              onMenu: widget.onMenu == null ? null : () => widget.onMenu!(s),
            );
          },
        );
      case _Section.artists:
        return _grid<rust.SearchArtist>(
          bundle.artists,
          (a, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () => widget.onOpenArtist(a),
            cover: _roundCover(a.avatarUrl, w),
            name: a.name,
            subtitle: a.alias.isNotEmpty
                ? a.alias
                : trArgs('{0} 张专辑', <Object?>[a.albumCount]),
          ),
        );
      case _Section.albums:
        return _grid<rust.SearchAlbum>(
          bundle.albums,
          (al, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () => widget.onOpenAlbum(al),
            cover: CoverArt(url: al.coverUrl, size: w, radius: 8),
            name: al.name,
            subtitle: trArgs('{0} · {1} 首', <Object?>[
              al.artist,
              al.trackCount,
            ]),
          ),
        );
      case _Section.playlists:
        return _grid<rust.SearchPlaylistItem>(
          bundle.playlists,
          (p, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () => widget.onOpenPlaylist(p),
            cover: CoverArt(url: p.coverUrl, size: w, radius: 8),
            name: p.name,
            subtitle: trArgs('{0} · {1} 首', <Object?>[
              p.creatorName,
              p.trackCount,
            ]),
            // 主从分栏: 右栏正在看的这一条加外框
            selected: widget.selectedPlaylistId == p.id,
          ),
        );
      case _Section.podcasts:
        return _grid<rust.SearchPodcast>(
          bundle.podcasts,
          (p, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () => widget.onOpenPodcast(p),
            cover: CoverArt(url: p.coverUrl, size: w, radius: 8),
            name: p.name,
            subtitle: trArgs('{0} · {1} 集', <Object?>[
              p.djName,
              p.programCount,
            ]),
          ),
        );
      case _Section.users:
        // 用户(cloudsearch type=1002): 点卡片直接进个人主页, 走全局 UserNav
        // (与评论/动态同一个入口), 不再单独接一层回调。
        return _grid<rust.UserItem>(
          bundle.users,
          (u, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () => UserNav.open(context, u.id, nickname: u.name),
            cover: _roundCover(u.avatarUrl, w),
            name: u.name,
            subtitle: u.signature.isEmpty ? '@${u.id}' : u.signature,
          ),
        );
      case _Section.mvs:
        // MV(cloudsearch type=1004): 点卡片进 MV 播放页(与 MV 页同一入口)
        final open = widget.onOpenMv;
        return _grid<SearchMv>(
          widget.mvs,
          (mv, w) => _gridCard(
            context,
            tileWidth: w,
            onTap: () {
              if (open != null) {
                open(mv);
              } else {
                showMvPage(context, mvId: mv.id, name: mv.name);
              }
            },
            cover: _mvCover(mv.coverUrl, w),
            name: mv.name,
            subtitle: _mvSubtitle(mv),
          ),
        );
    }
  }

  /// 卡片型分区共用网格: 每行正好 [AppSettings.gridColumns] 个,
  /// 格子宽 = (可用宽度 - (n-1)×间距) / n, 末行左对齐、右侧无固定留白。
  Widget _grid<T>(
    List<T> items,
    Widget Function(T item, double tileWidth) builder,
  ) {
    return CoverGrid(
      itemCount: items.length,
      // 底部 = 呼吸量 + 还没被底部条吃掉的系统手势区(见 layout.dart 的
      // listBottomPadding)。
      padding: kGridInsets.copyWith(bottom: listBottomPadding(context)),
      itemBuilder: (context, i, tileWidth) => builder(items[i], tileWidth),
    );
  }

  /// 圆形封面(艺人/用户): 直径不超过 [kGridAvatarMax], 但占位宽高与格子一致,
  /// 这样同一行卡片里的文字基线仍然对齐, 格子高度也不会和 delegate 算的差开。
  Widget _roundCover(String? url, double tileWidth) {
    final size = tileWidth < kGridAvatarMax ? tileWidth : kGridAvatarMax;
    return SizedBox(
      width: tileWidth,
      height: tileWidth,
      child: Center(
        child: CircleCover(url: url, size: size),
      ),
    );
  }

  /// MV 封面: 方形封面 + 右下角播放角标
  Widget _mvCover(String? url, double tileWidth) {
    return SizedBox(
      width: tileWidth,
      height: tileWidth,
      child: Stack(
        children: [
          Positioned.fill(
            child: CoverArt(url: url, size: tileWidth, radius: 8),
          ),
          const Positioned(right: 4, bottom: 4, child: _MvPlayBadge()),
        ],
      ),
    );
  }

  static String _mvSubtitle(SearchMv mv) {
    final count = mv.playCount;
    final parts = <String>[
      if (mv.artistName.isNotEmpty) mv.artistName,
      if (count != null && count > BigInt.zero)
        trArgs('{0} 次播放', <Object?>[formatCountMagnitude(count.toInt())]),
    ];
    return parts.join(' · ');
  }

  /// 封面 + 名字 + 副标题的竖排卡片(艺人/专辑/歌单/播客/用户/MV 共用)
  Widget _gridCard(
    BuildContext context, {
    required double tileWidth,
    required VoidCallback onTap,
    required Widget cover,
    required String name,
    required String subtitle,
    bool selected = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final card = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        cover,
        const SizedBox(height: kCardGap),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall,
        ),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
    return SizedBox(
      width: tileWidth,
      child: Semantics(
        selected: selected,
        child: Stack(
          children: [
            InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(8),
              child: card,
            ),
            // 选中外框: 画在卡片**之上**(IgnorePointer), 不参与布局 ⇒ 选中/未选中
            // 的格子尺寸完全一致, 网格不会因为点了一条就重排。
            if (selected)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: kGridCardSelectedKey,
                    decoration: BoxDecoration(
                      border: Border.all(color: scheme.primary, width: 2),
                      borderRadius: BorderRadius.circular(12),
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

/// 主从分栏里"右栏正在看的那一条"的外框(测试用它断言选中态真的画出来了)。
const Key kGridCardSelectedKey = Key('grid-card-selected');

/// 圆形头像(艺人/用户)在网格里的直径上限: 再宽也不放大,
/// 否则 2 列时一张头像就占满半屏。
const double kGridAvatarMax = 96;

/// MV 封面右下角的播放角标(深色半透明圆 + 白色三角)
class _MvPlayBadge extends StatelessWidget {
  const _MvPlayBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: const BoxDecoration(
        color: Color(0x8A000000),
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.play_arrow, size: 16, color: Color(0xFFFFFFFF)),
    );
  }
}
