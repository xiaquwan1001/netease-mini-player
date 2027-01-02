import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/ranking_view.dart';
import 'package:minincm/src/song_actions.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';
import 'support/playback_spy.dart';

rust.PlayRankEntryDto entry(int id, String name, int playCount) =>
    rust.PlayRankEntryDto(
      song: fakeSong(id: id, name: name),
      playCount: BigInt.from(playCount),
      score: BigInt.from(playCount * 10),
    );

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 长标题走跑马灯(无限循环动画)时 pumpAndSettle 永不收敛, 固定推进若干帧
/// 让 FutureBuilder/布局稳定即可(与 queue_sheet_test 同款处理).
Future<void> pumpFrames(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('总排行/当周切换各自取数, 点歌回调整批曲目', (tester) async {
    final periods = <String>[];
    List<rust.SongDto>? played;
    int? playedIndex;
    installPlaybackSpy((songs, index) {
      played = songs;
      playedIndex = index;
    });
    addTearDown(resetPlaybackSpy);

    await tester.pumpWidget(
      host(
        PlayRankingView(
          load: (period) async {
            periods.add(period);
            return period == 'week'
                ? [entry(2, '本周单曲', 7)]
                : [entry(1, '常听单曲', 120), entry(3, '第二首', 80)];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认总量排行
    expect(periods, ['all']);
    expect(find.text('常听单曲'), findsOneWidget);
    expect(find.text('120 次'), findsOneWidget);
    // 听歌排行行左右铺满: 与歌曲行统一 12/4 留白(用户反馈过左右有空隙)
    final rankTile = tester.widget<ListTile>(
      find.ancestor(of: find.text('常听单曲'), matching: find.byType(ListTile)),
    );
    expect(rankTile.contentPadding, kPageRowPadding);
    expect(find.text('1'), findsOneWidget);

    // 切当周
    await tester.tap(find.text('当周'));
    await tester.pumpAndSettle();
    expect(periods, ['all', 'week']);
    expect(find.text('本周单曲'), findsOneWidget);
    expect(find.text('常听单曲'), findsNothing);

    await tester.tap(find.text('本周单曲'));
    expect(played?.single.name, '本周单曲');
    expect(playedIndex, 0);
  });

  testWidgets('整页排行翻页收起周期分段, 反向唤回后可换榜并回到首行', (tester) async {
    await tester.pumpWidget(
      host(
        PlayRankingView(
          load: (period) async => [
            for (var i = 1; i <= 25; i++) entry(i, '$period-$i', 100 - i),
          ],
        ),
      ),
    );
    await pumpFrames(tester);
    final list = find.byType(ListView);
    final before = tester.getRect(list);
    final controls = find.byType(SegmentedButton<String>);
    expect(tester.getTopLeft(controls).dx, kPagePadding);

    await tester.drag(list, const Offset(0, -240));
    await pumpFrames(tester);
    expect(controls, findsNothing);
    expect(tester.getRect(list), tester.getRect(find.byType(PlayRankingView)));

    await tester.drag(list, const Offset(0, 80));
    await pumpFrames(tester);
    expect(tester.getRect(list), before);
    expect(find.text('all-1').hitTestable(), findsNothing);

    await tester.tap(find.text('当周'));
    await pumpFrames(tester);
    expect(find.text('week-1').hitTestable(), findsOneWidget);
    expect(tester.getRect(list), before);
  });

  testWidgets('compact 模式只显示前 5 条 + 查看全部', (tester) async {
    await tester.pumpWidget(
      host(
        PlayRankingView(
          compact: true,
          load: (_) async => [
            for (var i = 1; i <= 8; i++) entry(i, '歌曲$i', 100 - i),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('歌曲5'), findsOneWidget);
    expect(find.text('歌曲6'), findsNothing);

    await tester.tap(find.text('查看全部'));
    await pumpFrames(tester);
    expect(find.text('歌曲6').hitTestable(), findsOneWidget);
    expect(find.text('查看全部').hitTestable(), findsNothing);
  });

  testWidgets('compact 模式的 previewLimit 可调(他人主页传 20)', (tester) async {
    // 20 行在 800x600 的默认视口里会竖向溢出, 加高视口(真实使用是放在
    // 他人主页的 ListView 里, 高度本就无上限)
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(
        PlayRankingView(
          compact: true,
          previewLimit: 20,
          load: (_) async => [
            for (var i = 1; i <= 25; i++) entry(i, '歌曲$i', 100 - i),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('歌曲6'), findsOneWidget);
    expect(find.text('歌曲20'), findsOneWidget);
    expect(find.text('歌曲21'), findsNothing);
  });

  testWidgets('次数为 0 的行不渲染「0 次」(条目本身仍在)', (tester) async {
    await tester.pumpWidget(
      host(
        PlayRankingView(
          load: (_) async => [entry(1, '有次数', 120), entry(2, '上游没给次数', 0)],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('120 次'), findsOneWidget);
    expect(find.text('0 次'), findsNothing);
    expect(find.text('上游没给次数'), findsOneWidget);
  });

  testWidgets('空排行显示提示', (tester) async {
    await tester.pumpWidget(host(PlayRankingView(load: (_) async => const [])));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有听歌记录'), findsOneWidget);
  });

  testWidgets('整页首屏失败: friendlyError + 重试按钮, 重试后出数据', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      host(
        PlayRankingView(
          load: (period) async {
            attempts++;
            if (attempts <= 3) throw Exception('[network] reset');
            return [entry(1, '重试后的歌', 5)];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('网络不稳定'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试后的歌'), findsOneWidget);
    expect(attempts, 4);
  });

  testWidgets('排行行支持行尾 ...、右键与长按打开同一歌曲操作面板', (tester) async {
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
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
        home: Scaffold(
          body: AppActions(
            host: host,
            child: PlayRankingView(load: (_) async => [entry(1, '常听单曲', 120)]),
          ),
        ),
      ),
    );
    await pumpFrames(tester);
    expect(find.byType(SongOverflowButton), findsOneWidget);
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    expect(find.text('收藏到歌单'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.text('常听单曲'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('收藏到歌单'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('常听单曲'));
    await tester.pumpAndSettle();
    expect(find.text('收藏到歌单'), findsOneWidget);
  });

  testWidgets('300dp + 1.25 字号: 有数据不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(
            body: PlayRankingView(
              load: (_) async => [entry(1, '小屏上的第一名歌曲名很长', 999)],
            ),
          ),
        ),
      ),
    );
    // 排行行标题走跑马灯(无限动画), pumpAndSettle 永不收敛 → 固定帧推进.
    await pumpFrames(tester);
    expect(find.text('小屏上的第一名歌曲名很长'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('300dp + 1.25 字号: 错误态不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(
            body: PlayRankingView(load: (_) async => throw Exception(' boom')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Exception'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('300dp + 1.25 字号: 空态不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(body: PlayRankingView(load: (_) async => const [])),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有听歌记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
