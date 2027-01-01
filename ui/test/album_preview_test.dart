import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart';
import 'package:minincm/src/artist_lookup.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/detail/playlist_detail_parts.dart'
    show PlaylistActionRow;
import 'package:minincm/src/expandable_text.dart';
import 'package:minincm/src/layout.dart'
    show kTwoColumnGap, kTwoColumnListWidth;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_actions.dart';

import 'support/clipboard.dart';
import 'support/fakes.dart';
import 'support/playback_spy.dart';

// 共享工厂 + 周杰伦《叶惠美》(albumId=9) 口径。
rust.SongDto song(int id, String name) =>
    fakeSong(id: id, name: name, artist: '周杰伦', album: '叶惠美', albumId: 9);

rust.AlbumDetailDto album() => rust.AlbumDetailDto(
  id: BigInt.from(9),
  name: '叶惠美',
  coverUrl: null,
  artist: '周杰伦',
  description: '经典专辑',
  songs: [song(1, '以父之名'), song(2, '晴天')],
);

Widget host(VoidCallback onTap) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (ctx) => TextButton(onPressed: onTap, child: const Text('open')),
    ),
  ),
);

/// 约 200 字简介: 手机宽度下每行 ~18 字 ⇒ 一定超过 ExpandableText 的 3 行。
const longDescription =
    '这张专辑收录了十二首全新编曲的作品, 由多位客座乐手参与录制, '
    '从器乐编排到混音母带都在同一间录音棚里完成, 因此保留了相当完整的声音层次。'
    '简介本身的内容并不重要, 重要的是它的长度足以在专辑头部的窄列里排到三行以上, '
    '这样才量得出「超过三行」并渲染出展开按钮。'
    '再补一段冗余文字作为不同字体度量下的安全余量, 保证任何实现里都稳稳超过三行。';

/// 展开态有封面旁和封面下两段正文, 不包括「收起」按钮。
Finder expandedParagraphs() => find.descendant(
  of: find.byType(ExpandableText),
  matching: find.byWidgetPredicate((w) => w is Text && w.data != '收起'),
);

