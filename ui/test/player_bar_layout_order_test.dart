// 常驻播放条窄档(手机竖屏)的**槽位几何**: 顺序 + 均匀等距 + 播放键居中 + 进度条盒高。
//
// 背景(2026-11-26 用户截图, 手机竖屏): 原来那一排是「封面 → Spacer → 红心 → 播放顺序
// → 上一首 → 播放 → 下一首 → 队列」, 封面与右侧按钮之间是一大片没有口径的空白, 播放键
// 被推到偏右。用户三条要求:
//   A. 封面与各操作按钮**均匀等距**, 不留浪费的空白;
//   B. 顺序改成(左→右)封面 / 红心 / 上一首 / 播放暂停 / 下一首 / 播放顺序 / 播放队列,
//      即「播放键居中, 左右是切歌, 最右是播放列表」。7 个元素里播放键必须是第 4 个
//      才能严格居中 ⇒ 多出来的两个按钮被拆到两侧(红心在左、播放顺序在队列前)。
//   C. 进度条轨道只有 2dp 却占 48dp 高的盒子(「目测高度只有占用高度的 1/3」)
//      ⇒ kProgressHitHeight 48 → 32。
//
// 实现口径(见 player_bar.dart 的 `MiniPlayerBar._barSlot` / layout.dart 的
// 「常驻播放条的横向口径」): 窄档整行 = 7 个 `Expanded(flex: 1)` 等宽槽位, 元素在槽内
// 居中 ⇒ 槽宽相等 ⇒ 相邻中心间距全等; 播放键是第 4 个 ⇒ 中心就是播放条水平中心。
//
// 断言方式说明: 槽位矩形直接取控件行那个 RenderFlex 的 children(= 7 个 Expanded 的
// RenderBox), 而不是 IconButton 的矩形 —— 按钮本体宽 34/38 是既有触控口径(见 _barIcon),
// 它只是**居中放在**槽位里, 量它量不出「槽位是否等宽」。

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderBox, RenderFlex;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/player_bar.dart';
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

/// 窄档 7 个槽位的预期顺序(左→右)。第 1 个是封面(非 IconButton), 其余 6 个的
/// tooltip 就是下面这几个字符串(数据里 playing=true ⇒ 播放键 tooltip 是「暂停」)。
const List<String> _slotTooltips = [
  '喜欢',
  '上一首',
  '暂停',
  '下一首',
  '播放顺序: 列表循环',
  '播放队列',
];

