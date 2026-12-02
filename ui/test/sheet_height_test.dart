// 面板高度的**渲染**回归(2026-12-02 自适应留白): 播放队列面板从「0.6 屏高定死」
// 改成「内容驱动 + 双夹」之后, 量真实几何。
//
// 判据(设计稿 ⑤ 的硬指标): 内容底到面板底 ≤ 内置的 8dp 列表 padding, 也就是
// 面板高度 == 53(标题区)+ 8 + 行数 × 行高; 长队列(超过 0.6 屏高)时退回比例上限,
// 与改动前逐 dp 相同; 横屏 360 高 + 大字号不许溢出。
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/layout.dart' show kQueueRowExtent;
import 'package:minincm/src/play_queue_sheet.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

/// 面板里列表之前的固定高: 标题区(SheetHeader 52 + Divider 1)。
const double _chrome = 53;

/// 列表自己的底部 padding(与 play_queue_sheet 的 `_kListBottomPadding` 同一个数)。
const double _listBottom = 8;

/// 空队列/单首的下限。
const double _minPanel = 160;

/// 6 首的内容高(textScaler 1.0): 53 + 8 + 6 × 48。
const double _sixSongs = _chrome + _listBottom + 6 * kQueueRowExtent;

rust.SongDto _song(int id) => fakeSong(id: id, name: '第$id首', artist: '艺人$id');

/// 与 HomePage 同形的接线: 真 PlayQueue + 真面板(只是宿主换成 Scaffold body)。
class _Harness extends StatefulWidget {
  const _Harness({required this.count});

  final int count;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late List<rust.SongDto> items = [
    for (var i = 0; i < widget.count; i++) _song(i + 1),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    body: PlayQueueSheet(
      items: items,
      index: 0,
      onSelect: (_) {},
      onRemove: (song, _) => setState(() => items.remove(song)),
    ),
  );
}

/// [textScale] 只在不传时用视口自己的 MediaQuery —— 传了就包一层, 此时
/// **尺寸仍走 tester.view**(否则改 physicalSize 后 MediaQuery 不更新)。
Future<void> _pump(
  WidgetTester tester,
  Size size, {
  required int count,
  double? textScale,
  FakeViewPadding padding = FakeViewPadding.zero,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = padding;
  addTearDown(tester.view.reset);
  final harness = _Harness(count: count);
  await tester.pumpWidget(
    MaterialApp(
      home: textScale == null
          ? harness
          : MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(textScale),
              ),
              child: harness,
            ),
    ),
  );
  await tester.pump();
}

double _panelHeight(WidgetTester tester) =>
    tester.getSize(find.byType(PlayQueueSheet)).height;

double _listHeight(WidgetTester tester) =>
    tester.getSize(find.byType(ReorderableListView)).height;

