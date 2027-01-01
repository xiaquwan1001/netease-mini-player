import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/i18n/i18n.dart';
import 'package:minincm/src/playback_bridge.dart';
import 'package:minincm/src/radio_explore_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_actions.dart';

import 'support/playback_spy.dart';

rust.RadioCategory _cat(int id, String name) =>
    rust.RadioCategory(id: BigInt.from(id), name: name, coverUrl: '');

rust.PodcastRadio _radio(
  int id,
  String name, {
  String dj = '主播',
  int progs = 12,
  BigInt? plays,
}) => rust.PodcastRadio(
  id: BigInt.from(id),
  name: name,
  coverUrl: '',
  description: '',
  djName: dj,
  djId: BigInt.zero,
  programCount: BigInt.from(progs),
  playCount: plays ?? BigInt.from(6555956),
  subCount: BigInt.zero,
);

rust.RadioExploreHome _home({int cats = 3, int picks = 2}) =>
    rust.RadioExploreHome(
      categories: List.generate(cats, (i) => _cat(2001 + i, '分类$i')),
      picks: List.generate(
        picks,
        (i) => rust.RadioPick(
          categoryId: BigInt.from(2001 + i),
          categoryName: '分类$i',
          radios: [_radio(526564706 + i, '精选电台$i')],
        ),
      ),
    );

rust.RadioToplistDto _top(String kind) => rust.RadioToplistDto(
  kind: kind,
  radios: kind == 'hot' || kind == 'pay'
      ? [
          rust.RadioRankedRadio(
            rank: 1,
            lastRank: 3,
            radioId: BigInt.from(792868378),
            name: '榜单电台0',
            coverUrl: '',
            djName: '一条小团团OvO',
            category: '创作翻唱',
            playCount: BigInt.from(131838544),
            programCount: BigInt.from(56),
            subCount: BigInt.from(456521),
            score: BigInt.from(116563),
            rcmdText: '可神经可温柔的宝藏女声',
          ),
        ]
      : const [],
  djs: kind == 'popular'
      ? [
          rust.RadioRankedDj(
            rank: 1,
            lastRank: 3,
            userId: BigInt.from(97137413),
            nickname: '薛之谦',
            avatarUrl: '',
            score: BigInt.from(2591496),
            followedCount: BigInt.from(21579876),
          ),
        ]
      : const [],
  programs: kind == 'program'
      ? [
          rust.RadioRankedProgramDto(
            rank: 1,
            lastRank: 3,
            program: _program(9001, '深夜电台第 100 期', hasSong: true),
          ),
          rust.RadioRankedProgramDto(
            rank: 2,
            lastRank: -1,
            program: _program(9002, '无音频的节目', hasSong: false),
          ),
        ]
      : const [],
);

rust.PodcastProgramDto _program(int id, String name, {required bool hasSong}) =>
    rust.PodcastProgramDto(
      id: BigInt.from(id),
      name: name,
      coverUrl: '',
      durationMs: BigInt.from(924000),
      djName: '主播小张',
      radioId: BigInt.from(526564706),
      radioName: '伴听FM',
      description: '',
      song: hasSong
          ? rust.SongDto(
              id: BigInt.from(777001),
              name: 'song-777001',
              artist: '主播小张',
              artistId: BigInt.one,
              album: '伴听FM',
              albumId: BigInt.one,
              coverUrl: null,
              durationMs: BigInt.from(924000),
              fee: 0,
              vip: false,
              paid: false,
              playable: true,
            )
          : null,
    );

