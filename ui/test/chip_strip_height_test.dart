// chip 条(分类/地区/榜单页签)的定高几何回归。
//
// 判据(2026-11-28 定高横滑条收敛, P1-1): chip 的高度由 layout.dart 的
// chipStripHeightFor 决定 —— 标签行高 scale(14) × 1.43 + chip 内边距 16, 1.0 时
// 不低于 40。写死 40 时 1.625 字号下 chip 被纵向压扁(chip 不抛 overflow, 只能用
// rect 量), 所以这里的断言全部是 rect 比较, 不看"有没有报错"。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/new_release_page.dart';
import 'package:minincm/src/radio_explore_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

const _scales = [1.0, 1.12, 1.25, 1.625];

Widget host(Widget child, {required double scale, double width = 360}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );

/// chip 所在的横滑条(ListView)的 rect —— 就是 SizedBox 定出来的那一条。
Rect stripRectOf(WidgetTester tester, Finder chip) {
  final strip = find.ancestor(of: chip, matching: find.byType(ListView)).first;
  return tester.getRect(strip);
}

/// chip 条几何的三条判据:
///   ① 条高 == chipStripHeightFor(verticalPadding: vpad)(生产代码真的用了 token)
///   ② chip 高 >= 标签行高 + 16(chip 的上下内边距没被条高压掉)
///   ③ chip 底边不出条(条高够、chip 不被从下方裁掉)
void expectChipFitsStrip(
  WidgetTester tester, {
  required Finder chip,
  required Finder label,
  required double verticalPadding,
}) {
  final context = tester.element(chip);
  final strip = stripRectOf(tester, chip);
  final chipRect = tester.getRect(chip);
  final labelRect = tester.getRect(label);

  expect(
    strip.height,
    moreOrLessEquals(
      chipStripHeightFor(context, verticalPadding: verticalPadding),
      epsilon: 0.01,
    ),
    reason: '条高必须来自 chipStripHeightFor(不写死数字)',
  );
  // 0.5 = Flutter 把行盒向上取整到整 dp 的误差(1.625 字号下 32.53 → 33)
  expect(
    chipRect.height,
    greaterThanOrEqualTo(labelRect.height + 16 - 0.5),
    reason: 'chip 高必须容得下「标签行 + 上下各 8」',
  );
  expect(
    chipRect.bottom,
    lessThanOrEqualTo(strip.bottom + 0.5),
    reason: 'chip 不能被条底下沿裁掉',
  );
}

Future<void> pumpRadioExplore(
  WidgetTester tester, {
  required double scale,
}) async {
  await tester.pumpWidget(
    host(
      RadioExplorePage(
        loadHome: () async => rust.RadioExploreHome(
          categories: [
            rust.RadioCategory(id: BigInt.from(2001), name: '华语', coverUrl: ''),
            rust.RadioCategory(id: BigInt.from(2002), name: '欧美', coverUrl: ''),
          ],
          picks: const [],
        ),
        loadRecommend: (_) async => const [],
        loadToplist: (kind) async => rust.RadioToplistDto(
          kind: kind,
          radios: const [],
          djs: const [],
          programs: const [],
        ),
        onOpenRadio: (_, _) {},
      ),
      scale: scale,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final scale in _scales) {
    testWidgets('电台页分类胶囊: $scale 字号下不被条高压扁', (tester) async {
      await pumpRadioExplore(tester, scale: scale);

      expectChipFitsStrip(
        tester,
        chip: find.byType(FilterChip).first,
        label: find.text('精选'),
        verticalPadding: 0,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('电台页榜单页签: $scale 字号下不被条高压扁', (tester) async {
      await pumpRadioExplore(tester, scale: scale);

      expectChipFitsStrip(
        tester,
        chip: find.widgetWithText(ChoiceChip, '热门'),
        label: find.text('热门'),
        verticalPadding: 0,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('新碟页地区胶囊(条内 vertical padding 4): $scale 字号下不出条', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          NewReleasePage(
            onOpenAlbum: (_) {},
            onOpenArtist: (_) {},
            loadSongs: (_) async => [fakeSong(id: 1, name: '小屏新歌')],
            loadAlbums: (_) async => const [],
            loadArtists: () async => const [],
            loadNewestAlbums: () async => const [],
          ),
          scale: scale,
        ),
      );
      await tester.pumpAndSettle();

      expectChipFitsStrip(
        tester,
        chip: find.widgetWithText(ChoiceChip, '全部'),
        label: find.text('全部'),
        verticalPadding: 4,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('chip 条 token: 1.0 保持 40, 随字号线性放大', (tester) async {
    final heights = <double, double>{};
    for (final scale in _scales) {
      await tester.pumpWidget(host(const SizedBox.shrink(), scale: scale));
      final context = tester.element(find.byType(Scaffold));
      heights[scale] = chipStripHeightFor(context);
    }
    expect(heights[1.0], moreOrLessEquals(40, epsilon: 0.01));
    expect(heights[1.12], moreOrLessEquals(40, epsilon: 0.01));
    // 1.25 / 1.625 起超过 40(标签行 25.03 / 32.53 + 16), 1.0 的既有几何不动
    expect(heights[1.25], moreOrLessEquals(41.03, epsilon: 0.01));
    expect(heights[1.625], moreOrLessEquals(48.53, epsilon: 0.01));
    // 带条内 padding 时两端各加一次
    final context = tester.element(find.byType(Scaffold));
    expect(
      chipStripHeightFor(context, verticalPadding: 4),
      moreOrLessEquals(chipStripHeightFor(context) + 8, epsilon: 0.01),
    );
  });
}
