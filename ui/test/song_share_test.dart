import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/platform_is.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/share_qr.dart';
import 'package:minincm/src/song_share.dart';
import 'package:minincm/src/theme.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/fakes.dart';

// 共享工厂 + 分享卡片口径(周杰伦《晴天》, id 取官方曲目 id);
// name/artist/album 可替换, 给超长文本的排版回归用。
rust.SongDto _song({
  String name = '晴天',
  String artist = '周杰伦',
  String album = '叶惠美',
}) => fakeSong(
  id: 186016,
  name: name,
  artist: artist,
  album: album,
  durationMs: 269000,
);

/// 数一个 Text 实际排了几行: 拿它自己的 RenderParagraph, 按行的 top 去重
/// (`RenderParagraph.computeLineMetrics` 在本机 Flutter 上不可用, 用选区盒子代替)。
int _renderedLines(WidgetTester tester, String text) {
  final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: text.length),
  );
  return {for (final box in boxes) box.top.roundToDouble()}.length;
}

/// 卡片里带头 `Border.left` 的装饰(歌词块左边框)的边框颜色。
/// 强调色跟主题的判据: 它必须是 `colorScheme.primary`, 不再是硬编码品牌红。
Color? _accentBorderColor(WidgetTester tester) {
  final borders = tester
      .widgetList<Container>(find.byType(Container))
      .map((c) => c.decoration)
      .whereType<BoxDecoration>()
      .map((d) => d.border)
      .whereType<Border>()
      .where((b) => b.left.style != BorderStyle.none)
      .toList();
  return borders.isEmpty ? null : borders.first.left.color;
}

/// 品牌字「轻音 MiniNCM」的颜色(强调色的另一个落点)
Color? _brandTextColor(WidgetTester tester) =>
    tester.widget<Text>(find.text('轻音 MiniNCM')).style?.color;

