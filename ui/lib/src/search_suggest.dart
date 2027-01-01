import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'category_bar.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'cover_art.dart';
import 'layout.dart';
import 'nav_autohide.dart';
import 'rust/api_all.dart' as rust;
import 'i18n/i18n.dart';

IconData suggestIcon(String kind) {
  switch (kind) {
    case 'song':
      return Icons.music_note;
    case 'artist':
      return Icons.person_outline;
    case 'album':
      return Icons.album_outlined;
    case 'playlist':
      return Icons.queue_music;
    case 'mv':
      return Icons.play_circle_outline;
    default:
      return Icons.search;
  }
}

String suggestKindLabel(String kind) {
  switch (kind) {
    case 'song':
      return tr('单曲');
    case 'artist':
      return tr('艺人');
    case 'album':
      return tr('专辑');
    case 'playlist':
      return tr('歌单');
    case 'mv':
      return 'MV';
    default:
      return '';
  }
}

/// 联想里点单曲的结果(调用方按它决定提示哪一种失败)。
///
/// 与 [playSuggestSong] 的返回值配套: 协调器对「无版权」是**静默** `return false`
/// (`playback_coordinator.dart` 的 `_resolveAndPlay`), 提示责任在调用方,
/// 所以这里把四种结局分开报出来, 而不是压成一个 bool。
enum SuggestPlayResult { played, notFound, unplayable, failed }

/// 点联想里的单曲: 取详情 → 入队(单曲队列) → 起播。
///
/// 三个依赖由调用方注入(队列/协调器在页面 State 里, 这里不持全局), 单测可喂假实现;
/// [load] 不传就是生产默认 `rust.songDetail(songId: id)`。
/// **已知代价**: 每点一次 = 1 次 `/api/v3/song/detail` + 取直链, 该端点风控敏感且不缓存;
/// 只在**点击**时请求(不预取), 见 PLAN §10。
Future<({SuggestPlayResult result, rust.SongDto? song})> playSuggestSong(
  rust.SuggestItem item, {
  Future<rust.SongDto?> Function(BigInt id)? load,
  required void Function(rust.SongDto song) enqueue,
  required Future<void> Function(rust.SongDto song) play,
}) async {
  if (item.kind != 'song') {
    return (result: SuggestPlayResult.failed, song: null);
  }
  final loader = load ?? (BigInt id) => rust.songDetail(songId: id);
  rust.SongDto? song;
  try {
    song = await loader(item.id);
  } catch (_) {
    return (result: SuggestPlayResult.failed, song: null);
  }
  if (song == null) return (result: SuggestPlayResult.notFound, song: null);
  if (!song.playable) return (result: SuggestPlayResult.unplayable, song: song);
  try {
    enqueue(song);
    await play(song);
  } catch (_) {
    return (result: SuggestPlayResult.failed, song: song);
  }
  return (result: SuggestPlayResult.played, song: song);
}

/// 输入联想面板: 点条目 → 用它做一次搜索(与原版一致: 先给建议, 再出结果).
///
/// **例外(2026-12-10 用户口径)**: 单曲条目在传了 [onPlaySong] 时直接起播那一首
/// (见 [playSuggestSong]), 不再要求再点一次结果页; 其余 kind 仍是"用标题再搜一次"。
///
/// 2026-11-14 用户反馈(需求 3): 联想以前是"分类标题 + 条目"从上到下堆着排,
/// 想看后面的分类必须一直下滑, 而且和搜索结果页的分类 tab 完全两套交互。
/// 现在和搜索结果一样: 顶部一条可横滑的 [CategoryBar](单曲/艺人/专辑/MV/歌单, 带条数)。
/// 一次只渲染一个分类, 分类条随面板纵向滚动收起或唤回。
///
/// 默认打开的分类 = 后端个性化排序后的第一条所属分类(见 Rust 侧
/// `rank_suggest`: 与我关注艺人相关的类会被提前), 所以"搜 Chinese 却先看到
/// 冷门同名艺人"不会再把关注对象挤到后面。
///
/// 2026-12-10: **单曲**候选改成点了立刻起播(见 [onPlaySong]/[playSuggestSong]),
/// 其它 kind 仍是"再搜一次"。
class SuggestionPanel extends StatefulWidget {
  const SuggestionPanel({
    super.key,
    required this.items,
    required this.onSelected,
    this.keyword = '',
    this.onSearchAll,
    this.onPlaySong,
    this.onSongMenu,
  });

  final List<rust.SuggestItem> items;
  final void Function(rust.SuggestItem) onSelected;

  /// 点**单曲**候选: 直接起播这一首(不等第二次点击)。
  ///
  /// 不传 ⇒ 单曲也回落 [onSelected](旧调用点行为不变)。同一面板两种语义,
  /// 单曲行用 [Icons.play_arrow] 暗示"点了就播"。
  final Future<void> Function(rust.SuggestItem)? onPlaySong;

  /// 长按/右键**单曲**候选: 打开这首歌的统一动作菜单(调用方负责取详情/弹面板)。
  /// 不传 ⇒ 单曲候选只响应点击, 没有长按菜单。
  final Future<void> Function(rust.SuggestItem)? onSongMenu;

