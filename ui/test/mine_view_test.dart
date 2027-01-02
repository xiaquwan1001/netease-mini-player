import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/messages/message_types.dart';
import 'package:minincm/src/mine_view.dart';
import 'package:minincm/src/ranking_view.dart' show PlayRankingView;
import 'package:minincm/src/song_actions.dart' show AppActions, SongActionHost;
import 'package:minincm/src/user_page.dart' show UserPage;
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';
import 'support/playback_spy.dart';

/// 我的资料(简介/等级/uid) —— 「我的」页的简介/动态/我的主页都靠它
rust.ProfileDetail profileDetail({String signature = ''}) => rust.ProfileDetail(
  userId: BigInt.from(42),
  nickname: '我的账号',
  avatarUrl: null,
  backgroundUrl: null,
  signature: signature,
  vip: false,
  follows: BigInt.from(3),
  followeds: BigInt.from(4),
  level: BigInt.from(7),
);

rust.FeedEventDto feedEvent(int id, {String text = '今天听了点什么'}) =>
    rust.FeedEventDto(
      id: BigInt.from(id),
      threadId: 'A_EV_$id',
      userId: BigInt.from(42),
      kind: 'text',
      userName: '我的账号',
      avatarUrl: null,
      text: text,
      song: null,
      coverUrl: null,
      images: const [],
      videoUrl: null,
      title: '',
      timeMs: BigInt.from(DateTime.now().millisecondsSinceEpoch - 60000),
      liked: false,
      likedCount: BigInt.from(2),
      shareCount: BigInt.zero,
      commentCount: BigInt.from(1),
    );

/// 我的页现在顶部有「资料卡 + 我的主页(整行按钮) + 简介」, 默认 800x600 视口
/// 放不下我喜欢; 需要看到下方区块的用例统一放大视口.
void setTallView(
  WidgetTester tester, {
  double width = 420,
  double height = 1200,
}) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
}

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

MineView buildMine({
  required bool loggedIn,
  VoidCallback? onLogin,

  /// 账号资产入口(黑胶会员 / 等级与勋章)与消息中心入口
  VoidCallback? onOpenVip,
  VoidCallback? onOpenMedals,
  VoidCallback? onOpenMessages,
  MessageCountsLoader? loadMessageCounts,

  /// 覆盖收藏歌单/专辑/播客的返回数据(排序用例用)
  List<rust.Playlist>? playlists,
  List<rust.AlbumItem>? albums,
  List<rust.PodcastRadio>? podcasts,

  /// 我的资料(简介内容)
  rust.ProfileDetail? profile,

  /// 保存简介(不传 = 后端未接入, 只提示)
  Future<void> Function(String signature)? saveSignature,
}) => MineView(
  loggedIn: loggedIn,
  onLogin: onLogin ?? () {},
  onOpenAccounts: () {},
  loadLiked: () async => [fakeSong(id: 1, name: '喜欢的歌')],
  loadPlaylists: () async =>
      playlists ??
      [
        rust.Playlist(
          id: BigInt.from(2),
          name: '收藏歌单',
          coverUrl: null,
          trackCount: BigInt.from(5),
          special: false,
          subscribed: false,
        ),
      ],
  loadPodcasts: () async =>
      podcasts ??
      [
        rust.PodcastRadio(
          id: BigInt.from(3),
          name: '收藏播客',
          coverUrl: null,
          description: '',
          djName: '主播',
          djId: BigInt.zero,
          programCount: BigInt.from(2),
          playCount: BigInt.zero,
          subCount: BigInt.zero,
        ),
      ],

  onOpenPlaylist: (_) {},
  onOpenPodcast: (_) {},
  onOpenLiked: () {},
  onOpenRecent: () {},
  onOpenFollows: () async {},
  onOpenFolloweds: () async {},
  onOpenAlbum: (_) {},
  loadAlbums: () async =>
      albums ??
      [
        rust.AlbumItem(
          id: BigInt.from(4),
          name: '收藏专辑',
          coverUrl: null,
          artist: '艺人',
          trackCount: BigInt.from(10),
        ),
      ],
  onOpenVip: onOpenVip,
  onOpenMedals: onOpenMedals,
  onOpenMessages: onOpenMessages,
  loadMessageCounts: loadMessageCounts,
  loadProfile: () async => profile ?? profileDetail(),
  saveSignature: saveSignature,
  loadRecent: () async => [fakeSong(id: 7, name: '最近听的歌')],
  loadRanking: (period) async => [
    rust.PlayRankEntryDto(
      song: fakeSong(
        id: period == 'week' ? 9 : 8,
        name: period == 'week' ? '本周常听' : '最常听',
      ),
      playCount: BigInt.from(period == 'week' ? 3 : 42),
      score: BigInt.from(period == 'week' ? 30 : 420),
    ),
  ],
);

