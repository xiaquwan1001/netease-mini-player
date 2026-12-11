import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart';
import 'package:minincm/src/artist_lookup.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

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

  testWidgets('专辑预览: AppBar 收藏图标切换收藏/取消', (tester) async {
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

  testWidgets('专辑预览: albumId 为 0 时只显示封面标题(无网络请求)', (tester) async {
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
    final expanded = tester.widget<Text>(find.text(longDescription));
    expect(expanded.maxLines, isNull);
    expect(expanded.overflow, isNull);
    expect(
      tester.getRect(find.text(longDescription)).height,
      greaterThan(collapsedHeight),
      reason: '展开后显示完整文本',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('超长简介展开: 头部限高不溢出, 曲目行仍可点, 收起回到 3 行', (tester) async {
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

    // 展开: 头部限高(屏高 45%)后自己滚, 不再撑爆外层 Column
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '展开后不得 RenderFlex overflow');
    expect(
      tester.widget<Text>(find.text(huge)).maxLines,
      isNull,
      reason: '展开态不再截断',
    );

    // 曲目行仍在树上且可点(改前展开会把曲目表挤没)
    expect(find.text('晴天'), findsOneWidget);
    await tester.tap(find.text('晴天'));
    await tester.pumpAndSettle();
    expect(played?.length, 2);
    expect(played![1].name, '晴天');

    // 「收起」按钮此刻被超长文本推到头部滚动区下方: 先把头部滚到底再点
    final headerScroll = find.ancestor(
      of: find.text(huge),
      matching: find.byType(SingleChildScrollView),
    );
    expect(headerScroll, findsOneWidget, reason: '头部是独立滚动区');
    await tester.drag(headerScroll, const Offset(0, -4000));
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
}
