// 账号域异步回包的代际守卫回归(race-audit-20261219 候选 1)。
//
// 旧行为: loadLiked / syncAccount / resolveLikedPlaylistId / openLikedDetail /
// refreshInfo 在 await 之后不复查账号代际, 乱序回包(旧账号晚到)会覆盖新账号
// 状态, 甚至把刚登录的新账号登出。这里用可控 Completer 的 RustLib 替身把
// 「A 发起 → 切号/换代 → B 先回 → A 晚回」固定成确定性时序。
import 'dart:async';
import 'dart:collection';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show Uint64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:minincm/src/auth.dart';
import 'package:minincm/src/web_cookie.dart' show accountCapabilitiesFor;
import 'package:minincm/src/home/account_actions.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

import 'support/fakes.dart';

/// Rust 侧替身: 关键接口可按调用顺序挂 Completer, 精确控制回包先后。
class _FakeApi implements RustLibApi {
  _FakeApi._();

  static final _FakeApi instance = _FakeApi._();

  BigInt currentUid = BigInt.one;
  bool initLoggedIn = true;
  bool initVip = false;

  List<BigInt> likedIds = <BigInt>[BigInt.one, BigInt.two];
  bool switchResult = true;

  final Queue<Completer<rust.InitInfo>> initQueue = Queue();
  final Queue<Completer<Uint64List>> likedQueue = Queue();
  final Queue<Completer<rust.AccountDto>> syncActiveQueue = Queue();
  final Queue<Completer<List<rust.Playlist>>> myPlaylistsQueue = Queue();

  List<rust.Playlist> myPlaylists = <rust.Playlist>[];

  final List<BigInt> switchCalls = <BigInt>[];
  int logoutCalls = 0;
  int likedCalls = 0;
  int syncActiveCalls = 0;
  int myPlaylistsCalls = 0;

  void reset() {
    currentUid = BigInt.one;
    initLoggedIn = true;
    initVip = false;
    likedIds = <BigInt>[BigInt.one, BigInt.two];
    switchResult = true;
    initQueue.clear();
    likedQueue.clear();
    syncActiveQueue.clear();
    myPlaylistsQueue.clear();
    myPlaylists = <rust.Playlist>[];
    switchCalls.clear();
    logoutCalls = 0;
    likedCalls = 0;
    syncActiveCalls = 0;
    myPlaylistsCalls = 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.InitInfo> crateApiInit({String? dataDir}) {
    if (initQueue.isNotEmpty) return initQueue.removeFirst().future;
    return Future<rust.InitInfo>.value(
      rust.InitInfo(
        dataDir: dataDir ?? '',
        deviceId: 'device',
        loggedIn: initLoggedIn,
        vip: initVip,
        providers: const <rust.ProviderInfo>[],
      ),
    );
  }

  @override
  Future<Uint64List> crateApiLibraryLikedIds() {
    likedCalls += 1;
    if (likedQueue.isNotEmpty) return likedQueue.removeFirst().future;
    return Future<Uint64List>.value(
      Uint64List.fromList(likedIds.map((e) => e.toInt()).toList()),
    );
  }

  @override
  Future<bool> crateApiAccountAccountSwitch({required BigInt userId}) async {
    switchCalls.add(userId);
    if (switchResult) currentUid = userId;
    return switchResult;
  }

  @override
  Future<rust.AccountDto> crateApiAccountAccountSyncActive() {
    syncActiveCalls += 1;
    if (syncActiveQueue.isNotEmpty) {
      return syncActiveQueue.removeFirst().future;
    }
    return Future<rust.AccountDto>.value(
      rust.AccountDto(
        userId: currentUid,
        nickname: '当前账号',
        active: true,
        vip: false,
      ),
    );
  }

  @override
  Future<bool> crateApiAccountLogout() async {
    logoutCalls += 1;
    return true;
  }

  @override
  Future<BigInt> crateApiSocialMyUid() async => currentUid;

  @override
  Future<List<rust.AccountDto>> crateApiAccountAccounts() async => const [];

  @override
  Future<bool> crateApiAccountAccountRemove({required BigInt userId}) async =>
      true;

  @override
  Future<List<rust.CredentialOpDto>>
  crateApiAccountCredentialPendingWrites() async =>
      const <rust.CredentialOpDto>[];

  @override
  Future<List<rust.Playlist>> crateApiLibraryMyPlaylists() {
    myPlaylistsCalls += 1;
    if (myPlaylistsQueue.isNotEmpty) {
      return myPlaylistsQueue.removeFirst().future;
    }
    return Future<List<rust.Playlist>>.value(myPlaylists);
  }

  @override
  Future<List<rust.Playlist>>
  crateApiRecommendDailyRecommendPlaylists() async => const <rust.Playlist>[];
}

class _FakeAuth extends Auth {
  _FakeAuth()
    : super(capabilities: accountCapabilitiesFor(TargetPlatform.linux));
  int logoutCalls = 0;

