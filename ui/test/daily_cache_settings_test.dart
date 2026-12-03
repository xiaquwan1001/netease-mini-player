// 设置 → 数据与诊断 → 每日推荐缓存(2026-12-01 用户反馈)。
//
// 抱怨原文: 「数据的清理功能入口和可选范围含混不清 —— 不知道清理缓存意味着什么,
// 比如歌曲? 还是本地歌单? 有哪些东西被缓存了? 大小是多少? 而且把保留天数范围
// 缩小时会立刻触发一次清理, 和一个按钮一个职责不符。」
//
// 这里把三件事固定成判据:
// 1) 卡片上直接写清「存了什么 / 哪个账号 / 占多大」;
// 2) 改保留天数**只写设置**, 一个文件都不删;
// 3) 删除只有两颗各司其职的按钮: 按保留天数删过期 / 清空当前账号全部(二次确认)。

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/daily_refresh.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/settings_diagnostics_page.dart';

Directory _accountDir(Directory dataDir) =>
    Directory('${dataDir.path}/cache/daily-playlists/anonymous');

Future<void> _seed(Directory dataDir) async {
  final dir = _accountDir(dataDir);
  await dir.create(recursive: true);
  // 一份很早的 + 一份今天的(内容不重要, 只数文件)
  await File('${dir.path}/2026-01-01.json')
      .writeAsString('{"version":3,"songs":[]}');
  await File('${dir.path}/${DailyRefresh.todayKey()}.json')
      .writeAsString('{"version":3,"songs":[]}');
}

List<String> _dayFiles(Directory dataDir) {
  final dir = _accountDir(dataDir);
  if (!dir.existsSync()) return const [];
  return dir
      .listSync()
      .whereType<File>()
      .map((f) => f.uri.pathSegments.last)
      .where((n) => n.endsWith('.json'))
      .toList()
    ..sort();
}

void main() {
  late Directory dataDir;
  late int keepDays;

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('minincm-cache-settings');
    await _seed(dataDir);
    keepDays = AppSettings.instance.dailyCacheDays;
    await AppSettings.instance.update(dailyCacheDays: 3);
  });

  tearDown(() async {
    await AppSettings.instance.update(dailyCacheDays: keepDays);
    if (dataDir.existsSync()) await dataDir.delete(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: DiagnosticsPage(
          info: rust.InitInfo(
            dataDir: dataDir.path,
            deviceId: 'dev-1',
            loggedIn: false,
            vip: false,
            providers: const [],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('写清了存什么: 只存曲目、不是音频、哪个账号', (tester) async {
    await pumpPage(tester);
    // 范围与内容: 只存曲目(歌单不再落盘), 不含音频/凭据/云端收藏
    expect(find.textContaining('每日推荐的曲目清单'), findsOneWidget);
    expect(find.textContaining('不含歌单'), findsOneWidget);
    expect(find.textContaining('不含音频文件'), findsOneWidget);
    expect(find.textContaining('当前账号: anonymous'), findsOneWidget);
    // 两个删除动作各自说明了范围
    expect(find.text('清理过期缓存'), findsOneWidget);
    expect(find.textContaining('今天的不会删'), findsOneWidget);
    expect(find.text('清空当前账号的全部记录'), findsOneWidget);
  });

  testWidgets('改保留天数只写设置, 不删文件(一控件一职责)', (tester) async {
    await pumpPage(tester);
    final before = _dayFiles(dataDir);
    expect(before, hasLength(2));

    final dropdown = tester.widget<DropdownButton<int>>(
      find.byType(DropdownButton<int>),
    );
    dropdown.onChanged!(0); // 关掉缓存: 以前这一下会顺手把过期文件删掉
    await tester.pumpAndSettle();

    expect(AppSettings.instance.dailyCacheDays, 0);
    expect(_dayFiles(dataDir), before, reason: '改范围不该删除任何文件');
  });

  // 磁盘行为的判据在 daily_cache_test.dart(usage / cleanup / removeSong 都是
  // 纯 Dart 单元用例); testWidgets 跑在 FakeAsync 里, 组件内部的真实文件 I/O
  // 续体不会在 pump 期间跑完, 在这里断磁盘状态只会得到"没变化"的假结论。
}
