import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';
import 'toast.dart' show showToastWith;

/// 只复制资源原名, 不从可能截断/滚动的标题或分享文案反取。
Future<void> copyTitle(BuildContext context, String title) =>
    copyText(context, title, success: tr('名称已复制'));

Future<void> copyText(
  BuildContext context,
  String text, {
  required String success,
}) async {
  if (text.trim().isEmpty) return;
  // 歌曲操作面板会立即关闭, 等剪贴板返回时不能再用面板的 context。
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } catch (_) {
    if (messenger != null && messenger.mounted) {
      showToastWith(messenger, tr('复制失败，请重试'), isError: true);
    }
    return;
  }
  if (messenger != null && messenger.mounted) {
    showToastWith(messenger, success);
  }
}

/// 保留标题原有的跑马灯/省略策略。占位标题、多选计数不给长按动作。
class CopyableTitle extends StatelessWidget {
  const CopyableTitle({super.key, required this.title, required this.child});

  final String? title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final name = title;
    if (name == null || name.trim().isEmpty) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () => copyTitle(context, name),
      child: child,
    );
  }
}
