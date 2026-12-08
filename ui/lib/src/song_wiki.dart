import 'package:material_ui/material_ui.dart';

import 'app_sheet.dart';
import 'cover_art.dart';
import 'error_views.dart' show InlineError;
import 'layout.dart' show AppMetrics;
import 'net_retry.dart';
import 'rust/api_all.dart' as rust;
import 'sheet_header.dart';
import 'state_views.dart';
import 'i18n/i18n.dart';

typedef WikiLoader = Future<List<rust.WikiFact>> Function(BigInt songId);

/// 歌曲百科: 曲风/语种/BPM/获奖成就等标签(网易云"音乐百科"那块).
///
/// 接口 song_wiki_summary 返回的是装修块 + 富文本, Rust 侧已压成 label/value 对,
/// 这里只做两列渲染. 没有百科的歌返回空列表, 给一句提示就够.
Future<void> showSongWiki(
  BuildContext context, {
  required rust.SongDto song,
  WikiLoader? load,
}) {
  final loader = load ?? (id) => rust.songWiki(songId: id);
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    // 这个面板一直没拖拽条(自带 SheetHeader 的关闭键); 入口默认是 true, 显式写回来
    showDragHandle: false,
    // 百科面板本来就是**内容驱动**的: 内部是 `Column(mainAxisSize: min)`,
    // 这里给的只是“最多多高”。所以把旧的定比 maxHeight(0.75 屏高)换成
    // AppMetrics 的同一道比例上限 + 可用高夹取(矮窗口 / 3 键导航 / 键盘下会比
    // 以前矮一点, 但内容少的时候的高度由内容自己决定, 不留黑带)。
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: AppMetrics.of(sheetContext)
              .sheetHeightFor(contentHeight: double.infinity, ratio: 0.75),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: tr('歌曲百科'),
              onClose: () => Navigator.pop(sheetContext),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  CoverArt(url: song.coverUrl, size: 40, radius: 4),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Text(
                          song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Flexible(child: _WikiBody(load: () => loader(song.id))),
          ],
        ),
      ),
    ),
  );
}

typedef WikiFactsLoader = Future<List<rust.WikiFact>> Function();

class _WikiBody extends StatefulWidget {
  const _WikiBody({required this.load});

  final WikiFactsLoader load;

  @override
  State<_WikiBody> createState() => _WikiBodyState();
}

class _WikiBodyState extends State<_WikiBody> {
  List<rust.WikiFact>? _facts;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final facts = await retryNetwork(widget.load);
      if (!mounted) return;
      setState(() => _facts = facts);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = friendlyError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_error != null) {
      // 错误行统一走 InlineError(与歌单曲目列表同一份实现)
      return Padding(
        padding: const EdgeInsets.all(16),
        child: InlineError(message: _error!, onRetry: _load),
      );
    }
    final facts = _facts;
    if (facts == null) {
      return const LoadingView(
        size: 22,
        padding: EdgeInsets.symmetric(vertical: 24),
      );
    }
    if (facts.isEmpty) {
      return EmptyView(title: tr('这首歌还没有百科信息'));
    }
    // 非分页: 百科条目随详情一次全量返回
    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      itemCount: facts.length,
      separatorBuilder: (_, _) => const Divider(height: 16),
      itemBuilder: (context, i) {
        final f = facts[i];
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 72,
              child: Text(
                f.label,
                // 键值行(列表行审计 B4): 标签列宽固定 72, 不限行时一个长标签
                // 就能把整行撑成好几行高。
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.outline,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                f.value,
                // 值可能是枚举串(曲风/语种), 留到 2 行仍能看到前几项;
                // 不限行会被超长值无限撑高, 面板 75% 高度上限下会挤掉其它条目。
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        );
      },
    );
  }
}
