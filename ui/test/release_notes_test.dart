import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_meta.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/i18n/i18n.dart';
import 'package:minincm/src/release_notes.dart';
import 'package:minincm/src/settings/changelog_page.dart';
import 'package:minincm/src/settings_view.dart';
import 'package:minincm/src/update_checker.dart';
import 'package:minincm/src/update_dialog.dart';

/// 特性公告(2026-11 用户需求「每次更新的弹窗提示加上特性公告」)。
///
/// 两条消费路径各自锁一边:
/// - 更新前的「发现新版本」弹窗: 列出**当前版本之后**的公告条目 + release 说明;
/// - 更新后的「已更新到 X」弹窗: 只列当前版本这一条(每个版本只弹一次, 由
///   `home/startup.dart` 的 promptWhatsNew 用 AppSettings.announcedVersion 把关)。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    UpdateCheckHost.openUrl = (url) async {};
  });

  test('版本归一化与「比当前新」的条目筛选', () {
    expect(normalizeVersionKey('v0.39.0'), '0.39.0');
    expect(normalizeVersionKey('V0.39.0+90'), '0.39.0');
    expect(normalizeVersionKey(' 0.39.0 '), '0.39.0');
    expect(highlightsFor('0.39.0'), isNotEmpty);
    expect(highlightsFor('v0.39.0'), isNotEmpty);
    expect(highlightsFor('v9.9.9'), isEmpty);

    // 公告表里最新的那一版(发版只改表, 不改本用例)
    final newest =
        (kReleaseHighlights.keys.toList()..sort(compareVersionKeys)).last;

    // 当前版本就是最新: 没有任何"更新后可看"的条目
    expect(highlightsSince(newest), isEmpty);
    // 从更老的版本升级上来: 0.39.0 与最新一版的条目都要列出(旧的在上)
    final since = highlightsSince('v0.38.8');
    expect(since, containsAll(kReleaseHighlights['v0.39.0']!));
    expect(since, containsAll(kReleaseHighlights[newest]!));
    // 条数必须恰好等于"所有比 0.38.8 新的版本"的条目总和: 既不能漏, 也不能把更老的拉进来
    final newerThan0388 = kReleaseHighlights.entries
        .where((e) => compareVersionKeys(e.key, 'v0.38.8') > 0)
        .fold<int>(0, (sum, e) => sum + e.value.length);
    expect(since.length, newerThan0388, reason: '只列比 0.38.8 新的那几版, 不能把更老的也拉进来');
  });

  test('发版必须有日志：当前版本有内容，按语义版本倒序，不列出未来版本', () {
    final history = releaseHistory(kAppVersion);
    expect(
      history.first.key,
      'v$kAppVersion',
      reason: '请在 release_notes.dart 补上本次更新和英文翻译',
    );
    for (final release in history) {
      expect(release.value, isNotEmpty, reason: release.key);
      expect(release.value.every((line) => line.trim().isNotEmpty), isTrue);
    }
    final earlier = releaseHistory('V0.41.10+100');
    expect(earlier.take(2).map((e) => e.key), ['v0.41.10', 'v0.41.9']);
    expect(earlier.last.key, 'v0.1.0');
  });

  testWidgets('关于 → 更新日志: 本地查看、按版本/正文搜索、清空和返回，不触发联网', (tester) async {
    var checks = 0;
    final original = UpdateCheckHost.check;
    addTearDown(() => UpdateCheckHost.check = original);
    UpdateCheckHost.check = (_) async {
      checks++;
      return null;
    };
    await tester.pumpWidget(const MaterialApp(home: AboutSettingsPage()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('更新日志'));
    await tester.tap(find.text('更新日志'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本'), findsOneWidget);
    expect(find.text('v$kAppVersion'), findsOneWidget);
    expect(find.text(highlightsFor(kAppVersion).first), findsOneWidget);

    final search = find.byType(TextField);
    await tester.enterText(search, ' V0.1.0 ');
    await tester.pumpAndSettle();
    expect(find.text('v0.1.0'), findsOneWidget);
    expect(find.text('当前版本'), findsNothing);
    await tester.enterText(search, '共享代理');
    await tester.pumpAndSettle();
    expect(find.text('v0.57.2'), findsOneWidget);
    expect(find.text(highlightsFor('0.57.2').single), findsOneWidget);
    await tester.enterText(search, 'v999.999.999');
    await tester.pumpAndSettle();
    expect(find.text('「v999.999.999」没有匹配结果'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text('当前版本'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('检查更新'), findsOneWidget);
    expect(checks, 0);
  });

  testWidgets('窄屏大字号下可用英文检索历次更新，不截断长正文', (tester) async {
    I18n.debugSetLanguage('en');
    addTearDown(() => I18n.debugSetLanguage(null));
    tester.view.physicalSize = const Size(300, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: const ChangelogPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Changelog'), findsOneWidget);
    expect(find.text('Current version'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'SHARED PROXY');
    await tester.pumpAndSettle();
    expect(find.text('v0.57.2'), findsOneWidget);
    final note = tester.widget<Text>(find.textContaining('shared proxy'));
    expect(note.maxLines, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发现新版本弹窗: 标题 + 新特性公告 + 更新说明都在', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showUpdateDialog(
                ctx,
                const UpdateInfo(
                  latest: 'v0.39.0',
                  current: 'v0.38.8',
                  isNewer: true,
                  notes: '例行修复',
                  downloadUrl: 'https://example.com/a.apk',
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('发现新版本 v0.39.0'), findsOneWidget);
    expect(find.text('新特性公告'), findsOneWidget);
    // 公告条目的第一条(用户语言, 与 GitHub release 正文分开维护)
    expect(find.text(kReleaseHighlights['v0.39.0']!.first), findsOneWidget);
    expect(find.text('更新说明'), findsOneWidget);
    expect(find.text('例行修复'), findsOneWidget);
    // 按钮不被长正文挤掉
    expect(find.text('前往下载'), findsOneWidget);
    expect(find.text('稍后'), findsOneWidget);
  });

  testWidgets('更新后公告弹窗: 知道了按钮紧凑，不挤占正文高度', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showWhatsNewDialog(
                ctx,
                version: '0.61.0',
                highlights: kReleaseHighlights['v0.61.0']!,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final button = find.widgetWithText(TextButton, '知道了');
    expect(button, findsOneWidget);
    expect(tester.getSize(button).height, lessThan(40));
    expect(
      tester.getSize(find.byType(SingleChildScrollView)).height,
      greaterThan(400),
    );
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('知道了'), findsNothing);
  });

  testWidgets('更新后公告弹窗: 「已更新到 X」+ 本版本条目 + 知道了', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showWhatsNewDialog(
                ctx,
                version: kAppVersion,
                highlights: kReleaseHighlights['v0.39.0']!,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('已更新到 $kAppVersion'), findsOneWidget);
    expect(find.text('新特性公告'), findsOneWidget);
    expect(find.text('知道了'), findsOneWidget);
    // 更新后公告没有下载入口(已经装上了)
    expect(find.text('前往下载'), findsNothing);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('已更新到 $kAppVersion'), findsNothing);
  });

  testWidgets('没有公告也没有 release 说明时给兜底文案(不空白)', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: UpdateNotesBody(highlights: <String>[], notes: ''),
        ),
      ),
    );
    expect(find.text('这个版本没有填写更新说明。'), findsOneWidget);
  });

  test('「已公告版本」落盘后不再重复弹(首页启动的判据)', () async {
    // 只测数据面: hadStoredSettings 需要真实 settings.json 存在才算"老用户升级"。
    final settings = AppSettings.instance;
    final dir = await Directory.systemTemp.createTemp('ncm-whats-new');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final keep = settings.announcedVersion;
    settings.announcedVersion = null;
    await settings.load(dir.path);
    await settings.markAnnounced('0.39.0');
    final raw = File('${dir.path}/settings.json').readAsStringSync();
    expect(raw, contains('"announcedVersion":"0.39.0"'));
    await settings.load(dir.path);
    expect(settings.announcedVersion, '0.39.0');
    settings.announcedVersion = keep;
  });
}
