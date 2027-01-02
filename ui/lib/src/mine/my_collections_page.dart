import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../app_settings.dart';
import '../async_view.dart';
import '../cover_art.dart';
import '../error_views.dart';
import '../i18n/i18n.dart';
import '../layout.dart' show kPageRowPadding, listBottomPadding;
import '../net_retry.dart';
import '../recent_order.dart';
import '../rust/api_all.dart' as rust;
import '../state_views.dart';

// 预览和整页共用类别、ID 和排序规则；无交互或时间相同仍按原始顺序。
List<rust.Playlist> orderSavedPlaylists(List<rust.Playlist> items) =>
    sortByRecentInteraction(
      items,
      (p) => p.id,
      (id) => AppSettings.instance.lastInteractionMs('playlist', id),
    );

List<rust.PodcastRadio> orderSavedPodcasts(List<rust.PodcastRadio> items) =>
    sortByRecentInteraction(
      items,
      (r) => r.id,
      (id) => AppSettings.instance.lastInteractionMs('podcast', id),
    );

List<rust.AlbumItem> orderSavedAlbums(List<rust.AlbumItem> items) =>
    sortByRecentInteraction(
      items,
      (a) => a.id,
      (id) => AppSettings.instance.lastInteractionMs('album', id),
    );

/// 「我的」页里的收藏歌单 / 收藏播客 / 收藏专辑的"查看全部"二级页。
///
/// 用户反馈(2026-11): 我的页只给横向预览, 收藏多了看不到全部,
/// 需要各自有可展开的整页列表。三个页面结构一致, 共用一份实现。
Future<void> showMyPlaylistsPage(
  BuildContext context, {
  required Future<List<rust.Playlist>> Function() load,
  required void Function(rust.Playlist playlist) onOpen,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => _MyCollectionPage<rust.Playlist>(
        title: tr('收藏的歌单'),
        emptyText: tr('还没有收藏歌单'),
        load: load,
        order: orderSavedPlaylists,
        leading: (pl) => CoverArt(url: pl.coverUrl, size: 48, radius: 6),
        titleOf: (pl) => pl.special ? tr('我喜欢的音乐') : pl.name,
        subtitleOf: (pl) => trArgs('{0} 首', <Object?>[pl.trackCount]),
        onOpen: onOpen,
      ),
    ),
  );
}

Future<void> showMyPodcastsPage(
  BuildContext context, {
  required Future<List<rust.PodcastRadio>> Function() load,
  required void Function(rust.PodcastRadio radio) onOpen,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => _MyCollectionPage<rust.PodcastRadio>(
        title: tr('收藏的播客'),
        emptyText: tr('还没有收藏播客'),
        load: load,
        order: orderSavedPodcasts,
        leading: (r) => CoverArt(url: r.coverUrl, size: 48, radius: 6),
        titleOf: (r) => r.name,
        subtitleOf: (r) => [
          if (r.djName.isNotEmpty) r.djName,
          if (r.programCount > BigInt.zero)
            trArgs('{0} 集', <Object?>[r.programCount]),
        ].join(' · '),
        onOpen: onOpen,
      ),
    ),
  );
}

Future<void> showMyAlbumsPage(
  BuildContext context, {
  required Future<List<rust.AlbumItem>> Function() load,
  required void Function(rust.AlbumItem album) onOpen,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => _MyCollectionPage<rust.AlbumItem>(
        title: tr('收藏的专辑'),
        emptyText: tr('还没有收藏专辑(在专辑页点收藏)'),
        load: load,
        order: orderSavedAlbums,
        leading: (a) => CoverArt(url: a.coverUrl, size: 48, radius: 6),
        titleOf: (a) => a.name,
        subtitleOf: (a) => [
          if (a.artist.isNotEmpty) a.artist,
          if (a.trackCount > BigInt.zero)
            trArgs('{0} 首', <Object?>[a.trackCount]),
        ].join(' · '),
        onOpen: onOpen,
      ),
    ),
  );
}

class _MyCollectionPage<T> extends StatefulWidget {
  const _MyCollectionPage({
    required this.title,
    required this.emptyText,
    required this.load,
    required this.order,
    required this.leading,
    required this.titleOf,
    required this.subtitleOf,
    required this.onOpen,
  });

  final String title;
  final String emptyText;
  final Future<List<T>> Function() load;
  final List<T> Function(List<T>) order;
  final Widget Function(T item) leading;
  final String Function(T item) titleOf;
  final String Function(T item) subtitleOf;
  final void Function(T item) onOpen;

  @override
  State<_MyCollectionPage<T>> createState() => _MyCollectionPageState<T>();
}

class _MyCollectionPageState<T> extends State<_MyCollectionPage<T>> {
  late Future<List<T>> _items = retryNetwork(widget.load);

  Future<void> _refresh() async {
    setState(() {
      _items = retryNetwork(widget.load);
    });
    // 刷新提示等到请求结束；错误和重试由 AsyncView 展示。
    await _items.catchError((_) => <T>[]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: AsyncView<List<T>>(
        future: _items,
        onRetry: _refresh,
        emptyText: widget.emptyText,
        loadingBuilder: (_) => const LoadingView(),
        emptyBuilder: (_) => EmptyView(title: widget.emptyText),
        errorBuilder: (_, error, retry) =>
            FullError(message: friendlyError(error), onRetry: retry),
        // 从详情返回时只重排已有数据，不重取、不重置滚动位置。
        builder: (context, items, _) => AppSettingsScopedBuilder(
          domains: const {AppSettingsDomain.interactions},
          builder: (context) {
            final ordered = widget.order(items);
            return RefreshIndicator(
              onRefresh: _refresh,
              child: ListView.builder(
                padding: EdgeInsets.only(bottom: listBottomPadding(context)),
                itemCount: ordered.length,
                itemBuilder: (_, i) => _row(ordered[i]),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _row(T item) => ListTile(
    contentPadding: kPageRowPadding,
    leading: widget.leading(item),
    title: AdaptiveText(widget.titleOf(item)),
    subtitle: Text(
      widget.subtitleOf(item),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => widget.onOpen(item),
  );
}