void main() {
  testWidgets('专辑预览: 展示封面/信息/曲目, 点曲目回调整张专辑', (tester) async {
    List<rust.SongDto>? played;
    int? playedIndex;
    installPlaybackSpy((songs, index) {
      played = songs;
      playedIndex = index;
    });
    addTearDown(resetPlaybackSpy);
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => album(),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('叶惠美'), findsOneWidget);
    expect(find.text('周杰伦'), findsWidgets);
    expect(find.text('共 2 首'), findsOneWidget);
    expect(find.text('以父之名'), findsOneWidget);

    await tester.tap(find.text('晴天'));
    await tester.pumpAndSettle();
    expect(played?.length, 2);
    expect(playedIndex, 1);
  });

  testWidgets('写入契约: 专辑收藏 false 不静默，重试成功才翻转', (tester) async {
    final calls = <(BigInt, bool)>[];
    await tester.pumpWidget(
      host(
        () => showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),
          loadAlbum: (_) async => album(),
          setSubscribed: (id, target) async {
            calls.add((id, target));
            return calls.length > 1;
          },
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('收藏专辑'));
    await tester.pumpAndSettle();
    expect(find.textContaining('操作未生效'), findsOneWidget);
    await tester.tap(find.text('收藏专辑'));
    await tester.pumpAndSettle();
    expect(find.textContaining('操作未生效'), findsNothing);
    expect(find.text('取消收藏'), findsOneWidget);
    expect(calls, [(BigInt.from(9), true), (BigInt.from(9), true)]);
  });

  testWidgets('专辑预览: 主行动区切换收藏/取消', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => album(),
          setSubscribed: (id, subscribed) async {
            calls.add('$id:$subscribed');
            return true;
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 收藏收进头部下沿的主行动区(与歌单/播客统一: 三个动作同一行), AppBar 不再有收藏图标
    expect(
      find.byTooltip('收藏专辑'),
      findsNothing,
      reason: 'AppBar 不再有收藏图标(统一到主行动区)',
    );
    expect(find.text('收藏专辑'), findsOneWidget, reason: '主行动区的收藏按钮');
    await tester.tap(find.text('收藏专辑'));
    await tester.pumpAndSettle();
    expect(calls, ['9:true']);
    expect(find.text('取消收藏'), findsOneWidget);

    await tester.tap(find.text('取消收藏'));
    await tester.pumpAndSettle();
    expect(calls, ['9:true', '9:false']);
    expect(find.text('收藏专辑'), findsOneWidget);
  });

  testWidgets('专辑预览: 主行动区有播放全部/随机播放, 队列来自整张专辑', (tester) async {
    List<rust.SongDto>? played;
    int? playedIndex;
    installPlaybackSpy((songs, index) {
      played = songs;
      playedIndex = index;
    });
    addTearDown(resetPlaybackSpy);
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),
          loadAlbum: (_) async => album(),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('随机播放'), findsOneWidget);

    await tester.tap(find.text('播放全部'));
    await tester.pumpAndSettle();
    expect([for (final s in played!) s.id], [BigInt.from(1), BigInt.from(2)]);
    expect(playedIndex, 0);

    // 随机: 同一批曲目的排列(多重集相等), 且从第 1 首起播
    played = null;
    playedIndex = null;
    await tester.tap(find.text('随机播放'));
    await tester.pumpAndSettle();
    expect([for (final s in played!) s.id]..sort((a, b) => a.compareTo(b)), [
      BigInt.from(1),
      BigInt.from(2),
    ]);
    expect(playedIndex, 0);
  });

  testWidgets('专辑页整页滚动: 往下翻封面与动作行滚走, 滚回顶部恢复', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final many = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '叶惠美',
      coverUrl: null,
      artist: '周杰伦',
      description: '经典专辑',
      songs: [for (var i = 1; i <= 13; i++) song(i, '曲目$i')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => many,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 整页只有一个滚动区(封面/动作行/曲目表同属一个 CustomScrollView)
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byType(ListView), findsNothing, reason: '曲目表不再是独立滚动的 ListView');

    // 初态: 封面完整在视口内, 三个动作也在第一屏
    final coverTop0 = tester.getTopLeft(find.byType(CoverArt)).dy;
    expect(coverTop0, greaterThanOrEqualTo(0));
    expect(tester.getCenter(find.text('播放全部')).dy, lessThan(800));

    // 往下翻: 封面与动作行都随滚动离开视口(改前它们常驻固定高, 此断言必红)。
    // 滚出视口的 sliver 子项不再"onstage" ⇒ 默认 finder 直接找不到; 要量坐标
    // 必须 skipOffstage: false。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.byType(CoverArt), findsNothing, reason: '下滑后封面已滚出视口');
    expect(find.text('播放全部'), findsNothing, reason: '下滑后动作行已滚出视口');
    expect(
      tester.getTopLeft(find.byType(CoverArt, skipOffstage: false)).dy,
      lessThan(0),
      reason: '封面顶部的真实坐标在视口上方',
    );
    // 滚回顶部: 封面回到原位
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(CoverArt)).dy,
      moreOrLessEquals(coverTop0, epsilon: 0.5),
      reason: '上滑滚回顶部后头部恢复',
    );
  });

  testWidgets('主行动区: 360dp 下三个动作同一行(紧凑尺寸)', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => album(),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final centers = [
      for (final label in const ['播放全部', '随机播放', '收藏专辑'])
        tester.getCenter(find.text(label)).dy,
    ];
    expect(
      centers.toSet().length,
      1,
      reason: '三个按钮中心 y 必须相同(改前默认尺寸在 360dp 下换行): $centers',
    );
    // 整块(含上下留白)高 ≤ 48: 紧凑尺寸的硬指标
    final rowHeight = tester.getRect(find.byType(PlaylistActionRow)).height;
    expect(rowHeight, lessThanOrEqualTo(48), reason: '动作行整块高要 ≤ 48');
    expect(tester.takeException(), isNull);
  });

  // ---- 双列(窗口 >= kTwoColumnMinWidth 900 且 >= kTwoColumnMinHeight 560) ----
  // 与歌单/播客详情同构: 左栏 300(信息卡 + 动作行) / 间距 12 / 右栏曲目列表。
  testWidgets('双列: 1280x720 左栏 300 + 间距 12 + 右栏曲目', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final many = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '叶惠美',
      coverUrl: null,
      artist: '周杰伦',
      description: '经典专辑',
      songs: [for (var i = 1; i <= 13; i++) song(i, '曲目$i')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => many,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final info = find.byKey(const Key('album-preview-info-column'));
    final tracks = find.byKey(const Key('album-preview-songs-column'));
    expect(info, findsOneWidget, reason: '宽档要有左栏');
    expect(tracks, findsOneWidget, reason: '宽档要有右栏');

    // 栅格: 左栏 kTwoColumnListWidth(300) / 栏间距 kTwoColumnGap(12) / 右栏吃剩余
    final infoRect = tester.getRect(info);
    final tracksRect = tester.getRect(tracks);
    expect(infoRect.width, moreOrLessEquals(kTwoColumnListWidth, epsilon: 0.5));
    expect(
      tracksRect.left - infoRect.right,
      moreOrLessEquals(kTwoColumnGap, epsilon: 0.5),
      reason: '两栏之间的间距 = kTwoColumnGap',
    );
    expect(tracksRect.width, greaterThan(kTwoColumnListWidth));
    // 两列同高(顶部/底部严格对齐)
    expect(infoRect.top, moreOrLessEquals(tracksRect.top, epsilon: 0.5));
    expect(infoRect.bottom, moreOrLessEquals(tracksRect.bottom, epsilon: 0.5));

    // 切分点: 左栏 = 头部 + 动作行, 右栏 = 曲目
    expect(
      find.descendant(of: info, matching: find.byType(CoverArt)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: info, matching: find.text('播放全部')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: info, matching: find.text('曲目1')),
      findsNothing,
      reason: '曲目表在右栏, 不在左栏',
    );
    expect(
      find.descendant(of: tracks, matching: find.text('曲目1')),
      findsOneWidget,
    );
    expect(find.byType(CustomScrollView), findsOneWidget, reason: '右栏的滚动区');
    expect(tester.takeException(), isNull);
  });

  testWidgets('双列: 两列各自滚动, 左栏滚动不动右栏', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 简介要长到「展开后左栏内容高于视口」, 否则左栏根本没有可滚区间。
    // 封面下改为通栏后同样字数的高度约减半。
    final hugeDesc = List.filled(40, '这张专辑的简介很长, 用来验证双列左栏可以自己滚动。').join();
    final many = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '叶惠美',
      coverUrl: null,
      artist: '周杰伦',
      description: hugeDesc,
      songs: [for (var i = 1; i <= 13; i++) song(i, '曲目$i')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => many,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final info = find.byKey(const Key('album-preview-info-column'));
    final tracks = find.byKey(const Key('album-preview-songs-column'));

    // 先展开简介: 3 行截断态的头部远低于视口, 左栏没有可滚区间。
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final tracksTop0 = tester.getTopLeft(tracks).dy;
    final coverTop0 = tester.getTopLeft(find.byType(CoverArt)).dy;

    // 左栏自己滚: 封面滚走, 右栏(及其曲目)位置纹丝不动
    await tester.drag(info, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(CoverArt, skipOffstage: false)).dy,
      lessThan(coverTop0),
      reason: '左栏内容跟着左栏滚动上移',
    );
    expect(
      tester.getTopLeft(tracks).dy,
      moreOrLessEquals(tracksTop0, epsilon: 0.5),
    );
    expect(find.text('曲目1'), findsOneWidget, reason: '右栏曲目未被带走');

    // 右栏自己滚: 滚动的是曲目列表, 左栏不跟着动
    final infoTop1 = tester.getTopLeft(info).dy;
    await tester.drag(tracks, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(find.text('曲目1'), findsNothing, reason: '右栏曲目已滚出视口');
    expect(
      tester.getTopLeft(info).dy,
      moreOrLessEquals(infoTop1, epsilon: 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('双列空专辑: 右栏是空态, 左栏仍有头部与动作行', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final empty = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '空专辑',
      coverUrl: null,
      artist: '某人',
      description: '',
      songs: const [],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => empty,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final tracks = find.byKey(const Key('album-preview-songs-column'));
    expect(
      find.descendant(of: tracks, matching: find.textContaining('暂无曲目')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('album-preview-info-column')),
        matching: find.text('收藏专辑'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏 360x800 仍是单列: 没有 300 宽左栏, 一棵 sliver 树', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => album(),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('album-preview-info-column')), findsNothing);
    expect(find.byKey(const Key('album-preview-songs-column')), findsNothing);
    expect(find.byType(ListView), findsNothing, reason: '单列不许回退/偷加独立滚动列');
    expect(
      find.byType(CustomScrollView),
      findsOneWidget,
      reason: '仍是整页 sliver 树',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('无 id 专辑: 可以复制已有名称，不能分享无效链接，也不取数', (tester) async {
    final writes = trackClipboard(tester);
    var called = false;
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.zero,
          albumName: '未知专辑',

          loadAlbum: (_) async {
            called = true;
            return album();
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('未知专辑'), findsOneWidget);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('分享'), findsNothing);
    await tester.tap(find.text('复制专辑名'));
    await tester.pumpAndSettle();
    expect(writes, ['未知专辑']);
    expect(called, false);
  });

  testWidgets('专辑无曲目时显示空态提示', (tester) async {
    final empty = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '空专辑',
      coverUrl: null,
      artist: '某人',
      description: '',
      songs: const [],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => empty,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无曲目'), findsOneWidget);
  });

  testWidgets('加载失败显示 friendlyError + 重试后成功', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async {
            attempts++;
            if (attempts <= 3) throw Exception('[network] timeout');
            return album();
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('网络不稳定'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('以父之名'), findsOneWidget);
    expect(attempts, 4);
  });

  testWidgets('艺人可点: 单艺人用曲目 artistId 直接进主页', (tester) async {
    BigInt? openedId;
    String? openedName;
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => album(),
          onOpenArtist: (id, name) {
            openedId = id;
            openedName = name;
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('周杰伦').first);
    await tester.pumpAndSettle();
    expect(openedId, BigInt.one);
    expect(openedName, '周杰伦');
  });

  testWidgets('专辑署名跳过名字包含和空首位，复用后续曲目同名首位的 ID', (tester) async {
    final resolved = <String>[];
    final opened = <BigInt>[];
    await tester.pumpWidget(
      host(
        () => showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.one,
          loadAlbum: (id) async => rust.AlbumDetailDto(
            id: id,
            name: '合唱专辑',
            artist: '小雨',
            description: '',
            songs: [
              fakeSong(artist: '小雨点', artistId: 11),
              fakeSong(id: 2, artist: ' / 小雨', artistId: 22),
              fakeSong(id: 3, artist: '小雨 / 小雨点', artistId: 33),
            ],
          ),
          resolveArtistId: (name) async {
            resolved.add(name);
            return BigInt.zero;
          },
          onOpenArtist: (id, _) => opened.add(id),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小雨'));
    await tester.pumpAndSettle();
    expect(opened, [BigInt.from(33)]);
    expect(resolved, isEmpty);
  });

  testWidgets('多艺人: 弹窗选择后进对应艺人主页', (tester) async {
    BigInt? openedId;
    String? openedName;
    final multi = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: '合唱专辑',
      coverUrl: null,
      artist: '周杰伦 / 方文山',
      description: '',
      songs: [song(1, '以父之名')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => multi,
          resolveArtistId: (name) async =>
              name == '方文山' ? BigInt.from(7) : BigInt.one,
          onOpenArtist: (id, name) {
            openedId = id;
            openedName = name;
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('周杰伦 / 方文山').first);
    await tester.pumpAndSettle();
    expect(find.text('选择艺人'), findsOneWidget);

    await tester.tap(find.text('方文山').first);
    await tester.pumpAndSettle();
    expect(openedId, BigInt.from(7));
    expect(openedName, '方文山');
  });

  testWidgets('长简介: 3 行截断给「展开」, 点开后完整文本可见', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final long = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: 'AD:HOUSE 4',
      coverUrl: null,
      artist: 'Diverse System',
      description: longDescription,
      songs: [song(1, '以父之名')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => long,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 收起态: 头部窄列里 3 行截断 + 「展开」(改前只有截断, 没有展开入口)
    expect(tester.takeException(), isNull, reason: '头部 Row 内不溢出');
    expect(find.text('展开'), findsOneWidget);
    final collapsed = tester.widget<Text>(find.text(longDescription));
    expect(collapsed.maxLines, 3);
    expect(collapsed.overflow, TextOverflow.ellipsis);
    final collapsedHeight = tester.getRect(find.text(longDescription)).height;

    // 展开后不再截断: 同一段文本按完整内容排版(高度变大)
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    final paragraphs = expandedParagraphs();
    expect(paragraphs, findsNWidgets(2));
    final parts = tester.widgetList<Text>(paragraphs);
    expect(parts.map((part) => part.data).join(), longDescription);
    for (final part in parts) {
      expect(part.maxLines, isNull);
      expect(part.overflow, isNull);
    }
    final cover = tester.getRect(find.byType(CoverArt));
    final head = tester.getRect(paragraphs.first);
    final tail = tester.getRect(paragraphs.last);
    expect(head.left, greaterThan(cover.right));
    expect(head.top, lessThan(cover.bottom));
    expect(tail.top, greaterThanOrEqualTo(cover.bottom));
    expect(tail.left, cover.left);
    expect(tail.width, greaterThan(head.width));
    expect(tail.bottom - head.top, greaterThan(collapsedHeight));
    expect(tester.takeException(), isNull);
  });

  testWidgets('超长简介展开: 整页滚动不溢出, 曲目行仍可点, 收起回到 3 行', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 1200 字左右: 展开后内容远高于屏高(复核实测 1600 字曾溢出 903px)。
    final huge = List.filled(40, '这张专辑的简介很长, 用来验证展开后的头部限高与曲目表可见性。').join();
    List<rust.SongDto>? played;
    installPlaybackSpy((songs, index) => played = songs);
    addTearDown(resetPlaybackSpy);
    final albumWithHugeDesc = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: 'AD:HOUSE 4',
      coverUrl: null,
      artist: 'Diverse System',
      description: huge,
      songs: [song(1, '以父之名'), song(2, '晴天')],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => albumWithHugeDesc,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final collapsedHeight = tester.getRect(find.text(huge)).height;
    expect(tester.takeException(), isNull);

    // 展开: 头部不再是「限高 + 自己滚」的固定高子项, 而是整页滚动区被撑长
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '展开后不得 RenderFlex overflow');
    expect(
      tester.widgetList<Text>(expandedParagraphs()).map((w) => w.data).join(),
      huge,
      reason: '超长简介展开后不截断、不漏字、不重复',
    );

    // 「收起」被超长文本推到视口外: 整页滚到它再点
    await tester.scrollUntilVisible(find.text('收起'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();

    // 收起: 回到 3 行截断, 高度与展开前一致
    final back = tester.widget<Text>(find.text(huge));
    expect(back.maxLines, 3);
    expect(
      tester.getRect(find.text(huge)).height,
      moreOrLessEquals(collapsedHeight, epsilon: 0.5),
      reason: '收起后回到 3 行高度',
    );
    expect(tester.takeException(), isNull);

    // 曲目行仍在同一滚动区里且可点(改前展开会把曲目表挤没):
    // 整页滚动后曲目被推到简介下方, 滚到它再点 —— 行为断言不变(能用新队列起播)。
    await tester.scrollUntilVisible(find.text('晴天'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('晴天'));
    await tester.pumpAndSettle();
    expect(played?.length, 2);
    expect(played![1].name, '晴天');
  });

  testWidgets('艺人行: multimatch 无命中时走综合搜索艺人板块兜底后打开 id', (tester) async {
    BigInt? openedId;
    String? openedName;
    final calls = <String>[];
    // 实测 AD:HOUSE 4: 专辑 artist = Diverse System(id 19185), 但曲目 ar[].id 为 0,
    // 且 multimatch 对该名字返回空 ⇒ 只能靠综合搜索的艺人板块兜底。
    final diverse = rust.AlbumDetailDto(
      id: BigInt.from(9),
      name: 'AD:HOUSE 4',
      coverUrl: null,
      artist: 'Diverse System',
      description: '',
      songs: [
        fakeSong(
          id: 1,
          name: 'Track',
          artist: 'Diverse System',
          artistId: 0,
          albumId: 9,
        ),
      ],
    );
    await tester.pumpWidget(
      host(() {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => diverse,
          // 生产默认就是 resolveArtistIdByName; 这里只把两个只读接口换成假数据。
          resolveArtistId: (name) => resolveArtistIdByName(
            name,
            exact: (k) async {
              calls.add('exact:$k');
              return const rust.SearchExact(
                orders: [],
                artists: [],
                playlists: [],
                podcasts: [],
              );
            },
            searchAll: (k) async {
              calls.add('all:$k');
              return rust.SearchBundleDto(
                songs: const [],
                songTotal: BigInt.zero,
                artists: [
                  rust.SearchArtist(
                    id: BigInt.from(19185),
                    name: 'Diverse System',
                    alias: '',
                    albumCount: BigInt.zero,
                    musicCount: BigInt.zero,
                  ),
                ],
                albums: const [],
                playlists: const [],
                podcasts: const [],
                users: const [],
                mvs: const [],
              );
            },
          ),
          onOpenArtist: (id, name) {
            openedId = id;
            openedName = name;
          },
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Diverse System').first);
    await tester.pumpAndSettle();

    expect(calls, ['exact:Diverse System', 'all:Diverse System']);
    expect(find.textContaining('没有找到艺人'), findsNothing);
    expect(openedId, BigInt.from(19185));
    expect(openedName, 'Diverse System');
  });

  testWidgets('300dp + 1.25 字号不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showAlbumPreview(
                  ctx,
                  albumId: BigInt.from(9),
                  albumName: '一个特别特别长的专辑名称用来测试小屏溢出情况',

                  loadAlbum: (_) async => album(),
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
    expect(find.text('以父之名'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('专辑页曲目行: 已收藏歌曲显示实心红心(宿主 isLiked)', (tester) async {
    final actionHost = SongActionHost(
      loggedIn: true,
      isLiked: (id) => id == BigInt.from(1),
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
      AppActions(
        host: actionHost,
        child: host(() {
          showAlbumPreview(
            tester.element(find.text('open')),
            albumId: BigInt.from(9),
            loadAlbum: (_) async => album(),
          );
        }),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('以父之名'), findsOneWidget);
    expect(find.text('晴天'), findsOneWidget);
    // id=1《以父之名》已收藏 ⇒ 可点实心; id=2《晴天》未收藏 ⇒ 可点空心
    expect(find.byTooltip('取消喜欢'), findsOneWidget);
    expect(find.byTooltip('喜欢'), findsOneWidget);
  });
}
