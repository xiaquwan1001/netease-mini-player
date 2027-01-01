// 账号切换/登录后日推刷新与账号分区回归(2026-12-21 用户反馈)。
//
// 旧行为:
// 1) 登录/切号先 bumpAccountEpoch 再 syncAccount: profile 未落定时推荐页按
//    旧 uid/匿名分区命中旧缓存; RPC 却已是新账号 cookie。
// 2) 账号变化不 bump DailyRefresh.tick: 已打开的日推页不重载。
// 3) 不感兴趣仅在本地缓存删到时才 bump: 缓存缺失/分区错位时界面不消行。
//
// 这里用可控 RustLib 替身 + 临时 dataDir 走真实 AccountActions / DailySongsCache。
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show Uint64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/web_cookie.dart' show accountCapabilitiesFor;
import 'package:minincm/src/daily_cache.dart';
import 'package:minincm/src/daily_refresh.dart';
import 'package:minincm/src/discover/daily_songs_tab.dart';
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/home/song_action_wiring.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/song_actions.dart';

import 'support/fakes.dart';

class _FakeApi implements RustLibApi {
  _FakeApi._();

  static final _FakeApi instance = _FakeApi._();

  BigInt currentUid = BigInt.zero;
  BigInt? pendingSyncUid;
  BigInt loginUid = BigInt.from(2);
  bool loggedIn = false;
  bool vip = false;
  bool failLikes = false;
  Completer<void>? syncGate;

  int fetchCalls = 0;
  final List<BigInt> fetchUids = <BigInt>[];
  final List<BigInt> dislikeCalls = <BigInt>[];
  Completer<void>? dislikeGate;
  final List<BigInt> fmTrashCalls = <BigInt>[];
  final List<BigInt> switchCalls = <BigInt>[];
  List<rust.AccountDto> accounts = const <rust.AccountDto>[];
  int logoutCalls = 0;

  void reset() {
    currentUid = BigInt.zero;
    pendingSyncUid = null;
    loginUid = BigInt.from(2);
    loggedIn = false;
    vip = false;
    failLikes = false;
    syncGate = null;
    fetchCalls = 0;
    fetchUids.clear();
    dislikeCalls.clear();
    dislikeGate = null;
    fmTrashCalls.clear();
    switchCalls.clear();
    accounts = const <rust.AccountDto>[];
    logoutCalls = 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.InitInfo> crateApiInit({String? dataDir}) async => rust.InitInfo(
    dataDir: dataDir ?? '',
    deviceId: 'device',
    loggedIn: loggedIn,
    vip: vip,
    providers: const <rust.ProviderInfo>[],
  );

  @override
  Future<rust.QrLoginKey> crateApiAccountLoginQrCreate() async =>
      rust.QrLoginKey(
        key: 'test',
        url: 'https://example.invalid/',
        expiresIn: BigInt.from(180),
      );

  @override
  Future<rust.QrLoginCheck> crateApiAccountLoginQrCheck({
    required String key,
    String? secureCaptcha,
  }) async {
    currentUid = BigInt.zero;
    pendingSyncUid = loginUid;
    return const rust.QrLoginCheck(
      state: rust.QrLoginState.confirmed,
      code: 803,
      loggedIn: true,
      nickname: '',
      avatarUrl: null,
    );
  }

  @override
  Future<rust.AccountDto> crateApiAccountAccountSyncActive() async {
    if (syncGate != null) await syncGate!.future;
    final pending = pendingSyncUid;
    if (pending != null) {
      currentUid = pending;
      pendingSyncUid = null;
    }
    return rust.AccountDto(
      userId: currentUid,
      nickname: '账号$currentUid',
      active: true,
      vip: vip,
    );
  }

  @override
  Future<bool> crateApiAccountAccountSwitch({required BigInt userId}) async {
    switchCalls.add(userId);
    currentUid = userId;
    loggedIn = true;
    return true;
  }

  @override
  Future<bool> crateApiAccountLogout() async {
    logoutCalls += 1;
    loggedIn = false;
    currentUid = BigInt.zero;
    pendingSyncUid = null;
    return true;
  }

  @override
  Future<BigInt> crateApiSocialMyUid() async => currentUid;

  @override
  bool crateApiAccountLoggedIn() => loggedIn;

  @override
  Future<Uint64List> crateApiLibraryLikedIds() async {
    if (failLikes) throw StateError('读取失败');
    return Uint64List.fromList(const <int>[]);
  }

  @override
  Future<List<rust.AccountDto>> crateApiAccountAccounts() async => accounts;

  @override
  Future<bool> crateApiAccountAccountRemove({required BigInt userId}) async =>
      true;

  @override
  Future<List<rust.CredentialOpDto>>
  crateApiAccountCredentialPendingWrites() async =>
      const <rust.CredentialOpDto>[];

  @override
  Future<List<rust.SongDto>> crateApiRecommendDailyRecommendSongs() async {
    fetchCalls += 1;
    fetchUids.add(currentUid);
    final label = currentUid == BigInt.zero ? 'anon' : 'uid$currentUid';
    return <rust.SongDto>[
      for (var i = 1; i <= 6; i++) fakeSong(id: 100 + i, name: '$label-歌$i'),
    ];
  }

  @override
  Future<List<rust.Playlist>>
  crateApiRecommendDailyRecommendPlaylists() async => const <rust.Playlist>[];

  @override
  Future<bool> crateApiRecommendTrashFmSong({required BigInt songId}) async {
    fmTrashCalls.add(songId);
    return true;
  }

  @override
  Future<bool> crateApiLibraryDislikeRecommendSong({
    required BigInt songId,
  }) async {
    dislikeCalls.add(songId);
    if (dislikeGate != null) await dislikeGate!.future;
    return true;
  }
}

class _FakeAuth extends Auth {
  _FakeAuth(this.api)
    : super(capabilities: accountCapabilitiesFor(TargetPlatform.android));

