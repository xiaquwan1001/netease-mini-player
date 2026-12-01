import 'dart:async';

import 'package:flutter/widgets.dart';

/// 每日推荐列表的「该重新取一次」信号。
///
/// ## 为什么需要(2026-12-01 用户反馈)
///
/// 日推的磁盘缓存本来就是按天一个文件(`daily_cache.dart`), 但**界面**只在
/// 组件第一次挂载时取一次数(`AsyncView` 的 future 活到组件销毁为止)。桌面端
/// 常年不关, 手机端切后台也不算重启 —— 于是过了零点, 推荐页/日推页仍然是
/// **昨天那份清单**, 而服务端的"不感兴趣"只认当天的日推, 对着旧清单点它必然
/// 失败(`code=432`)。用户的直观归因是"缓存卡住了, 得清全部缓存", 其实是
/// 显示层没有跨天概念。
///
/// 修法: 一个全局的刷新计数器 ——
/// - 本地日期变了(定时到零点 / 从后台恢复时补一次检查) ⇒ [tick] +1;
/// - 用户在日推里点了"不感兴趣"、或在设置里清了日推缓存 ⇒ [bump] +1。
///
/// 日推相关的 `AsyncView` 把这个 notifier 传给 `refreshOn`, 变化即重新走一遍
/// 加载(磁盘缓存按当天文件读, 所以跨天拿到的就是今天那份, 无需清任何缓存)。
class DailyRefresh {
  DailyRefresh._();

  /// 刷新计数器。**只增不减**, 值本身没有含义, 变化才是信号。
  static final ValueNotifier<int> tick = ValueNotifier<int>(0);

  /// 上一次同步到的本地日期键(`YYYY-MM-DD`)。
  static String? _today;

  /// 下一个零点(或下一次恢复)的定时器。
  static Timer? _timer;

  /// 前后台观察者(手机锁屏/切后台期间 Timer 不一定按时触发, 恢复时补一次检查)。
  static _LifecycleObserver? _observer;

  /// 启动信号源: 记下今天的日期, 定时到本地零点, 并在前后台切换时补检查。
  ///
  /// 幂等: 重复调用只会重置定时器。由 `main()` 在 `runApp` 前调用一次。
  static void start() {
    if (_observer == null) {
      _observer = _LifecycleObserver();
      WidgetsBinding.instance.addObserver(_observer!);
    }
    // 首次同步只记日期**不**触发刷新(界面还没建, 也没有"旧数据"要换掉)。
    _sync();
    _scheduleNextMidnight();
  }

  /// 停止定时器与观察者(测试/热重启后清理用)。
  @visibleForTesting
  static void stop() {
    _timer?.cancel();
    _timer = null;
    final observer = _observer;
    if (observer != null) {
      WidgetsBinding.instance.removeObserver(observer);
      _observer = null;
    }
    _today = null;
  }

  /// 手动触发一次刷新(不感兴趣 / 清缓存 / 用户下拉)。
  static void bump() {
    tick.value = tick.value + 1;
  }

  /// 按**当前**本地日期检查一次: 跨天则 [bump]。
  ///
  /// [now] 只给测试注入(真实调用不传)。
  @visibleForTesting
  static void checkNow([DateTime? now]) {
    _sync(now: now);
    _scheduleNextMidnight(now: now);
  }

  /// 本地日期键 `YYYY-MM-DD`(与 `daily_cache.dart` 的日期文件名同一口径)。
  static String todayKey([DateTime? now]) {
    final at = now ?? DateTime.now();
    final y = at.year.toString().padLeft(4, '0');
    final m = at.month.toString().padLeft(2, '0');
    final d = at.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static void _sync({DateTime? now}) {
    final key = todayKey(now);
    final previous = _today;
    _today = key;
    // 第一次同步只登记日期: 没有"昨天的数据"要换掉, 不该白刷新一次。
    if (previous == null || previous == key) return;
    bump();
  }

  /// 定时到「本地下一个零点 + 1 秒」再检查(留 1s 余量, 避免边界上仍是昨天)。
  static void _scheduleNextMidnight({DateTime? now}) {
    _timer?.cancel();
    final at = now ?? DateTime.now();
    final next = DateTime(at.year, at.month, at.day + 1);
    var wait = next.difference(at) + const Duration(seconds: 1);
    // Timer 的上限差不多是 2^31 ms(约 24.8 天); 一天一次不会碰到, 但时钟被
    // 拨到很早时 difference 可能异常 —— 兜底成 1 小时后再看, 宁可多查几次。
    if (wait.isNegative || wait > const Duration(hours: 25)) {
      wait = const Duration(hours: 1);
    }
    _timer = Timer(wait, () {
      _sync();
      _scheduleNextMidnight();
    });
  }
}

/// 前后台观察者: 恢复时补一次"是不是跨天了"的检查。
///
/// 手机深睡时 Dart 定时器不保证在零点触发; 用户第二天打开 App 的那一刻恢复,
/// 这里就把旧清单换掉。
class _LifecycleObserver extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    DailyRefresh._sync();
    DailyRefresh._scheduleNextMidnight();
  }
}
