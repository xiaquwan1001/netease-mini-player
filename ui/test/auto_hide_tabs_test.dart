import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/discover/daily_recommend_page.dart';
import 'package:minincm/src/new_release_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';
import 'support/pump_scaffold.dart';

Widget _dailyPage() => MaterialApp(
  home: DailyRecommendPage(
    loadSongs: () async => [
      for (var i = 0; i < 80; i++) fakeSong(id: i + 1, name: '歌曲 $i'),
    ],
    loadPlaylists: () async => const <rust.Playlist>[],
    loadHistoryDates: () async => const <String>[],
    loadHistorySongs: (_) async => const <rust.SongDto>[],
    onOpenPlaylist: (_) {},
  ),
);

void main() {
  testWidgets('TabBar 随纵向深滚动收起、反向恢复', (tester) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(left: 37, right: 16);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_dailyPage());
    await pumpFrames(tester);
    final tabs = tester.getRect(find.byType(TabBar));
    expect(tabs.left, 37);
    expect(tabs.right, 800 - 16);
    final title = tester.getRect(find.text('每日推荐'));
    final view = find.byType(TabBarView);
    final before = tester.getRect(view);

    await tester.drag(find.text('歌曲 2'), const Offset(0, -180));
    await pumpFrames(tester, frames: 8);
    expect(find.byType(TabBar), findsNothing);
    expect(tester.getRect(view).top, before.top - tabs.height);
    expect(tester.getRect(find.text('每日推荐')), title);

    await tester.drag(find.text('歌曲 4'), const Offset(0, 160));
    await pumpFrames(tester, frames: 8);
    expect(tester.getRect(find.byType(TabBar)), tabs);
    expect(tester.getRect(view), before);
  });

  testWidgets('隐藏时横滑到短/空列表会复位 TabBar', (tester) async {
    await tester.pumpWidget(_dailyPage());
    await pumpFrames(tester);

    await tester.drag(find.text('歌曲 2'), const Offset(0, -180));
    await pumpFrames(tester, frames: 8);
    expect(find.byType(TabBar), findsNothing);

    final view = find.byType(TabBarView);
    await tester.drag(view, Offset(-tester.getSize(view).width * 0.8, 0));
    await tester.pumpAndSettle();
    expect(DefaultTabController.of(tester.element(view)).index, 1);
    expect(find.text('今天没有推荐歌单'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget, reason: '横滑换到空列表也必须显示 TabBar');
  });

  testWidgets('从历史日推长歌单返回只有一天的日期列表时，页签仍可用', (tester) async {
    await pumpScaffold(
      tester,
      DailyRecommendPage(
        initialTab: 2,
        loadSongs: () async => [],
        loadPlaylists: () async => [],
        loadHistoryDates: () async => ['2026-01-01'],
        loadHistorySongs: (_) async => [
          for (var i = 0; i < 40; i++) fakeSong(id: i + 1, name: '历史 $i'),
        ],
        onOpenPlaylist: (_) {},
      ),
    );
    await tester.tap(find.text('2026-01-01'));
    await pumpFrames(tester);
    await tester.drag(find.text('历史 2'), const Offset(0, -180));
    await pumpFrames(tester);
    expect(find.byType(TabBar), findsNothing);
    await tester.tap(find.byTooltip('返回日期列表'));
    await pumpFrames(tester);
    expect(find.text('2026-01-01'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
  });

  testWidgets('新歌地区筛选条随列表收起，换地区复位并重新加载', (tester) async {
    final areas = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: NewReleasePage(
          onOpenAlbum: (_) {},
          onOpenArtist: (_) {},
          loadSongs: (area) async {
            areas.add(area);
            return [
              for (var i = 0; i < 80; i++) fakeSong(id: i + 1, name: '新歌 $i'),
            ];
          },
          loadAlbums: (_) async => const <rust.AlbumItem>[],
        ),
      ),
    );
    await pumpFrames(tester);
    final area = find.text('华语');
    final areaRect = tester.getRect(area);
    expect(find.byType(TabBar), findsOneWidget);
    await tester.drag(find.text('新歌 2'), const Offset(0, -180));
    await pumpFrames(tester, frames: 8);
    expect(find.byType(TabBar), findsNothing);
    expect(area, findsNothing, reason: '地区筛选条也应收起');

    await tester.drag(find.text('新歌 4'), const Offset(0, 160));
    await pumpFrames(tester, frames: 8);
    expect(tester.getRect(area), areaRect);
    await tester.tap(area);
    await pumpFrames(tester);
    expect(areas, ['all', 'zh']);
    expect(tester.getRect(area), areaRect, reason: '换地区应复位筛选条');
  });
}