  @override
  bool get isAndroid => false;

  @override
  Future<bool> logout() async {
    logoutCalls += 1;
    return true;
  }

  @override
  Future<String?> loginWeb() async => null;

  @override
  Future<bool> commitCookie(
    String cookie, {
    bool Function()? isCurrent,
  }) async => true;
}

class _Harness {
  final _FakeApi api = _FakeApi.instance;
  final _FakeAuth auth = _FakeAuth();

  rust.InitInfo? info;
  Set<BigInt> liked = <BigInt>{};

  final List<String> toasts = <String>[];
  final List<String> errors = <String>[];
  final List<bool> searchBusy = <bool>[];
  int setInfoCalls = 0;
  int setLikedCalls = 0;
  int clearLikedCalls = 0;
  int notifies = 0;

  late final AccountActions actions = AccountActions(
    contextOf: () => throw StateError('这条路径不该用 BuildContext'),
    isMounted: () => true,
    auth: auth,
    infoOf: () => info,
    setInfo: (v) {
      setInfoCalls += 1;
      info = v;
    },
    dataDirOf: () async => '',
    toast: toasts.add,
    toastError: errors.add,
    likedOf: () => liked,
    markLiked: (trackId, isLiked) {
      isLiked ? liked.add(trackId) : liked.remove(trackId);
    },
    setLiked: (ids) {
      setLikedCalls += 1;
      liked = ids;
    },
    clearLiked: () {
      clearLikedCalls += 1;
      liked = <BigInt>{};
    },
    rebuildActionsHost: () {},
    setSearchBusy: searchBusy.add,
    currentTrackIdOf: () => null,
    touchInteraction: (_, _) {},
  )..addListener(() => notifies += 1);

  rust.InitInfo infoValue({bool loggedIn = true, bool vip = false}) =>
      rust.InitInfo(
        dataDir: '',
        deviceId: 'device',
        loggedIn: loggedIn,
        vip: vip,
        providers: const <rust.ProviderInfo>[],
      );

