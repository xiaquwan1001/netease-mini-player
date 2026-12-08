import 'package:material_ui/material_ui.dart';

import 'adaptive_text.dart';
import 'app_settings.dart';
import 'cover_art.dart';
import 'layout.dart';
import 'format.dart' show formatDurationShort, formatFanCount;
import 'net_retry.dart';
import 'paged_list_view.dart';
import 'playback_bridge.dart';
import 'rust/api_all.dart' as rust;
import 'i18n/i18n.dart';

typedef AreaSongLoader = Future<List<rust.SongDto>> Function(String area);
typedef AreaAlbumLoader = Future<List<rust.AlbumItem>> Function(String area);
typedef HotArtistLoader = Future<List<rust.HotArtist>> Function();
typedef NewestAlbumLoader = Future<List<rust.AlbumItem>> Function();

/// 地区选项: key 传给 Rust(area 简写), label 给 UI
List<({String key, String label})> releaseAreas = [
  (key: 'all', label: tr('全部')),
  (key: 'zh', label: tr('华语')),
  (key: 'ea', label: tr('欧美')),
  (key: 'jp', label: tr('日本')),
  (key: 'kr', label: tr('韩国')),
];

/// 新歌 / 新碟 / 热门艺人 三个页签的"更多"页.
/// 新歌=top_song(按地区 areaId), 新碟=top_album(weekData+monthData 合并), 艺人=top_artists.
Future<void> showNewReleasePage(
  BuildContext context, {
  required void Function(rust.AlbumItem album) onOpenAlbum,
  required void Function(rust.HotArtist artist) onOpenArtist,
  AreaSongLoader? loadSongs,
  AreaAlbumLoader? loadAlbums,
  HotArtistLoader? loadArtists,
  NewestAlbumLoader? loadNewestAlbums,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => NewReleasePage(
        onOpenAlbum: onOpenAlbum,
        onOpenArtist: onOpenArtist,
        loadSongs: loadSongs,
        loadAlbums: loadAlbums,
        loadArtists: loadArtists,
        loadNewestAlbums: loadNewestAlbums,
      ),
    ),
  );
}

class NewReleasePage extends StatelessWidget {
  const NewReleasePage({
    super.key,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    this.loadSongs,
    this.loadAlbums,
    this.loadArtists,
    this.loadNewestAlbums,
  });

  final void Function(rust.AlbumItem album) onOpenAlbum;
  final void Function(rust.HotArtist artist) onOpenArtist;
  final AreaSongLoader? loadSongs;
  final AreaAlbumLoader? loadAlbums;
  final HotArtistLoader? loadArtists;

