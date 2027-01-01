import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../copy_title.dart' show copyText;
import '../song_actions.dart' show AppActions;
import '../net_retry.dart';
import '../playback_bridge.dart' show LoadMoreSongs;
import '../rust/api_all.dart' as rust;
import '../sheet_header.dart';
import '../toast.dart' show showToast, showUndoToast;
import '../i18n/i18n.dart';

/// 每次起播单独记录已经入队的列表位置。滚动或定位可能已经拉回后续几页，
/// 先消费这些行，追上页面后才共用它的翻页请求。换序、整表重置或卸载后
/// [loaded] 返回 null，旧队列不能借用新列表的游标，等待中的结果也要丢弃。
LoadMoreSongs detailQueueContinuation<T>({
  required List<T>? Function() loaded,
  required int pageSize,
  required Future<List<T>> Function() loadMore,
  required List<rust.SongDto> Function(List<T>) songsOf,
}) {
  var cursor = loaded()?.length ?? 0;
  return () async {
    var rows = loaded();
    if (rows == null) return const [];
    if (rows.length == cursor) {
      await loadMore();
      rows = loaded();
    }
    if (rows == null || rows.length <= cursor) return const [];
    // 按实际追加的行数推进；服务端 offset 仍由页面按请求 limit 管理。
    final end = (cursor + pageSize).clamp(cursor, rows.length);
    final songs = songsOf(rows.sublist(cursor, end));
    cursor = end;
    return songs;
  };
}

/// 歌单展示在途目标，播客和专辑只展示已确认的收藏结果。
/// 页面销毁、切号或后续写入成功后，根 Messenger 上的旧撤销不能再发请求。
mixin DetailSubscription<T extends StatefulWidget> on State<T> {
  bool? _pending;
  bool? _confirmed;
  String? _error;
  bool Function()? _writeSession;
  int _revision = 0;

  bool get _current => _writeSession?.call() != false;
  bool get subscriptionBusy => _current && _pending != null;
  bool? get confirmedSubscription => _current ? _confirmed : null;
  bool? get optimisticSubscription => _current ? _pending ?? _confirmed : null;
  String? get subscriptionError => _current ? _error : null;

  /// 歌单和播客传入成对的提示文案，取消后可撤销。专辑沿用行内错误。
  Future<void> setSubscription({
    required bool target,
    required Future<bool> Function(bool) write,
    String? addedMessage,
    String? removedMessage,
  }) async {
    assert((addedMessage == null) == (removedMessage == null));
    if (subscriptionBusy) return;
    final current = AppActions.maybeOf(context)?.isCurrentSession;
    final route = ModalRoute.of(context);
    bool active() => route?.isActive != false && current?.call() != false;
    if (!active()) return;
    setState(() {
      if (!_current) _confirmed = null;
      _writeSession = current;
      _pending = target;
      _error = null;
    });
    try {
      requireApplied(await write(target));
      if (!mounted || !active()) return;
      _confirmed = target;
      final revision = ++_revision;
      if (addedMessage == null || removedMessage == null) return;
      if (target) {
        showToast(context, addedMessage);
      } else {
        showUndoToast(
          context,
          message: removedMessage,
          onUndo: () {
            if (!mounted ||
                !active() ||
                route?.isCurrent == false ||
                revision != _revision) {
              return;
            }
            setSubscription(
              target: true,
              write: write,
              addedMessage: addedMessage,
              removedMessage: removedMessage,
            );
          },
        );
      }
    } catch (e) {
      if (!mounted || !active()) return;
      final message = friendlyWriteError(e);
      if (addedMessage == null) {
        _error = message;
      } else {
        showToast(context, message);
      }
    } finally {
      // 新账号可能已经发起下一笔，旧请求不能解锁它的按钮。
      if (mounted && identical(_writeSession, current)) {
        setState(() => _pending = null);
      }
    }
  }
}

enum _ShareAction { publish, copy }

/// 单曲、专辑、歌单和播客共用。面板只返回选择，关闭后最多执行一次写入。
Future<void> showResourceShareSheet(
  BuildContext context, {
  required String kind,
  required BigInt resourceId,
  required String message,
  required String link,
  bool Function()? isCurrentSession,
}) async {
  final current =
      isCurrentSession ?? AppActions.maybeOf(context)?.isCurrentSession;
  final action = await showAppSheet<_ShareAction>(
    context,
    isScrollControlled: false,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(title: tr('分享')),
          ListTile(
            leading: const Icon(Icons.share_outlined),
            title: Text(tr('分享到动态')),
            onTap: () => Navigator.pop(sheetContext, _ShareAction.publish),
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: Text(tr('复制链接')),
            onTap: () => Navigator.pop(sheetContext, _ShareAction.copy),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || action == null) return;
  if (action == _ShareAction.copy) {
    await copyText(context, link, success: tr('链接已复制'));
    return;
  }
  if (current?.call() == false) return;
  try {
    final ok = await rust.shareResource(
      kind: kind,
      resourceId: resourceId,
      msg: message,
    );
    if (!context.mounted || current?.call() == false) return;
    showToast(context, ok ? tr('已分享到动态') : tr('分享未生效, 请稍后重试'), isError: !ok);
  } catch (e) {
    if (!context.mounted || current?.call() == false) return;
    showToast(context, friendlyWriteError(e), isError: true);
  }
}

/// 曲目/节目加载骨架(灰块占位, 不引入动画依赖)
class DetailSkeletonList extends StatelessWidget {
  const DetailSkeletonList({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget box(double width, double height) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }

    return Column(
      children: [
        for (var i = 0; i < 8; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                box(20, 14),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      box(180, 14),
                      const SizedBox(height: 6),
                      box(120, 12),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                box(32, 12),
                const SizedBox(width: 12),
                box(20, 20),
              ],
            ),
          ),
      ],
    );
  }
}