Future<void> _pump(
  WidgetTester tester, {
  Future<rust.RadioExploreHome?> Function()? home,
  Future<List<rust.PodcastRadio>> Function(BigInt)? recommend,
  Future<rust.RadioToplistDto?> Function(String)? toplist,
  void Function(BuildContext, rust.PodcastRadio)? onOpenRadio,
  void Function(List<rust.SongDto>, int)? onPlaySongs,
}) async {
  PlaybackBridge.instance.resetDebugOverride();
  if (onPlaySongs != null) installPlaybackSpy(onPlaySongs);
  await tester.pumpWidget(
    MaterialApp(
      home: RadioExplorePage(
        loadHome: home,
        loadRecommend: recommend,
        loadToplist: toplist,
        onOpenRadio: onOpenRadio,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 长标题走跑马灯(无限循环动画)时 pumpAndSettle 永不收敛, 固定推进若干帧
/// 让 FutureBuilder/布局稳定即可(与 queue_sheet_test 同款处理).
Future<void> pumpFrames(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('首页: 分类胶囊 + 精选分组 + 榜单', (tester) async {
    await _pump(
      tester,
      home: () async => _home(),
      toplist: (kind) async => _top(kind),
    );
    expect(find.text('精选'), findsOneWidget);
    expect(find.text('分类0'), findsWidgets); // 胶囊 + 分组标题
    expect(find.text('精选电台0'), findsOneWidget);
    expect(find.text('播客榜单'), findsOneWidget);
    expect(find.text('榜单电台0'), findsOneWidget); // hot 榜电台
  });

  for (final (label, pick, select) in [
    ('短分组', '故事', false),
    ('长分组', '音乐创作与独立音乐人的幕后故事', false),
    ('英文分类推荐', '故事', true),
  ]) {
    testWidgets('窄屏大字号：$label 标题单行，首屏可点第三个播客', (tester) async {
      tester.view.devicePixelRatio = 1;
      // 窄屏分屏窗口：一组 3 个播客，标题不应把最后一个名称挤到首屏外。
      tester.view.physicalSize = const Size(300, 400);
      tester.platformDispatcher.textScaleFactorTestValue = 1.625;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      I18n.debugSetLanguage(select ? 'en' : 'zh');
      addTearDown(() => I18n.debugSetLanguage(null));
      addTearDown(resetPlaybackSpy);
      final opened = <BigInt>[];
      final requests = <BigInt>[];
      var plays = 0;
      final category = _cat(7, '音乐');
      await _pump(
        tester,
        home: () async => rust.RadioExploreHome(
          categories: [category],
          picks: [
            rust.RadioPick(
              categoryId: BigInt.one,
              categoryName: pick,
              radios: List.generate(3, (i) => _radio(10 + i, '精选$i')),
            ),
          ],
        ),
        recommend: (id) async {
          requests.add(id);
          return List.generate(3, (i) => _radio(20 + i, '推荐$i'));
        },
        toplist: (_) async => null,
        onOpenRadio: (_, radio) => opened.add(radio.id),
        onPlaySongs: (_, _) => plays++,
      );
      if (select) {
        await tester.ensureVisible(find.text(category.name));
        await tester.pumpAndSettle();
        await tester.tap(find.text(category.name));
        await tester.pumpAndSettle();
      }
      final title = select ? trArgs('「{0}」推荐播客', [category.name]) : pick;
      final third = find.text(select ? '推荐2' : '精选2');
      final heading = find.text(title);
      expect(
        third.hitTestable(),
        findsOneWidget,
        reason:
            '标题 ${tester.getRect(heading)} 不应把第三项 ${tester.getRect(third)} 挤出首屏',
      );
      expect(
        tester.getSize(heading).height,
        lessThanOrEqualTo(tester.getSize(third).height),
      );
      if (select) {
        // 不能仅截断英文标题，导致末尾的分类名也被省略。
        expect(title, contains(category.name));
        final end = title.indexOf(category.name) + category.name.length;
        final paragraph = tester.renderObject<RenderParagraph>(heading);
        expect(
          paragraph.getBoxesForSelection(
            TextSelection(baseOffset: end - 1, extentOffset: end),
          ),
          isNotEmpty,
        );
      }
      expect(opened, isEmpty);
      await tester.tap(third);
      expect(opened, [BigInt.from(select ? 22 : 12)]);
      expect(requests, select ? [category.id] : isEmpty);
      expect(plays, 0);
    });
  }

  testWidgets('分类切换: 点分类拉推荐电台, 切回精选恢复分组', (tester) async {
    var recommendCalls = 0;
    await _pump(
      tester,
      home: () async => _home(),
      recommend: (cateId) async {
        recommendCalls++;
        expect(cateId, BigInt.from(2001));
        return [_radio(980333710, '分类推荐电台', dj: '音乐疗愈研究所', plays: BigInt.zero)];
      },
      toplist: (kind) async => _top(kind),
    );
    expect(recommendCalls, 0);
    await tester.tap(find.text('分类0').first); // 胶囊
    await tester.pumpAndSettle();
    expect(recommendCalls, 1);
    expect(find.text('「分类0」推荐播客'), findsOneWidget);
    expect(find.text('分类推荐电台'), findsOneWidget);
    // 切回精选
    await tester.tap(find.text('精选'));
    await tester.pumpAndSettle();
    expect(recommendCalls, 1);
    expect(find.text('精选电台0'), findsOneWidget);
  });

  testWidgets('分类重试只拉当前分类，旧分类迟到不替换可点的播客', (tester) async {
    final old = Completer<List<rust.PodcastRadio>>();
    final requests = <BigInt>[];
    final opened = <BigInt>[];
    final kinds = <String>[];
    await _pump(
      tester,
      home: () async => _home(picks: 0),
      recommend: (id) async {
        requests.add(id);
        if (id == BigInt.from(2001)) return old.future;
        if (requests.length == 2) throw Exception('[internal] unavailable');
        return [_radio(42, '当前播客')];
      },
      toplist: (kind) async {
        kinds.add(kind);
        return _top(kind);
      },
      onOpenRadio: (_, radio) => opened.add(radio.id),
    );
    await tester.tap(find.text('分类0'));
    await tester.pump();
    await tester.tap(find.text('分类1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('当前播客'), findsOneWidget);
    old.complete([_radio(17, '旧播客')]);
    await tester.pumpAndSettle();
    expect(find.text('旧播客'), findsNothing);
    expect(find.text('「分类1」推荐播客'), findsOneWidget);
    expect(opened, isEmpty);
    await tester.tap(find.text('当前播客'));
    expect(opened, [BigInt.from(42)]);
    expect(requests, [2001, 2002, 2002].map(BigInt.from));
    expect(kinds, ['hot']);
  });

  testWidgets('榜单切走再切回，旧请求的失败不能盖掉同榜新结果', (tester) async {
    final old = Completer<rust.RadioToplistDto?>();
    final kinds = <String>[];
    await _pump(
      tester,
      home: () async => _home(picks: 0),
      toplist: (kind) async {
        kinds.add(kind);
        if (kinds.length == 2) return old.future;
        return _top(kind);
      },
    );
    await tester.tap(find.text('主播'));
    await tester.pump();
    await tester.tap(find.text('新晋'));
    await tester.pumpAndSettle();
    expect(find.text('该榜单暂无数据'), findsOneWidget);
    await tester.tap(find.text('主播'));
    await tester.pumpAndSettle();
    expect(find.text('薛之谦'), findsOneWidget);
    old.completeError(Exception('[internal] unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);
    expect(find.text('薛之谦'), findsOneWidget);
    expect(kinds, ['hot', 'popular', 'new', 'popular']);
  });

  testWidgets('长分类列表滚到底再返回不重拉，下拉刷新各重取一次', (tester) async {
    final requests = <BigInt>[];
    final kinds = <String>[];
    await _pump(
      tester,
      home: () async => _home(picks: 0),
      recommend: (id) async {
        requests.add(id);
        return List.generate(
          40,
          (i) => _radio(i + 1, '播客${requests.length}-$i'),
        );
      },
      toplist: (kind) async {
        kinds.add(kind);
        return _top(kind);
      },
    );
    await tester.tap(find.text('分类0'));
    await tester.pumpAndSettle();
    expect(find.text('播客1-0'), findsOneWidget);
    expect(find.text('播客1-39'), findsNothing);
    final scroll = find.byType(CustomScrollView);
    await tester.dragUntilVisible(
      find.text('榜单电台0'),
      scroll,
      const Offset(0, -400),
    );
    await tester.pumpAndSettle();
    expect(find.text('榜单电台0').hitTestable(), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('精选'),
      scroll,
      const Offset(0, 400),
    );
    await tester.pumpAndSettle();
    expect(find.text('播客1-0'), findsOneWidget);
    expect(kinds, ['hot']);
    expect(requests, [BigInt.from(2001)]);
    // dragUntilVisible 对齐首个胶囊后，顶部还可能有一段页面留白没滚出来。
    await tester.drag(scroll, const Offset(0, 80));
    await tester.pumpAndSettle();
    await tester.drag(scroll, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(kinds, ['hot', 'hot']);
    expect(requests, [BigInt.from(2001), BigInt.from(2001)]);
    expect(find.text('播客2-0'), findsOneWidget);
  });

  testWidgets('推荐空态 + 榜单切换到主播榜', (tester) async {
    await _pump(
      tester,
      home: () async => _home(),
      recommend: (cateId) async => const [],
      toplist: (kind) async => _top(kind),
    );
    await tester.tap(find.text('分类1').first);
    await tester.pumpAndSettle();
    expect(find.text('该分类暂无推荐播客'), findsOneWidget);
    // 切主播榜: djs 行显示昵称与粉丝
    await tester.tap(find.text('主播'));
    await tester.pumpAndSettle();
    expect(find.text('薛之谦'), findsOneWidget);
    expect(find.textContaining('粉丝'), findsOneWidget);
  });

  testWidgets('错误态可重试: 首页失败给重试, 点击后恢复', (tester) async {
    var fail = true;
    await _pump(
      tester,
      home: () async {
        if (fail) throw Exception('[network] boom');
        return _home();
      },
      toplist: (kind) async => _top(kind),
    );
    expect(find.textContaining('加载失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('精选电台0'), findsOneWidget);
  });

  testWidgets('行点击回调携带电台 DTO', (tester) async {
    rust.PodcastRadio? opened;
    await _pump(
      tester,
      home: () async => _home(),
      toplist: (kind) async => _top(kind),
      onOpenRadio: (ctx, radio) => opened = radio,
    );
    await tester.tap(find.text('精选电台0'));
    expect(opened?.id, BigInt.from(526564706));
    // 榜单行也能打开(把榜单电台转成 PodcastRadioDto)
    await tester.tap(find.text('榜单电台0'));
    expect(opened?.id, BigInt.from(792868378));
    expect(opened?.name, '榜单电台0');
  });

  testWidgets('节目榜页签: 渲染排名/节目名/电台/主播/时长, 点行直接播放', (tester) async {
    List<rust.SongDto>? played;
    var playIndex = -1;
    rust.PodcastRadio? opened;
    await _pump(
      tester,
      home: () async => _home(),
      toplist: (kind) async => _top(kind),
      onOpenRadio: (ctx, radio) => opened = radio,
      onPlaySongs: (songs, i) {
        played = songs;
        playIndex = i;
      },
    );
    await tester.tap(find.text('节目'));
    await tester.pumpAndSettle();
    expect(find.text('深夜电台第 100 期'), findsOneWidget);
    expect(find.textContaining('伴听FM'), findsWidgets); // 两条节目同电台
    expect(find.textContaining('主播小张'), findsWidgets);
    expect(find.textContaining('15:24'), findsWidgets); // 924000ms
    // 有音频的节目直接走播放回调链
    await tester.tap(find.text('深夜电台第 100 期'));
    expect(played?.single.id, BigInt.from(777001));
    expect(playIndex, 0);
    // 无音频本体回落打开电台详情(复用 onOpenRadio 链)
    await tester.tap(find.text('无音频的节目'));
    expect(opened?.id, BigInt.from(526564706));
    expect(opened?.name, '伴听FM');
  });

  testWidgets('未注入播放回调时节目行回落打开电台详情', (tester) async {
    rust.PodcastRadio? opened;
    await _pump(
      tester,
      home: () async => _home(),
      toplist: (kind) async => _top(kind),
      onOpenRadio: (ctx, radio) => opened = radio,
    );
    await tester.tap(find.text('节目'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深夜电台第 100 期'));
    expect(opened?.id, BigInt.from(526564706));
  });

  testWidgets('节目榜有歌曲时, 行尾与长按菜单都针对 program.song 且不重复起播', (tester) async {
    final menuSongs = <rust.SongDto>[];
    var playCalls = 0;
    installPlaybackSpy((songs, index) => playCalls++);
    addTearDown(PlaybackBridge.instance.resetDebugOverride);
    final actionHost = SongActionHost(
      loggedIn: true,
      isLiked: (_) => false,
      toggleLike: (_) async {},
      playNext: (song) async => menuSongs.add(song),
      addToPlaylist: (_) async {},
      share: (_) async {},
      comments: (_) async {},
      openArtist: (_) async {},
      openAlbum: (_) async {},
      download: (_) async {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AppActions(
          host: actionHost,
          child: RadioExplorePage(
            loadHome: () async => _home(),
            loadToplist: (kind) async => _top(kind),
            onOpenRadio: (_, _) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('节目'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    await tester.tap(find.text('下一首播放'));
    await tester.pumpAndSettle();

    expect(menuSongs, hasLength(1));
    expect(menuSongs.single.id, BigInt.from(777001));
    expect(playCalls, 0, reason: '菜单动作不能误触节目行的直接播放');

    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('深夜电台第 100 期'));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    await tester.tap(find.text('下一首播放'));
    await tester.pumpAndSettle();
    expect(menuSongs, hasLength(2));
    expect(menuSongs.last.id, BigInt.from(777001));

    await tester.tap(find.text('深夜电台第 100 期'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('无音频的节目'), findsOneWidget);
  });
  testWidgets('窄屏 300dp + 1.25 字号不溢出', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(300, 700);
    tester.platformDispatcher.textScaleFactorTestValue = 1.25;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.reset);
    await _pump(
      tester,
      home: () async => _home(cats: 8, picks: 3),
      recommend: (cateId) async => [_radio(1, '很长的电台名字很长很长很长很长很长')],
      toplist: (kind) async => _top(kind),
    );
    await tester.tap(find.text('分类0').first);
    await pumpFrames(tester, frames: 12);
    // 「主播」胶囊在 300dp 下被横向裁在右边缘, 先滚进可视区再点(否则 tap 会落空)
    await tester.ensureVisible(find.text('主播'));
    await pumpFrames(tester, frames: 2);
    await tester.tap(find.text('主播'));
    // 长电台名走跑马灯(无限动画), pumpAndSettle 永不收敛 → 固定帧推进.
    await pumpFrames(tester, frames: 12);
    expect(tester.takeException(), isNull);
  });
}
