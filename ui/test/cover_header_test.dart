import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/detail/cover_header.dart';
import 'package:minincm/src/expandable_text.dart';

Widget _host({
  required String description,
  required bool coverAtEnd,
  double width = 300,
  double scale = 1,
  double metadataHeight = 48,
}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
    child: Scaffold(
      body: SingleChildScrollView(
        child: SizedBox(
          width: width,
          child: CoverHeader(
            cover: const CoverArt(url: null, size: 120),
            gap: 12,
            coverAtEnd: coverAtEnd,
            description: description,
            descriptionGap: 8,
            metadata: SizedBox(height: metadataHeight),
          ),
        ),
      ),
    ),
  ),
);

Finder get _paragraphs => find.descendant(
  of: find.byType(ExpandableText),
  matching: find.byWidgetPredicate((w) => w is Text && w.data != '收起'),
);

void main() {
  for (final atEnd in [false, true]) {
    testWidgets('封面在${atEnd ? "右" : "左"}：展开随宽度和字号重排，收起复原', (tester) async {
      final text = '专辑说明 🎶 mixed text 👩‍🎨 演出阵容与录制信息。' * 12;
      Widget host(double width, double scale) => _host(
        description: text,
        coverAtEnd: atEnd,
        width: width,
        scale: scale,
      );
      await tester.pumpWidget(host(300, 1));
      final preview = tester.getRect(find.text(text));
      await tester.tap(find.text('展开'));
      await tester.pumpAndSettle();
      for (final (width, scale) in [(300.0, 1.0), (420.0, 1.625)]) {
        await tester.pumpWidget(host(width, scale));
        await tester.pumpAndSettle();
        expect(_paragraphs, findsNWidgets(2));
        final cover = tester.getRect(find.byType(CoverArt));
        final head = tester.getRect(_paragraphs.first);
        final tail = tester.getRect(_paragraphs.last);
        expect(head.top, lessThan(cover.bottom));
        expect(head.overlaps(cover), isFalse);
        expect(tail.top, greaterThanOrEqualTo(cover.bottom));
        expect(tail.top, greaterThanOrEqualTo(head.bottom));
        expect(tail.width, width);
        final parts = tester.widgetList<Text>(_paragraphs).map((w) => w.data!);
        expect(parts.join(), text);
        expect(parts.expand((s) => s.characters), text.characters);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(host(300, 1));
      await tester.pumpAndSettle();
      await tester.tap(_paragraphs.first);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text(text)), preview);
    });
  }

  testWidgets('标题和标签比封面高时，展开直接从通栏开始', (tester) async {
    final text = '很长的节目简介' * 42;
    await tester.pumpWidget(
      _host(description: text, coverAtEnd: true, metadataHeight: 152),
    );
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text(text)).width, 300);
    expect(tester.getTopLeft(find.text(text)).dy, 160);
    expect(tester.widget<Text>(find.text(text)).maxLines, isNull);
  });

  testWidgets('在段落边界分栏：保留空行、缩进，不重复换行', (tester) async {
    const text = '第一行\n第二行\n\n第四行\n  第五行\n第六行\n第七行';
    await tester.pumpWidget(_host(description: text, coverAtEnd: true));
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    final parts = tester.widgetList<Text>(_paragraphs).map((w) => w.data!);
    expect(parts.join('\n'), text);
    expect(parts.last, startsWith('  第五行'));
    expect(tester.getTopLeft(_paragraphs.last).dy, 120);
  });
}
