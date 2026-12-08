import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../app_sheet.dart';
import '../async_view.dart';
import '../cover_art.dart';
import '../error_views.dart' show InlineError;
import '../net_retry.dart' show friendlyError, retryNetwork;
import '../rust/api_all.dart' as rust;
import '../sheet_header.dart';
import '../state_views.dart';
import '../toast.dart' show showToast;
import '../user_nav.dart';
import 'message_types.dart';
import '../i18n/i18n.dart';

/// 单人私信历史(只读; 官方 App 才允许回复)
Future<void> showPrivateChat(
  BuildContext context, {
  required rust.PrivateSession session,
  required HistoryPageLoader load,
  PrivateSender? send,
  int pageSize = 30,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    showDragHandle: true,
    // 键盘避让(审查 P1-4, 2026-11-28): 以前面板定高 0.7 屏且不管键盘, 键盘一弹
    // 输入框与发送键就沉到键盘底下。现在整块抬到键盘之上, 同时把高度压掉同样的量
    // (再留 24 的呼吸位); 收起键盘回到 0.7 屏。下限 200 与评论弹层同一口径
    // (极矮视口/键盘占大半屏时不给负高度)。
    builder: (sheetContext) {
      final insets = MediaQuery.viewInsetsOf(sheetContext).bottom;
      final screen = MediaQuery.sizeOf(sheetContext).height;
      return Padding(
        key: const ValueKey('private-chat-sheet'),
        padding: EdgeInsets.only(bottom: insets),
        child: SizedBox(
          height: math.max(200.0, math.min(screen * 0.7, screen - insets - 24)),
          // 定高容器内包一层面板自己的提示宿主(审查 P1-2 opt-in): 发送失败的提示
          // 要画在面板里, 而不是被遮罩盖住的底下那个页面(入口默认不包, 原因见
          // [SheetMessenger] 的注记)。
          child: SheetMessenger(
            child: SafeArea(
              child: Column(
                children: [
                  SheetHeader(
                    title: session.nickname,
                    leading: CircleCover(
                      url: session.avatarUrl,
                      size: 36,
                      icon: Icons.person_outline,
                    ),
                    onClose: () => Navigator.pop(context),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: _ChatBody(
                      session: session,
                      load: load,
                      send: send,
                      pageSize: pageSize,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _ChatBody extends StatefulWidget {
  const _ChatBody({
    required this.session,
    required this.load,
    required this.pageSize,
    this.send,
  });

  final rust.PrivateSession session;
  final HistoryPageLoader load;
  final int pageSize;

  /// 发送私信(为 null 时退回只读: 测试/宿主未注入时不显示输入框)
  final PrivateSender? send;

  @override
  State<_ChatBody> createState() => _ChatBodyState();
}

class _ChatBodyState extends State<_ChatBody> {
  /// 当前完整列表(含「加载更早」拼进来的更早页);
  /// null = 直接用 AsyncView 刚取回的最新一页。
  List<rust.PrivateMessage>? _items;

  bool _loadingOlder = false;
  bool _noMore = false;
  bool _sending = false;

  /// 「加载更早」失败时的提示: 只贴在该按钮的位置, 已渲染的消息不消失
  /// (改造前会把整屏换成错误行, 且"重试"其实是重拉最新页)。
  String? _olderError;

  final TextEditingController _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  PrivateSender get _sender => widget.send ?? _rustSend;

  Future<bool> _rustSend(BigInt userId, String content) =>
      rust.privateSend(userId: userId, content: content);

  /// 发送一条私信: 成功后重拉最新一页(服务端回显才算数, 不做本地乐观插入)
  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final ok = await _sender(widget.session.userId, text);
      if (!mounted) return;
      if (ok) {
        _input.clear();
        await _refresh();
      }
    } catch (e) {
      if (!mounted) return;
      showToast(context, friendlyError(e), isError: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// [AsyncView] 的取数入口(组件自己套 [retryNetwork]): 取最新一页,
  /// 并把「加载更早」拼出来的状态清零, 让列表回到只有最新一页。
  Future<List<rust.PrivateMessage>> _load() async {
    final items = await widget.load(
      widget.session.userId,
      widget.pageSize,
      BigInt.zero,
    );
    if (!mounted) return items;
    _items = null;
    _noMore = items.length < widget.pageSize;
    _olderError = null;
    return items;
  }

  /// 发送成功后重拉最新一页(不经过 AsyncView, 免得整块闪回加载态)
  Future<void> _refresh() async {
    try {
      final items = await retryNetwork(
        () => widget.load(widget.session.userId, widget.pageSize, BigInt.zero),
      );
      if (!mounted) return;
      setState(() {
        _items = items;
        _noMore = items.length < widget.pageSize;
        _olderError = null;
      });
    } catch (e) {
      if (!mounted) return;
      showToast(context, friendlyError(e), isError: true);
    }
  }

  /// 加载更早: 用当前最早一条的 time_ms 当 before_ms, 不重复拉最新一页
  Future<void> _loadOlder(List<rust.PrivateMessage> latest) async {
    final items = _items ?? latest;
    if (items.isEmpty || _loadingOlder || _noMore) return;
    final before = items.first.timeMs;
    if (before <= BigInt.zero) {
      // 没有可用游标(异常数据), 不再翻页
      setState(() => _noMore = true);
      return;
    }
    setState(() {
      _loadingOlder = true;
      _olderError = null;
    });
    try {
      final page = await retryNetwork(
        () => widget.load(widget.session.userId, widget.pageSize, before),
      );
      if (!mounted) return;
      final known = items.map((m) => m.id).toSet();
      final fresh = page.where((m) => !known.contains(m.id)).toList();
      setState(() {
        _items = [...fresh, ...items];
        _loadingOlder = false;
        if (page.length < widget.pageSize) _noMore = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingOlder = false;
        _olderError = friendlyError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 列表 + 底部输入框: 输入框只在有真实 uid 时出现(缺 uid 的会话给一句提示)
    return Column(
      children: [
        Expanded(child: _buildList(context)),
        if (UserNav.canOpen(widget.session.userId))
          _buildComposer(context)
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              tr('这个会话无法回复(缺少用户 id)'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  /// 底部发送框: 空内容/发送中禁用; 成功后重拉最新一页(不做本地乐观插入)
  Widget _buildComposer(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: _input,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.newline,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr('发私信…'),
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: tr('发送'),
              onPressed: _sending ? null : _send,
              icon: _sending
                  ? const SizedBox(
                      // token-ok: 行内 spinner 的方形尺寸(与 Material 默认 18 一致), 不是间距
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    return AsyncView<List<rust.PrivateMessage>>(
      load: _load,
      emptyText: tr('还没有消息'),
      loadingBuilder: (_) => const LoadingView(),
      emptyBuilder: (_) =>
          EmptyView(icon: Icons.notifications_none, title: tr('还没有消息')),
      // 聊天记录的错误保持改造前的一行式(文案走 friendlyError, 右侧重试)
      errorBuilder: (_, error, retry) => Padding(
        padding: const EdgeInsets.all(16),
        child: InlineError(message: friendlyError(error), onRetry: retry),
      ),
      builder: (context, latest, _) => _buildMessages(context, latest),
    );
  }

  Widget _buildMessages(
    BuildContext context,
    List<rust.PrivateMessage> latest,
  ) {
    final items = _items ?? latest;
    final scheme = Theme.of(context).colorScheme;
    // 非分页: 私信按时间倒序锚底 + 向上"加载更早"(reverse + prepend), PagedListView 不支持该形态
    // 注意: 这个方法只负责列表本身, 外层 build 负责「列表 + 底部输入框」的 Column
    // reverse: 列表锚在底部(最新消息在下), 顶部是"加载更早"
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      reverse: true,
      itemCount: items.length + (_noMore ? 0 : 1),
      itemBuilder: (context, i) {
        if (i == items.length) return _buildOlderSlot(latest);
        final m = items[items.length - 1 - i];
        final mine = m.fromMe;
        return Align(
          alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.72,
            ),
            decoration: BoxDecoration(
              color: mine
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              m.content,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        );
      },
    );
  }

  /// 列表顶部的「加载更早」槽位: 加载中转小 spinner, 失败给一行提示 + 重试
  Widget _buildOlderSlot(List<rust.PrivateMessage> latest) {
    if (_loadingOlder) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(child: LoadingView.inline(size: 18)),
      );
    }
    final error = _olderError;
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: InlineError(message: error, onRetry: () => _loadOlder(latest)),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: TextButton(
          onPressed: () => _loadOlder(latest),
          child: Text(tr('加载更早')),
        ),
      ),
    );
  }
}