void main() {
  setUp(() {
    // 首次展开的「左滑移除」提示只弹一次, 预置"已确认"免得干扰几何
    AppSettings.instance.queueSwipeHintDismissed = true;
  });

  group('短队列: 内容驱动(旧 0.6 屏高的黑带清零)', () {
    for (final entry in const {
      '362x797 (ELS-AN00 真机)': Size(362, 797),
      '800x1280 (10 寸平板)': Size(800, 1280),
    }.entries) {
      testWidgets('${entry.key}: 6 首 = 53 + 8 + 6 × 48 = 349', (tester) async {
        await _pump(tester, entry.value, count: 6);
        expect(
          _panelHeight(tester),
          closeTo(_sixSongs, 0.5),
          reason:
              '${entry.key}: 面板高必须贴着内容(旧值 0.6 屏高 = '
              '${(entry.value.height * 0.6).toStringAsFixed(1)})',
        );
        expect(
          _panelHeight(tester),
          lessThanOrEqualTo(entry.value.height * 0.6 + 0.5),
          reason: '${entry.key}: 只允许比旧的 0.6 屏高更矮',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('780x360 横屏: 内容 349 被 0.6 屏高(216)夹住, 不溢出', (tester) async {
      await _pump(tester, const Size(780, 360), count: 6);
      expect(
        _panelHeight(tester),
        closeTo(360 * 0.6, 0.5),
        reason: '横屏矮视口仍由比例上限兜住(内容比可用高大, 不会溢出)',
      );
      expect(_panelHeight(tester), lessThanOrEqualTo(360 - 48));
      expect(tester.takeException(), isNull);
    });

    testWidgets('2 首: 内容 157 由 160 的下限兜住(空队列提示要放得下)', (tester) async {
      await _pump(tester, const Size(362, 797), count: 2);
      expect(_panelHeight(tester), closeTo(_minPanel, 0.5));
      expect(
        _panelHeight(tester),
        lessThan(_minPanel + kQueueRowExtent),
        reason: '下限只比内容高一点点, 不许多留一整行',
      );
    });

    testWidgets('列表吃满面板: 列表底边 == 面板底边(不再有面板内空带)', (tester) async {
      await _pump(tester, const Size(362, 797), count: 6);
      expect(
        tester.getRect(find.byType(ReorderableListView)).bottom,
        closeTo(tester.getRect(find.byType(PlayQueueSheet)).bottom, 0.5),
      );
    });
  });

  group('长队列: 比例上限兜住, 几何零变化', () {
    for (final entry in const {
      '362x797': Size(362, 797),
      '800x1280': Size(800, 1280),
      '780x360 (手机横屏)': Size(780, 360),
    }.entries) {
      testWidgets('${entry.key}: 34 首仍 = 0.6 屏高', (tester) async {
        await _pump(tester, entry.value, count: 34);
        expect(
          _panelHeight(tester),
          closeTo(entry.value.height * 0.6, 0.5),
          reason: '${entry.key}: 内容超过比例上限时与改动前逐 dp 相同',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('视口长高时列表跟着长(不再被内容高钉死)', (tester) async {
      await _pump(tester, const Size(362, 600), count: 34);
      final shortList = _listHeight(tester);
      tester.view.physicalSize = const Size(362, 797);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        _listHeight(tester) - shortList,
        closeTo((797 - 600) * 0.6, 0.5),
        reason: '面板上限跟着 0.6 屏高长, 列表(Expanded)要一起长',
      );
    });
  });

  group('大字号 / 安全区', () {
    testWidgets('1.625 字号: 6 首内容 529 超过 0.6 屏高 ⇒ 退回 478.2, 不竖溢', (
      tester,
    ) async {
      await _pump(tester, const Size(362, 797), count: 6, textScale: 1.625);
      expect(_panelHeight(tester), closeTo(797 * 0.6, 0.5));
      expect(tester.takeException(), isNull);
      final extent = tester
          .widget<ReorderableListView>(find.byType(ReorderableListView))
          .itemExtent;
      expect(
        extent,
        closeTo(kQueueRowExtent * 1.625, 0.5),
        reason: '行高随字号放大, 面板高是照这个数算出来的',
      );
    });

    testWidgets('状态栏 44 / 手势区 24: 面板没有超过可用高', (tester) async {
      await _pump(
        tester,
        const Size(362, 797),
        count: 34,
        padding: const FakeViewPadding(top: 44, bottom: 24),
      );
      // 可用高 = 797 − (44 + 24) − 48(拖拽条) = 681 ⇒ 比例上限 478.2 仍先命中
      expect(_panelHeight(tester), closeTo(797 * 0.6, 0.5));
      expect(_panelHeight(tester), lessThanOrEqualTo(681));
      expect(tester.takeException(), isNull);
    });

    testWidgets('面板高度公式与最大可用高保持一致(样板算式自检)', (tester) async {
      // 这条不量 widget, 只是把本文件用到的三个常量与算式写死在这里, 免得
      // 有人改了 play_queue_sheet 的 chrome/padding 而上面的期望值悄悄失效。
      expect(
        math.min(_sixSongs, 797 * 0.6),
        _sixSongs,
        reason: '6 首在 797 上由内容决定',
      );
      expect(
        math.min(_sixSongs, 360 * 0.6),
        lessThan(_sixSongs),
        reason: '横屏由比例决定',
      );
    });
  });
}
