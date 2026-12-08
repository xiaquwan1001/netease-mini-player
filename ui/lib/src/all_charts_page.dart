import 'package:material_ui/material_ui.dart';

import 'adaptive_text.dart';
import 'cover_art.dart';
import 'layout.dart' show kPageRowPadding;
import 'net_retry.dart';
import 'paged_list_view.dart';
import 'rust/api_all.dart' as rust;
import 'i18n/i18n.dart';

typedef ToplistCatalogLoader =
    Future<List<rust.ToplistCatalogGroup>> Function();

/// toplist_catalog 的 categoryCode → 中文小标题.
/// 实测 7 组(顺序按服务端返回): TOPPING(置顶推广) / OFFICIAL(官方榜) /
/// FEATURE(特色榜) / MUSIC_STYLE(曲风榜) / GLOBAL(全球榜) / LANGUAGE(语种榜) /
/// MORE(更多). 未知 code 原样展示, 不吞组.
String toplistGroupTitle(String code) => switch (code) {
  'TOPPING' => tr('置顶'),
  'OFFICIAL' => tr('官方榜'),
  'FEATURE' => tr('特色榜'),
  'MUSIC_STYLE' => tr('曲风榜'),
  'GLOBAL' => tr('全球榜'),
  'LANGUAGE' => tr('语种榜'),
  'MORE' => tr('更多'),
  _ => code,
};

/// 打开"全部榜单"页(榜单即歌单, 点可播条目走上层歌单详情回调).
Future<void> showAllChartsPage(
  BuildContext context, {
  required void Function(rust.Playlist playlist) onOpenPlaylist,
  ToplistCatalogLoader? loadCatalog,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AllChartsPage(
        onOpenPlaylist: onOpenPlaylist,
        loadCatalog: loadCatalog,
      ),
    ),
  );
}

class AllChartsPage extends StatefulWidget {
  const AllChartsPage({
    super.key,
    required this.onOpenPlaylist,
    this.loadCatalog,
  });

  final void Function(rust.Playlist playlist) onOpenPlaylist;

  /// 可注入(测试用); 默认走 FFI toplist_catalog.
  final ToplistCatalogLoader? loadCatalog;

  @override
  State<AllChartsPage> createState() => _AllChartsPageState();
}

class _AllChartsPageState extends State<AllChartsPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('全部榜单'))),
      // PagedListView 非分页模式: loader 恒 hasMore:false, 三态壳交给组件
      body: PagedListView<rust.ToplistCatalogGroup>(
        refreshable: false,
        emptyText: tr('暂时没有榜单'),
        loader: (cursor) async => PagedPage(
          await retryNetwork(widget.loadCatalog ?? rust.toplistCatalog),
          hasMore: false,
        ),
        itemBuilder: (context, g, i, groups) =>
            _GroupSection(group: g, onOpenPlaylist: widget.onOpenPlaylist),
      ),
    );
  }
}

class _GroupSection extends StatelessWidget {
  const _GroupSection({required this.group, required this.onOpenPlaylist});

  final rust.ToplistCatalogGroup group;
  final void Function(rust.Playlist playlist) onOpenPlaylist;

  @override
  Widget build(BuildContext context) {
    if (group.items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 4),
          child: Text(
            toplistGroupTitle(group.code),
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        for (final item in group.items)
          ListTile(
            dense: true,
            // 整页铺满列表(PagedListView padding 0): 左 12 与上面小标题的 12 共线
            // (列表行审计 C 级, 此前是 Material 默认 16/16)
            contentPadding: kPageRowPadding,
            leading: CoverArt(url: item.coverUrl, size: 48, radius: 6),
            title: AdaptiveText(
              item.name,
              style: item.canPlay
                  ? null
                  : TextStyle(color: Theme.of(context).disabledColor),
            ),
            subtitle: Text(
              item.updateFrequency,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            // canPlay=false 的条目灰显不可点(榜单即歌单, 传 id 走歌单详情)
            onTap: item.canPlay
                ? () => onOpenPlaylist(
                    rust.Playlist(
                      id: item.id,
                      name: item.name,
                      coverUrl: item.coverUrl,
                      trackCount: BigInt.zero,
                      special: false,
                      subscribed: false,
                    ),
                  )
                : null,
            enabled: item.canPlay,
          ),
      ],
    );
  }
}
