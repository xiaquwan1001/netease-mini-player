// 日推列表的跨天刷新(2026-12-01 用户反馈)。
//
// 症状: 桌面端常年不关 / 手机切后台, 过了零点推荐页仍是**昨天**那份清单;
// 服务端的「不感兴趣」只认当天日推, 对着旧歌点就失败(`code=432`)。
//
// 判据两条:
// 1) 日期键变了才 +1(同一天多次检查不刷新, 首次登记也不刷新);
// 2) `AsyncView.refreshOn` 真的会重新取数(不是只把 notifier 变了)。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/async_view.dart';
import 'package:minincm/src/daily_refresh.dart';
import 'package:minincm/src/discover/history_tab.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

void main() {
  tearDown(DailyRefresh.stop);

  test('同一天不刷新; 跨天刷新一次', () {
    final day1 = DateTime(2026, 12, 1, 23, 30);
    DailyRefresh.checkNow(day1);
    final baseline = DailyRefresh.tick.value;
    expect(DailyRefresh.todayKey(day1), '2026-12-01');

    // 同一天再过一会儿: 不刷新
    DailyRefresh.checkNow(DateTime(2026, 12, 1, 23, 59));
    expect(DailyRefresh.tick.value, baseline, reason: '同一天不该白刷新');

    // 过了零点: 刷新一次
    DailyRefresh.checkNow(DateTime(2026, 12, 2, 0, 1));
    expect(DailyRefresh.tick.value, baseline + 1);

    // 再检查同一天: 不重复
    DailyRefresh.checkNow(DateTime(2026, 12, 2, 9, 0));
    expect(DailyRefresh.tick.value, baseline + 1);
  });

  test('首次登记不算跨天(界面还没建, 没有旧数据要换)', () {
    DailyRefresh.stop();
    final baseline = DailyRefresh.tick.value;
    DailyRefresh.checkNow(DateTime(2026, 12, 1, 8));
    expect(DailyRefresh.tick.value, baseline);
  });

  testWidgets('refreshOn 变化 ⇒ AsyncView 重新取数', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AsyncView<int>(
            load: () async => ++calls,
            refreshOn: DailyRefresh.tick,
            emptyText: '空',
            builder: (context, value, _) => Text('v=$value'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('v=1'), findsOneWidget);

    DailyRefresh.bump();
    await tester.pumpAndSettle();
    expect(calls, 2, reason: '信号变化必须重新取数');
    expect(find.text('v=2'), findsOneWidget);
  });

  testWidgets('refreshOn 为 null 时外部信号不影响其它 AsyncView', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AsyncView<int>(
            load: () async => ++calls,
            emptyText: '空',
            builder: (context, value, _) => Text('v=$value'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    DailyRefresh.bump();
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('历史日推: 跨天/清缓存信号后重新合并本地天', (tester) async {
    // 这一页把本地缓存的"每一天"也列出来: 缓存被清掉或跨天多了一天时,
    // 页面必须跟着重取, 否则还列着已经删掉的那几天。
    var dateCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HistoryTab(
            loadDates: () async {
              dateCalls += 1;
              return const <String>[];
            },
            loadSongs: (date) async => const <rust.SongDto>[],
            loadLocalDays: () async => const [],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(dateCalls, 1);

    DailyRefresh.bump();
    await tester.pump();
    await tester.pump();
    expect(dateCalls, 2, reason: '日推缓存变化后历史列表要重取');
  });
  testWidgets('refreshOn 自动刷新失败时保留旧内容(不把列表打成错误态)', (tester) async {
    // 零点正好离线: 跨天刷新会失败。此时旧清单仍然可看, 不该换成红字。
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AsyncView<int>(
            load: () async {
              calls += 1;
              if (calls > 1) throw Exception('offline');
              return 7;
            },
            refreshOn: DailyRefresh.tick,
            emptyText: '空',
            errorBuilder: (context, error, retry) => Text('error'),
            builder: (context, value, _) => Text('v=$value'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('v=7'), findsOneWidget);

    DailyRefresh.bump();
    await tester.pumpAndSettle();
    expect(calls, 2, reason: '确实重试了一次');
    expect(find.text('v=7'), findsOneWidget, reason: '失败不该把已验证的内容换掉');
    expect(find.text('error'), findsNothing);
  });
}
