// 封面卡片横滑条(相似歌单 / 曲风页歌单)的定高几何回归。
//
// 判据(2026-11-28 定高横滑条收敛, P2-6): 条高由 layout.dart 的
// coverCardStripHeight 按「封面 + 每行文字实测高 × 字号」算出来, 不再写死 150/176。
// 写死的数字在 1.625 字号下会把卡片里最后一行文字顶出条底(Column 竖溢), 所以断言
// 同时看 rect(末行文字底边不出条) 和 takeException(没有 RenderFlex overflow)。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/similar_sheet.dart';
import 'package:minincm/src/style_page.dart';

import 'support/fakes.dart';
import 'support/playback_spy.dart';

const _scales = [1.0, 1.3, 1.625];

Finder horizontalStrip() => find.byWidgetPredicate(
  (w) => w is ListView && w.scrollDirection == Axis.horizontal,
);

// 面板高度按 MediaQuery.size 算(showSimilarSongs 是 0.8 × 屏高), 所以这里用
// copyWith 保留真实视口尺寸, 只换 textScaler。
Widget host(Widget child, {required double scale}) => MaterialApp(
  builder: (context, nav) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: nav!,
  ),
  home: Scaffold(body: child),
);

void useView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

rust.Playlist playlist(int id, String name, {int tracks = 20}) => rust.Playlist(
  id: BigInt.from(id),
  name: name,
  coverUrl: null,
  trackCount: BigInt.from(tracks),
  special: false,
  subscribed: false,
);

/// 断言: 条高 == token 值, 末行文字(卡片最深内容)底边不出条。
void expectCardStripFits(
  WidgetTester tester, {
  required Finder strip,
  required Finder lastLine,
  required double cover,
  required List<(double, int)> lines,
}) {
  final context = tester.element(strip);
  final stripRect = tester.getRect(strip);
  final lineRect = tester.getRect(lastLine);

  expect(
    stripRect.height,
    moreOrLessEquals(
      coverCardStripHeight(context, cover: cover, lines: lines),
      epsilon: 0.01,
    ),
    reason: '条高必须来自 coverCardStripHeight(不写死数字)',
  );
  expect(
    lineRect.bottom,
    lessThanOrEqualTo(stripRect.bottom + 0.5),
    reason: '卡片最后一行文字不能出条底',
  );
}

void main() {
  for (final scale in _scales) {
    testWidgets('曲风页歌单卡片条: $scale 字号下末行不出条', (tester) async {
      useView(tester, const Size(400, 900));
      await tester.pumpWidget(
        host(
          StyleDetailView(
            tag: rust.StyleTag(
              id: '1009',
              name: '粤语流行',
              songCount: BigInt.from(1),
            ),
            loadSongs: (_) async => [fakeSong(id: 1, name: '风格单曲')],
            loadPlaylists: (_) async => [playlist(7, '风格歌单')],
            onOpenPlaylist: (_) {},
          ),
          scale: scale,
        ),
      );
      await tester.pumpAndSettle();

      expectCardStripFits(
        tester,
        strip: horizontalStrip().first,
        lastLine: find.text('20 首'),
        cover: 118,
        lines: const [(14, 1), (12, 1)],
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('相似歌单卡片条: $scale 字号下末行不出条', (tester) async {
      useView(tester, const Size(400, 1000));
      installPlaybackSpy((_, _) {});
      addTearDown(resetPlaybackSpy);

      await tester.pumpWidget(
        host(
          Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showSimilarSongs(
                ctx,
                song: fakeSong(id: 1, name: '种子歌'),
                onOpenPlaylist: (_) {},
                loadSongs: (id, limit) async => [fakeSong(id: 2, name: '相似一')],
                loadPlaylists: (id, limit) async => [
                  playlist(9, '相似歌单A'),
                  playlist(10, '相似歌单B'),
                ],
              ),
              child: const Text('open'),
            ),
          ),
          scale: scale,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expectCardStripFits(
        tester,
        strip: horizontalStrip().first,
        lastLine: find.text('相似歌单A'),
        cover: 100,
        lines: const [(11, 2)],
      );
      expect(tester.takeException(), isNull);
    });
  }
}