PlayerBarData _data() => PlayerBarData(
  player: PlayerView(
    playing: true,
    positionMs: BigInt.from(30 * 1000),
    durationMs: BigInt.from(200 * 1000),
    volume: 1.0,
  ),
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
  tester.view.physicalSize = Size(width, 400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 400),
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

/// 播放/暂停键的**命中矩形** —— 用图标认, 不用 tooltip 也不用序号。
///
/// 为什么不用现成的量法(都实测踩过):
///   · `tester.getRect(find.byTooltip('暂停'))` —— 命中的是 IconButton **内部**的
///     `Tooltip` 元素, 盒只包住「图标 + 内边距」, 不是可点范围;
///   · tooltip 文案本身会随播放状态在「播放/暂停」之间切;
///   · 序号: 窄档 7 个槽位里播放键是 index 3, 但 6 个 IconButton 里它也是 index 3
///     —— 两个 3 来源不同, 极易数错(实现时真的错过一次)。
/// 播放键的图标(`pause_circle` / `play_circle`, 38dp)在全条里唯一, 于是:
/// 图标元素 → 往上找最近的 `IconButton` → 再往上找第一个 `_RenderInputPadding`
/// (Material 把命中层包在按钮**外面**, 往下走只会撞进 InkWell/Semantics 的内层盒)。
Rect _playButtonHitRect(WidgetTester tester, {required bool playing}) {
  // 播放键图标在全条里唯一(pause_circle / play_circle, 38dp)。
  final iconElement = tester.element(
    find.byIcon(playing ? Icons.pause_circle : Icons.play_circle),
  );
  Element? button;
  iconElement.visitAncestorElements((a) {
    if (a.widget is IconButton) {
      button = a;
      return false;
    }
    return true;
  });
  if (button == null) throw StateError('播放键图标不在 IconButton 里');
  debugPrint(
    'ZZELEM identity=${identityHashCode(button)} ${button.runtimeType}',
  );
  final ro = button!.renderObject! as RenderBox;
  final p = ro.localToGlobal(Offset.zero);
  final r = Rect.fromLTWH(p.dx, p.dy, ro.size.width, ro.size.height);
  return r;
}

/// 控件行那一个 RenderFlex = 子节点最多的**横排** Flex(窄档它的 children 就是 7 个槽位)。
/// 窄档控件行那一个 `Row` 的 RenderBox。
///
/// **从播放键图标往上走**找到的第一个横排 `RenderFlex` 就是控件行, 不是「children
/// 最多的那个横排 Flex」—— 后者会在别的档位/别的文件状态下挑到音量行或信息行,
/// 于是「槽位」和「按钮」量的根本不是同一排(实现时踩过: 一个说播放键在 150,
/// 另一个说在 191.7, 差的正好是一整槽)。
RenderFlex _controlsFlex(WidgetTester tester) {
  final iconElement = tester.element(find.byIcon(Icons.pause_circle));
  RenderFlex? row;

  iconElement.visitAncestorElements((a) {
    final ro = a.renderObject;
    if (ro is RenderFlex && ro.direction == Axis.horizontal) {
      row = ro;
      return false;
    }
    return true;
  });
  if (row == null) throw StateError('播放键图标不在任何横排 Flex 里');
  return row!;
}

/// 控件行 children 的全局矩形 = 窄档的 7 个槽位矩形(左→右)。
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
  // 用户要求的三项验收, 全在 300dp + 1.625 字号(项目最严口径)这一组里钉死。
  for (final textScale in const [1.0, 1.25, 1.625]) {
    testWidgets('窄档(300dp × 字号 $textScale): 顺序 = 封面/红心/上一首/播放/下一首/播放顺序/队列', (
      tester,
    ) async {
      await _pump(tester, width: 300, textScale: textScale);

      final slots = _slotRects(tester);
      expect(slots.length, 7, reason: '窄档必须是 7 个等宽槽位(封面 + 6 个按钮), 少一个就是排版分叉了');

      // ① 顺序: 槽位 0 是封面, 槽位 1..6 依次是那 6 个 tooltip。
      final cover = tester.getRect(find.byType(CoverArt));
      // 封面图形落在第 1 个槽位内(左右都不越界)
      expect(
        cover.left,
        greaterThanOrEqualTo(slots[0].left - 0.01),
        reason: '封面跑到第 1 个槽位左边了',
      );
      expect(
        cover.right,
        lessThanOrEqualTo(slots[0].right + 0.01),
        reason: '封面被裁切/跑到红心里了',
      );
      var prevCenter = cover.center.dx;
      for (var i = 0; i < _slotTooltips.length; i++) {
        final r = tester.getRect(find.byTooltip(_slotTooltips[i]));
        expect(
          r.center.dx,
          greaterThan(prevCenter),
          reason: '${_slotTooltips[i]} 不在前一个元素的右边(顺序变了)',
        );
        // 按钮本体在**自己那一个**槽位里(而不是跑到别的槽位)
        expect(
          r.center.dx,
          inInclusiveRange(slots[i + 1].left - 0.01, slots[i + 1].right + 0.01),
          reason: '${_slotTooltips[i]} 不在第 ${i + 2} 个槽位里',
        );
        prevCenter = r.center.dx;
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄档(300dp × 字号 $textScale): 播放键中心与播放条水平中心偏差 <= 1.5dp', (
      tester,
    ) async {
      await _pump(tester, width: 300, textScale: textScale);

      final bar = tester.getRect(find.byType(MiniPlayerBar));
      // 播放键 = 第 4 个槽位(index 3, 封面占 0)。槽位口径与命中口径各断一次:
      // 槽位中心是「排版是否居中」的判据, 命中盒中心是「用户手指按到哪儿」的判据。
      // (命中层的 x 会带 IconButton 内部 Align 的偏移, 所以这条比槽位那条松。)
      // 播放键 = 第 4 个槽位(封面占 0)。两条一起断言:
      //   · 命中层 —— 用户手指按到的那一层(_iconHitRect), 这才是「按得到/按不到」;
      //   · 槽位   —— 排版层面的等分盒子, 说明居中的来源。
      // 用 tooltip 而不是序号定位: 序号在「7 个槽位」与「6 个按钮」两种数法下会差一,
      // 之前就踩过一次(拿按钮 index 3 当播放键, 实际是下一首)。
      final play = _playButtonHitRect(tester, playing: true);
      expect(
        (play.center.dx - bar.center.dx).abs(),
        lessThanOrEqualTo(1.5),
        reason:
            '播放键必须居中(用户口径 B: 播放键居中、左右是切歌、最右是播放列表); '
            '实测偏差 ${(play.center.dx - bar.center.dx).abs()}dp',
      );
      final slotRects = _slotRects(tester);
      expect(
        slotRects[3].width,
        greaterThanOrEqualTo(play.width),
        reason: '第 4 个槽位必须放得下播放键的命中盒(否则会被压窄)',
      );
      expect(
        (play.center.dx - slotRects[3].center.dx).abs(),
        lessThanOrEqualTo(play.width / 2),
        reason: '播放键的命中区必须落在第 4 个槽位里(槽位等宽 = 均匀等距的来源)',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄档(300dp × 字号 $textScale): 相邻槽位中心间距彼此相等(容差 0.5dp)', (
      tester,
    ) async {
      await _pump(tester, width: 300, textScale: textScale);

      final slots = _slotRects(tester);
      final pitch = <double>[
        for (var i = 1; i < slots.length; i++)
          slots[i].center.dx - slots[i - 1].center.dx,
      ];
      expect(pitch.length, 6);
      for (var i = 1; i < pitch.length; i++) {
        expect(
          (pitch[i] - pitch.first).abs(),
          lessThanOrEqualTo(0.5),
          reason:
              '第 ${i + 1} 段中心间距 ${pitch[i]}dp 与第 1 段 ${pitch.first}dp 不等 ⇒ '
              '不是均匀等距(用户口径 A: 不许留浪费的空白)',
        );
      }
      // 间距 = 槽宽(等宽槽位 + 槽内居中 ⇒ 中心差就是槽宽), 顺带钉住「等宽」这件事。
      final slotWidth = slots.first.width;
      expect(pitch.first, moreOrLessEquals(slotWidth, epsilon: 0.5));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('窄档(300dp): 进度条盒高 == kProgressHitHeight == 32', (tester) async {
    await _pump(tester, width: 300, textScale: 1.625);

    expect(kProgressHitHeight, 32, reason: '瘦身的数字口径只有一处: kProgressHitHeight');
    expect(tester.getRect(find.byType(Slider)).height, kProgressHitHeight);
    // 视觉没跟着长高: 轨道仍是 2dp(瘦身只收留白, 不动视觉)。
    final theme = tester
        .widget<SliderTheme>(
          find
              .ancestor(
                of: find.byType(Slider),
                matching: find.byType(SliderTheme),
              )
              .first,
        )
        .data;
    expect(theme.trackHeight, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄档: 封面命中高度仍是 48 且可点(瘦身只动进度条, 不动控件行)', (tester) async {
    var detail = 0;
    tester.view.physicalSize = const Size(300, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(300, 400)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: MiniPlayerBar(
                data: _data(),
                actions: PlayerBarActions(
                  onSeekStart: (_) {},
                  onSeekChanging: (_) {},
                  onSeekEnd: (_) {},
                  onToggleLyrics: () {},
                  onOpenDetail: () => detail++,
                  onToggleLike: () {},
                  onCycleMode: () {},
                  onOpenQueue: () {},
                  onToggle: () {},
                  onPrevious: () {},
                  onNext: () {},
                ),
                absorbBottomInset: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final coverHit = tester.getRect(
      find
          .ancestor(
            of: find.byType(CoverArt),
            matching: find.byType(GestureDetector),
          )
          .first,
    );
    expect(coverHit.height, greaterThanOrEqualTo(kBarIconHitHeight));
    // 6 个按钮的命中高度同样不回退(2026-11-26 安卓交互审计 P2#4)
    for (final t in _slotTooltips) {
      expect(
        tester.getRect(find.byTooltip(t)).height,
        greaterThanOrEqualTo(kBarIconHitHeight),
        reason: '$t 的命中高度被瘦身带走了',
      );
    }
    // 命中盒不是空的: 点在封面图形左缘外的那段透明区也算命中(整槽可点)
    await tester.tapAt(coverHit.centerLeft + const Offset(1, 0));
    await tester.pump();
    expect(detail, 1, reason: '重排后窄档封面必须仍可点(点封面 = 播放详情)');
    expect(tester.takeException(), isNull);
  });

  test('封面边长判据(playerBarCoverSize): 永不大于 40, 极窄槽位自动缩', () {
    // 300dp 上槽位 41.7 > 40 ⇒ 图形仍是 40(视觉零变化)
    expect(playerBarCoverSize(41.7), 40);
    expect(playerBarCoverSize(40), 40);
    // 槽位比 40 窄时按槽位夹紧(不裁切)
    expect(playerBarCoverSize(33.7), 33.7);
    // 拿不到有限宽(横滑容器/NaN)时保守取基准值
    expect(playerBarCoverSize(double.infinity), 40);
    expect(playerBarCoverSize(double.nan), 40);
  });
}
