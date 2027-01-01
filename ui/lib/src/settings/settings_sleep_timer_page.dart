import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../layout.dart';
import '../platform.dart' show currentProcessPlatform;
import '../section_header.dart';
import '../sleep_timer.dart';
import '../toast.dart';
import '../i18n/i18n.dart';

/// 设置二级页: 定时关闭(睡眠定时)。
///
/// 只读写 [SleepTimer](生产上是全局 [sleepTimer] 单例): 真正的到点动作由播放侧
/// 接线，本页按同一平台策略显示提示。
Future<void> showSleepTimerPage(
  BuildContext context, {
  TargetPlatform? platform,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => SleepTimerPage(platform: platform)),
  );
}

class SleepTimerPage extends StatelessWidget {
  const SleepTimerPage({super.key, this.timer, this.platform});

  final TargetPlatform? platform;
  bool get _exitsApp =>
      sleepTimerExitFor(platform ?? currentProcessPlatform) !=
      SleepTimerExit.stay;

  /// 测试可注入的状态机; 生产为全局单例。
  final SleepTimer? timer;

  @override
  Widget build(BuildContext context) {
    final state = timer ?? sleepTimer;
    return Scaffold(
      appBar: AppBar(title: Text(_exitsApp ? tr('定时关闭') : tr('定时停止播放'))),
      body: AnimatedBuilder(
        animation: state,
        builder: (context, _) => ListView(
          // 底部 = 呼吸量 + 还没被底部条吃掉的手势区(见 listBottomPadding)
          padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
          children: [
            SectionTitle(tr('停法'), icon: Icons.pause_circle_outline),
            Card(margin: kCardMargin, child: _modeCard(context, state)),
            const SizedBox(height: kSectionGap),
            SectionTitle(tr('时长'), icon: Icons.timer_outlined),
            Card(margin: kCardMargin, child: _presetCard(context, state)),
            const SizedBox(height: kSectionGap),
            SectionTitle(tr('当前状态'), icon: Icons.hourglass_bottom),
            Card(margin: kCardMargin, child: _statusCard(context, state)),
          ],
        ),
      ),
    );
  }

  Widget _modeCard(BuildContext context, SleepTimer state) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: SegmentedButton<SleepTimerMode>(
            key: const Key('sleepTimerModeSegmented'),
            segments: [
              for (final mode in SleepTimerMode.values)
                ButtonSegment(value: mode, label: Text(mode.label)),
            ],
            selected: {state.mode},
            onSelectionChanged: (selection) => state.setMode(selection.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: AdaptiveText(
            state.mode.hint(exitsApp: _exitsApp),
            mode: AdaptiveTextMode.wrap,
            maxLines: 2,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  Widget _presetCard(BuildContext context, SleepTimer state) {
    final activeMinutes = state.active || state.pendingFinish
        ? state.duration?.inMinutes
        : null;
    return Column(
      children: [
        for (final minutes in kSleepTimerPresets) ...[
          if (minutes != kSleepTimerPresets.first) const Divider(height: 1),
          ListTile(
            key: Key('sleepTimerPreset$minutes'),
            title: Text(trArgs('{0} 分钟', <Object?>[minutes])),
            trailing: activeMinutes == minutes ? const Icon(Icons.check) : null,
            onTap: () {
              state.start(duration: Duration(minutes: minutes));
              showToast(
                context,
                _exitsApp
                    ? trArgs('已设置 {0} 分钟后停止播放并退出', <Object?>[minutes])
                    : trArgs('已设置 {0} 分钟后停止播放', <Object?>[minutes]),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _statusCard(BuildContext context, SleepTimer state) {
    final theme = Theme.of(context);
    final remaining = state.remaining;
    final String title;
    final String detail;
    if (state.pendingFinish) {
      title = tr('等当前这首播完');
      detail = _exitsApp
          ? tr('到点后不再续播下一首, 本曲结束即停止播放并退出应用')
          : tr('本曲结束即停止播放，不再续播下一首');
    } else if (remaining != null) {
      title = trArgs('还剩 {0}', <Object?>[sleepTimerRemainingLabel(remaining)]);
      detail = trArgs('{0} · 关闭应用后不保留', <Object?>[
        state.mode.hint(exitsApp: _exitsApp),
      ]);
    } else if (state.fired) {
      title = tr('定时已到点');
      detail = _exitsApp ? tr('已按设置停止播放并退出') : tr('已按设置停止播放');
    } else {
      title = tr('未开启');
      detail = tr('选一个时长即开始计时; 应用关闭后定时不保留');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: Icon(
            remaining == null && !state.pendingFinish
                ? Icons.timer_off_outlined
                : Icons.timer_outlined,
          ),
          title: AdaptiveText(title, mode: AdaptiveTextMode.wrap, maxLines: 1),
          subtitle: AdaptiveText(
            detail,
            mode: AdaptiveTextMode.wrap,
            maxLines: 2,
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (remaining != null || state.pendingFinish)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const Key('sleepTimerCancel'),
                onPressed: () {
                  state.cancel();
                  showToast(
                    context,
                    _exitsApp ? tr('已取消定时关闭') : tr('已取消定时停止播放'),
                  );
                },
                child: Text(tr('取消定时')),
              ),
            ),
          ),
      ],
    );
  }
}
