import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/mine_view.dart';
import 'package:minincm/src/my_collections_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/section_header.dart';

import 'support/fakes.dart';

// 共享工厂 + 本文件口径(收藏歌单按 5 首 / 主播 2 期电台)。
rust.Playlist playlist(int id, String name) =>
    fakePlaylist(id: id, name: name, trackCount: 5);

rust.PodcastRadio radio(int id, String name) => fakeRadio(id: id, name: name);

rust.AlbumItem album(int id, String name) => rust.AlbumItem(
  id: BigInt.from(id),
  name: name,
  coverUrl: null,
  artist: '艺人',
  trackCount: BigInt.from(10),
);

/// 「我的」页顶部现在有「资料卡 / 我的主页 / 简介 / 我的动态」(需求 1/2),
/// 默认 800x600 视口下下方区块的位置全变了; 需要整体滚动的用例统一放大视口.
void setTallView(
  WidgetTester tester, {
  double width = 420,
  double height = 1400,
}) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
}

Widget pushHost(String label, VoidCallback onTap) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (ctx) => TextButton(onPressed: onTap, child: Text(label)),
    ),
  ),
);

Widget buildMine({required int Function() onLikedLoad}) => MineView(
  loggedIn: true,
  onLogin: () {},
  onOpenAccounts: () {},

  onOpenPlaylist: (_) {},
  onOpenPodcast: (_) {},
  onOpenAlbum: (_) {},
  onOpenRecent: () {},
  onOpenFollows: () async {},
  onOpenFolloweds: () async {},
  onOpenLiked: () {},
  loadLiked: () async {
    onLikedLoad();
    return [fakeSong(id: 1, name: '喜欢的歌')];
  },
  loadProfile: () async => throw Exception('[auth]'),
  loadPlaylists: () async => [
    fakePlaylist(id: 10, special: true),
    playlist(20, '收藏歌单A'),
    playlist(30, '收藏歌单B'),
  ],
  loadPodcasts: () async => [radio(30, '收藏播客A'), radio(20, '收藏播客B')],
  loadAlbums: () async => [album(5, '收藏专辑A')],
  loadRecent: () async => [fakeSong(id: 6, name: '最近听的歌')],
  loadRanking: (_) async => const [],
);

void main() {
  testWidgets('收藏歌单"查看全部"打开整页列表, 点条目回调', (tester) async {
    rust.Playlist? opened;
    await tester.pumpWidget(
      pushHost('open', () {
        showMyPlaylistsPage(
          tester.element(find.text('open')),
          load: () async => [playlist(2, '收藏歌单A'), playlist(3, '收藏歌单B')],
          onOpen: (p) => opened = p,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('收藏的歌单'), findsOneWidget);
    expect(find.text('收藏歌单A'), findsOneWidget);
    expect(find.text('收藏歌单B'), findsOneWidget);

    await tester.tap(find.text('收藏歌单B'));
    expect(opened?.id, BigInt.from(3));
  });

  testWidgets('收藏播客"查看全部"打开整页列表', (tester) async {
    rust.PodcastRadio? opened;
    await tester.pumpWidget(
      pushHost('open', () {
        showMyPodcastsPage(
          tester.element(find.text('open')),
          load: () async => [radio(4, '收藏播客A')],
          onOpen: (r) => opened = r,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('收藏的播客'), findsOneWidget);
    expect(find.text('收藏播客A'), findsOneWidget);
    await tester.tap(find.text('收藏播客A'));
    expect(opened?.id, BigInt.from(4));
  });

  testWidgets('收藏专辑"查看全部"打开整页列表', (tester) async {
    rust.AlbumItem? opened;
    await tester.pumpWidget(
      pushHost('open', () {
        showMyAlbumsPage(
          tester.element(find.text('open')),
          load: () async => [album(5, '收藏专辑A')],
          onOpen: (a) => opened = a,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('收藏的专辑'), findsOneWidget);
    expect(find.text('收藏专辑A'), findsOneWidget);
    await tester.tap(find.text('收藏专辑A'));
    expect(opened?.id, BigInt.from(5));
  });

  testWidgets('区块滚出视野再回来不重新加载(修"上下抽搐")', (tester) async {
    setTallView(tester);
    var likedLoads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: buildMine(onLikedLoad: () => likedLoads++)),
      ),
    );
    await tester.pumpAndSettle();
    expect(likedLoads, 1);

    // 滚到下方让"我喜欢的音乐"离开视口(旧实现会 dispose + 重新 initState)
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 2000));
    await tester.pumpAndSettle();

    expect(find.text('喜欢的歌'), findsOneWidget);
    expect(likedLoads, 1, reason: '区块回到视野应复用已加载数据, 不再转圈');
  });

  testWidgets('收藏歌单和播客的查看全部按类别沿用预览排序，不混入我喜欢', (tester) async {
    setTallView(tester);
    final settings = AppSettings.instance;
    await settings.touchInteraction('playlist', BigInt.from(30), nowMs: 100);
    await settings.touchInteraction('podcast', BigInt.from(20), nowMs: 200);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: buildMine(onLikedLoad: () => 0)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '查看全部'), findsAtLeastNWidgets(4));
    for (final kind in ['歌单', '播客']) {
      final all = find.descendant(
        of: find.widgetWithText(SectionHeader, '收藏的$kind'),
        matching: find.text('查看全部'),
      );
      final a = find.text('收藏${kind}A');
      final b = find.text('收藏${kind}B');
      await tester.ensureVisible(all);
      await tester.pumpAndSettle();
      expect(tester.getCenter(b).dx, lessThan(tester.getCenter(a).dx));
      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '收藏的$kind'), findsOneWidget);
      expect(find.text('我喜欢的音乐'), findsNothing);
      expect(tester.getCenter(b).dy, lessThan(tester.getCenter(a).dy));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(all.hitTestable(), findsOneWidget);
    }
  });

  testWidgets('收藏列表取数失败可重试，下拉刷新后展示空态', (tester) async {
    var loads = 0;
    await tester.pumpWidget(
      pushHost('open', () {
        showMyAlbumsPage(
          tester.element(find.text('open')),
          load: () async {
            loads++;
            if (loads == 1 || loads == 3) throw Exception('[internal]');
            if (loads == 2) return [album(5, '收藏专辑A')];
            return [];
          },
          onOpen: (_) => fail('刷新不应打开专辑'),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('收藏专辑A').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(loads, 3);
    expect(find.text('收藏专辑A'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(loads, 4);
    expect(find.text('还没有收藏专辑(在专辑页点收藏)'), findsOneWidget);
  });
}
