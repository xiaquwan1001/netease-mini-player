import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_actions.dart';
import 'package:minincm/src/song_tile.dart';

import 'support/fakes.dart';

// 共享工厂 + 歌曲行口径(周杰伦《晴天》4:29)。
rust.SongDto song({
  int id = 1,
  String name = '晴天',
  int fee = 0,
  bool vip = false,
  bool paid = false,
  bool playable = true,
}) => fakeSong(
  id: id,
  name: name,
  artist: '周杰伦',
  album: '叶惠美',
  durationMs: 269000,
  fee: fee,
  vip: vip,
  paid: paid,
  playable: playable,
);

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('无版权曲目: 灰显 + 无版权标, 点击仍回调(由调用方弹提示)', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      host(
        SongTile(
          song: song(playable: false),
          active: false,
          liked: false,
          onTap: () => taps++,
        ),
      ),
    );

    expect(find.text('无版权'), findsOneWidget);
    expect(find.text('VIP'), findsNothing);
    // 名称变灰
    final title = tester.widget<Text>(find.text('晴天'));
    // 不可播 ⇒ 标题色 = theme.colorScheme.outline。
    // 2026-11-22 审计 D4: 原来只断言 isNotNull(恒真), 灰色被删掉/改成别的颜色也能绿。
    final expected = Theme.of(tester.element(find.text('晴天')))
        .colorScheme
        .outline;
    expect(title.style?.color, expected);
    await tester.tap(find.text('晴天'));
    expect(taps, 1);
  });

  testWidgets('VIP 曲目带 VIP 标, 可播曲目不显示无版权', (tester) async {
    await tester.pumpWidget(
      host(
        SongTile(
          song: song(fee: 1, vip: true),
          active: true,
          liked: true,
          onTap: () {},
        ),
      ),
    );
    expect(find.text('VIP'), findsOneWidget);
    expect(find.text('无版权'), findsNothing);
    expect(find.byIcon(Icons.favorite), findsOneWidget);
  });

  testWidgets('红心跟在歌名后面(不做 leading, 保证歌名左对齐)', (tester) async {
    await tester.pumpWidget(
      host(
        Column(
          children: [
            SongTile(
              song: song(id: 1, name: '普通歌曲'),
              active: false,
              liked: false,
              onTap: () {},
            ),
            SongTile(
              song: song(id: 2, name: '已收藏歌曲'),
              active: false,
              liked: true,
              onTap: () {},
            ),
          ],
        ),
      ),
    );
    final plain = tester.getTopLeft(find.text('普通歌曲'));
    final likedName = tester.getTopLeft(find.text('已收藏歌曲'));
    // 两行歌名左边界一致(红心不再是 leading)
    expect(likedName.dx, plain.dx);
    // 红心在歌名右侧
    final heart = tester.getTopLeft(find.byIcon(Icons.favorite));
    expect(heart.dx, greaterThan(likedName.dx));
  });

  testWidgets('付费专辑显示 付费, 会员与非会员标不重复', (tester) async {
    await tester.pumpWidget(
      host(
        SongTile(
          song: song(fee: 4, paid: true),
          active: false,
          liked: false,
          onTap: () {},
        ),
      ),
    );
    expect(find.text('付费'), findsOneWidget);
    expect(find.text('VIP'), findsNothing);
  });

  testWidgets('300dp 窄屏: VIP 标必须可见(徽标固定宽度, 不会被歌名挤掉)', (tester) async {
    tester.view.physicalSize = const Size(300, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: child!,
        ),
        home: Scaffold(
          body: SongTile(
            song: song(fee: 1, vip: true),
            active: false,
            liked: true,
            onTap: () {},
            onToggleLike: () {},
            onMenu: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('VIP'), findsOneWidget, reason: '用户反馈歌曲行看不到 VIP 标记');
  });

  testWidgets('300dp + 1.25 字号不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: child!,
        ),
        home: Scaffold(
          body: SongTile(
            song: song(name: '一个特别长的歌曲名字用来挤窄屏布局'),
            active: true,
            liked: true,
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  // v0.7.2: 用户要求徽标位置与推荐页/歌单页统一 —— 在歌名之后, 不在艺人之前。
  testWidgets('VIP 标在歌名之后(与推荐页一致), 不在艺人行', (tester) async {
    await tester.pumpWidget(
      host(
        SongTile(
          song: song(fee: 1, vip: true),
          active: false,
          liked: true,
          onTap: () {},
          onToggleLike: () {},
          onMenu: () {},
        ),
      ),
    );
    final nameRect = tester.getRect(find.text('晴天'));
    final vipRect = tester.getRect(find.text('VIP'));
    final artistRect = tester.getRect(find.text('周杰伦 · 叶惠美'));
    expect(vipRect.left, greaterThan(nameRect.left), reason: 'VIP 标应在歌名右侧');
    expect(
      (vipRect.center.dy - nameRect.center.dy).abs(),
      lessThan(8),
      reason: 'VIP 标应与歌名同一行',
    );
    expect(
      (vipRect.center.dy - artistRect.center.dy).abs(),
      greaterThan(4),
      reason: 'VIP 标不应再出现在艺人那一行',
    );
  });

  testWidgets('歌曲行左右留白收到页面线 12/4(把横向空间让给文字)', (tester) async {
    await tester.pumpWidget(
      host(
        SongTile(
          song: song(name: '需要更多横向空间的歌名'),
          active: false,
          liked: false,
          onTap: () {},
          onMenu: () {},
        ),
      ),
    );
    final tile = tester.widget<ListTile>(find.byType(ListTile));
    expect(
      tile.contentPadding,
      kPageRowPadding,
      reason: '默认 16+16 会白白吃掉 32dp; 整页铺满的歌曲行与页面标题线共线(12/4)',
    );
    // 歌名那块文字区域必须占到行宽的绝大部分
    final nameBox = tester.renderObject<RenderBox>(find.text('需要更多横向空间的歌名'));
    expect(nameBox.size.width, greaterThan(120));
  });

  testWidgets('搜索行与普通歌曲行的红心失败均有提示, 不泄漏异步异常', (tester) async {
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async => throw StateError('offline'),
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
    );
    for (final row in [
      SongTile(song: song(id: 1), liked: false, onTap: () {}),
      SongRow.cardPreview(song: song(id: 2), onTap: () {}),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          home: AppActions(
            host: host,
            child: Scaffold(body: row),
          ),
        ),
      );
      await tester.tap(find.byTooltip('喜欢'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('收藏失败'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  // 2026-12-14 回归: 推荐/专辑/艺人/日推等页的 SongRow(不逐个传 liked/onToggleLike)
  // 之前红心全丢 —— 已收藏的歌必须能看到实心红心, 且点它走全局动作宿主。
  testWidgets('SongRow 未显式传 liked/onToggleLike 时退到 AppActions 宿主红心', (
    tester,
  ) async {
    final likedId = BigInt.from(1);
    final toggled = <rust.SongDto>[];
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (id) => id == likedId,
      toggleLike: (s) async => toggled.add(s),
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AppActions(
          host: host,
          child: Scaffold(
            body: Column(
              children: [
                SongRow(
                  song: song(id: 1, name: '已收藏'),
                  onTap: () {},
                ),
                SongRow(
                  song: song(id: 2, name: '未收藏'),
                  onTap: () {},
                ),
                SongRow.cardPreview(
                  song: song(id: 1, name: '推荐页已收藏'),
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // id=1 与 id=3 实心, id=2 空心
    expect(find.byIcon(Icons.favorite), findsNWidgets(2));
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);

    await tester.tap(find.byTooltip('取消喜欢').first);
    await tester.pump();
    expect(
      toggled.single.id,
      BigInt.from(1),
      reason: '点红心应走 AppActions.toggleLike',
    );
  });
}