  void dispose() => actions.dispose();
}

Uint64List _uids(List<int> ids) => Uint64List.fromList(ids);

void main() {
  final api = _FakeApi.instance;
  RustLib.initMock(api: api);

  late _Harness h;

  setUp(() {
    h = _Harness();
    api.reset();
  });

  tearDown(() {
    h.dispose();
  });

  group('loadLiked 按账号代际丢弃旧回包', () {
    test('A 发起 → 切到 B → B 先回 → A 晚到不覆盖 B 的红心', () async {
      h.info = h.infoValue();
      h.liked = {BigInt.from(71)};
      final cA = Completer<Uint64List>();
      final cB = Completer<Uint64List>();
      api.likedQueue.addAll([cA, cB]);

      // 旧账号 A 的启动拉取在飞
      final oldLoad = h.actions.loadLiked();
      await pumpEventQueue();
      expect(api.likedCalls, 1, reason: 'A 已发出');

      // 切到账号 B: 先 syncAccount → refreshInfo(新代 loadLiked 在飞) → 最后换代
      final switching = h.actions.switchAccount(
        rust.AccountDto(
          userId: BigInt.two,
          nickname: 'B',
          active: false,
          vip: false,
        ),
      );
      await pumpEventQueue();
      expect(api.likedCalls, 2, reason: '刷新登录态后按新账号重取红心');
      expect(h.actions.accountEpoch, 0, reason: '身份落定(refreshInfo)完成前不换代');
      expect(h.liked, isEmpty, reason: 'B 已登录, 等待 B 的红心时不能还显示 A 的快照');

      // B 先回
      cB.complete(_uids([22]));
      await switching;
      await pumpEventQueue();
      expect(h.actions.accountEpoch, 1);
      expect(h.liked, {BigInt.from(22)});
      expect(h.setLikedCalls, 1);

      // A 晚回: 必须被代际守卫丢弃, 不能把红心盖回旧账号
      cA.complete(_uids([11]));
      await oldLoad;
      await pumpEventQueue();
      expect(h.liked, {BigInt.from(22)}, reason: '旧账号红心晚到不得覆盖新账号');
      expect(h.setLikedCalls, 1, reason: '旧回包不应再写 setLiked');
    });
  });

  group('syncAccount 旧账号校验失败不得登出新账号', () {
    test('A 校验在飞 → 切到 B → A 回 auth 错不调用 logout', () async {
      h.info = h.infoValue();
      final cSync = Completer<rust.AccountDto>();
      api.syncActiveQueue.add(cSync);

      final oldSync = h.actions.syncAccount();
      await pumpEventQueue();
      expect(api.syncActiveCalls, 1);

      // 校验期间切到新账号 B
      await h.actions.switchAccount(
        rust.AccountDto(
          userId: BigInt.two,
          nickname: 'B',
          active: false,
          vip: false,
        ),
      );
      await pumpEventQueue();
      expect(h.actions.accountEpoch, 1);

      // 旧账号 A 的校验这时才返回 auth 错
      cSync.completeError(
        rust.FfiError(kind: 'auth', retryable: false, detail: 'token expired'),
      );
      await oldSync;
      await pumpEventQueue();

      expect(api.logoutCalls, 0, reason: '旧代 auth 错不得把刚切好的新账号登出');
      expect(h.errors, isEmpty);
      expect(h.toasts, isNot(contains('登录状态已失效, 请重新登录')));
    });

    test('旧账号 sync 的 auth 错在新切号 sync 仍在飞时返回: 不得登出新账号', () async {
      // reviewer P0 回归(2026-12-21): 落定窗口内 epoch 还没 bump, 但旧回包
      // 必须靠会话代际立刻失效, 否则旧 auth 错会把刚切的 B 登出并删凭据。
      h.info = h.infoValue();
      final cOld = Completer<rust.AccountDto>();
      api.syncActiveQueue.add(cOld);

      final oldSync = h.actions.syncAccount();
      await pumpEventQueue();
      expect(api.syncActiveCalls, 1);

      // 切换 B 的 profile 同步也在飞(尚未完成)
      final cNew = Completer<rust.AccountDto>();
      api.syncActiveQueue.add(cNew);
      final switching = h.actions.switchAccount(
        rust.AccountDto(
          userId: BigInt.two,
          nickname: 'B',
          active: false,
          vip: false,
        ),
      );
      await pumpEventQueue();
      expect(api.syncActiveCalls, 2);
      expect(h.actions.accountEpoch, 0, reason: 'profile 未落定前不换代');

      // 旧账号 A 的 auth 错此时返回
      cOld.completeError(
        rust.FfiError(kind: 'auth', retryable: false, detail: 'token expired'),
      );
      await oldSync;
      await pumpEventQueue();

      expect(api.logoutCalls, 0, reason: '落定窗口内旧 auth 错不得登出新账号');
      expect(h.toasts, isEmpty);
      expect(api.currentUid, BigInt.two);

      // 新账号 B 的同步随后完成
      cNew.complete(
        rust.AccountDto(
          userId: BigInt.two,
          nickname: 'B',
          active: true,
          vip: false,
        ),
      );
      await switching;
      await pumpEventQueue();
      expect(h.actions.accountEpoch, 1);
      expect(api.logoutCalls, 0);
      expect(h.toasts, ['已切换到 B']);
    });

    test('同一代 auth 错仍正常登出(守卫不误伤)', () async {
      h.info = h.infoValue();
      api.initLoggedIn = false;
      final cSync = Completer<rust.AccountDto>();
      api.syncActiveQueue.add(cSync);

      final sync = h.actions.syncAccount();
      await pumpEventQueue();
      cSync.completeError(
        rust.FfiError(kind: 'auth', retryable: false, detail: 'token expired'),
      );
      await sync;
      await pumpEventQueue();

      expect(api.logoutCalls, 1);
      expect(h.clearLikedCalls, 1);
      expect(h.toasts, ['登录状态已失效, 请重新登录']);
    });
  });

  group('我喜欢的音乐歌单 id 的代际清理与守卫', () {
    test('resolveLikedPlaylistId 旧回包晚到不写缓存', () async {
      h.info = h.infoValue();
      final cPls = Completer<List<rust.Playlist>>();
      api.myPlaylistsQueue.add(cPls);

      final resolving = h.actions.resolveLikedPlaylistId();
      await pumpEventQueue();
      expect(api.myPlaylistsCalls, 1);

      // 切号/登出换代(此处等价于 bumpAccountEpoch 的效果)
      h.actions.bumpAccountEpoch();
      final notifiesAfterBump = h.notifies;

      cPls.complete([fakePlaylist(id: 9, name: '我喜欢的音乐', special: true)]);
      await resolving;
      await pumpEventQueue();

      expect(h.actions.likedPlaylistId, isNull, reason: '旧账号的歌单 id 不得写回');
      expect(h.notifies, notifiesAfterBump);
    });

    test('切号清掉已缓存的我喜欢的歌单 id; 登出同样清掉', () async {
      h.info = h.infoValue();
      api.myPlaylists = [fakePlaylist(id: 9, name: '我喜欢的音乐', special: true)];

      await h.actions.resolveLikedPlaylistId();
      expect(h.actions.likedPlaylistId, BigInt.from(9));

      await h.actions.switchAccount(
        rust.AccountDto(
          userId: BigInt.two,
          nickname: 'B',
          active: false,
          vip: false,
        ),
      );
      expect(h.actions.likedPlaylistId, isNull, reason: '换账号后旧歌单 id 必须清掉');

      await h.actions.resolveLikedPlaylistId();
      expect(h.actions.likedPlaylistId, BigInt.from(9));

      api.initLoggedIn = false;
      await h.actions.logout();
      await pumpEventQueue();
      expect(h.actions.likedPlaylistId, isNull, reason: '登出后旧歌单 id 必须清掉');
    });

    test('openLikedDetail 旧回包晚到不写 id 也不导航', () async {
      h.info = h.infoValue();
      final cPls = Completer<List<rust.Playlist>>();
      api.myPlaylistsQueue.add(cPls);

      final opening = h.actions.openLikedDetail();
      await pumpEventQueue();
      expect(h.searchBusy, [true]);

      h.actions.bumpAccountEpoch();
      cPls.complete([fakePlaylist(id: 9, name: '我喜欢的音乐', special: true)]);
      await opening;
      await pumpEventQueue();

      expect(h.actions.likedPlaylistId, isNull);
      expect(h.errors, isEmpty, reason: '不该用旧账号歌单去导航(会取 BuildContext 抛错)');
      expect(h.toasts, isEmpty);
      expect(h.searchBusy, [true, false], reason: '转圈仍要收掉');
    });
  });

  group('refreshInfo 旧代回包不覆盖新账号快照', () {
    test('旧代 init 晚到被丢弃, 新代 info 保留', () async {
      h.info = h.infoValue(vip: false);
      final cOld = Completer<rust.InitInfo>();
      api.initQueue.add(cOld);

      final oldRefresh = h.actions.refreshInfo();
      await pumpEventQueue();

      // 换代后新的 refreshInfo 先完成(未登录新号)
      h.actions.bumpAccountEpoch();
      api.initLoggedIn = false;
      api.initVip = false;
      await h.actions.refreshInfo();
      await pumpEventQueue();
      expect(h.setInfoCalls, 1);
      expect(h.info!.loggedIn, isFalse);

      // 旧代 init 带着旧账号信息晚到: 不得覆盖
      cOld.complete(h.infoValue(loggedIn: true, vip: true));
      await oldRefresh;
      await pumpEventQueue();
      expect(h.setInfoCalls, 1, reason: '旧代 refreshInfo 不应写 setInfo');
      expect(h.info!.loggedIn, isFalse);
      expect(h.info!.vip, isFalse);
    });
  });
}
