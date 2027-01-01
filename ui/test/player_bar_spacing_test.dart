// 常驻播放条的横向口径: 窄屏(手机预算) / 宽屏(桌面窗口+平板)两档留白与控件间隔.
//
// 背景(2026-11-18 用户反馈「播放条控件挤在右下角, 间距不自然」): 同一份 Dart 代码
// 在手机(360dp)上紧凑排得下, 到 Linux 桌面窗口(默认 1280x720)上就变成左右留白仍
// 只有 4dp、六个控件零间隔贴成一坨压在窗口右下角, 与左边的歌名之间一大片空白.
// 根因是播放条只有「手机预算」一档排版, 没有宽度断点.
//
// 修法见 layout.dart「常驻播放条的横向口径」: 宽度 >= kPlayerBarRoomyWidth 时
// 左右留白改用 kPagePadding(12), 控件之间插入 kRowTitleGap(8); 窄屏留白仍是
// kPlayerBarEdgeInset = 4(改成 12 会把信息行挤到 0).
//
// 窄档的控件**间隔**口径 2026-11-26 换过一次(用户反馈「封面与按钮之间一大片空白、
// 播放键偏右」): 以前是「封面 + Spacer + 控件贴右零间隔」, 现在是 **7 个等宽槽位**
// (封面/红心/上一首/播放/下一首/播放顺序/队列), 槽内居中 ⇒ 相邻槽位中心间距全等且
// 等于槽宽, 播放键(第 4 个)中心严格落在播放条水平中心. 所以窄屏这一档的断言从
// 「控件贴排(间隔 <= 4)」改成「槽位等宽且紧贴」.
//
// 断言口径:
//   · 宽屏: 左右留白都 == kPagePadding, 相邻控件间隔全等 == kRowTitleGap,
//     左侧信息块与右侧控件之间留白 >= kRowTitleGap, 新顺序(红心/顺序前移、队列最右);
//   · 窄屏(300dp + 1.25 字号, 项目最严口径): 不溢出(无 RenderFlex overflow),
//     留白仍是手机预算的 kPlayerBarEdgeInset(没有偷偷变宽), 7 个等宽槽位, 新顺序.
//   窄档的居中/中心间距详细几何断言在 player_bar_layout_order_test.dart.

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderBox, RenderFlex;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/player_bar.dart';
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

PlayerBarData _data() => PlayerBarData(
  player: PlayerView(
    playing: true,
    positionMs: BigInt.from(30 * 1000),
    durationMs: BigInt.from(200 * 1000),
    volume: 1.0,
  ),
  // 长歌名 + VIP: 让信息行在窄屏上真的会被挤(验证 ellipsis 而不是溢出)
  current: rust.SongDto(
    id: BigInt.one,
    name: '一首很长很长的歌名用来验证窄屏降级不溢出',
    artist: '某位名字也不短的艺人',
    artistId: BigInt.one,
    album: '专辑',
    albumId: BigInt.one,
    coverUrl: null,
    durationMs: BigInt.from(200 * 1000),
    fee: 0,
    vip: true,
    paid: false,
    playable: true,
  ),
  liked: false,
  queueIndex: 3,
  queueLength: 12,
  dragMax: null,
  dragMs: null,
);

