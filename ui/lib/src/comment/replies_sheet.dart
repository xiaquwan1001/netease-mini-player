part of 'comment_thread.dart';

// ───────────────────────────────────────────────────────────────────────────
// 楼层面板的高度口径(内容驱动, 算法见 build 里的 AppMetrics.sheetHeightFor)
//
// 以前是死板的「0.6 屏高」: 3 条回复在 362x797 上要 478dp, 内容只占 ~320dp,
// 底部空出 ~160dp 纯黑, 而且屏幕越高空得越多。现在高度 = 标题 + 行数 × 行高 +
// 底部输入框, 只有内容超过比例上限(仍是 0.6 屏高)时才回到旧几何。
// ───────────────────────────────────────────────────────────────────────────

/// 标题区固定高: `SheetHeader` 在 1.0 字号下的 52 + 下面那条 `Divider(height: 1)`。
const double _kRepliesChromeHeight = 53;

/// 回复列表自己的上下 padding(`ListView(padding: EdgeInsets.symmetric(vertical: 8))`)。
const double _kRepliesListPadding = 16;

/// 一条回复的行高基准(`ListTile(dense: true)` 双行: 昵称 + 正文 = 64 @ 1.0 字号)。
///
/// 这里的行高由 ListTile 决定, 不写死 —— 大字号下它跟着涨, 内容高也必须跟着涨,
/// 否则面板比内容矮, 最后一条回复会被裁掉(不会报 overflow, 只是看不见)。
const double _kReplyRowExtent = 64;

/// 底部输入框固定区: 输入行的 `Padding(12, 4, 12, 8)`(12) + 输入框/按钮(48)。
///
/// 系统手势区不在这里加: [AppMetrics.sheetAvailHeight] 已经扣过 `viewPadding.vertical`,
/// 重复加会把面板顶出屏幕。
const double _kReplyComposerHeight = 60;

/// 面板高度下限: 标题 + 输入框 + 一行回复放得下(空楼层不被压成一条缝)。
const double _kRepliesMinHeight = 240;

/// 原实现的比例上限(0.6 屏高)。**必须与原值一致**: 长楼层(内容高超过它)的
/// 几何才能与改前逐 dp 相同 —— 这次只让短楼层收身。
const double _kRepliesRatio = 0.6;

/// 楼层: 某条评论的回复列表 + 底部输入框发回复
class _RepliesSheet extends StatefulWidget {
  const _RepliesSheet({
    required this.parent,
    required this.load,
    required this.reply,
    this.focusComposer = false,
  });

  final rust.Comment parent;
  final CommentRepliesLoader load;
  final CommentReplyHook reply;

  /// true = 「回复」动作打开: 直接聚焦输入框进写回复
  final bool focusComposer;

  @override
  State<_RepliesSheet> createState() => _RepliesSheetState();
}

class _RepliesSheetState extends State<_RepliesSheet> {
  static const _limit = 20;
  final TextEditingController _controller = TextEditingController();

  /// 发送失败的提示。改造前写进 `_error`, 而那个位置只在「整块加载失败」时显示,
  /// 列表已经加载出来时发送失败等于静默; 现在单独留一处, 贴在输入框上方。
  String? _sendError;
  bool _sending = false;

  /// 已取到的回复条数(null = 还在取数, 行数不可知)。
  ///
  /// 面板高度按它算, 而列表本身的四态由 [AsyncView] 管 —— 后者重建时**不会**重建
  /// 外层的定高盒, 所以取数完成时要自己 setState 一次把条数递上来。
  int? _replyCount;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// [AsyncView] 的取数入口(组件自己套 [retryNetwork]): 楼层回复一次全量返回,
  /// 无游标不分页。
  Future<List<rust.Comment>> _load() async {
    final page = await widget.load(widget.parent.id, _limit);
    if (mounted) setState(() => _replyCount = page.comments.length);
    return page.comments;
  }

  /// 面板内容高: 标题区 + 回复行 + 底部输入框。
  ///
  /// 行数还没拿到(首次取数中)时返回 null ⇒ 调用方传 `double.infinity`, 退回
  /// 「0.6 屏高与可用高取小」的旧行为。
  double? _contentHeight(AppMetrics metrics) {
    final count = _replyCount;
    if (count == null) return null;
    return _kRepliesChromeHeight +
        _kRepliesListPadding +
        count * metrics.rowExtent(_kReplyRowExtent) +
        _kReplyComposerHeight;
  }

