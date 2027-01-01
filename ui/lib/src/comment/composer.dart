part of 'comment_thread.dart';

/// 评论区底部"写评论"入口(点击打开输入面板)。
class _ComposerBar extends StatelessWidget {
  const _ComposerBar({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Material(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.edit_outlined,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    enabled ? tr('写评论…') : tr('评论暂时不可用'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Icon(
                  Icons.send,
                  size: 18,
                  color: enabled ? scheme.primary : scheme.outline,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 发表和回复的写入、列表更新归线程；两种面板只管理输入、重试和自身路由。
abstract class _CommentSheet extends StatefulWidget {
  const _CommentSheet({required this.submit});

  final Future<void> Function(String content) submit;
}

abstract class _CommentSheetState<T extends _CommentSheet> extends State<T> {
  final TextEditingController _controller = TextEditingController();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 空文本 / 发送中都不给发
  bool get _canSend => !_sending && _controller.text.trim().isNotEmpty;

  Future<void> _send() async {
    if (!_canSend) return;
    final content = _controller.text.trim();
    setState(() {
      _sending = true;
      _error = null;
    });
    final route = ModalRoute.of(context);
    try {
      await widget.submit(content);
      // 手动收起后退场期间仍 mounted，不能再退掉下层页面。
      if (mounted) dismissPopupRoute(route);
    } catch (e) {
      // 失败: 保留已输入文本, 原地给 friendlyWriteError, 按钮恢复可点(= 重试)
      if (!mounted || route?.isActive != true) return;
      setState(() {
        _sending = false;
        _error = friendlyWriteError(e);
      });
    }
  }
}

class _ComposeSheet extends _CommentSheet {
  const _ComposeSheet({required super.submit});

  @override
  State<_ComposeSheet> createState() => _ComposeSheetState();
}

class _ComposeSheetState extends _CommentSheetState<_ComposeSheet> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      // 键盘避让(弹层内打开同样生效)
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SheetHeader(title: tr('写评论')),
              const SizedBox(height: 8),
              TextField(
                controller: _controller,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                maxLength: 140,
                textInputAction: TextInputAction.newline,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr('说点什么…'),
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(
                  _error!,
                  style: TextStyle(color: scheme.error, fontSize: 12),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _sending
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(tr('取消')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _canSend ? _send : null,
                    child: _sending
                        ? const LoadingView.inline(size: 16)
                        : Text(tr('发送')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