  final _FakeApi api;

  @override
  bool get isAndroid => !desktop;
  bool desktop = false;

  @override
  bool get usesLoginSheet => desktop;

  @override
  Future<bool> webViewAvailable() async => false;

  @override
  Future<String?> loginWeb() async => 'MUSIC_U=new_cookie';

  @override
  Future<bool> commitCookie(String cookie, {bool Function()? isCurrent}) async {
    // login_session 清空旧 profile: 同步资料前 myUid=0
    api.currentUid = BigInt.zero;
    api.loggedIn = true;
    api.pendingSyncUid = api.loginUid;
    return true;
  }

  @override
  Future<bool> logout() async {
    api.loggedIn = false;
    api.currentUid = BigInt.zero;
    api.pendingSyncUid = null;
    return true;
  }
}

class _Harness {
  _Harness(this.dataDir, {this.context});
  final BuildContext? context;

  final _FakeApi api = _FakeApi.instance;
  final String dataDir;
  late final _FakeAuth auth = _FakeAuth(api);

  rust.InitInfo? info;
  Set<BigInt> liked = <BigInt>{};
  final List<String> toasts = <String>[];
  final List<String> errors = <String>[];

  late final AccountActions actions = AccountActions(
    contextOf: () => context ?? (throw StateError('该路径不该用 BuildContext')),
    isMounted: () => true,
    auth: auth,
    infoOf: () => info,
    setInfo: (v) => info = v,
    dataDirOf: () async => dataDir,
    toast: toasts.add,
    toastError: errors.add,
    likedOf: () => liked,
    markLiked: (id, on) => on ? liked.add(id) : liked.remove(id),
    setLiked: (ids) => liked = ids,
    clearLiked: () => liked = <BigInt>{},
    rebuildActionsHost: () {},
    setSearchBusy: (_) {},
    currentTrackIdOf: () => null,
    touchInteraction: (_, _) {},
  );

  rust.InitInfo infoValue({bool loggedIn = true, bool vip = false}) =>
      rust.InitInfo(
        dataDir: dataDir,
        deviceId: 'device',
        loggedIn: loggedIn,
        vip: vip,
        providers: const <rust.ProviderInfo>[],
      );

