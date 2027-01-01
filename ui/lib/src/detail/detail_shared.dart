import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../copy_title.dart' show copyText;
import '../song_actions.dart' show AppActions;
import '../net_retry.dart';
import '../rust/api_all.dart' as rust;
import '../sheet_header.dart';
import '../toast.dart' show showToast;
import '../i18n/i18n.dart';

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
