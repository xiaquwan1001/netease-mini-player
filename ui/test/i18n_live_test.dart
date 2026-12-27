// i18n-live 回归: 界面文案必须按当前语言实时求值，不能被顶层/static final 缓存。
//
// 历史(2026-12-08 两次同型事故 5d97879 / 1588adf): 顶层/static `final` 只在首次访问时
// 初始化一次，切到英文后分享水印、设置下拉、更新公告、榜单周期等仍停在旧语言。
// 静态面由 tools/check-i18n-live.py 守(每次访问都不得缓存 tr())，这里从运行侧钉住
// 「同一进程内切语言后，这些曾踩坑的公开文案立刻跟随」。
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/i18n/i18n.dart';
import 'package:minincm/src/player_bar.dart' show playModeLabels;
import 'package:minincm/src/queue.dart' show PlayMode;
import 'package:minincm/src/ranking_view.dart' show rankingPeriods;
import 'package:minincm/src/release_notes.dart' show kReleaseHighlights;

void main() {
  setUp(() => I18n.debugSetLanguage('zh'));
  tearDown(() => I18n.debugSetLanguage(null));

  test('同一进程内切语言：曾用 final 缓存的公开文案都跟着变', () {
    expect(rankingPeriods.first.$2, '总排行');
    expect(playModeLabels[PlayMode.repeatAll], '列表循环');
    expect(AppSettings.audioLevels['standard'], '标准');
    expect(AppSettings.loudnessTargets[-23.0], '-23 LUFS(广播)');
    expect(kReleaseHighlights['v0.51.5']!.first, startsWith('修复: Linux 启动后'));

    I18n.debugSetLanguage('en');

    expect(rankingPeriods.first.$2, 'Overall ranking');
    expect(playModeLabels[PlayMode.repeatAll], 'Repeat list');
    expect(AppSettings.audioLevels['standard'], 'Standard');
    expect(AppSettings.loudnessTargets[-23.0], '-23 LUFS (Broadcast)');
    expect(kReleaseHighlights['v0.51.5']!.first, startsWith('Fix: on Linux'));
  });
}
