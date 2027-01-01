// 列表底部留白与播放条 inset 归属(2026-11-28 页面内相互作用审计 P2-7)。
//
// 口径(见 lib/src/app_shell.dart 的 `_PlayerBarChrome` 与 lib/src/layout.dart 的
// `listBottomPadding`):
//   · 屏幕底边的系统手势区由**根布局的常驻底部条**吃: 底部条在场时壳层把 body 的
//     底部 inset 剥掉 ⇒ 页面里 `viewPaddingOf().bottom` 只剩"自己还得留多少" = 0;
//   · 没有底部条(冷启动没播歌 / 键盘弹起)时没人吃 ⇒ 页面读到手势区高度, 三键导航
//     (48)下最后一行也不会被系统按钮压住。
//
// 断言的是实际渲染矩形: 滚到底后「末行底边」到「列表视口底边」的距离 = 底部留白。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_shell.dart'
    show PlayerBarHost, playerBarActions, playerBarData, playerBarSlot;
import 'package:minincm/src/layout.dart' show kPageInsets, listBottomPadding;
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/player_bar.dart';

const double _breathing = 24; // listBottomPadding 的呼吸量
const double _screenHeight = 800;

/// 整页滚动列表: 底部留白按 listBottomPadding 算(与那 5 个整页列表同口径)。
class _ProbeListPage extends StatelessWidget {
  const _ProbeListPage();

  @override
  Widget build(BuildContext context) => ListView.builder(
    padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
    itemCount: 30,
    itemBuilder: (context, i) => SizedBox(
      height: 56,
      child: Text('第 $i 行', textDirection: TextDirection.ltr),
    ),
  );
}

void main() {
  setUp(() {
    playerBarActions.value = PlayerBarActions(
      onSeekStart: (_) {},
      onSeekChanging: (_) {},
      onSeekEnd: (_) {},
      onToggleLyrics: () {},
      onOpenDetail: () {},
      onToggleLike: () {},
      onCycleMode: () {},
      onOpenQueue: () {},
      onToggle: () {},
      onPrevious: () {},
      onNext: () {},
    );
  });

  tearDown(() {
    playerBarSlot.value = null;
    playerBarData.value = null;
    playerBarActions.value = null;
  });

  /// [withBar] = 有歌在播(底部条在场); [gesture] = 系统底部手势区(三键导航 48 / 手势 24)。
  Future<void> pump(
    WidgetTester tester, {
    required bool withBar,
    required double gesture,
  }) async {
    tester.view.physicalSize = const Size(400, _screenHeight);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    playerBarData.value = withBar
        ? PlayerBarData(
            player: PlayerView(
              playing: true,
              positionMs: BigInt.from(30000),
              durationMs: BigInt.from(200000),
              volume: 1.0,
            ),
            current: null,
            liked: false,
            queueIndex: 1,
            queueLength: 1,
            dragMax: null,
            dragMs: null,
          )
        : null;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQueryData(
            size: const Size(400, _screenHeight),
            padding: EdgeInsets.only(bottom: gesture),
            viewPadding: EdgeInsets.only(bottom: gesture),
          ),
          child: PlayerBarHost(content: child ?? const SizedBox.shrink()),
        ),
        home: const Scaffold(body: _ProbeListPage()),
      ),
    );
    await tester.pumpAndSettle();
    // 滚到底: 末行底边与视口底边之差就是真实的底部留白
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
  }

  /// 末行底边到列表(视口)底边的距离。
  double lastRowGap(WidgetTester tester) {
    final row = tester.getRect(find.text('第 29 行'));
    return tester.getRect(find.byType(ListView)).bottom - row.bottom;
  }

  testWidgets('有播放条 + 手势区 24: 列表底部留白 = 24(不与播放条双算)', (tester) async {
    await pump(tester, withBar: true, gesture: 24);

    expect(find.byType(MiniPlayerBar), findsOneWidget, reason: '有数据就该有播放条');
    final gap = lastRowGap(tester);
    expect(
      gap,
      _breathing,
      reason: '底部条已经吃掉手势区, 页面只该留呼吸量; 48/72 说明 inset 被算了两次',
    );
    // 末行与播放条顶边之间只剩呼吸量
    final barTop = tester.getRect(find.byType(MiniPlayerBar)).top;
    expect(tester.getRect(find.byType(ListView)).bottom, barTop);
  });

  testWidgets('无播放条 + 三键导航(48): 末行不被手势区压住', (tester) async {
    await pump(tester, withBar: false, gesture: 48);

    expect(find.byType(MiniPlayerBar), findsNothing, reason: '没播歌就没有底部条');
    final list = tester.getRect(find.byType(ListView));
    expect(list.bottom, _screenHeight, reason: '没有底部条 ⇒ 列表铺到屏幕底边');
    final gap = lastRowGap(tester);
    expect(gap, _breathing + 48, reason: '没人吃手势区 ⇒ 页面必须自己让出 48, 否则末行被系统按钮盖住');
    // 末行整行都在手势区之上(不是因为留白够大而已: 直接比高度)
    final row = tester.getRect(find.text('第 29 行'));
    expect(row.bottom, lessThan(_screenHeight - 48), reason: '末行不能落进手势区');
  });
}
