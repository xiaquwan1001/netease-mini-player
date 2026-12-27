import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';

/// 统一 SnackBar 提示: 先收起旧的再弹, 避免排队连弹.
///
/// - `showToast(context, msg)`: 日常提示(悬浮 + 3 秒自动回落).
/// - `isError: true`: 失败提示, 用 error 底色.
/// - 弹层 pop 之后才提示的场景, 先拿住 messenger 再用
///   `showToastWith`, 避免 context 失效.
void showToast(BuildContext context, String message, {bool isError = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  showToastWith(messenger, message, isError: isError);
}

/// 提示条统一配称: 悬浮(不贴底、不盖住播放条) + 3 秒自动回落 + 可横扫关闭.
///
/// 用户反馈「取关/取消喜欢的弹窗不会自动回落, 遮挡内容」: 根因是默认的
/// fixed SnackBar 贴在底部、和常驻播放条叠在一起, 而且 4~5 秒的存在感很长。
/// 现在统一 floating + 3 秒, 且**默认没有 action**(有 action 的撤销条会让人觉得
/// 不走就一直在), 只有真正高代价的写操作才给撤销(见 [showUndoToast])。
const Duration kToastDuration = Duration(seconds: 3);

SnackBar _toastBar(
  String message, {
  Color? background,
  SnackBarAction? action,
  Duration duration = kToastDuration,
}) {
  return SnackBar(
    content: Text(message),
    duration: duration,
    behavior: SnackBarBehavior.floating,
    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    dismissDirection: DismissDirection.horizontal,
    backgroundColor: background,
    action: action,
  );
}

/// 应用根 ScaffoldMessenger 的 key(挂在 MaterialApp.scaffoldMessengerKey)。
///
/// 播放/调音管线这类**后台**代码拿不到 BuildContext(不在任何 widget 的回调里),
/// 又要让用户看到"设置没落地"的失败, 于是把根 messenger 暴露成一个全局 key。
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// 无 context 场合的提示(播放/调音等后台失败)。
///
/// 根壳还没挂上(纯 Dart 单测 / 首帧前)时静默丢弃 —— 日志仍然会打, 不丢可观测性。
void showGlobalToast(String message, {bool isError = false}) {
  final messenger = rootMessengerKey.currentState;
  if (messenger == null) return;
  showToastWith(messenger, message, isError: isError);
}

void showToastWith(
  ScaffoldMessengerState messenger,
  String message, {
  bool isError = false,
}) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      _toastBar(
        message,
        background: isError
            ? Theme.of(messenger.context).colorScheme.error
            : null,
      ),
    );
}

/// 面板内提示的控制器: 由 [SheetToastHost] 创建, 面板动作回调可在 await 前
/// 取出它, await 之后直接 [show] —— 不依赖 context/messenger 是否还活着。
class SheetToastController {
  _SheetToastHostState? _state;

  void show(String message, {bool isError = false}) =>
      _state?.show(message, isError: isError);
}

/// 可变高底部面板的提示宿主(不改变面板高度).
///
/// 为什么不能直接用根 `ScaffoldMessenger`: 模态 bottom sheet 盖在页面之上, 根
/// messenger 的 SnackBar 画在**面板底下的页面**里, 被面板裁掉(用户 2026-12-26
/// 截图: 「已保存到 …」只露出两侧)。SheetMessenger 需要定高容器才能用, 而
/// 分享面板按内容收缩; 这里用 `Stack` 在面板内容上方叠一条悬浮提示, 不改几何。
class SheetToastHost extends StatefulWidget {
  const SheetToastHost({super.key, required this.child, this.controller});

  final Widget child;

  /// 可选外部控制器: 面板 State 需要在自己的回调里直接提示时传进来
  /// (State.context 在 SheetToastHost 之上, 取不到内层 scope).
  final SheetToastController? controller;

  /// 取出面板内提示控制器; 调用点不在 [SheetToastHost] 内时返回 null.
  static SheetToastController? maybeControllerOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_SheetToastScope>()?.controller;

  @override
  State<SheetToastHost> createState() => _SheetToastHostState();
}

class _SheetToastHostState extends State<SheetToastHost> {
  late final SheetToastController _controller =
      widget.controller ?? SheetToastController();
  String? _message;
  bool _isError = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _controller._state = this;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller._state = null;
    super.dispose();
  }

  void show(String message, {bool isError = false}) {
    if (!mounted) return;
    _timer?.cancel();
    setState(() {
      _message = message;
      _isError = isError;
    });
    _timer = Timer(kToastDuration, () {
      if (mounted) setState(() => _message = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _SheetToastScope(
      controller: _controller,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          widget.child,
          if (_message != null)
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              // 纯展示层: 不拦截底部动作按钮的点击
              child: IgnorePointer(
                child: Material(
                  key: const ValueKey('sheet-toast'),
                  elevation: 6,
                  borderRadius: BorderRadius.circular(8),
                  color: _isError ? scheme.error : scheme.inverseSurface,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: Text(
                      _message!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: _isError
                            ? scheme.onError
                            : scheme.onInverseSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SheetToastScope extends InheritedWidget {
  const _SheetToastScope({required this.controller, required super.child});

  final SheetToastController controller;

  @override
  bool updateShouldNotify(_SheetToastScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}

/// 可撤销操作的横条: 默认 5 秒, 期间点「撤销」执行 [onUndo].
///
/// 只用于**有明确反向操作**的写动作(取消喜欢 / 取消收藏歌单 / 取消关注):
/// 正向动作(喜欢/收藏/关注)不给撤销 —— 官方客户端也没有, 且撤销一次收藏
/// 再撤销一次等于把用户的误触放大成两次网络写请求。
void showUndoToast(
  BuildContext context, {
  required String message,
  required VoidCallback onUndo,
  Duration duration = const Duration(seconds: 4),
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      _toastBar(
        message,
        duration: duration,
        action: SnackBarAction(label: tr('撤销'), onPressed: onUndo),
      ),
    );
}
