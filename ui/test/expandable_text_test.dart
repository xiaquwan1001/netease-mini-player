// 简介「3 行截断 + 展开/收起」的几何回归。
//
// 判据(2026-11-28 定高横滑条收敛, P2-9):
//   ① 文本不超过 3 行时**不渲染**「展开」按钮, 整行不占位(总高 == 文本高 + topPadding);
//   ② 超过 3 行时给按钮, 展开/收起走 AnimatedSize(150ms), 按钮位置平滑移动、
//      收起后回到原位(不跳)。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/expandable_text.dart';

/// 一句话简介: 320dp 宽、bodySmall(12sp) 下只有 1 行。
const _short = '华语流行男歌手。';

/// 约 200 字: 320dp / 12sp 下每行约 24 字 ⇒ 至少 8 行, 一定超过 3 行。
const _long =
    '这是一段很长的艺人简介, 用来验证超过三行时的展开与收起行为。'
    '这段文字必须足够长, 保证在窄屏和默认字号下都一定超过三行, 否则测试就失去意义。'
    '简介的内容本身不重要, 重要的是行数、按钮是否出现以及展开收起后的几何位置。'
    '再补几句让总长度稳定超过十行, 这样收起态一定是三行加省略号。'
    '最后一句用来收尾, 保证不同字体度量下也不会退化成三行以内。'
    '还有一句冗余的安全余量, 让文本在任何实现里都稳稳超过三行。';

Widget host(Widget child, {double width = 320, double scale = 1.0}) =>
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

void main() {
  testWidgets('3 行以内: 不给「展开」按钮, 也不占那一行的高度', (tester) async {
    await tester.pumpWidget(host(const ExpandableText(text: _short)));
    await tester.pumpAndSettle();

    expect(find.text('展开'), findsNothing);
    expect(find.text('收起'), findsNothing);

    // 总高 == 文本自身高度(按钮行彻底不占位)。
    // 改前的口径: 文本 + 按钮行(labelMedium 14 × 1.43 = 20) + 上下 padding 2×2 = 24,
    // 所以这里量到的值比改前**小**整整 24dp。
    final textRect = tester.getRect(find.text(_short));
    final widgetRect = tester.getRect(find.byType(ExpandableText));
    expect(widgetRect.height, moreOrLessEquals(textRect.height, epsilon: 0.5));
  });

  testWidgets('topPadding 仍然生效(详情页 8 / 艺人页 0)', (tester) async {
    await tester.pumpWidget(
      host(const ExpandableText(text: _short, topPadding: 8)),
    );
    await tester.pumpAndSettle();

    final textRect = tester.getRect(find.text(_short));
    final widgetRect = tester.getRect(find.byType(ExpandableText));
    expect(
      widgetRect.height,
      moreOrLessEquals(textRect.height + 8, epsilon: 0.5),
    );
    expect(textRect.top - widgetRect.top, moreOrLessEquals(8, epsilon: 0.5));
    expect(find.text('展开'), findsNothing);
  });

  testWidgets('超过 3 行: 给按钮, 展开/收起按钮位置平滑且可复原', (tester) async {
    await tester.pumpWidget(host(const ExpandableText(text: _long)));
    await tester.pumpAndSettle();

    expect(find.text('展开'), findsOneWidget);

    // 收起态: 文本三行 + 省略号
    final collapsedText = tester.getRect(find.text(_long));
    final collapsedButton = tester.getRect(find.text('展开'));
    expect(
      collapsedButton.top,
      greaterThanOrEqualTo(collapsedText.bottom - 0.5),
      reason: '按钮在文本下方',
    );

    // 展开: 高度变化走 AnimatedSize, 按钮在 150ms 内**平滑**下移(不是一步跳到底)
    await tester.tap(find.text('展开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final midwayButton = tester.getRect(find.text('收起'));
    expect(
      midwayButton.top,
      greaterThan(collapsedButton.top),
      reason: '动画进行到一半时按钮已经开始下移',
    );

    await tester.pumpAndSettle();
    final expandedText = tester.getRect(find.text(_long));
    final expandedButton = tester.getRect(find.text('收起'));
    expect(expandedText.height, greaterThan(collapsedText.height));
    expect(
      midwayButton.top,
      lessThan(expandedButton.top),
      reason: '中途位置落在起点与终点之间 ⇒ 是动画而不是瞬间跳位',
    );
    expect(
      expandedButton.top,
      greaterThanOrEqualTo(expandedText.bottom - 0.5),
      reason: '展开后按钮仍在文本下方, 不叠在文本上',
    );

    // 收起: 回到与收起态完全一致的位置(按钮不漂)
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    final backButton = tester.getRect(find.text('展开'));
    expect(
      backButton.top,
      moreOrLessEquals(collapsedButton.top, epsilon: 0.01),
      reason: '收起后按钮回到原位',
    );
    expect(
      tester.getRect(find.text(_long)).height,
      moreOrLessEquals(collapsedText.height, epsilon: 0.01),
    );
  });
}