void main() {
  testWidgets('未登录时只显示登录引导', (tester) async {
    var logins = 0;
    await tester.pumpWidget(
      host(buildMine(loggedIn: false, onLogin: () => logins++)),
    );
    expect(find.textContaining('登录后查看'), findsOneWidget);
    await tester.tap(find.text('登录'));
    expect(logins, 1);
  });

  testWidgets('登录后展示我喜欢/歌单/播客(关注艺人在独立 tab)', (tester) async {
    setTallView(tester);
    List<rust.SongDto>? played;
    int? index;
    installPlaybackSpy((songs, i) {
      played = songs;
      index = i;
    });
    addTearDown(resetPlaybackSpy);
    await tester.pumpWidget(host(buildMine(loggedIn: true)));
    await tester.pumpAndSettle();

    // 顶部现在是「资料卡 / 我的主页 / 简介」(需求 1/2),
    // 我喜欢被推到下面 —— 按真实用户路径滚过去。
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('我喜欢的音乐'),
      200,
      scrollable: scrollable,
    );
    expect(find.text('我喜欢的音乐'), findsOneWidget);
    expect(find.text('喜欢的歌'), findsOneWidget);

    await tester.tap(find.text('喜欢的歌'));
    expect(played?.single.name, '喜欢的歌');
    expect(index, 0);

    // 下半部分要滚动才会被 ListView 构建
    await tester.scrollUntilVisible(
      find.text('收藏的歌单'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('收藏的歌单'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('收藏播客'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('收藏播客'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('收藏的专辑'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('收藏的专辑'), findsOneWidget);
    // 关注艺人不在这里: 已挪到独立的「关注」tab
    expect(find.text('关注艺人'), findsNothing);
  });

  testWidgets('登录后下方有听歌排行, 支持总排行/当周切换', (tester) async {
    await tester.pumpWidget(host(buildMine(loggedIn: true)));
    await tester.pumpAndSettle();

    // 听歌排行在"我的"最下方(收藏专辑/最近听过都在它前面), 要滚到底
    await tester.scrollUntilVisible(
      find.text('当周'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('听歌排行'), findsOneWidget);
    expect(find.text('最常听'), findsOneWidget);

    await tester.tap(find.text('当周'));
    await tester.pumpAndSettle();
    expect(find.text('本周常听'), findsOneWidget);
    expect(find.text('最常听'), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(PlayRankingView),
        matching: find.text('查看全部'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '听歌排行'), findsOneWidget);
    expect(find.text('本周常听').hitTestable(), findsOneWidget);
    expect(find.text('最常听'), findsNothing);
    await tester.tap(find.text('总排行'));
    await tester.pumpAndSettle();
    expect(find.text('最常听').hitTestable(), findsOneWidget);
    expect(find.text('本周常听'), findsNothing);
  });

  // 我的页抽搐回归: 旧实现用 ListView 懒构建区块, 滚动区总高按已构建子项估算 ——
  // 快甩时估算值先虚高再塌到真实值(实测 1749 -> 1101), 位置被纠偏、区块被回收重挂载,
  // keepAlive 首帧通知未落下就 dispose, 于是每次重新取数并闪回加载态(专辑/播客/最近
  // 听过等元素消失又出现)。改成整页一次性构建后, 总高稳定且各区块只取数一次。
  testWidgets('快速甩动到底再回顶: 区块不重挂载/不重拉, 内容总高不抖', (tester) async {
    tester.view.devicePixelRatio = 4.8;
    tester.view.physicalSize = const Size(1440, 3168);
    addTearDown(tester.view.reset);
    final loads = <String, int>{};
    void bump(String key) => loads[key] = (loads[key] ?? 0) + 1;
    final albums = [
      for (var i = 0; i < 12; i++)
        rust.AlbumItem(
          id: BigInt.from(100 + i),
          name: '专辑$i',
          coverUrl: null,
          artist: '艺人',
          trackCount: BigInt.from(3),
        ),
    ];
    final podcasts = [
      for (var i = 0; i < 12; i++) fakeRadio(id: 200 + i, name: '播客$i'),
    ];
    await tester.pumpWidget(
      host(
        MineView(
          loggedIn: true,
          onLogin: () {},
          onOpenAccounts: () {},
          onOpenPlaylist: (_) {},
          onOpenPodcast: (_) {},
          onOpenAlbum: (_) {},
          onOpenRecent: () {},
          onOpenFollows: () async {},
          onOpenFolloweds: () async {},
          onOpenLiked: () {},
          loadProfile: () async => profileDetail(),
          loadLiked: () async {
            bump('liked');
            return [fakeSong(id: 1, name: '喜欢的歌')];
          },
          loadPlaylists: () async {
            bump('playlists');
            return [fakePlaylist(id: 2, name: '收藏歌单', trackCount: 5)];
          },
          loadAlbums: () async {
            bump('albums');
            return albums;
          },
          loadPodcasts: () async {
            bump('podcasts');
            return podcasts;
          },
          loadRecent: () async {
            bump('recent');
            return [fakeSong(id: 6, name: '最近听的歌')];
          },
          loadRanking: (_) async {
            bump('ranking');
            return const [];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final contentMax = position.maxScrollExtent;

    // 单次大幅位移 = 快甩(会触发旧 ListView 的估算塌缩/位置纠偏)
    await tester.dragFrom(const Offset(150, 330), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent, reason: '应停在真实底部');
    expect(position.maxScrollExtent, contentMax, reason: '滚动区总高不能随估算/回收变化');

    await tester.dragFrom(const Offset(150, 330), const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    expect(position.maxScrollExtent, contentMax);
    expect(loads, {
      'liked': 1,
      'playlists': 1,
      'albums': 1,
      'podcasts': 1,
      'recent': 1,
      'ranking': 1,
    }, reason: '各区块只取数一次: 滚动不重挂载、不闪回加载态');
    expect(find.text('专辑0'), findsWidgets);
    expect(find.text('播客0'), findsWidgets);
  });

  testWidgets('收藏专辑默认在收藏播客前; 播客最近交互后换到前面', (tester) async {
    await tester.pumpWidget(host(buildMine(loggedIn: true)));
    await tester.pumpAndSettle();

    // 两个区块在页面下半部分, 滚到它们同时可见
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1400));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('收藏的专辑')).dy,
      lessThan(tester.getTopLeft(find.text('收藏的播客')).dy),
      reason: '两边都没有交互记录时按默认顺序: 专辑 → 播客',
    );

    // 专辑记一条更早的、播客记一条更晚的 ⇒ 播客应排到前面
    final settings = AppSettings.instance;
    await settings.touchInteraction('album', BigInt.from(4), nowMs: 1000);
    await settings.touchInteraction('podcast', BigInt.from(3), nowMs: 2000);
    await tester.pumpAndSettle();

    expect(find.text('收藏的播客'), findsOneWidget);
    expect(find.text('收藏的专辑'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('收藏的播客')).dy,
      lessThan(tester.getTopLeft(find.text('收藏的专辑')).dy),
      reason: '播客最近被打开过, 应换到专辑之前',
    );
  });

  testWidgets('收藏歌单按最近交互倒序, 无记录时保持后端顺序', (tester) async {
    await tester.pumpWidget(
      host(
        buildMine(
          loggedIn: true,
          playlists: [
            rust.Playlist(
              id: BigInt.from(20),
              name: '歌单A',
              coverUrl: null,
              trackCount: BigInt.from(1),
              special: false,
              subscribed: false,
            ),
            rust.Playlist(
              id: BigInt.from(21),
              name: '歌单B',
              coverUrl: null,
              trackCount: BigInt.from(2),
              special: false,
              subscribed: false,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('收藏的歌单'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('歌单A')).dx,
      lessThan(tester.getTopLeft(find.text('歌单B')).dx),
      reason: '没有交互记录时保持后端返回顺序',
    );

    await AppSettings.instance.touchInteraction(
      'playlist',
      BigInt.from(21),
      nowMs: 5000,
    );
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.text('歌单B')).dx,
      lessThan(tester.getTopLeft(find.text('歌单A')).dx),
      reason: '最近打开过的歌单排到最前',
    );
  });

  testWidgets('300dp + 1.25 字号: 未登录引导不溢出', (tester) async {
    await pumpNarrow(tester, Scaffold(body: buildMine(loggedIn: false)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // ── 需求 1/2: 「我的」页与「其他用户主页」统一结构 ──────────────────
  //
  // 之前「我的」页看不到自己的简介、没有动态入口、也不能改简介; 现在:
  // 资料卡 / 我的主页 / 简介(空也给文案 + 编辑)。
  testWidgets('简介区块: 空时给明确文案 + 编辑入口', (tester) async {
    setTallView(tester);
    await tester.pumpWidget(
      host(buildMine(loggedIn: true, profile: profileDetail())),
    );
    await tester.pumpAndSettle();

    // 用户反馈 6: 简介不再是独立区块, 而是昵称下方的普通文字 + 行内编辑入口
    expect(find.text('简介'), findsNothing);
    expect(find.text('还没有填写简介'), findsOneWidget);
    expect(find.text('编辑简介'), findsOneWidget);
  });

  testWidgets('简介区块: 有签名时展示签名文本', (tester) async {
    setTallView(tester);
    await tester.pumpWidget(
      host(
        buildMine(loggedIn: true, profile: profileDetail(signature: '听歌就好')),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('听歌就好'), findsOneWidget);
    expect(find.text('还没有填写简介'), findsNothing);
    expect(find.text('编辑简介'), findsOneWidget);
  });

  // 需求 5: 后端(修改用户资料)接口未接入 ⇒ 弹输入框但不伪造成功
  testWidgets('编辑简介: 点按钮弹输入框, 未接后端时如实提示', (tester) async {
    setTallView(tester);
    await tester.pumpWidget(
      host(buildMine(loggedIn: true, profile: profileDetail(signature: '旧签名'))),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('编辑简介'));
    await tester.pumpAndSettle();

    // 输入框带出当前简介
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '旧签名',
    );

    await tester.enterText(find.byType(TextField), '新签名');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing, reason: '保存后弹窗关闭');
    expect(find.textContaining('还没接入后端接口'), findsOneWidget);
  });

  testWidgets('编辑简介: 注入 saveSignature 时真的保存并回填', (tester) async {
    setTallView(tester);
    String? saved;
    await tester.pumpWidget(
      host(
        buildMine(
          loggedIn: true,
          profile: profileDetail(),
          saveSignature: (signature) async => saved = signature,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('编辑简介'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新签名');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved, '新签名');
    expect(find.text('简介已保存'), findsOneWidget);
  });

  // 用户反馈 15: 「我的动态」区块已并入「我的主页」, 本页不再有动态预览。
  testWidgets('我的动态不再是本页区块, 入口只剩「我的主页」', (tester) async {
    setTallView(tester);
    await tester.pumpWidget(host(buildMine(loggedIn: true)));
    await tester.pumpAndSettle();

    expect(find.text('我的动态'), findsNothing);
    expect(find.text('我的主页'), findsOneWidget);
  });

  // ── 审计 P7: 资产卡收进「我的资产」2×2 格子(含年度听歌报告入口) ──────
  testWidgets('我的资产: 资产入口仍在且可点(含年度听歌报告), 消息未读数仍在', (tester) async {
    setTallView(tester);
    var vip = 0;
    var medals = 0;
    var messages = 0;
    await tester.pumpWidget(
      host(
        buildMine(
          loggedIn: true,
          onOpenVip: () => vip++,
          onOpenMedals: () => medals++,
          onOpenMessages: () => messages++,
          loadMessageCounts: () async => rust.MessageCountsDto(
            private: 3,
            notices: 1,
            comments: 0,
            forwards: 0,
            total: 4,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 消息中心的未读数仍按分项写在副标题里(首屏就能看到), 入口仍可点
    expect(find.text('消息中心'), findsOneWidget);
    expect(find.textContaining('私信 3'), findsOneWidget);
    await tester.tap(find.text('消息中心'));
    expect(messages, 1);

    // 资产格子已降级到页面末尾, 滚到底才构建
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('我的资产'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('我的资产'), findsOneWidget);
    expect(find.text('2026 年 · 官方活动页'), findsOneWidget);
    for (final label in const ['黑胶会员', '年度听歌报告', '音乐云盘', '数字专辑(只读)', '等级与勋章']) {
      expect(find.text(label), findsOneWidget, reason: label);
      final ink = find
          .ancestor(of: find.text(label), matching: find.byType(InkWell))
          .first;
      expect(
        tester.widget<InkWell>(ink).onTap,
        isNotNull,
        reason: '$label 仍可点',
      );
    }

    await tester.ensureVisible(find.text('黑胶会员'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('黑胶会员'));
    expect(vip, 1);
    await tester.ensureVisible(find.text('等级与勋章'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('等级与勋章'));
    expect(medals, 1);
  });

  testWidgets('360x800 首屏: 资产格子之后露出「我喜欢」内容区块', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('我的')),
          body: buildMine(
            loggedIn: true,
            onOpenVip: () {},
            onOpenMedals: () {},
            onOpenMessages: () {},
            loadMessageCounts: () async => rust.MessageCountsDto(
              private: 0,
              notices: 0,
              comments: 0,
              forwards: 0,
              total: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 结构断言(不写像素): 首屏不滚动就能看到「我喜欢」区块的标题与第一行。
    final header = find.text('我喜欢的音乐');
    expect(header, findsOneWidget);
    expect(
      tester.getRect(header).top,
      lessThan(800),
      reason: '首屏应露出至少一个内容区块(审计 P7)',
    );
    expect(find.text('喜欢的歌'), findsOneWidget);
  });

  // bug 反馈: 「我喜欢」不显示红心标记 + 「共 N 首」放列表末尾单独一行;
  // 收藏的歌单不含「我喜欢的音乐」(有独立区块).
  testWidgets('我喜欢预览无红心、共 N 首在末尾、收藏歌单排除 special', (tester) async {
    setTallView(tester, height: 2200);
    final songs = [
      for (var i = 1; i <= 9; i++) fakeSong(id: i, name: '喜欢的歌$i'),
    ];
    final host = SongActionHost(
      loggedIn: true,
      isLiked: (_) => true,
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
      MaterialApp(
        home: AppActions(
          host: host,
          child: Scaffold(
            body: MineView(
              loggedIn: true,
              onLogin: () {},
              onOpenAccounts: () {},
              onOpenPlaylist: (_) {},
              onOpenPodcast: (_) {},
              onOpenAlbum: (_) {},
              onOpenRecent: () {},
              onOpenFollows: () async {},
              onOpenFolloweds: () async {},
              onOpenLiked: () {},
              loadLiked: () async => songs,
              loadPlaylists: () async => [
                fakePlaylist(id: 9, name: '我喜欢的音乐', special: true),
                fakePlaylist(id: 2, name: '收藏歌单A'),
              ],
              loadPodcasts: () async => const [],
              loadAlbums: () async => const [],
              loadRecent: () async => const [],
              loadRanking: (_) async => const [],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 红心标记不出现(心形标题图标是 favorite_outline, 这里查实心 favorite)
    expect(find.byIcon(Icons.favorite), findsNothing);
    // 共 N 首在最后一行歌曲之下(单独一行)
    final total = find.text('共 9 首');
    expect(total, findsOneWidget);
    final lastSong = tester.getRect(find.text('喜欢的歌8'));
    expect(tester.getRect(total).top, greaterThanOrEqualTo(lastSong.bottom));
    // 收藏的歌单不含 special(不重复出现两个「我喜欢的音乐」)
    expect(find.text('我喜欢的音乐'), findsOneWidget);
    expect(find.text('收藏歌单A'), findsOneWidget);
  });

  // 需求 2: 能跳到自己对外的主页形态(复用 user_page, 不另写资料卡)
  testWidgets('我的主页: 入口可见, 点击进自己的用户主页', (tester) async {
    setTallView(tester);
    await tester.pumpWidget(host(buildMine(loggedIn: true)));
    await tester.pumpAndSettle();

    expect(find.text('我的主页'), findsOneWidget);
    await tester.tap(find.text('我的主页'));
    await tester.pumpAndSettle();

    expect(find.byType(UserPage), findsOneWidget);
  });
}

/// 窄屏 + 大字号回归宿主: 300dp 宽 + 1.25 字号(builder 层注入, 对弹层也生效).
Future<void> pumpNarrow(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(300, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.25)),
        child: child!,
      ),
      home: home,
    ),
  );
}
