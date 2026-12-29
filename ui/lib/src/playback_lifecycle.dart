import 'dart:async';

import 'package:flutter/widgets.dart';

/// iOS 只在真正进入后台时暂停。短暂失焦或 hidden 不打断播放，
/// resumed 只重新允许用户操作，不发出播放命令。
class PlaybackLifecycleController with WidgetsBindingObserver {
  PlaybackLifecycleController({
    required this.platform,
    required this.pauseForBackground,
    required this.onResumed,
  });

  final TargetPlatform platform;
  final Future<void> Function() pauseForBackground;
  final VoidCallback onResumed;
  bool _attached = false;
  bool _background = false;

  void attach() {
    if (_attached || platform != TargetPlatform.iOS) return;
    _attached = true;
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    // 首页可能在后台才完成初始化，不能漏掉先前的 paused。
    final state = binding.lifecycleState;
    if (state != null) didChangeAppLifecycleState(state);
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_attached) return;
    if (state == AppLifecycleState.paused && !_background) {
      _background = true;
      unawaited(pauseForBackground());
    } else if (state == AppLifecycleState.resumed && _background) {
      _background = false;
      onResumed();
    }
  }
}
