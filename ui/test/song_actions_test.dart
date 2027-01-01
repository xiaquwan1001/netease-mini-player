import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/home/song_action_wiring.dart';
import 'package:minincm/src/local_audio.dart' show localAudioTrackIdValue;
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/section_header.dart' show SectionTitle;
import 'package:minincm/src/song_actions.dart';

import 'support/clipboard.dart';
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
  int preloadCalls = 0;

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
    counts: (_) async {
      preloadCalls++;
      return const SongActionCounts();
    },
    mvId: (_) async {
      preloadCalls++;
      return null;
    },
    openMv: (_, _) async {},
  );
}

// 本文件沿用 fakeSong 这个名字(调用点很多), 具体构造委托共享工厂(fakes.fakeSong)。
rust.SongDto fakeSong({
  BigInt? artistId,
  BigInt? albumId,
  String artist = '测试艺人',
}) => fakes.fakeSong(
  id: 42,
  name: '测试歌曲',
  artist: artist,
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

  testWidgets('本地文件只允许复制标题, 不向云端预取或提交哨兵 ID', (tester) async {
    final host = FakeHost();
    await tester.pumpWidget(
      app(host, fakes.fakeSong(id: localAudioTrackIdValue)),
    );
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    expect(find.text('复制歌曲名'), findsOneWidget);
    expect(find.text('收藏到歌单'), findsNothing);
    expect(find.text('查看评论'), findsNothing);
    expect(find.text('分享'), findsNothing);
    expect(host.preloadCalls, 0);
  });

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

  testWidgets('未登录也能复制完整歌曲名，不附带艺人、专辑或分享链接', (tester) async {
    final writes = trackClipboard(tester);
    final host = FakeHost(loggedIn: false);
    final song = fakes.fakeSong(id: 42, name: '测试歌曲🎵 (Live) ' * 6);
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('复制歌曲名'));
    await tester.tap(find.text('复制歌曲名'));
    await tester.pumpAndSettle();

    expect(writes, [song.name]);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('名称已复制'), findsOneWidget);
    expect(host.shareCalls, 0);
  });

  testWidgets('剪贴板不可用时给出失败提示，不误报复制成功', (tester) async {
    trackClipboard(tester, fail: true);
    await tester.pumpWidget(app(FakeHost(), fakeSong()));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('复制歌曲名'));
    await tester.tap(find.text('复制歌曲名'));
    await tester.pumpAndSettle();
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(find.text('名称已复制'), findsNothing);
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

  testWidgets('artistId 为 0 且没有艺人名 ⇒ 艺人入口仍禁用', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.zero, artist: '  ');
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息')).onTap,
      isNull,
    );

    await tester.ensureVisible(find.text('艺人信息'));
    await tester.tap(find.text('艺人信息'));
    await tester.pumpAndSettle();
    expect(host.openArtistCalls, 0);
  });

  // 判据与 wiring 同口径(splitArtistLine): 只有分隔符也算"没有艺人名",
  // 不能让入口"可点 → 点开立即 toast"。
  testWidgets('artist 只有分隔符(artistId 为 0) ⇒ 艺人入口禁用', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.zero, artist: ' / 、& ');
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息')).onTap,
      isNull,
    );
  });

  // 名字缺失但有 id: 改前靠 artistId 打开的行为不能因为名字重构而收窄。
  testWidgets('artistId > 0 但 artist 为空 ⇒ 入口可点且仍调用 openArtist', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.from(888), artist: '');
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息')).onTap,
      isNotNull,
    );
    await tester.ensureVisible(find.text('艺人信息'));
    await tester.tap(find.text('艺人信息'));
    await tester.pumpAndSettle();

    expect(host.openArtistCalls, 1);
    expect(find.text('这首歌没有关联艺人信息'), findsNothing);
  });

  // 2026-12-11 用户反馈(歌 Someday (feat. Kiri)): 上游 cloudsearch 对多艺人曲目
  // 回 `ar:[{id:0,Lvndr},{id:0,Kiri}]`, 只看 artistId 会把入口灰掉且没得选。
  // 新口径: 有名字就能点(wiring 负责选人/解析 id), 专辑不看名字。
  testWidgets('artistId 为 0 但有艺人名 ⇒ 艺人入口可点并触发 openArtist', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.zero, albumId: BigInt.zero);
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息')).onTap,
      isNotNull,
    );
    // 专辑入口不看名字: albumId 为 0 仍然禁用
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '专辑信息')).onTap,
      isNull,
    );

    await tester.ensureVisible(find.text('艺人信息'));
    await tester.tap(find.text('艺人信息'));
    await tester.pumpAndSettle();
    expect(host.openArtistCalls, 1);
    expect(host.openAlbumCalls, 0);
  });

  testWidgets('多艺人行(artist: A / B)时艺人入口可点', (tester) async {
    final host = FakeHost();
    final song = fakeSong(artistId: BigInt.zero, artist: 'Lvndr / Kiri');
    await tester.pumpWidget(app(host, song));
    await tester.tap(find.byType(SongOverflowButton));
    await tester.pumpAndSettle();

    final tile = tester.widget<ListTile>(find.widgetWithText(ListTile, '艺人信息'));
    expect(tile.onTap, isNotNull);
    await tester.ensureVisible(find.text('艺人信息'));
    await tester.tap(find.text('艺人信息'));
    await tester.pumpAndSettle();
    expect(host.openArtistCalls, 1);
  });

  // wiring 层的多艺人选择: 解析/打开都可注入, 全程不联网。
  group('wiring: 菜单「艺人信息」的多艺人语义', () {
    late BuildContext ctx;
    late List<String> resolved;
    late List<String> opened;

    SongActionWiring wiring() {
      return SongActionWiring(
        contextOf: () => ctx,
        toast: (_) {},
        isMounted: () => true,
        loggedIn: () => true,
        isLiked: (_) => false,
        markLiked: (_, _) {},
        queueChanged: () {},
        queue: PlayQueue<rust.SongDto>(),
        playSongsList: (_, _) async {},
        currentSong: () => null,
        markManualEntry: (_) {},
        syncActionState: () async {},
        openPlaylist: (_) async {},
        resolveArtistId: (name) async {
          resolved.add(name);
          return BigInt.from(777);
        },
        onOpenArtist: (id, name) => opened.add('$name:$id'),
      );
    }

    Future<void> pumpHost(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
    }

    setUp(() {
      resolved = [];
      opened = [];
    });

    testWidgets('id 为 0 的多艺人: 弹「选择艺人」, 选中的名字走名字解析', (tester) async {
      await pumpHost(tester);
      unawaited(
        wiring().buildHost().openArtist(
          fakeSong(artistId: BigInt.zero, artist: 'Lvndr / Kiri'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('选择艺人'), findsOneWidget);
      expect(find.text('Lvndr'), findsOneWidget);
      expect(find.text('Kiri'), findsOneWidget);

      await tester.tap(find.text('Kiri'));
      await tester.pumpAndSettle();

      expect(resolved, ['Kiri'], reason: '非第一个名字不能用曲目的 artistId');
      expect(opened, ['Kiri:777']);
    });

    testWidgets('多艺人选第一个且 artistId 已知: 不联网解析, 直接用曲目 id', (tester) async {
      await pumpHost(tester);
      unawaited(
        wiring().buildHost().openArtist(
          fakeSong(artistId: BigInt.from(4242), artist: 'A / B'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('A'));
      await tester.pumpAndSettle();

      expect(resolved, isEmpty);
      expect(opened, ['A:4242']);
    });

    testWidgets('第一位艺人缺名: 不能把第一位的 ID 给下一位', (tester) async {
      await pumpHost(tester);
      unawaited(
        showSongActionsSheet(
          ctx,
          fakeSong(artistId: BigInt.from(4242), artist: ' / B'),
          wiring().buildHost(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('艺人信息'));
      await tester.tap(find.text('艺人信息'));
      await tester.pumpAndSettle();
      expect(find.text('选择艺人'), findsNothing);
      expect(resolved, ['B']);
      expect(opened, ['B:777']);
    });

    testWidgets('名字缺失但 artistId 已知: 按 id 打开, 展示名回落「艺人」', (tester) async {
      await pumpHost(tester);
      unawaited(
        wiring().buildHost().openArtist(
          fakeSong(artistId: BigInt.from(888), artist: ' / '),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('这首歌没有关联艺人信息'), findsNothing);
      expect(resolved, isEmpty);
      expect(opened, ['艺人:888']);
    });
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
      dislike: (_, _) async => disliked++,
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
  // 锁定各来源的菜单项、组标题与组内顺序。门控与禁用态另有用例。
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
      dislike: (_, _) async {},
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
        '复制歌曲名',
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
        '复制歌曲名',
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
        '复制歌曲名',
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
