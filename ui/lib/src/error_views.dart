import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';

/// 统一的错误态视图, 收敛各页各写一份的 `_InlineError` / `_ErrorView`.
///
/// 视觉与原各页私有实现保持一致, 替换时只改类名不改口径.

/// 行内错误: 一行错误文案 + 右侧重试按钮(嵌在列表/区块中间时用).
class InlineError extends StatelessWidget {
  const InlineError({
    super.key,
    required this.message,
    required this.onRetry,
    this.icon,
    this.maxLines,
  });

  final String message;
  final VoidCallback onRetry;

  /// 可选前缀图标(error 色)。播客单集详情弹层的错误条带 `error_outline`,
  /// 其余调用方不传 = 无图标(与原各页实现一致)。
  final IconData? icon;

  /// 文案行数上限; null = 不限(默认)。详情弹层里限 2 行省略, 列表行保持不限。
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: Theme.of(context).colorScheme.error),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text(
            message,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: TextStyle(
              color: Theme.of(context).colorScheme.error,
              fontSize: 12,
            ),
          ),
        ),
        TextButton(onPressed: onRetry, child: Text(tr('重试'))),
      ],
    );
  }
}

/// 整块/首屏错误: 居中文案 + 重试主按钮.
///
/// [actionLabel]/[onAction] 是可选的主按钮替身: 有些错误重试永远不会成功
/// (典型是 auth —— 未登录时重试同一请求还是 auth), 这类页面把主按钮换成
/// 「去登录」并接上现成的登录入口。两者都不传时行为与改造前完全一致(「重试」
/// 调 [onRetry]).
class FullError extends StatelessWidget {
  const FullError({
    super.key,
    required this.message,
    required this.onRetry,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final VoidCallback onRetry;

  /// 主按钮文案; null = 保持「重试」([onRetry]).
  final String? actionLabel;

  /// 主按钮动作; null = 保持「重试」([onRetry]).
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onAction ?? onRetry,
            child: Text(actionLabel ?? tr('重试')),
          ),
        ],
      ),
    );
  }
}
