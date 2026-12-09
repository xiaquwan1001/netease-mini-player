import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/section_header.dart' show SectionTitle;
import 'package:minincm/src/song_actions.dart';

import 'support/fakes.dart' as fakes;

/// 假 host: 记录各回调的调用次数(通过 Host 闭包, 不再 implements)
class FakeHost {
  FakeHost({this.loggedIn = true});

  bool loggedIn;

  int toggleLikeCalls = 0;
  int playNextCalls = 0;
  int addToPlaylistCalls = 0;
  int shareCalls = 0;
  int commentsCalls = 0;
  int openArtistCalls = 0;
  int openAlbumCalls = 0;
  int downloadCalls = 0;

  /// 可赋值以便个别用例换成抛异常的实现
  Future<void> Function(rust.SongDto song)? playNextOverride;

  late final SongActionHost host = SongActionHost(
    loggedIn: loggedIn,
    isLiked: (_) => false,
    toggleLike: (_) async => toggleLikeCalls++,
    playNext: (song) async {
      if (playNextOverride != null) return playNextOverride!(song);
      playNextCalls++;
    },
    addToPlaylist: (_) async => addToPlaylistCalls++,
    share: (_) async => shareCalls++,
    comments: (_) async => commentsCalls++,
    openArtist: (_) async => openArtistCalls++,
    openAlbum: (_) async => openAlbumCalls++,
    download: (_) async => downloadCalls++,
  );
}

// 本文件沿用 fakeSong 这个名字(调用点很多), 具体构造委托共享工厂(fakes.fakeSong)。
rust.SongDto fakeSong({BigInt? artistId, BigInt? albumId}) => fakes.fakeSong(
  id: 42,
  name: '测试歌曲',
  artist: '测试艺人',
  artistId: (artistId ?? BigInt.one).toInt(),
  album: '测试专辑',
  albumId: (albumId ?? BigInt.one).toInt(),
  durationMs: 200000,
);