  Future<void> _send() async {
    final content = _controller.text.trim();
    if (content.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _sendError = null;
    });
    try {
      await widget.reply(widget.parent.id, content);
      if (!mounted) return;
      _controller.clear();
      FocusScope.of(context).unfocus();
      // 不在面板里再重拉一次(结果在 pop 前看不到): 回传 true, 由外层本地 +1
      // 并重取行内预览。
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sendError = friendlyError(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 高度内容驱动(2026-12-02 自适应留白): 3 条回复在 797 屏上曾占满 478dp,
    // 底部空 ~160dp 纯黑。现在由 [AppMetrics.sheetHeightFor] 按「标题 + 行数 × 行高
    // + 输入框」定高, 比例上限仍是 0.6 屏高 ⇒ 长楼层的几何与改前逐 dp 相同,
    // 只有短楼层收身。输入框留在 Column 末尾(贴着面板底), 列表在中间 Expanded 里滚。
    final metrics = AppMetrics.of(context);
    final height = metrics.sheetHeightFor(
      contentHeight: _contentHeight(metrics) ?? double.infinity,
      ratio: _kRepliesRatio,
      minHeight: _kRepliesMinHeight,
    );
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 标题统一走 SheetHeader(与其它弹层一致): 楼层面板把被回复的内容当副标题
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SheetHeader(
                title: tr('回复'),
                subtitle: '${widget.parent.userName}: ${widget.parent.content}',
              ),
            ),
            const Divider(height: 1),
            // 非分页: 楼层回复一次全量返回, 无游标。四态收敛到 AsyncView:
            // 加载中 = LoadingView, 空态 = EmptyView, 出错 = 只有一行错误文案
            // (改造前就是这个形态, 这里不新增重试按钮), 有数据 = 回复列表。
            Expanded(
              child: AsyncView<List<rust.Comment>>(
                load: _load,
                emptyText: tr('还没有回复'),
                loadingBuilder: (_) => const LoadingView(),
                emptyBuilder: (_) => EmptyView(title: tr('还没有回复')),
                errorBuilder: (context, error, _) => Center(
                  child: Text(
                    friendlyError(error),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
                ),
                builder: (context, replies, _) =>
                    _buildReplies(context, replies),
              ),
            ),
            if (_sendError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
                child: Text(
                  _sendError!,
                  style: TextStyle(color: scheme.error, fontSize: 12),
                ),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        autofocus: widget.focusComposer,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: tr('回复这条评论…'),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _sending ? null : _send,
                      child: _sending
                          ? const LoadingView.inline(size: 16)
                          : Text(tr('发送')),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 回复列表(四态已由 AsyncView 判完, 这里只画有数据的形态)
  Widget _buildReplies(BuildContext context, List<rust.Comment> replies) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: replies.length,
      itemBuilder: (context, i) {
        final r = replies[i];
        return ListTile(
          dense: true,
          // 与主楼评论(12+2+32+8)对齐: 收窄 contentPadding,
          // leading 固定 32 槽, 避免楼层面板文字比主楼右移一截。
          // token-ok: 卡片内嵌套回复行, 左 4 是扣掉主楼缩进后的对齐量,
          // 右 12 让回复正文与主楼正文右边界共线(列表行审计 C 级例外)
          contentPadding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
          leading: SizedBox(
            width: 32,
            child: UserAvatarTap(
              userId: r.userId,
              nickname: r.userName,
              child: CircleCover(
                url: r.avatarUrl,
                size: 28,
                icon: Icons.person_outline,
              ),
            ),
          ),
          title: Text(
            r.userName.isEmpty ? tr('匿名用户') : r.userName,
            style: theme.textTheme.labelMedium?.copyWith(color: scheme.primary),
          ),
          subtitle: Text(
            (r.repliedTo ?? '').isEmpty
                ? r.content
                : trArgs('回复 @{0}：{1}', <Object?>[r.repliedTo, r.content]),
          ),
        );
      },
    );
  }
}