/// 把卡片放在固定宽度里渲染(默认 340, 与面板宽屏封顶一致)。
///
/// 外面套 SingleChildScrollView 与真实面板一致: 卡片高度是自适应的,
/// 不套滚动容器就会被测试默认 600 高的画布截出 RenderFlex overflow。
Future<void> _pumpCard(
  WidgetTester tester,
  rust.SongDto song, {
  double width = 340,
  List<String> lyricLines = const [],
  bool showCover = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: Center(
            child: SongShareCard(
              song: song,
              lyricLines: lyricLines,
              width: width,
              showCover: showCover,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('二维码内容指向官方网页', () {
    expect(
      songShareUrl(BigInt.from(186016)),
      'https://music.163.com/song?id=186016',
    );
  });

  test('分享歌词: 过滤空行/♪ 并按统一上限截断', () {
    expect(shareableLyricLines(['  ', '♪', ' 第一句 ', '']), ['第一句']);
    // 默认上限 = kShareMaxLyricLines(12): 旧版写死 6, 选多了一句也看不见
    final twelve = List.generate(kShareMaxLyricLines, (i) => 'l$i');
    expect(shareableLyricLines(List.generate(20, (i) => 'l$i')), twelve);
    expect(shareableLyricLines(List.generate(20, (i) => 'l$i'), max: 3), [
      'l0',
      'l1',
      'l2',
    ]);
  });

  test('kShareMaxLyricLines 是卡片与选中集合共用的唯一上限', () {
    expect(kShareMaxLyricLines, 12);
  });

  test('桌面分享: 图片本身交给系统剪贴板, 不再改写为落盘', () async {
    final png = Uint8List.fromList(const [0x89, 0x50, 0x4e, 0x47]);
    Uint8List? copied;
    final msg = await SongShare.shareImage(
      png,
      filename: 'share.png',
      text: '周杰伦 - 晴天',
      copyImage: (bytes) async => copied = bytes,
    );
    expect(copied, png);
    expect(msg, '图片已复制到剪贴板');
  });

  testWidgets('Android 分享: 仍走 ncm/share 系统分享通道', (tester) async {
    debugForceAndroid = true;
    addTearDown(() => debugForceAndroid = false);
    const channel = MethodChannel('ncm/share');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final png = Uint8List.fromList(const [0x89, 0x50, 0x4e, 0x47]);
    final msg = await SongShare.shareImage(
      png,
      filename: 'share.png',
      text: '周杰伦 - 晴天',
    );

    expect(msg, '已打开系统分享');
    expect(calls.single.method, 'shareImage');
    expect((calls.single.arguments as Map)['filename'], 'share.png');
    expect((calls.single.arguments as Map)['text'], '周杰伦 - 晴天');
  });

  group('SongShareCard', () {
    testWidgets('渲染曲名/艺人/歌词/二维码', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SongShareCard(song: _song(), lyricLines: const ['故事的小黄花']),
          ),
        ),
      );
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('故事的小黄花'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
    });

    testWidgets('排版: 封面铺满内容宽, 二维码白边 4 + 码块 60', (tester) async {
      await _pumpCard(tester, _song());
      final cover = tester.getSize(find.byType(CoverArt));
      final qr = tester.getSize(find.byType(ShareQrCode));
      final qrWidget = tester.widget<ShareQrCode>(find.byType(ShareQrCode));
      // 封面 = 内容宽(340 - 2*20)的正方形
      expect(cover.width, 300);
      expect(cover.height, 300);
      // 白边 4 + 码块 60 ⇒ 68 见方(尺寸没变, 但白框比例变了)
      expect(qrWidget.padding, 4);
      expect(qrWidget.size, 60);
      expect(qr.width, 60 + 4 * 2);
      // 白边是扫码静区: 白边/码块 ≥ 4/60 不得再收窄, 也不得回到旧值 6
      expect(qrWidget.padding / qrWidget.size, greaterThanOrEqualTo(4 / 60));
      expect(qrWidget.padding, lessThan(6));
      // 诉求⑤: 二维码与左侧小字列垂直居中(旧版是底对齐 ⇒ 左列中心比码块中心低几像素)
      final leftColumn = find
          .ancestor(of: find.text('扫码听这首歌'), matching: find.byType(Column))
          .first;
      final qrCenterY = tester.getCenter(find.byType(ShareQrCode)).dy;
      final leftCenterY = tester.getCenter(leftColumn).dy;
      expect((leftCenterY - qrCenterY).abs(), lessThan(1));
      // 诉求⑦: 封面是主体, 明显大于二维码块(至少 1.5 倍)
      expect(cover.width, greaterThan(qr.width * 1.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('强调色跟主题: 歌词块左边框 / 品牌字取 colorScheme.primary', (tester) async {
      final theme = buildLightTheme(accent: AccentPalette.pink);
      final primary = theme.colorScheme.primary;
      // 前提: 樱粉的 primary 不是旧硬编码品牌红, 否则下面的断言看不出差别
      expect(primary, isNot(const Color(0xFFEC4141)));
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SongShareCard(
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
              ),
            ),
          ),
        ),
      );
      expect(_accentBorderColor(tester), primary);
      expect(_brandTextColor(tester), primary.withValues(alpha: 0.85));
      // 卡片底色/文字色仍固定深色卡口径(不跟主题变成 surface)
      expect(primary, isNot(const Color(0xFF15171C)));
    });

    testWidgets('强调色可显式覆盖(默认仍读主题)', (tester) async {
      const custom = Color(0xFF00FF00);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(accent: AccentPalette.pink),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SongShareCard(
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                  accent: custom,
                ),
              ),
            ),
          ),
        ),
      );
      expect(_accentBorderColor(tester), custom);
    });

    testWidgets('歌词: kShareMaxLyricLines 句全部渲染, 不再截到 6 行', (tester) async {
      final lines = [for (var i = 0; i < kShareMaxLyricLines; i++) '第 $i 句歌词'];
      await _pumpCard(tester, _song(), lyricLines: lines);
      // 卡片里歌词 Text 的 maxLines = 实际句数, 12 句全部排出来
      expect(_renderedLines(tester, lines.join('\n')), kShareMaxLyricLines);
      final lyricText = tester.widget<Text>(find.text(lines.join('\n')));
      expect(lyricText.maxLines, kShareMaxLyricLines);
      expect(tester.takeException(), isNull);
    });

    testWidgets('诉求⑥: 40 字中文歌名不断行也不省略号, 卡片增高', (tester) async {
      final longName = List.filled(40, '晴').join();
      await _pumpCard(
        tester,
        _song(name: longName),
        lyricLines: const ['故事的小黄花'],
      );
      expect(tester.takeException(), isNull);
      // 300 宽 / 20 号字 ⇒ 每行约 15 字, 40 字必然 >= 3 行
      expect(_renderedLines(tester, longName), greaterThanOrEqualTo(3));
    });

    testWidgets('诉求⑥: 40 字符无空格英文单词按字符断行, 不 overflow', (tester) async {
      // 40 字符、无空格 ⇒ 只能按字符断行
      final longName = List.filled(4, 'Supercalif').join();
      expect(longName.length, 40);
      await _pumpCard(tester, _song(name: longName));
      expect(tester.takeException(), isNull);
      expect(_renderedLines(tester, longName), greaterThanOrEqualTo(3));
    });

    testWidgets('诉求⑥: 40 字艺人/专辑多行展示, 不 overflow', (tester) async {
      final longArtist = List.filled(40, '杰').join();
      final longAlbum = List.filled(40, '美').join();
      await _pumpCard(tester, _song(artist: longArtist, album: longAlbum));
      expect(tester.takeException(), isNull);
      expect(_renderedLines(tester, longArtist), greaterThanOrEqualTo(2));
      expect(_renderedLines(tester, '《$longAlbum》'), greaterThanOrEqualTo(2));
    });

    testWidgets('300dp 窄屏不溢出', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(300, 640);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SongShareCard(
                song: _song(),
                lyricLines: const ['故事的小黄花', '从出生那年就飘着'],
                width: 300,
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(QrImageView), findsOneWidget);
    });

    testWidgets('纯文字卡片: 不挂封面, 卡片变矮, PNG 仍能导出', (tester) async {
      await _pumpCard(tester, _song(), lyricLines: const ['故事的小黄花']);
      final withCover = tester.getSize(find.byType(SongShareCard)).height;

      await _pumpCard(
        tester,
        _song(),
        lyricLines: const ['故事的小黄花'],
        showCover: false,
      );
      final textOnly = tester.getSize(find.byType(SongShareCard)).height;
      expect(find.byType(CoverArt), findsNothing);
      // 封面本身(300) + 其下 16 的间距整块不挂
      expect(withCover - textOnly, greaterThanOrEqualTo(300));
      // 文字仍在, 二维码仍在
      expect(find.text('晴天'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);

      // 纯文字卡片也必须能导出 PNG(分享/保存都在用这条路径)
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: SongShareCard(
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                  showCover: false,
                ),
              ),
            ),
          ),
        ),
      );
      Uint8List? png;
      await tester.runAsync(() async {
        png = await capturePng(key, pixelRatio: 1);
      });
      expect(png, isNotNull);
      expect(png!.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);
    });

    testWidgets('RepaintBoundary 能导出 PNG 字节', (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: RepaintBoundary(
                key: key,
                child: SongShareCard(
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
              ),
            ),
          ),
        ),
      );
      Uint8List? png;
      await tester.runAsync(() async {
        png = await capturePng(key, pixelRatio: 1);
      });
      expect(png, isNotNull);
      // PNG 魔数
      expect(png!.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);
    });
  });

  testWidgets('分享面板: 预览 + 分享/保存/复制链接', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongShareSheet(
                  context,
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('分享歌曲'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);

    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(copied, 'https://music.163.com/song?id=186016');
  });

  testWidgets('分享面板: 分享/保存/复制链接 同一行三等分, 整块高 ≤ 56', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongShareSheet(
                  context,
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 同一个 Row: 既是「分享」的祖先, 又是「复制链接」的祖先
    final actionRow = find.ancestor(
      of: find.text('复制链接'),
      matching: find.ancestor(of: find.text('分享'), matching: find.byType(Row)),
    );
    expect(actionRow, findsOneWidget);
    expect(
      tester.widget<Row>(actionRow).children.whereType<Expanded>().length,
      3,
    );
    // 中心 y 相同 ⇒ 不换行
    final centers = <double>{
      for (final label in ['分享', '保存', '复制链接'])
        tester.getCenter(find.text(label)).dy,
    };
    expect(centers.length, 1);
    // 整块高 ≤ 56(旧版三按钮占两行 + 默认按钮尺寸, 明显更高)
    expect(tester.getSize(actionRow).height, lessThanOrEqualTo(56));
    // 命中区不许靠 `tapTargetSize: shrinkWrap` 缩到视觉高(38dp): compact 之后
    // padded 的最小触控区是 40dp(见 gate 判据 F4)
    for (final label in ['分享', '保存', '复制链接']) {
      final button = tester.getSize(
        find
            .ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            )
            .first,
      );
      expect(
        button.height,
        greaterThanOrEqualTo(40),
        reason: '「$label」的命中区不能小于 40dp',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('分享面板: 三个动作按钮与开关标题仍走主题字族(不丢 CJK 字体)', (tester) async {
    // `ButtonStyle.textStyle` 是**整份替换**(不与 bodyMedium merge): 裸
    // `TextStyle(fontSize: 13)` 会把 fontFamily 一起丢掉 —— 本仓主题在 arm64 Linux
    // 上显式挂 CJK 字体, 丢了就是按钮中文整片空白。这里用一份挂着假字族名的主题
    // 假装那条链路, 钉住「label 的 fontFamily == 主题 labelLarge 的 fontFamily」。
    final base = buildLightTheme();
    final theme = base.copyWith(
      textTheme: base.textTheme.apply(fontFamily: 'GoldenCjkProbe'),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongShareSheet(
                  context,
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    TextStyle? labelStyle(String text) =>
        tester.renderObject<RenderParagraph>(find.text(text)).text.style;
    for (final label in ['分享', '保存', '复制链接', '纯文字卡片']) {
      final style = labelStyle(label);
      expect(
        style?.fontFamily,
        'GoldenCjkProbe',
        reason: '「$label」的字体被按钮 textStyle 覆盖掉了(arm64 Linux 上就是空白)',
      );
      expect(style?.fontSize, 13, reason: '紧凑字号仍是 13');
    }
  });

  testWidgets('分享面板: 纯文字开关切换后预览卡片不画封面', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showSongShareSheet(
                  context,
                  song: _song(),
                  lyricLines: const ['故事的小黄花'],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('纯文字卡片'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SongShareCard),
        matching: find.byType(CoverArt),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('纯文字卡片'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(SongShareCard),
        matching: find.byType(CoverArt),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
