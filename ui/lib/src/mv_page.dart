import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'adaptive_text.dart';
import 'async_view.dart';
import 'comment_thread.dart';
import 'cover_art.dart';
import 'error_views.dart' show FullError;
import 'layout.dart' show kSectionGap;
import 'net_retry.dart' show describeError, friendlyError;
import 'state_views.dart' show LoadingView;
import 'format.dart' show formatCountMagnitude, formatDurationMs;
import 'mv_playback.dart';
import 'platform.dart' show OpenActionException;
import 'platform_capabilities.dart' show PlatformCancelled, PlatformUnsupported;
import 'rust/api_all.dart' as rust;
import 'toast.dart' show showToast;
import 'i18n/i18n.dart';

/// MV 详情/播放页(C3): 封面大图 + 标题/艺人/播放量/发布时间/简介 + 播放按钮
/// + **评论区**(需求 10: 看评论 / 发评论 / 点赞)。
/// Android 内嵌 VideoView(独立 Activity, 不进歌曲队列); 其余平台显式交给系统打开。
/// 打开方式: [showMvPage]。
Future<void> showMvPage(
  BuildContext context, {
  required BigInt mvId,
  String? name,
  MvPlayback? playback,
  Future<rust.MvDetailDto> Function(BigInt)? loadDetail,
  Future<rust.MvUrlDto> Function(BigInt, int r)? loadUrl,
  Future<rust.CommentPage> Function(int limit, int offset)? loadComments,
  Future<bool> Function(BigInt commentId, bool liked)? likeComment,
  Future<bool> Function(BigInt commentId, String content)? replyComment,
}) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => MvPage(
        mvId: mvId,
        name: name,
        playback: playback ?? MvPlayback(),
        loadDetail: loadDetail,
        loadUrl: loadUrl,
        loadComments: loadComments,
        likeComment: likeComment,
        replyComment: replyComment,
      ),
    ),
  );
}

class MvPage extends StatefulWidget {
  const MvPage({
    super.key,
    required this.mvId,
    required this.playback,
    this.name,
    this.loadDetail,
    this.loadUrl,
    this.loadComments,
    this.likeComment,
    this.replyComment,
  });

  final BigInt mvId;
  final String? name;
  final MvPlayback playback;
  final Future<rust.MvDetailDto> Function(BigInt)? loadDetail;
  final Future<rust.MvUrlDto> Function(BigInt, int r)? loadUrl;

  /// MV 评论列表(测试注入)。缺省走 rust.comments(kind: 'mv') →
  /// provider 的 comment_mv, threadId 形如 R_MV_5_数字, 与歌曲评论同形。
  final Future<rust.CommentPage> Function(int limit, int offset)? loadComments;

  /// 评论点赞(MV 评论区同形复用; 缺省走 rust.likeComment)
  final Future<bool> Function(BigInt commentId, bool liked)? likeComment;

  /// 发表评论/回复(缺省走 rust.replyComment, commentId=0 即顶层评论)
  final Future<bool> Function(BigInt commentId, String content)? replyComment;

  @override
  State<MvPage> createState() => _MvPageState();
}

class _MvPageState extends State<MvPage> with WidgetsBindingObserver {
  bool _starting = false;
  String? _startError;
  rust.MvDetailDto? _detail;

  /// 只为成功打开的 MV 保留一次返回提示；失败回滚由各次尝试自己负责。
  bool _pendingMvReturn = false;

  /// 系统选择器可能先触发 resumed，再回报打开成功或取消。
  bool _returnedWhileOpening = false;

  /// 上一次的生命周期状态: 只在「后台 → 前台」这一次跳变上提示(= 从 MV 全屏回来),
  /// 避免其他 resumed 事件重复弹提示。
  AppLifecycleState? _lastLifecycle;