  void dispose() => actions.dispose();
}

void main() {
  final api = _FakeApi.instance;
  RustLib.initMock(api: api);

  late Directory dir;
  late _Harness h;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ncm-acct-daily');
    api.reset();
    DailySongsCache.resetFreshRequests();
  });

  tearDown(() async {
    DailyRefresh.stop();
    h.dispose();
    await dir.delete(recursive: true);
  });

  test('登出→登录后日推不读匿名缓存, 而是新账号分区', () async {
    h = _Harness(dir.path);
    api.currentUid = BigInt.one;
    api.loggedIn = true;
    h.info = h.infoValue(loggedIn: true);

    // 匿名分区先有一份当天缓存(登录后绝不能读到它)
    await DailySongsCache(
      dataDir: dir.path,
      accountKey: DailySongsCache.anonymousKey,
    ).loadSongs(
      fetchSongs: () async => [
        for (var i = 1; i <= 6; i++) fakeSong(id: i, name: 'anon缓存-$i'),
      ],
      keepDays: 7,
    );

    await h.actions.logout();
    final tickAfterLogout = DailyRefresh.tick.value;
    final epochAfterLogout = h.actions.accountEpoch;
    api.loginUid = BigInt.from(2);

    await h.actions.login();
    await pumpEventQueue();

    expect(h.errors, isEmpty);
    expect(
      DailyRefresh.tick.value,
      tickAfterLogout + 1,
      reason: '登录只 bump 一次日推信号',
    );
    expect(h.actions.accountEpoch, epochAfterLogout + 1, reason: '登录只换代一次');

    final before = api.fetchCalls;
    final songs = await h.actions.dailySongs();
    expect(api.fetchCalls, before + 1, reason: '新账号分区没有缓存, 必须联网拉; 不能命中匿名缓存');
    expect(api.fetchUids.last, BigInt.from(2));
    expect(songs.first.name, startsWith('uid2-'));
    expect(songs.first.name, isNot(startsWith('anon')));
  });

  for (final desktop in [false, true]) {
    for (final changed in [false, true]) {
      testWidgets('账号页添加账号后红心读取失败: 桌面扫码=$desktop, 换人=$changed', (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        h = _Harness(dir.path, context: tester.element(find.byType(Scaffold)));
        h.auth.desktop = desktop;
        api.currentUid = BigInt.one;
        api.loggedIn = true;
        api.loginUid = changed ? BigInt.two : BigInt.one;
        api.failLikes = true;
        final sync = api.syncGate = Completer<void>();
        h.info = h.infoValue();
        h.liked = {BigInt.from(71)};
        final closed = h.actions.openAccountPage();
        await tester.pumpAndSettle();
        await tester.tap(find.text('添加账号'));
        await tester.pump();
        if (desktop) {
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pump(const Duration(seconds: 2));
        }
        expect(api.pendingSyncUid, api.loginUid);
        expect(h.liked, isEmpty, reason: '新身份未确认时不展示旧快照');
        sync.complete();
        await tester.pumpAndSettle();
        expect(api.currentUid, api.loginUid);
        expect(h.errors, isEmpty);
        expect(h.actions.accountEpoch, 1);
        expect(h.liked, changed ? isEmpty : equals({BigInt.from(71)}));
        await tester.pageBack();
        await tester.pumpAndSettle();
        await closed;
      });
    }
  }

  test('日推队列来源不跨天，换一个当天队列才恢复；手动插队不继承', () {
    h = _Harness(dir.path);
    final today = DateTime.now();
    DailyRefresh.checkNow(today);
    final song = fakeSong(id: 27);
    final manual = fakeSong(id: 28);
    h.actions.applyPlaybackStarted(null, SongActionSource.dailyRecommend);
    h.actions.markManualEntry(manual);
    expect(h.actions.queueSourceFor(song), SongActionSource.dailyRecommend);
    expect(h.actions.queueSourceFor(manual), SongActionSource.other);
    h.actions.dailySongRemoved();
    expect(h.actions.queueSourceFor(song), SongActionSource.dailyRecommend);
    expect(h.actions.queueSourceFor(manual), SongActionSource.other);
    DailyRefresh.checkNow(DateTime(today.year, today.month, today.day + 1));
    expect(h.actions.queueSourceFor(song), SongActionSource.other);
    h.actions.applyPlaybackStarted(null, SongActionSource.dailyRecommend);
    expect(h.actions.queueSourceFor(song), SongActionSource.dailyRecommend);
  });

  test('A→B 同 vip: 不保留 A 的日推, 页面换代且日推信号刷新', () async {
    h = _Harness(dir.path);
    api.currentUid = BigInt.one;
    api.loggedIn = true;
    api.vip = false;
    h.info = h.infoValue(loggedIn: true, vip: false);

    final aSongs = await h.actions.dailySongs();
    expect(aSongs.first.name, startsWith('uid1-'));
    expect(api.fetchCalls, 1);

    final tickBefore = DailyRefresh.tick.value;
    final ok = await h.actions.switchAccount(
      rust.AccountDto(
        userId: BigInt.two,
        nickname: 'B',
        active: false,
        vip: false,
      ),
    );
    await pumpEventQueue();
    expect(ok, isTrue);
    expect(h.actions.accountEpoch, 1, reason: '同 vip 也必须换代让页面重挂载');
    expect(DailyRefresh.tick.value, tickBefore + 1, reason: '切号必须通知日推重取');

    final bSongs = await h.actions.dailySongs();
    expect(api.fetchCalls, 2, reason: 'B 没缓存必须联网, 不能保留 A 的日推');
    expect(api.fetchUids.last, BigInt.two);
    expect(bSongs.first.name, startsWith('uid2-'));
  });

  testWidgets('日推页打开时登录: reload 并切到新账号分区', (tester) async {
    h = _Harness(dir.path);
    api.currentUid = BigInt.zero;
    api.loggedIn = false;
    h.info = h.infoValue(loggedIn: false);

    final loadedUids = <BigInt>[];
    Future<List<rust.SongDto>> load() async {
      loadedUids.add(api.currentUid);
      final label = api.currentUid == BigInt.zero
          ? '匿名'
          : '账号${api.currentUid}';
      return [fakeSong(id: 1, name: '$label 日推')];
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DailySongsTab(load: load)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('匿名 日推'), findsOneWidget);
    expect(loadedUids, [BigInt.zero]);

    api.loginUid = BigInt.from(2);
    await h.actions.login();
    await tester.pumpAndSettle();

    expect(find.text('账号2 日推'), findsOneWidget);
    expect(find.text('匿名 日推'), findsNothing);
    expect(loadedUids, [BigInt.zero, BigInt.two], reason: '登录落定后日推页必须按新账号分区重取');
  });

  test('已登录但 profile 未落定: resolveAccountKey 不读旧 active 也不当匿名', () async {
    h = _Harness(dir.path);
    h.info = h.infoValue(loggedIn: true);
    api.currentUid = BigInt.zero;
    api.loggedIn = true;
    api.accounts = <rust.AccountDto>[
      rust.AccountDto(
        userId: BigInt.one,
        nickname: '旧 active',
        active: true,
        vip: false,
      ),
    ];

    final key = await DailySongsCache.resolveAccountKey();
    expect(key, DailySongsCache.loggedInUnsettledKey);
    expect(key, isNot(DailySongsCache.anonymousKey));
    expect(key, isNot('uid-1'), reason: '不能落回可能过期的旧 active 账号分区');
  });

  SongActionHost songHost({DateTime Function() now = DateTime.now}) {
    return SongActionWiring(
      contextOf: () => throw StateError('不该用 BuildContext'),
      toast: h.toasts.add,
      isMounted: () => true,
      loggedIn: () => true,
      sessionGeneration: () => h.actions.sessionGeneration,
      now: now,
      isLiked: (_) => false,
      markLiked: (_, _) {},
      queueChanged: () {},
      queue: PlayQueue<rust.SongDto>(),
      playSongsList: (_, _) async {},
      currentSong: () => null,
      markManualEntry: (_) {},
      syncActionState: () async {},
      openPlaylist: (_) async {},
    ).buildHost();
  }

  for (final crossDay in [false, true]) {
    test('日推不感兴趣晚到: ${crossDay ? "跨天" : "分区变化"}不改缓存也不刷新', () async {
      h = _Harness(dir.path);
      api.currentUid = BigInt.one;
      api.loggedIn = true;
      var now = DateTime(2026, 12, 31, 23, 59);
      final cache = DailySongsCache(dataDir: dir.path, accountKey: 'uid-1');
      Future<void> seed() async {
        await cache.loadSongs(
          now: () => now,
          fetchSongs: () async => [fakeSong(id: 777)],
          keepDays: 7,
        );
      }

      await seed();
      final gate = api.dislikeGate = Completer<void>();
      final host = songHost(now: () => now);
      final pending = host.dislike!(
        fakeSong(id: 777),
        SongActionSource.dailyRecommend,
      );
      await pumpEventQueue();
      expect(api.dislikeCalls, [BigInt.from(777)]);
      if (crossDay) {
        now = now.add(const Duration(minutes: 2));
        await seed();
      } else {
        // profile 重新落定, 即使页面没有换代也不能沿用旧分区。
        api.currentUid = BigInt.two;
      }
      final before = DailyRefresh.tick.value;
      gate.complete();
      await pending;
      expect(DailyRefresh.tick.value, before);
      expect(h.toasts, isEmpty);
      expect((await cache.days()).map((day) => day.date), [
        if (crossDay) '2027-01-01',
        '2026-12-31',
      ]);
    });
  }

  test('日推同曲只处理最后一次请求, 不影响另一首歌在飞的操作', () async {
    h = _Harness(dir.path);
    api.currentUid = BigInt.one;
    api.loggedIn = true;
    final cache = DailySongsCache(dataDir: dir.path, accountKey: 'uid-1');
    final songs = [
      for (final id in [27, 28, 29]) fakeSong(id: id),
    ];
    await cache.loadSongs(fetchSongs: () async => songs, keepDays: 7);
    final host = songHost();
    Future<void> dislike(int index) =>
        host.dislike!(songs[index], SongActionSource.dailyRecommend);
    final before = DailyRefresh.tick.value;
    final gate = api.dislikeGate = Completer<void>();
    final old = dislike(0);
    final other = dislike(1);
    await pumpEventQueue();
    expect(api.dislikeCalls, [songs[0].id, songs[1].id]);
    api.dislikeGate = null;
    await dislike(0);
    expect(DailyRefresh.tick.value, before + 1);
    gate.complete();
    await Future.wait([old, other]);
    expect(DailyRefresh.tick.value, before + 2);
    expect(h.toasts, hasLength(2));
    expect((await cache.days()).single.songs.single.id, songs[2].id);
  });

  test('缓存缺失时点不感兴趣: 仍刷新当天列表', () async {
    h = _Harness(dir.path);
    api.currentUid = BigInt.one;
    api.loggedIn = true;
    h.info = h.infoValue(loggedIn: true);

    // _active 有缓存实例, 但今天的文件不存在 ⇒ removeSongFromToday 返回 false
    DailySongsCache(dataDir: dir.path, accountKey: 'uid-1');
    final tickBefore = DailyRefresh.tick.value;
    final host = songHost();
    expect(host.dislike, isNotNull);

    await host.dislike!(fakeSong(id: 777), SongActionSource.dailyRecommend);
    expect(api.dislikeCalls, [BigInt.from(777)]);
    expect(
      DailyRefresh.tick.value,
      tickBefore + 1,
      reason: '服务端成功就必须刷新, 不能因本地缓存没删到而不刷新',
    );
    expect(h.toasts.single, contains('已减少'));
    expect(api.fmTrashCalls, isEmpty);
    await host.dislike!(fakeSong(id: 888), SongActionSource.personalFm);
    await host.dislike!(fakeSong(id: 999), SongActionSource.search);
    expect(api.fmTrashCalls, [BigInt.from(888)]);
    expect(api.dislikeCalls, [BigInt.from(777)]);
    expect(DailyRefresh.tick.value, tickBefore + 1);
  });
}
