import 'package:material_ui/material_ui.dart';

import '../i18n/i18n.dart';
import '../net_retry.dart';
import '../rust/api_all.dart' as rust;
import '../toast.dart';

typedef FeedLikeHook = Future<bool> Function({
  required String threadId,
  required bool liked,
});
typedef FeedForwardHook = Future<bool> Function({
  required BigInt eventId,
  required BigInt userId,
  required String msg,
});
typedef FeedStats = ({
  bool liked,
  BigInt likes,
  BigInt shares,
  BigInt comments,
});

/// 一份列表及其推出的详情共用，跟随列表宿主销毁，不跨账号缓存。
/// 同一 ID 在关注流与艺人流里的正文、附件可能不同，只覆盖交互字段。
class FeedActions extends ChangeNotifier {
  FeedActions({FeedLikeHook? like, FeedForwardHook? forward})
    : _like = like ?? rust.likeEvent,
      _forward = forward ?? rust.forwardEvent;

  final FeedLikeHook _like;
  final FeedForwardHook _forward;
  final _pending = <BigInt>{};
  final _forwarding = <BigInt>{};
  final _commentWrites = <BigInt, int>{};
  final _changes = <BigInt, ({FeedStats stats, int revision})>{};
  bool _disposed = false;
  int _revision = 0;
  int beginRefresh() => ++_revision;

  FeedStats _snapshot(rust.FeedEventDto event) => (
    liked: event.liked,
    likes: event.likedCount,
    shares: event.shareCount,
    comments: event.commentCount,
  );

  FeedStats stats(rust.FeedEventDto event) =>
      _changes[event.id]?.stats ?? _snapshot(event);

  /// 只接受本次刷新实际带回的条目。更早发出的读不能盖掉在途或刚落地的写。
  void acceptRefresh(Iterable<rust.FeedEventDto> events, int startedAt) {
    if (_disposed) return;
    var changed = false;
    for (final event in events) {
      final previous = _changes[event.id];
      if ((previous != null && previous.revision >= startedAt) ||
          _pending.contains(event.id) ||
          _commentWrites.containsKey(event.id) ||
          _forwarding.contains(event.id)) {
        continue;
      }
      final value = _snapshot(event);
      _changes[event.id] = (stats: value, revision: startedAt);
      changed |= previous?.stats != value;
    }
    // 刷新可能在详情打开之后才返回，此时详情仍持有打开时的 DTO。
    if (changed) notifyListeners();
  }

  /// 每次只改本次交互的字段，点赞失败也不能撤销并行完成的评论或转发。
  void _update(
    rust.FeedEventDto event, {
    bool? liked,
    BigInt? likes,
    int commentDelta = 0,
    int shareDelta = 0,
  }) {
    final current = stats(event);
    final comments = current.comments + BigInt.from(commentDelta);
    final FeedStats value = (
      liked: liked ?? current.liked,
      likes: likes ?? current.likes,
      shares: current.shares + BigInt.from(shareDelta),
      comments: comments.isNegative ? BigInt.zero : comments,
    );
    _changes[event.id] = (stats: value, revision: ++_revision);
    notifyListeners();
  }

  /// 详情关闭后请求仍可能在途。期间刷新的计数可能已经包含这次操作，
  /// 不能再把增量加到刷新值上。不同楼层并发提交时，最后一笔结束才解锁。
  Future<bool> trackComment(
    rust.FeedEventDto event,
    Future<bool> write,
    int delta,
  ) async {
    final id = event.id;
    _commentWrites[id] = (_commentWrites[id] ?? 0) + 1;
    try {
      final ok = await write;
      if (ok && !_disposed) _update(event, commentDelta: delta);
      return ok;
    } finally {
      final left = _commentWrites[id]! - 1;
      if (left == 0) {
        _commentWrites.remove(id);
      } else {
        _commentWrites[id] = left;
      }
    }
  }

  Future<void> toggleLike(
    BuildContext context,
    rust.FeedEventDto event, {
    void Function(BigInt id, bool liked, BigInt count)? onLikeChanged,
  }) async {
    if (_disposed) return;
    if (event.threadId.isEmpty) {
      showToast(context, tr('这条动态不支持点赞'));
      return;
    }
    if (!_pending.add(event.id)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final before = stats(event);
    final liked = !before.liked;
    final likes = liked
        ? before.likes + BigInt.one
        : before.likes > BigInt.zero
        ? before.likes - BigInt.one
        : BigInt.zero;
    _update(event, liked: liked, likes: likes);
    String? failure;
    try {
      if (!await _like(threadId: event.threadId, liked: liked)) {
        failure = tr('操作未生效, 请稍后重试');
      }
    } catch (e) {
      failure = trArgs('点赞失败: {0}', <Object?>[friendlyError(e)]);
    } finally {
      _pending.remove(event.id);
    }
    if (_disposed) return;
    if (failure != null) {
      _update(event, liked: before.liked, likes: before.likes);
      if (messenger != null && messenger.mounted) {
        showToastWith(messenger, failure);
      }
      return;
    }
    // 提交代次晚于写入期间发出的刷新；保留并行转发的计数。
    _changes[event.id] = (stats: stats(event), revision: ++_revision);
    onLikeChanged?.call(event.id, liked, likes);
  }

  FeedForwardHook forwardFor(rust.FeedEventDto event) =>
      ({required eventId, required userId, required msg}) async {
        if (_disposed ||
            eventId != event.id ||
            userId != event.userId ||
            !_forwarding.add(event.id)) {
          return false;
        }
        final bool ok;
        try {
          ok = await _forward(eventId: eventId, userId: userId, msg: msg);
        } finally {
          _forwarding.remove(event.id);
        }
        if (ok && !_disposed) _update(event, shareDelta: 1);
        return ok;
      };

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