  /// 返回后的提示(默认口径是"不自动恢复歌曲", 见 [mvReturnPlan])
  static String get _mvReturnHint => tr('歌曲已暂停(MV 播放时不会叠音), 要接着听请点底部播放条的播放键');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 从 MV 全屏 Activity 回到本页(Flutter 侧表现为后台 → 前台)。
  ///
  /// MV 是独立 Activity, 起播时歌曲已被暂停([MvPlayback.duckSong]); 回来这段
  /// 按 [mvReturnPlan] 的默认口径处理: **不自动恢复**歌曲, 只提示一次"要接着听点播放条"
  /// (播放条是常驻的, 手动续播不需要额外入口)。提示只为"这次真的暂停过"给一次。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final prev = _lastLifecycle;
    _lastLifecycle = state;
    if (state != AppLifecycleState.resumed) return;
    if (prev == null || prev == AppLifecycleState.resumed) return;
    if (_starting) {
      _returnedWhileOpening = true;
      return;
    }
    _handleMvReturn();
  }

  void _handleMvReturn() {
    if (!_pendingMvReturn) return;
    _pendingMvReturn = false;
    switch (mvReturnPlan(songWasDucked: true)) {
      case MvReturnPlan.autoResume:
        unawaited(widget.playback.unduckSong());
      case MvReturnPlan.hintManualResume:
        if (mounted) showToast(context, _mvReturnHint);
      case MvReturnPlan.nothing:
        break;
    }
  }

  Future<rust.MvDetailDto> _loadDetail(BigInt id) =>
      widget.loadDetail?.call(id) ?? rust.mvDetail(mvId: id);

  Future<rust.MvUrlDto> _loadUrl(BigInt id, int r) =>
      widget.loadUrl?.call(id, r) ?? rust.mvUrl(mvId: id, r: r);

  bool get _inline => widget.playback.supportsInlinePlayback;

  /// http 直链转 https(已验证签名直链 https 可用; Android 默认禁 cleartext)
  static String _toHttps(String url) =>
      url.startsWith('http://') ? 'https://${url.substring(7)}' : url;

  Future<void> _startPlayback() async {
    if (_starting) return;
    final playback = widget.playback;
    var rollbackPause = false;
    String? error;
    _pendingMvReturn = false;
    setState(() {
      _starting = true;
      _startError = null;
    });
    try {
      final u = await _loadUrl(widget.mvId, 0);
      // 退页(dispose)后拒绝继续: 不 duck 歌曲、不拉起 MV(审计 Dart #19)。
      if (!mounted) return;
      final url = u.url;
      if (url == null || url.isEmpty) {
        throw Exception(tr('该 MV 无可播放链接(可能需要 VIP 或已下架)'));
      }
      // U-04: MV 是第二个音源 —— 起播前先让歌曲让路(只有真在播才暂停, 见 mvDuckPlan)。
      // 这一层管"听感顺滑"; 原生侧 MvPlayerActivity 的音频焦点是"无论如何不叠音"的兜底。
      rollbackPause = await playback.duckSong();
      if (!mounted) return;
      _returnedWhileOpening = false;
      await playback.play(_toHttps(url), _detail?.name ?? widget.name ?? 'MV');
      _pendingMvReturn = rollbackPause;
      rollbackPause = false;
    } catch (e) {
      if (!mounted) return;
      error = switch (e) {
        OpenActionException(result: PlatformCancelled()) => null,
        OpenActionException(result: PlatformUnsupported()) => e.toString(),
        OpenActionException() => trArgs('播放失败: {0}', <Object?>[e]),
        _ => trArgs('播放失败: {0}\n(直链约 1 小时过期, 可返回重进重试)', <Object?>[
          describeError(e),
        ]),
      };
    } finally {
      // 取消、失败或暂停过程中退页：只回滚本次真正暂停过的歌曲。
      if (rollbackPause) await playback.unduckSong();
      if (mounted) {
        setState(() {
          _starting = false;
          _startError = error;
        });
        if (_returnedWhileOpening) _handleMvReturn();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.name ?? 'MV')),
      body: AsyncView<rust.MvDetailDto>(
        // 收敛: 四态(加载/错误/空/数据)统一到 async_view.dart, 原来这里手写
        // FutureBuilder; 重试与首载现在走同一条 load(内部套 retryNetwork)。
        load: () => _loadDetail(widget.mvId),
        emptyText: tr('没有取到 MV 详情'),
        // 整页错误/加载视觉沿用改前: 全尺寸 LoadingView + 居中 FullError,
        // 而不是区块级的行内四态(MV 页整页只有这一块内容)。
        loadingBuilder: (_) => const LoadingView(),
        errorBuilder: (_, error, retry) =>
            FullError(message: friendlyError(error), onRetry: retry),
        builder: (context, d, reload) {
          _detail = d;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (d.coverUrl != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: NetImage(url: d.coverUrl, fit: BoxFit.cover),
                ),
              const SizedBox(height: 16),
              // MV 名允许两行(长标题一行放不下时不再硬截断)
              AdaptiveText(
                d.name,
                mode: AdaptiveTextMode.wrap,
                maxLines: 2,
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (d.artistName.isNotEmpty) d.artistName,
                  // 播放量按量级显示(1234567 → 123w+), 不把 BigInt 原样铺出来
                  trArgs('播放 {0}', <Object?>[
                    formatCountMagnitude(d.playCount.toInt()),
                  ]),
                  if (d.publishTime.isNotEmpty) d.publishTime,
                  formatDurationMs(d.durationMs),
                  if (d.maxBr > 0) trArgs('最高 {0}P', <Object?>[d.maxBr]),
                ].join(' · '),
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if ((d.desc ?? '').isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(d.desc!, style: theme.textTheme.bodyMedium),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _starting ? null : _startPlayback,
                icon: Icon(
                  _inline ? Icons.play_circle_fill : Icons.open_in_new,
                ),
                label: Text(
                  _starting
                      ? tr('正在取链…')
                      : _inline
                      ? tr('播放')
                      : tr('用系统播放器打开'),
                ),
              ),
              if (!_inline) ...[
                const SizedBox(height: 8),
                Text(
                  tr('当前平台没有内嵌视频播放能力，可用系统播放器或浏览器打开 MV 直链。'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (_startError != null) ...[
                const SizedBox(height: 12),
                Text(
                  _startError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
              const SizedBox(height: kSectionGap),
              const Divider(height: 1),
              // MV 评论区(需求 10): 看评论/发评论/点赞全部复用 CommentThread,
              // kind 'mv' 走 provider 的 comment_mv(/R_MV_5_<id>), 与歌曲评论同形,
              // 点赞/回复仍用第一页返回的 threadId, 不需要新增 FFI。
              // inset 0: 页面本身已有 16dp 边距, 评论区不再加一层(与动态详情同一口径)。
              CommentThread(
                kind: 'mv',
                resourceId: widget.mvId,
                inset: EdgeInsets.zero,
                loadPage: widget.loadComments,
                like: widget.likeComment,
                reply: widget.replyComment,
                // 评论分享卡片的语境(需求 10): 来自哪个 MV
                shareSourceTitle: widget.name ?? '',
                shareSourceKind: commentSourceKindLabel('mv'),
              ),
            ],
          );
        },
      ),
    );
  }
}
