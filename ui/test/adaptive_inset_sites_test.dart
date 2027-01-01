// 两处「裸数字留白」接 AppMetrics 之后的几何锁(只读审计 P1, 2026-12)。
//
// 改造点与语义:
//   · 推荐页根 padding `EdgeInsets.only(top: 8, bottom: 24)` → `pageInsets`(横向 0);
//   · 推荐页 5 处区块间距 `SizedBox(height: 16)` → `sectionGap`;
//   · 歌单详情单列/双列尾部 `SizedBox(height: 24)` → `listBottomBreathing`。
//
// 盯三件事:
//  1. **800dp 锚点**: 上面三处仍等于旧裸数字(8 / 16 / 24) —— golden 的
//     360x800 / 300x640 就压在这条线上, 差 1dp 就是重出基准图;
//  2. **1280dp**: 同三处按 AppMetrics 的 sqrt 曲线放大到 10 / 20 / 30(高屏不再
//     被固定 dp 的留白显得「黑边比内容还多」, 正是改这一处的理由);
//  3. **取值来源护栏**: 这两处不能又把字面量抄回来。推荐页用真实 widget 树断言
//     (根 ListView 的 padding 与子节点里的 SizedBox 高度); 歌单详情尾部 sliver
//     在视口外不参与布局(拿不到 RenderBox), 改为源码护栏 —— 它锁的是"用的是
//     AppMetrics, 不是 24", 数值本身由 1/2 两条纯函数断言保。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/recommend_view.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

/// 推荐页的宿主: 数据全部走假 loader(不联网、不碰 FFI), 只关心壳内的留白。
Widget _recommendPage() => MaterialApp(
  home: Scaffold(
    body: RecommendView(
      loggedIn: true,
      loadDailySongs: () async => [fakeSong(id: 1, name: '每日一歌')],
      loadDailyPlaylists: () async => [fakePlaylist(id: 10, name: '推荐歌单A')],
      loadPodcasts: () async => [fakeRadio(id: 20, name: '推荐播客A')],
      loadFm: () async => [fakeSong(id: 3, name: 'FM 曲')],
      loadStyles: () async => const [rust.StyleTag(id: '1009', name: '粤语流行')],
      loadNewSongs: () async => [fakeSong(id: 30, name: '新歌速递一')],
      loadNewAlbums: () async => [
        rust.AlbumItem(
          id: BigInt.from(40),
          name: '新碟A',
          coverUrl: null,
          artist: '艺人',
          trackCount: BigInt.from(8),
        ),
      ],
      onOpenAlbum: (_) {},
      onOpenNewRelease: () {},

      onOpenPlaylist: (_) {},
      onOpenPodcast: (_) {},
      onHeartMode: () {},
      onOpenDaily: () {},
    ),
  ),
);

/// 固定视口渲染推荐页, 返回根 ListView 的 widget(留白与子节点都从它读)。
Future<ListView> _pumpRecommend(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(_recommendPage());
  // 各区块的假 future 落位 + 长标题跑马灯不收敛 ⇒ 固定帧推进
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }

  // 根列表是 RefreshIndicator 里那一层(区块内部可能还有横滑 ListView)
  final listView = find.descendant(
    of: find.byType(RefreshIndicator),
    matching: find.byType(ListView),
  );
  return tester.widget<ListView>(listView.first);
}

/// 根 ListView 直接子节点里的 SizedBox 高度(区块之间的间距, 顺序即渲染顺序)。
List<double?> _sectionGaps(ListView list) {
  final delegate = list.childrenDelegate as SliverChildListDelegate;
  return [
    for (final child in delegate.children)
      if (child is SizedBox) child.height,
  ];
}

void main() {
  testWidgets('推荐页 @360x800: 根 padding 与 5 处区块间距仍是旧裸数字 8 / 24 / 16', (
    tester,
  ) async {
    final list = await _pumpRecommend(tester, const Size(360, 800));

    expect(
      list.padding,
      const EdgeInsets.fromLTRB(0, 8, 0, 24),
      reason: '800dp 锚点: 顶部 8 / 底部 24 与改造前逐像素一致, 横向 0 是推荐页本来的口径',
    );
    expect(_sectionGaps(list), const [
      16,
      16,
      16,
      16,
      16,
    ], reason: '5 处区块间距在锚点下仍是 16');
  });

  testWidgets('推荐页 @800x1280: 同样两处跟屏高放大到 10 / 30 / 20', (tester) async {
    final list = await _pumpRecommend(tester, const Size(800, 1280));

    expect(
      list.padding,
      const EdgeInsets.fromLTRB(0, 10, 0, 30),
      reason: '高屏: pageTopInset 8→10, listBottomBreathing 24→30(横向仍是 0)',
    );
    expect(_sectionGaps(list), const [
      20,
      20,
      20,
      20,
      20,
    ], reason: '高屏: sectionGap 16→20');
  });

  test('歌单详情尾部呼吸量: 800dp 是旧值 24, 1280dp 放大到 30', () {
    AppMetrics metrics(double height) =>
        AppMetrics.fromMediaQuery(MediaQueryData(size: Size(360, height)));

    expect(
      metrics(800).listBottomBreathing,
      24,
      reason: '锚点值必须与改造前手抄的 24 逐 dp 相同(golden 视口就压在这里)',
    );
    expect(metrics(800).listBottomBreathing, kListBottomBreathing);
    expect(
      metrics(1280).listBottomBreathing,
      30,
      reason: '高屏才放大: 单列/双列末尾不再因为固定 24 显得尾巴被裁',
    );
  });

  test('歌单详情单列/双列尾部已改用 AppMetrics(不再手抄 24)', () {
    final source = File('lib/src/detail/playlist_detail_page.dart')
        .readAsStringSync();

    expect(
      source.contains('SizedBox(height: 24)'),
      isFalse,
      reason: '尾部留白必须走 listBottomBreathing —— 手抄 24 在高屏下会与其它页漂移',
    );
    expect(
      RegExp(r'AppMetrics\.of\(context\)\.listBottomBreathing')
          .allMatches(source)
          .length,
      2,
      reason: '单列与双列两个 body 各一处, 漏一处就是某档窗口仍吃 24',
    );
  });
}