  /// 当前输入词(底部「搜索全部结果」按钮用)
  final String keyword;

  /// 底部「看全部结果」回调; 不传就不渲染该入口
  final VoidCallback? onSearchAll;

  @override
  State<SuggestionPanel> createState() => _SuggestionPanelState();
}

class _SuggestionPanelState extends State<SuggestionPanel> {
  /// 当前分类(null = 跟随第一条所在的分类)
  String? _kind;

  /// 固定优先顺序(= 日用查找频率, 与搜索结果页 `_Section` 对齐):
  /// 歌曲 → 艺人 → 专辑 → MV → 歌单; 未知分类按返回顺序补在最后。
  /// 分类条只有一排, 低频分类靠右、由用户横滑查看。
  static const List<String> _kindOrder = [
    'song',
    'artist',
    'album',
    'mv',
    'playlist',
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final groups = <String, List<rust.SuggestItem>>{};
    for (final item in widget.items) {
      groups.putIfAbsent(item.kind, () => <rust.SuggestItem>[]).add(item);
    }
    final kinds = <String>[
      for (final kind in _kindOrder)
        if (groups.containsKey(kind)) kind,
      for (final kind in groups.keys)
        if (!_kindOrder.contains(kind)) kind,
    ];
    // 旧选择仍然有效就保留(用户还在打字时不要每次跳回第一类)
    final selectedKind = (_kind != null && groups.containsKey(_kind))
        ? _kind!
        : kinds.first;
    final items = groups[selectedKind]!;
    // 输入先变, 联想异步返回; 两次都要展开分类、回到列表顶部。
    // 用原始列表, 不用每次 build 都会重分组生成的 items。
    final scrollKey = (widget.keyword, widget.items, selectedKind);
    // 底部让出系统手势/导航条安全区, 最后一条不会被系统条压住。
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.fromLTRB(
        kPagePadding,
        0,
        kPagePadding,
        kPagePadding + safeBottom,
      ),
      clipBehavior: Clip.antiAlias,
      child: AutoHideHeader(
        resetKey: scrollKey,
        header: CategoryBar(
          labels: [for (final kind in kinds) _labelOf(kind)],
          counts: [for (final kind in kinds) groups[kind]!.length],
          selected: kinds.indexOf(selectedKind),
          onSelected: (i) => setState(() => _kind = kinds[i]),
        ),
        child: ListView(
          key: ValueKey(scrollKey),
          padding: const EdgeInsets.only(bottom: kSectionTitleGap),
          children: [
            for (final item in items)
              Builder(
                builder: (context) {
                  final songMenu = item.kind == 'song'
                      ? widget.onSongMenu
                      : null;
                  final VoidCallback? menuAction = songMenu == null
                      ? null
                      : () => songMenu(item);
                  return GestureDetector(
                    onSecondaryTap: menuAction,
                    child: ListTile(
                      dense: true,
                      leading: item.coverUrl == null
                          ? Icon(_iconOf(item.kind), size: 22)
                          : CoverArt(url: item.coverUrl, size: 36, radius: 4),
                      title: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: item.subtitle.isEmpty
                          ? null
                          : Text(
                              item.subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      trailing: item.kind == 'song' && widget.onPlaySong != null
                          ? const Icon(Icons.play_arrow, size: 22)
                          : null,
                      onTap: () {
                        // 单曲 = 立刻起播; 其它 kind 保持"再做一次搜索"
                        if (item.kind == 'song' && widget.onPlaySong != null) {
                          widget.onPlaySong!(item);
                          return;
                        }
                        widget.onSelected(item);
                      },
                      onLongPress: menuAction == null
                          ? null
                          : () {
                              if (isAndroidPlatform) {
                                HapticFeedback.selectionClick();
                              }
                              menuAction();
                            },
                    ),
                  );
                },
              ),
            if (widget.onSearchAll != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: widget.onSearchAll,
                    icon: const Icon(Icons.search, size: 18),
                    label: Text(
                      widget.keyword.isEmpty
                          ? tr('查看全部搜索结果')
                          : trArgs('在搜索结果里看全部「{0}」', <Object?>[widget.keyword]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.primary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 联想条目自带的 kind 与结果页的分类名对齐(kind 可能为空/未知)。
  static String _labelOf(String kind) {
    final label = suggestKindLabel(kind);
    return label.isEmpty ? tr('其他') : label;
  }

  static IconData _iconOf(String kind) =>
      kind.isEmpty ? Icons.search : suggestIcon(kind);
}

/// 搜索历史(没输入内容时展示): 点一下直接搜, 右侧可清空.
class SearchHistoryBar extends StatelessWidget {
  const SearchHistoryBar({
    super.key,
    required this.history,
    required this.onSelected,
    required this.onClear,
  });

  final List<String> history;
  final void Function(String keyword) onSelected;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    if (history.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadding, 0, kPagePadding, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(tr('搜索历史'), style: Theme.of(context).textTheme.labelMedium),
              const Spacer(),
              TextButton(
                onPressed: onClear,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(tr('清空')),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final keyword in history)
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    keyword,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  onPressed: () => onSelected(keyword),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
