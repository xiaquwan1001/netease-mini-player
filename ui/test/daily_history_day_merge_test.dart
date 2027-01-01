// 历史日推「某一天」的曲目来源(2026-12-07 用户反馈「存储错位」)。
//
// 现场: 日期列表里 2026-12-06 那行同时有「本地」标记和「查看这一天的每日推荐
// (含缓存曲目)」副标题, 点进去却只有 2 首 —— 因为页面只信在线接口的结果, 而
// 这个接口会把某天截断(只回 2 首), 本地缓存里那 34 首被整个丢掉。
//
// 判据: 在线在前 + 本地缓存在后按 id 去重合并 ⇒ 本地有的歌不会因为在线截断而
// 消失; 头部副标题要说清"补了多少首", 不能再让列表行和详情页互相矛盾。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/daily_cache.dart' show DailyCacheDay;
import 'package:minincm/src/daily_refresh.dart' show DailyRefresh;
import 'package:minincm/src/discover/history_tab.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

Widget _tab({
  required List<String> dates,
  required Future<List<rust.SongDto>> Function(String date) loadSongs,
  List<DailyCacheDay> localDays = const <DailyCacheDay>[],
}) => MaterialApp(
  home: Scaffold(
    body: HistoryTab(
      loadDates: () async => dates,
      loadSongs: loadSongs,
      loadLocalDays: () async => localDays,
    ),
  ),
);

void main() {
  testWidgets('在线只回 2 首(截断)而本地有 34 首 ⇒ 点进去仍能看到 34 首', (tester) async {
    final local = <rust.SongDto>[
      for (var i = 1; i <= 34; i++) fakeSong(id: i, name: '缓存$i'),
    ];
    await tester.pumpWidget(
      _tab(
        dates: const ['2026-12-06'],
        // 在线接口截断: 只回前两首
        loadSongs: (_) async => [fakeSong(id: 1), fakeSong(id: 2)],
        localDays: [DailyCacheDay(date: '2026-12-06', songs: local)],
      ),
    );
    await tester.pumpAndSettle();

    // 列表行: 在线日期 + 本地标记
    expect(find.text('2026-12-06'), findsOneWidget);
    expect(find.text('本地'), findsOneWidget);

    await tester.tap(find.text('2026-12-06'));
    await tester.pumpAndSettle();

    expect(find.text('2026-12-06 的日推'), findsOneWidget);
    expect(
      find.text('34 首（本地缓存补 32 首）'),
      findsOneWidget,
      reason: '副标题要说明在线 2 首之外补了多少首',
    );
    // 第 3 首起只在本地缓存里, 必须出现在这一天的列表里
    expect(find.text('缓存3'), findsOneWidget);
  });

  testWidgets('在线结果完整时与本地缓存去重, 不重复列同一天', (tester) async {
    final all = <rust.SongDto>[
      for (var i = 1; i <= 6; i++) fakeSong(id: i, name: '歌$i'),
    ];
    await tester.pumpWidget(
      _tab(
        dates: const ['2026-12-05'],
        loadSongs: (_) async => all,
        localDays: [DailyCacheDay(date: '2026-12-05', songs: all)],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026-12-05'));
    await tester.pumpAndSettle();

    expect(find.text('6 首'), findsOneWidget, reason: '同一天的曲目只出一份');
    expect(find.textContaining('歌1'), findsOneWidget);
  });

  testWidgets('纯本地日期仍按缓存展示', (tester) async {
    await tester.pumpWidget(
      _tab(
        dates: const <String>[],
        loadSongs: (_) async => throw StateError('纯本地日期不该联网'),
        localDays: [
          DailyCacheDay(
            date: '2026-12-07',
            songs: [for (var i = 1; i <= 3; i++) fakeSong(id: i)],
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('缓存的每日推荐: 3 首'), findsOneWidget);
    await tester.tap(find.text('2026-12-07'));
    await tester.pumpAndSettle();
    expect(find.text('缓存 3 首'), findsOneWidget);
  });

  testWidgets('某天二级页打开时账号/日推信号变化: 退回日期列表重取', (tester) async {
    addTearDown(DailyRefresh.stop);
    await tester.pumpWidget(
      _tab(
        dates: const ['2026-12-06'],
        loadSongs: (_) async => [fakeSong(id: 1, name: '旧账号歌')],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026-12-06'));
    await tester.pumpAndSettle();
    expect(find.text('2026-12-06 的日推'), findsOneWidget);

    DailyRefresh.bump();
    await tester.pumpAndSettle();
    expect(find.text('2026-12-06 的日推'), findsNothing);
    expect(find.text('2026-12-06'), findsOneWidget, reason: '退回日期列表按新身份重取');
  });
}