PlayerBarActions _actions() => PlayerBarActions(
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

Future<void> _pump(
  WidgetTester tester, {
  required double width,
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = Size(width, 240);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 240),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MiniPlayerBar(
              data: _data(),
              actions: _actions(),
              absorbBottomInset: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// 播放条「信息行」(封面 + 歌名 + 控件)那一个 Row 的矩形: 它的左右边界就是
/// 播放条自己的横向留白之后的内容区(外层 Padding 的可见结果), 比量封面更准
/// (封面内部还有自己的 8dp 左内边距).
Rect _rowRect(WidgetTester tester) => tester.getRect(
  find
      .ancestor(of: find.byType(IconButton).first, matching: find.byType(Row))
      .first,
);

/// 播放条控件(红心/上一首/播放/下一首/播放顺序/队列, 宽档还有音量)的点击区矩形, 按行内顺序.
List<Rect> _controlRects(WidgetTester tester) => [
  for (final e in tester.elementList(find.byType(IconButton)))
    tester.getRect(find.byWidget(e.widget)),
];

/// 新顺序口径(左→右): 红心 → 上一首 → 播放/暂停 → 下一首 → 播放顺序 → 播放队列.
/// 窄/宽两档共用同一个顺序(2026-11-26 用户口径: 播放键居中、左右是切歌、最右是列表;
/// 红心与播放顺序被拆到播放键两侧, 见 player_bar.dart 的 `compactSlots`).
/// 数据里 playing=true, 所以播放键的 tooltip 是「暂停」.
const List<String> _orderTooltips = [
  '喜欢',
  '上一首',
  '暂停',
  '下一首',
  '播放顺序: 列表循环',
  '播放队列',
];

/// 控件行那一个 RenderFlex(子节点最多的**横排** Flex) —— 窄档它的 children 就是槽位.
RenderFlex _controlsFlex(WidgetTester tester) {
  RenderFlex? best;
  var bestN = 0;
  for (final r in tester.allRenderObjects) {
    if (r is! RenderFlex || r.direction != Axis.horizontal) continue;
    var n = 0;
    for (var c = r.firstChild; c != null; c = r.childAfter(c)) {
      n++;
    }
    if (n > bestN) {
      bestN = n;
      best = r;
    }
  }
  return best!;
}

/// 控件行 children 的矩形(窄档 = 7 个等宽槽位矩形).
List<Rect> _slotRects(WidgetTester tester) {
  final flex = _controlsFlex(tester);
  return [
    for (var c = flex.firstChild; c != null; c = flex.childAfter(c))
      () {
        final ro = c as RenderBox;
        final p = ro.localToGlobal(Offset.zero);
        return Rect.fromLTWH(p.dx, p.dy, ro.size.width, ro.size.height);
      }(),
  ];
}

void main() {
  testWidgets('宽屏(1280): 左右留白按 kPagePadding, 控件间隔全等且不贴边', (tester) async {
    const width = 1280.0;
    await _pump(tester, width: width);

    final bar = tester.getRect(find.byType(MiniPlayerBar));
    final row = _rowRect(tester);
    final cover = tester.getRect(find.byType(CoverArt));
    final controls = _controlRects(tester);
    // 宽档多一个音量入口(2026-11-26: 桌面/平板在播放条上调精细音量), 其余 6 个不变
    expect(
      controls.length,
      7,
      reason: '播放条右侧控件数变了(红心/上一首/播放/下一首/播放顺序/队列 + 宽档的音量)',
    );

    // 1) 左右都不贴窗口边: 以前左右留白只有 4dp, 肉眼看就是压在右下角.
    expect(
      row.left - bar.left,
      moreOrLessEquals(kPagePadding, epsilon: 0.01),
      reason: '左侧留白没有按宽屏口径(kPagePadding)',
    );
    expect(
      bar.right - row.right,
      moreOrLessEquals(kPagePadding, epsilon: 0.01),
      reason: '右侧留白没有按宽屏口径(kPagePadding)',
    );

    // 2) 控件之间间距一致: 相邻间隔全等 == kRowTitleGap(以前是 0, 六个控件挤成一片).
    for (var i = 1; i < controls.length; i++) {
      expect(
        controls[i].left - controls[i - 1].right,
        moreOrLessEquals(kRowTitleGap, epsilon: 0.01),
        reason: '第 $i 个与第 ${i + 1} 个控件之间的间隔不是 kRowTitleGap',
      );
    }

    // 4) 新顺序(中/宽档与窄档共用): 红心 → 上一首 → 播放 → 下一首 → 播放顺序 → 队列.
    //    红心在左、播放顺序靠到队列前(队列仍是最后一个常规控件, 宽档音量在其后).
    for (var i = 0; i + 1 < _orderTooltips.length; i++) {
      expect(
        controls[i].center.dx,
        lessThan(controls[i + 1].center.dx),
        reason:
            '顺序变了: ${_orderTooltips[i]} 应在 ${_orderTooltips[i + 1]} 左边(新口径: 红心/顺序前移)',
      );
    }
    expect(
      controls.last.center.dx,
      greaterThan(tester.getRect(find.byTooltip('播放队列')).center.dx),
      reason: '宽档音量在队列之后(队列仍是最后一个常规控件)',
    );

    // 3) 两侧之间留白: 左侧信息块(封面)与右侧控件组之间 >= kRowTitleGap.
    expect(
      controls.first.left - cover.right,
      greaterThanOrEqualTo(kRowTitleGap),
      reason: '左侧信息与右侧控件之间没有留白',
    );

    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏(300dp + 1.25 字号): 不溢出, 留白仍是手机预算', (tester) async {
    const width = 300.0;
    await _pump(tester, width: width, textScale: 1.25);

    final bar = tester.getRect(find.byType(MiniPlayerBar));
    final row = _rowRect(tester);

    // 手机预算不变: 左右留白仍是 4(改成 12 会把信息行挤到 0)
    expect(
      row.left - bar.left,
      moreOrLessEquals(kPlayerBarEdgeInset, epsilon: 0.01),
      reason: '窄屏留白被改宽了(300dp 上信息行会归零)',
    );
    expect(
      bar.right - row.right,
      moreOrLessEquals(kPlayerBarEdgeInset, epsilon: 0.01),
      reason: '窄屏右留白被改宽了(300dp 上信息行会归零)',
    );
    // 窄屏新口径(2026-11-26): 不再“封面 + Spacer + 控件贴右零间隔”, 而是 7 个等宽
    // 槽位, 所以这里断言**槽位等宽且相互紧贴**(均匀性由均分给出, 而不是插间隔 widget),
    // 并钉住新顺序(红心在左、播放顺序靠到队列前, 队列仍在最右)。
    final slots = _slotRects(tester);
    expect(
      slots.length,
      7,
      reason: '窄档控件行应当是 7 个等宽槽位(封面/红心/上一首/播放/下一首/播放顺序/队列)',
    );
    for (var i = 1; i < slots.length; i++) {
      expect(
        slots[i].width,
        moreOrLessEquals(slots.first.width, epsilon: 0.01),
        reason: '第 ${i + 1} 个槽位与第 1 个不等宽 ⇒ 不可能均匀等距',
      );
      expect(
        slots[i].left - slots[i - 1].right,
        lessThanOrEqualTo(0.01),
        reason: '槽位之间不允许再插额外间隔 widget(均匀性由均分给出)',
      );
    }
    // 新顺序: 6 个按钮中心仍按新口径从左到右递进(队列最右)
    for (var i = 0; i + 1 < _orderTooltips.length; i++) {
      final a = tester.getRect(find.byTooltip(_orderTooltips[i])).center.dx;
      final b = tester.getRect(find.byTooltip(_orderTooltips[i + 1])).center.dx;
      expect(
        a,
        lessThan(b),
        reason: '${_orderTooltips[i]} 应在 ${_orderTooltips[i + 1]} 左边',
      );
    }
    // 行内不溢出: 最后一个槽位仍在播放条内(300dp 全宽的窄屏上不允许压到边界外)
    expect(slots.last.right, lessThanOrEqualTo(bar.right + 0.01));
    expect(tester.takeException(), isNull, reason: '窄屏 + 1.25 字号下播放条行内溢出');
  });
}
