// FeedView 的 key 必须带 account.accountEpoch(race-audit-20261219 候选 6)。
//
// 旧行为: key 只拼 `feed-${loggedIn}`。两个已登录账号互切时 loggedIn 都是
// true ⇒「关注」tab 复用同一个 State, 不重新取数, 仍是上一个账号的动态。
// 这里用 HomeTabBuilder + 可换代 AccountActions 走一遍真实 key 路径:
// 换代后 FeedView 必须重挂载并重新触发 loadFeed。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/home/navigation.dart';
import 'package:minincm/src/home/search_controller.dart' as search_state;
import 'package:minincm/src/home/tab_builder.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/song_actions.dart';

/// TabBuilder 构建的 FeedView 没有注入口子, 走默认的 `rust.feedPage`。
/// 这里用替身把默认取数接管成测试里的 fetch, 证明换代后真的重新取数。
class _FeedApi implements RustLibApi {
  _FeedApi._();

  static final _FeedApi instance = _FeedApi._();

  Future<List<rust.FeedEventDto>> Function()? fetch;
  Future<rust.FeedPageDto> Function(int cursor)? page;
  final likeCalls = <(String, bool)>[];
  Completer<bool>? pending;

  @override
  Future<bool> crateApiSocialLikeEvent({
    required String threadId,
    required bool liked,
  }) {
    likeCalls.add((threadId, liked));
    return pending!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.FeedPageDto> crateApiSocialFeedPage({
    required int limit,
    required int lastTime,
  }) async {
    if (page != null) return page!(lastTime);
    final events = await fetch!();
    return rust.FeedPageDto(events: events, lastTime: -1, more: false);
  }
}

rust.FeedEventDto _event(String label) => rust.FeedEventDto(
  id: BigInt.one,
  threadId: 'A_EV_2_1_10',
  userId: BigInt.from(10),
  kind: 'text',
  userName: label,
  text: '动态 $label',
  title: '',
  images: const [],
  timeMs: BigInt.from(1700000000000),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

SongActionHost _dummyHost() => SongActionHost(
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
);

/// 模拟首页: 监听 AccountActions 变化并像 HomePage 一样重建五个 tab,
/// 只有「关注」tab(2) 被访问过。
class _FeedEpochHost extends StatelessWidget {
  const _FeedEpochHost({
    required this.account,
    required this.infoOf,
    required this.search,
    required this.navigation,
  });

  final AccountActions account;
  final rust.InitInfo? Function() infoOf;
  final search_state.SearchController search;
  final HomeNavigation navigation;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (innerContext) => AnimatedBuilder(
            animation: account,
            builder: (_, _) {
              final tabs = HomeTabBuilder(
                contextOf: () => innerContext,
                infoOf: infoOf,
                account: account,
                search: search,
                navigation: navigation,
                queryOf: () => '',
                tabOf: () => 2,
                tabVisitedOf: () => const {2},
                currentOf: () => null,
                visibleSongsOf: () => const [],
                hiddenUnplayableOf: () => 0,
                likedOf: () => const {},
                errorOf: () => null,
                isLiked: (_) => false,
                playFromList: (_) async {},
                playFromSearch: (_) async {},
                notifyUnplayable: (_) {},
                buildActionsHost: _dummyHost,
                openHeartMode: () async {},
              );
              return tabs.buildPages(null);
            },
          ),
        ),
      ),
    );
  }
}

void main() {
  final api = _FeedApi.instance;
  RustLib.initMock(api: api);

  testWidgets('关注流空态刷新: 首次有内容后用新游标加载更早, 不重用空页游标', (tester) async {
    final cursors = <int>[];
    api.page = (cursor) async {
      cursors.add(cursor);
      if (cursors.length == 1) {
        return const rust.FeedPageDto(events: [], lastTime: 0, more: false);
      }
      return rust.FeedPageDto(events: [_event('A')], lastTime: 789, more: true);
    };
    addTearDown(() => api.page = null);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FeedView(
            loggedIn: true,
            onLogin: () {},
            onOpenUrl: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有动态'), findsOneWidget);
    await tester.fling(find.byType(ListView).last, const Offset(0, 400), 1200);
    await tester.pumpAndSettle();
    expect(find.text('动态 A'), findsOneWidget);
    expect(cursors, [-1, -1, 789]);
  });

  testWidgets('两个 loggedIn=true 账号切换: FeedView key 带 accountEpoch, 重建并重新取数', (
    tester,
  ) async {
    late rust.InitInfo info;
    var label = 'A';
    var loads = 0;

    final text = TextEditingController();
    final focus = FocusNode();
    final search = search_state.SearchController(
      text: text,
      focus: focus,
      onSearchFailed: (_) {},
      onClearSearchError: () {},
      onLeaveLibrary: () {},
    );
    final navigation = HomeNavigation(
      contextOf: () => throw StateError('unused'),
      exactOf: () => null,
      openPlaylist: (_) async {},
      dailyPlaylists: () async => const [],
      dailyLocalDays: () async => const [],
      touchInteraction: (_, _) {},
    );
    final account = AccountActions(
      contextOf: () => throw StateError('unused'),
      isMounted: () => true,
      auth: Auth(),
      infoOf: () => info,
      setInfo: (v) => info = v,
      dataDirOf: () async => '',
      toast: (_) {},
      toastError: (_) {},
      likedOf: () => const {},
      markLiked: (_, _) {},
      setLiked: (_) {},
      clearLiked: () {},
      rebuildActionsHost: () {},
      setSearchBusy: (_) {},
      currentTrackIdOf: () => null,
      touchInteraction: (_, _) {},
    );
    addTearDown(() {
      account.dispose();
      search.dispose();
      text.dispose();
      focus.dispose();
    });

    info = rust.InitInfo(
      dataDir: '',
      deviceId: 'device',
      loggedIn: true,
      vip: false,
      providers: const <rust.ProviderInfo>[],
    );

    api.fetch = () async {
      loads += 1;
      return [_event(label)];
    };

    await tester.pumpWidget(
      _FeedEpochHost(
        account: account,
        infoOf: () => info,
        search: search,
        navigation: navigation,
      ),
    );
    await tester.pumpAndSettle();

    expect(loads, 1);
    expect(find.text('动态 A'), findsOneWidget);
    expect(
      tester.widget<FeedView>(find.byType(FeedView)).key,
      const ValueKey('feed-true-0'),
      reason: 'key 必须含 loggedIn + accountEpoch',
    );

    // A 提交点赞，在途切到 B。两人的关注流包含同一动态，B 不继承 A 的状态。
    final gate = api.pending = Completer<bool>();
    addTearDown(() {
      api.pending = null;
      api.likeCalls.clear();
    });
    await tester.tap(find.byIcon(Icons.favorite_border));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite), findsOneWidget);
    expect(api.likeCalls, [('A_EV_2_1_10', true)]);

    // 切到账号 B: 两个账号都登录(loggedIn=true 不变), 只有 accountEpoch 递增
    label = 'B';
    account.bumpAccountEpoch();
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    gate.completeError(StateError('账号 A 的请求失败'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
    expect(api.likeCalls, hasLength(1));
    expect(loads, 2, reason: '换代后 FeedView 必须重挂载并重新取数');
    expect(find.text('动态 B'), findsOneWidget);
    expect(find.text('动态 A'), findsNothing, reason: '上一账号的关注动态不得残留');
    expect(
      tester.widget<FeedView>(find.byType(FeedView)).key,
      const ValueKey('feed-true-1'),
    );
  });
}