void main() {
  Widget app(
    FakeHost fake,
    rust.SongDto song, {
    SongActionSource source = SongActionSource.other,
  }) => MaterialApp(
    home: Scaffold(
      body: AppActions(
        host: fake.host,
        child: SongOverflowButton(song: song, source: source),
      ),
    ),
  );

  testWidgets('点击 ... 打开动作面板并展示全部菜单项', (tester) async {
    final host = FakeHost();
    await tester.pumpWidget(app(host, fakeSong()));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('喜欢'), findsOneWidget);
    expect(find.text('收藏到歌单'), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('查看评论'), findsOneWidget);
    expect(find.text('艺人信息'), findsOneWidget);
    expect(find.text('专辑信息'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
  });

  testWidgets('点下一首播放关闭面板并计数 +1', (tester) async {
    final host = FakeHost();
    await tester.pumpWidget(app(host, fakeSong()));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下一首播放'));
    await tester.pumpAndSettle();

    expect(host.playNextCalls, 1);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('artistId/albumId 为 0 时艺人/专辑入口禁用', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.zero, albumId: BigInt.zero);
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息')).onTap,
      isNull,
    );
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '专辑信息')).onTap,
      isNull,
    );

    await tester.ensureVisible(find.text('艺人信息'));
    await tester.tap(find.text('艺人信息'));
    await tester.pumpAndSettle();
    expect(host.openArtistCalls, 0);
  });

  testWidgets('回调抛异常时提示 操作失败', (tester) async {
    final host = FakeHost();
    var failedCalls = 0;
    host.playNextOverride = (song) async {
      failedCalls++;
      throw StateError('网络异常');
    };
    await tester.pumpWidget(app(host, fakeSong()));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('下一首播放'));
    await tester.pumpAndSettle();

    expect(failedCalls, 1);
    expect(find.textContaining('操作失败'), findsOneWidget);
  });

  testWidgets('挂了"不感兴趣"回调才显示该菜单项', (tester) async {
    var disliked = 0;
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
      dislike: (_) async => disliked++,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppActions(
            host: host,
            // "不感兴趣"只在日推/FM 来源显示
            child: SongOverflowButton(
              song: fakeSong(),
              source: SongActionSource.dailyRecommend,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    expect(find.text('不感兴趣'), findsOneWidget);
    // 统一标题栏占 52px 后, 末项在默认视口折叠线下; 与日推用例同样先 ensureVisible
    await tester.ensureVisible(find.text('不感兴趣'));
    await tester.tap(find.text('不感兴趣'));
    await tester.pumpAndSettle();
    expect(disliked, 1);
  });

  testWidgets('没有回调时不显示"不感兴趣"与"相似歌曲"', (tester) async {
    await tester.pumpWidget(app(FakeHost(), fakeSong()));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    expect(find.text('不感兴趣'), findsNothing);
    expect(find.text('相似歌曲'), findsNothing);
  });

  testWidgets('未挂 AppActions 时按钮渲染为空', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SongOverflowButton(song: fakeSong())),
      ),
    );
    expect(find.byType(SongOverflowButton), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsNothing);
  });

  testWidgets('300dp + 1.25 字号不溢出', (tester) async {
    tester.view.physicalSize = const Size(300, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = FakeHost();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: child!,
        ),
        home: Scaffold(
          body: AppActions(
            host: fake.host,
            child: SongOverflowButton(song: fakeSong()),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('菜单打开后补上 喜欢/评论/分享 的数量级(与原版对齐)', (tester) async {
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
      counts: (_) async => const SongActionCounts(
        liked: '1w+',
        comments: '100w+',
        shares: '3k+',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppActions(
            host: host,
            child: SongOverflowButton(song: fakeSong()),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(find.text('1w+'), findsOneWidget);
    expect(find.text('100w+'), findsOneWidget);
    expect(find.text('3k+'), findsOneWidget);
    // 计数是装饰: 原有菜单项一个都不能少
    expect(find.text('喜欢'), findsOneWidget);
    expect(find.text('查看评论'), findsOneWidget);
  });

  // 分组(2026-12-09 渐进呈现 P2): 12~14 项平铺 → 4 组。
  //
  // 锁的是两件事: ①同一来源下菜单项**文案多重集**与改前逐字一致(不新增/不删除动作);
  // ②组标题与组内项顺序。门控与禁用态另有用例(song_action_source_test 等)。
  group('菜单按 4 组排列', () {
    /// 菜单项文案(按视觉顺序)。组标题是 [SectionTitle], 不在 ListTile 里;
    /// 首个 ListTile 是曲目头部(歌名/艺人), 所以按 ListTile 取就是纯动作项。
    List<String> labels(WidgetTester tester) => tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((tile) => (tile.title as Text).data!)
        .skip(1)
        .toList();

    List<String> groupTitles(WidgetTester tester) => tester
        .widgetList<SectionTitle>(find.byType(SectionTitle))
        .map((title) => title.title)
        .toList();

    /// 挂了全部可选动作(相似/百科/MV/不感兴趣)的 host
    SongActionHost fullHost() => SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
      similarSongs: (_) async {},
      dislike: (_) async {},
      songWiki: (_) async {},
      mvId: (_) async => BigInt.from(5432),
      openMv: (_, _) async {},
    );

    Future<void> open(WidgetTester tester, SongActionSource source) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppActions(
              host: fullHost(),
              child: SongOverflowButton(song: fakeSong(), source: source),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(SongOverflowButton));
      await tester.pumpAndSettle();
    }

    testWidgets('日推来源: 项目文案多重集与改前一致 + 组内顺序固定', (tester) async {
      await open(tester, SongActionSource.dailyRecommend);

      expect(labels(tester), [
        // 播放与收藏
        '下一首播放',
        '喜欢',
        '收藏到歌单',
        // 社区
        '分享',
        '查看评论',
        // 跳转
        '艺人信息',
        '专辑信息',
        '相似歌曲',
        '官方 MV',
        '歌曲百科',
        // 更多
        '下载',
        '不感兴趣',
      ]);
      expect(groupTitles(tester), ['播放与收藏', '社区', '跳转', '更多']);
    });

    testWidgets('歌单来源: 只少了「不感兴趣」, 4 个组标题照旧', (tester) async {
      await open(tester, SongActionSource.playlist);

      expect(labels(tester), [
        '下一首播放',
        '喜欢',
        '收藏到歌单',
        '分享',
        '查看评论',
        '艺人信息',
        '专辑信息',
        '相似歌曲',
        '官方 MV',
        '歌曲百科',
        '下载',
      ]);
      // 「更多」组只剩下载, 组标题不因组内少一项而消失
      expect(groupTitles(tester), ['播放与收藏', '社区', '跳转', '更多']);
    });

    testWidgets('最小 host(无可选动作): 项集与改前一致, 无空组', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppActions(
              host: FakeHost().host,
              child: SongOverflowButton(song: fakeSong()),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(SongOverflowButton));
      await tester.pumpAndSettle();

      expect(labels(tester), [
        '下一首播放',
        '喜欢',
        '收藏到歌单',
        '分享',
        '查看评论',
        '艺人信息',
        '专辑信息',
        '下载',
      ]);
      expect(groupTitles(tester), ['播放与收藏', '社区', '跳转', '更多']);
    });

    testWidgets('组标题在 300dp + 1.25 字号下不溢出', (tester) async {
      tester.view.physicalSize = const Size(300, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
            child: child!,
          ),
          home: Scaffold(
            body: AppActions(
              host: fullHost(),
              child: SongOverflowButton(
                song: fakeSong(),
                source: SongActionSource.dailyRecommend,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(SongOverflowButton));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(groupTitles(tester), ['播放与收藏', '社区', '跳转', '更多']);
    });
  });

  testWidgets('计数加载失败时菜单照常可用(不显示计数, 不报错)', (tester) async {
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
      playNext: (_) async {},
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
      counts: (_) async => throw Exception('boom'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppActions(
            host: host,
            child: SongOverflowButton(song: fakeSong()),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(find.text('喜欢'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