  /// "精选新碟"页签(album_newest, 固定 12 张, 无地区/分页); 可注入(测试用)
  final NewestAlbumLoader? loadNewestAlbums;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('新歌 · 新碟 · 艺人')),
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: tr('新歌')),
              Tab(text: tr('新碟')),
              Tab(text: tr('艺人')),
              Tab(text: tr('精选新碟')),
            ],
          ),
        ),
        // P1-7.15: 底部让出手势导航条
        body: SafeArea(
          top: false,
          child: TabBarView(
            children: [
              _NewSongsTab(
                load:
                    loadSongs ??
                    (area) => rust.newSongsByArea(area: area, limit: 50),
              ),
              _NewAlbumsTab(
                load:
                    loadAlbums ??
                    (area) => rust.newAlbumsByArea(area: area, limit: 30),
                onOpen: onOpenAlbum,
              ),
              _HotArtistsTab(
                load:
                    loadArtists ?? () => rust.hotArtists(limit: 50, offset: 0),
                onOpen: onOpenArtist,
              ),
              _NewestAlbumsTab(
                load: loadNewestAlbums ?? () => rust.newestAlbums(limit: 12),
                onOpen: onOpenAlbum,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 地区筛选条
class _AreaChips extends StatelessWidget {
  const _AreaChips({required this.value, required this.onChange});

  final String value;
  final ValueChanged<String> onChange;

  @override
  Widget build(BuildContext context) {
    // 条高 = chip 标签实测高 + 上下各 4(条内 ListView 的 vertical padding),
    // 写死 44 时 1.625 字号下 chip 被压扁、条内文字贴边(见 chipStripHeightFor)。
    return SizedBox(
      height: chipStripHeightFor(context, verticalPadding: 4),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        children: [
          for (final a in releaseAreas)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(a.label),
                selected: value == a.key,
                onSelected: (_) => onChange(a.key),
              ),
            ),
        ],
      ),
    );
  }
}

class _NewSongsTab extends StatefulWidget {
  const _NewSongsTab({required this.load});

  final AreaSongLoader load;

  @override
  State<_NewSongsTab> createState() => _NewSongsTabState();
}

class _NewSongsTabState extends State<_NewSongsTab> {
  String _area = 'all';

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _AreaChips(
          value: _area,
          onChange: (area) {
            if (area == _area) return;
            setState(() => _area = area);
          },
        ),
        Expanded(
          // PagedListView 非分页模式: loader 恒 hasMore:false, 三态壳交给组件
          child: PagedListView<rust.SongDto>(
            key: ValueKey(_area),
            refreshable: false,
            emptyText: tr('这个地区暂时没有新歌'),
            loader: (cursor) async => PagedPage(
              await retryNetwork(() => widget.load(_area)),
              hasMore: false,
            ),
            itemBuilder: (context, s, i, songs) => LayoutBuilder(
              builder: (context, box) => ListTile(
                dense: true,
                // 整页铺满列表(PagedListView padding 0) + 行首封面:
                // 左 12 与地区 chips 的 12 共线(列表行审计 C 级)
                contentPadding: kPageRowPadding,
                leading: CoverArt(url: s.coverUrl, size: 44, radius: 4),
                title: AdaptiveText(s.name),
                subtitle: Text(
                  s.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                // 行尾(时长/发行日期)位数与字号都可变, 封顶 45%
                // (列表行审计 B10)。
                trailing: capRowTrailing(
                  box.maxWidth,
                  Text(
                    formatDurationShort(s.durationMs),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
                onTap: s.playable
                    ? () => PlaybackBridge.instance.playSongs(songs, i)
                    : null,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _NewAlbumsTab extends StatefulWidget {
  const _NewAlbumsTab({required this.load, required this.onOpen});

  final AreaAlbumLoader load;
  final void Function(rust.AlbumItem album) onOpen;

  @override
  State<_NewAlbumsTab> createState() => _NewAlbumsTabState();
}

class _NewAlbumsTabState extends State<_NewAlbumsTab> {
  String _area = 'all';

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _AreaChips(
          value: _area,
          onChange: (area) {
            if (area == _area) return;
            setState(() => _area = area);
          },
        ),
        Expanded(
          child: PagedListView<rust.AlbumItem>(
            key: ValueKey(_area),
            refreshable: false,
            emptyText: tr('这个地区暂时没有新碟'),
            loader: (cursor) async => PagedPage(
              await retryNetwork(() => widget.load(_area)),
              hasMore: false,
            ),
            itemBuilder: (context, a, i, albums) => ListTile(
              // 整页铺满列表 + 行首封面: 左 12 与地区 chips 共线(列表行审计 C 级)
              contentPadding: kPageRowPadding,
              leading: CoverArt(url: a.coverUrl, size: 52, radius: 6),
              title: AdaptiveText(a.name),
              subtitle: Text(
                [
                  if (a.artist.isNotEmpty) a.artist,
                  if (a.trackCount > BigInt.zero)
                    trArgs('{0} 首', <Object?>[a.trackCount]),
                ].join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onOpen(a),
            ),
          ),
        ),
      ],
    );
  }
}

class _HotArtistsTab extends StatelessWidget {
  const _HotArtistsTab({required this.load, required this.onOpen});

  final HotArtistLoader load;
  final void Function(rust.HotArtist artist) onOpen;

  @override
  Widget build(BuildContext context) {
    return PagedListView<rust.HotArtist>(
      refreshable: false,
      emptyText: tr('暂时没有艺人榜'),
      loader: (cursor) async =>
          PagedPage(await retryNetwork(load), hasMore: false),
      itemBuilder: (context, a, i, artists) => ListTile(
        // 整页铺满列表 + 行首头像: 左 12(列表行审计 C 级)
        contentPadding: kPageRowPadding,
        leading: CircleCover(
          url: a.avatarUrl,
          size: 44,
          icon: Icons.person_outline,
        ),
        title: AdaptiveText(a.name),
        // 粉丝数口径与艺人页/他人主页同一套(format.dart 的 formatFanCount: 万/亿一位小数);
        // 0 粉丝时不渲染副标题(空串会留一条空白行)。
        subtitle: a.fans > BigInt.zero
            ? Text(trArgs('粉丝 {0}', <Object?>[formatFanCount(a.fans)]))
            : null,
        onTap: () => onOpen(a),
      ),
    );
  }
}

/// "精选新碟"页签: album_newest 固定 12 张编辑精选新碟, 封面网格(无地区筛选).
class _NewestAlbumsTab extends StatefulWidget {
  const _NewestAlbumsTab({required this.load, required this.onOpen});

  final NewestAlbumLoader load;
  final void Function(rust.AlbumItem album) onOpen;

  @override
  State<_NewestAlbumsTab> createState() => _NewestAlbumsTabState();
}

class _NewestAlbumsTabState extends State<_NewestAlbumsTab> {
  @override
  Widget build(BuildContext context) {
    return PagedListView<rust.AlbumItem>(
      refreshable: false,
      emptyText: tr('暂时没有精选新碟'),
      padding: const EdgeInsets.all(12),
      gridDelegateBuilder: (context, availableWidth) => coverGridDelegate(
        availableWidth,
        columns: AppSettings.instance.gridColumns,
        crossAxisSpacing: 12,
        textScaler: MediaQuery.textScalerOf(context),
      ),
      loader: (cursor) async =>
          PagedPage(await retryNetwork(widget.load), hasMore: false),
      itemBuilder: (context, a, i, albums) => InkWell(
        onTap: () => widget.onOpen(a),
        borderRadius: BorderRadius.circular(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 封面随格子宽度伸缩(AspectRatio + LayoutBuilder 取实际宽):
            // 写死 size: 100 与真实格子宽脱钩(窄视口 300dp 屏 3 列 ⇒ 格子 ≈ 84dp),
            // 取图分辨率按 100dp 请求却只显示 84dp; 尺寸也靠上层约束夹,
            // 一改列数/字号就得跟着调。按 box.maxWidth 取宽后两者自动一致。
            AspectRatio(
              aspectRatio: 1,
              child: LayoutBuilder(
                builder: (context, box) =>
                    CoverArt(url: a.coverUrl, size: box.maxWidth, radius: 8),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              a.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            Text(
              a.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
