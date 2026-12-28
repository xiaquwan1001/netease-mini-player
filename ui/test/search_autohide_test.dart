import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/category_bar.dart';
import 'package:minincm/src/nav_autohide.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/search_results.dart';
import 'package:minincm/src/search_suggest.dart';

import 'support/fakes.dart';
import 'support/pump_scaffold.dart' show pumpFrames;

const _navHeight = 64.0;

Widget _host(Widget content) => MaterialApp(
  builder: (_, child) => NavAutoHide(
    content: child!,
    nav: const SizedBox(height: _navHeight),
  ),
  home: Scaffold(body: content),
);

rust.SearchBundleDto _bundle(String prefix) => rust.SearchBundleDto(
  songs: [for (var i = 0; i < 40; i++) fakeSong(id: i, name: '$prefix-s$i')],
  songTotal: BigInt.from(40),
  artists: [
    for (var i = 0; i < 40; i++)
      rust.SearchArtist(
        id: BigInt.from(i),
        name: '$prefix-a$i',
        alias: '',
        albumCount: BigInt.one,
        musicCount: BigInt.one,
      ),
  ],
  albums: [
    for (var i = 0; i < 40; i++)
      rust.SearchAlbum(
        id: BigInt.from(i),
        name: '$prefix-b$i',
        artist: 'artist',
        trackCount: BigInt.one,
      ),
  ],
  playlists: const [],
  podcasts: const [],
  users: const [],
  mvs: const [],
);

Widget _results(rust.SearchBundleDto bundle, {BigInt? playing}) => _host(
  SearchResultsView(
    bundle: bundle,
    liked: <BigInt>{},
    currentTrackId: playing,
    // 生产里每次重建都从 bundle.mvs 重新映射出一份列表。
    mvs: <SearchMv>[],
    onPlaySong: (_) {},
    onOpenArtist: (_) {},
    onOpenAlbum: (_) {},
    onOpenPlaylist: (_) {},
    onOpenPodcast: (_) {},
  ),
);

double _offset(WidgetTester tester, Finder view) => tester
    .state<ScrollableState>(
      find.descendant(of: view, matching: find.byType(Scrollable)).first,
    )
    .position
    .pixels;

Future<void> _drag(WidgetTester tester, Finder view, Offset offset) async {
  await tester.drag(view, offset);
  // 歌名可能有跑马灯, 有界推进动画, 不等所有帧停下。
  await pumpFrames(tester);
}

/// 同一次拖动, 正文的上下边界应分别吃掉分类条和导航; 不到顶也能反向唤回。
Future<void> _checkBothBars(WidgetTester tester, Finder view) async {
  final initial = tester.getRect(view);
  final headerHeight = tester.getSize(find.byType(CategoryBar)).height;
  await _drag(tester, view, const Offset(0, -230));
  final expanded = tester.getRect(view);
  expect(expanded.top, initial.top - headerHeight);
  expect(expanded.bottom, initial.bottom + _navHeight);

  await _drag(tester, view, const Offset(0, 90));
  expect(_offset(tester, view), greaterThan(kNavAutoHideTopSlack));
  expect(tester.getRect(view), initial);
}

void main() {
  testWidgets('单曲: 分类横滑不收起, 纵滑联动底栏, 只在换结果时回顶并展开分类', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bundle = _bundle('A');
    await tester.pumpWidget(_results(bundle));
    final list = find.byType(ListView);
    final initial = tester.getRect(list);
    final songChip = find.widgetWithText(ChoiceChip, '单曲');
    final x = tester.getTopLeft(songChip).dx;
    await _drag(tester, find.byType(CategoryBar), const Offset(-160, 0));
    final scrolledX = tester.getTopLeft(songChip).dx;
    expect(scrolledX, lessThan(x));
    expect(tester.getRect(list), initial);
    await _checkBothBars(tester, list);
    expect(tester.getTopLeft(songChip).dx, scrolledX);

    await _drag(tester, list, const Offset(0, -180));
    final offset = _offset(tester, list);
    await tester.pumpWidget(_results(bundle, playing: BigInt.from(8)));
    expect(tester.getRect(list).top, 0);
    expect(_offset(tester, list), offset);

    await tester.pumpWidget(_results(_bundle('B')));
    expect(tester.getRect(list).top, initial.top);
    expect(_offset(tester, list), 0);
    expect(find.text('B-s0'), findsOneWidget);
  });

  testWidgets('网格: 纵滑联动底栏, 切到同构分类不沿用滚动位置', (tester) async {
    await tester.pumpWidget(_results(_bundle('A')));
    await tester.tap(find.widgetWithText(ChoiceChip, '艺人'));
    await tester.pump();
    final grid = find.byType(GridView);
    final top = tester.getRect(grid).top;
    await _checkBothBars(tester, grid);
    await tester.tap(find.widgetWithText(ChoiceChip, '专辑'));
    await tester.pump();
    expect(_offset(tester, grid), 0);
    expect(find.text('A-b0'), findsOneWidget);

    await _drag(tester, grid, const Offset(0, -180));
    await tester.pumpWidget(_results(_bundle('B')));
    expect(tester.getRect(grid).top, top);
    expect(_offset(tester, grid), 0);
    expect(find.text('B-b0'), findsOneWidget, reason: '保留已选的专辑分类');
  });

  testWidgets('联想: 纵滑联动底栏, 切分类、改关键词及异步换结果均展开并回顶', (tester) async {
    List<rust.SuggestItem> items(String prefix) => [
      for (final kind in ['song', 'artist'])
        for (var i = 0; i < 40; i++)
          rust.SuggestItem(
            kind: kind,
            id: BigInt.from(i),
            title: '$prefix-$kind$i',
            subtitle: '',
          ),
    ];
    Widget panel(String keyword, List<rust.SuggestItem> suggestions) => _host(
      SuggestionPanel(items: suggestions, keyword: keyword, onSelected: (_) {}),
    );

    final first = items('A');
    await tester.pumpWidget(panel('a', first));
    final list = find.byType(ListView);
    final top = tester.getRect(list).top;
    await _checkBothBars(tester, list);
    await tester.tap(find.widgetWithText(ChoiceChip, '艺人 40'));
    await tester.pump();
    expect(_offset(tester, list), 0);
    expect(find.text('A-artist0'), findsOneWidget);

    await _drag(tester, list, const Offset(0, -180));
    final offset = _offset(tester, list);
    await tester.pumpWidget(panel('a', first));
    expect(tester.getRect(list).top, lessThan(top));
    expect(_offset(tester, list), offset, reason: '同一批联想重建不回顶');

    await tester.pumpWidget(panel('ab', first));
    expect(tester.getRect(list).top, top);
    expect(_offset(tester, list), 0);

    await _drag(tester, list, const Offset(0, -180));
    await tester.pumpWidget(panel('ab', items('B')));
    expect(tester.getRect(list).top, top);
    expect(_offset(tester, list), 0);
    expect(find.text('B-artist0'), findsOneWidget);
  });
}
