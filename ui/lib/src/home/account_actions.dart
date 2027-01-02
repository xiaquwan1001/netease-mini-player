import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app_settings.dart' show AppSettings;
import '../auth.dart' show Auth;
import '../daily_cache.dart' show DailyCacheDay, DailySongsCache;
import '../daily_refresh.dart' show DailyRefresh;
import '../detail_page.dart' show PlaylistPlayback, showPlaylistDetail;
import '../detail/playlist_search.dart' show PlaylistSearch;
import '../keystore.dart' show credentialSync;
import '../login_sheet.dart' show showLoginSheet;
import '../net_retry.dart' show errorKind, friendlyError, retryNetwork;
import '../platform.dart' show PlatformBridge;
import '../web_cookie.dart' show WebCookieProjector;
import '../rust/api_all.dart' as rust;
import '../settings_account_page.dart' show showAccountPage;
import '../song_actions.dart' show SongActionSource;
import '../user_list_page.dart' show showUserList;
import '../vip_page.dart' show showVipPage;
import '../i18n/i18n.dart';
import 'song_action_wiring.dart' show LikeUpdates;

/// 账号/登录态动作 + 二级页导航(从 main.dart 的 _HomePageState 搬出,
/// 2026-11 拆壳 S7, 对应审计 G7 + G9)。
///
/// 搬的是什么(逐行等价搬运, 不改文案/不改判定/不改调用顺序):
/// - **登录态动作(原 G7)**: 登录 [login](扫码通道 + 安卓 WebView 两条路)、
///   账号页 [openAccountPage](账号簿/切换/移除/清除凭据)、切号 [switchAccount]、
///   退出 [logout](可选 thenLogin)、登录态校验 [syncAccount]、init 信息刷新
///   [refreshInfo]、红心集合拉取 [loadLiked]、会员页 [openVip]。
/// - **二级页导航(原 G9)**: 关注/粉丝 [openUserList]、歌单详情 [openPlaylist]、
///   "我喜欢的音乐"详情 [openLikedDetail] 与 id 懒解析 [resolveLikedPlaylistId]。
/// - **歌单浏览态(列表态)的写入口**: [applyPlaybackStarted] / [applyPlaybackRestored] /
///   [leaveLibrary] / [enterHeartMode] / [exitHeartMode]。
///   字段本体(标题/歌单 id/队列来源/来源标记)搬到这里持有, 页面只读。
/// - **日推缓存按 uid 分区的入口**: [dailyPlaylists] / [dailyLocalDays] /
///   [purgeDailyCache](登出/切号时清上一个账号的缓存)。
///
/// 所有权边界(为什么这些仍留在页面):
/// - **登录态快照 `_info` / 红心集合 `_liked` 仍是页面状态**: 页面 build、
///   `_visibleSongs`、[SongActionWiring] 都直接读它们, 这里通过 [infoOf] /
///   [likedOf] 只读, 改动回灌 [setInfo] / [setLiked] / [clearLiked] / [markLiked]。
/// - **歌单浏览态的"单写"归属**: [_libraryTitle] 是搜索态/心动模式/现场恢复
///   三处共享的真相, **只在本类里被赋值**, 页面与
///   [QueueSheetController]/[PlaybackCoordinator] 的 `libraryTitleOf` 注入都只读
///   [libraryTitle], 所以不会出现两处各自 setState 打架。
/// - **心动模式取数**(`_heartMode`)、`_playFromSearch`、播放轮询
///   仍在页面/协调器: 它们只是**调用**上面的写入口, 不直接碰字段。
/// - **需要 BuildContext 的东西**一律不进来: 登录 sheet / 账号页 / 歌单详情 /
///   关注列表 / toast 都经 [contextOf] 在调用瞬间取, 本类不持有 BuildContext
///   (与 [SongActionWiring]/[QueueSheetController] 同款)。
///
/// 状态变化(浏览态四件套 + 我喜欢的歌单 id)一律 [notifyListeners]; 页面用
/// `addListener(→setState)` 订阅, 与拆分前"每处 setState"的重建语义一一对应。
class AccountActions extends ChangeNotifier {
  AccountActions({
    required this.contextOf,
    required this.isMounted,
    required this.auth,
    required this.infoOf,
    required this.setInfo,
    required this.dataDirOf,
    required this.toast,
    required this.toastError,
    required this.likedOf,
    required this.markLiked,
    required this.setLiked,
    required this.clearLiked,
    required this.rebuildActionsHost,
    required this.setSearchBusy,
    required this.currentTrackIdOf,
    required this.touchInteraction,
  });

  /// 当前页面的 BuildContext(sheet/账号页/详情页用; 调用瞬间取, 不缓存)。
  final BuildContext Function() contextOf;

  /// 页面是否还挂在树上(原 `mounted` 判定)。
  final bool Function() isMounted;

  /// 登录态门面(网页登录/commitCookie/logout; 登录态本体在页面 `_info`)。
  final Auth auth;

  /// 当前 init 信息快照(原 `_info`; 真相在页面)。
  final rust.InitInfo? Function() infoOf;

  /// 页面侧写回 init 信息(原 `setState(() => _info = info)`)。
  final void Function(rust.InitInfo info) setInfo;

  /// 数据目录(原 `_playback.dataDir()`; 日推缓存要用)。
  final Future<String?> Function() dataDirOf;

  /// 普通提示(页面实现: mounted 判断 + `showToast`)。
  final void Function(String message) toast;

  /// 错误提示(页面实现: mounted 判断 + `showToast(isError: true)`)。
  final void Function(String message) toastError;

  /// 当前红心集合(原 `_liked`; 真相在页面)。
  final Set<BigInt> Function() likedOf;

  /// 页面侧改单曲红心(原 `setState(() => _liked.add/remove)`; 详情页回调)。
  final void Function(BigInt trackId, bool liked) markLiked;

  /// 页面侧整批替换红心集合(原 `setState(() => _liked = ids.toSet())`)。
  final void Function(Set<BigInt> ids) setLiked;

  /// 账号已变更时立即清空红心并同步读者, 不等待新账号的加载结果。
  final void Function() clearLiked;

  /// 页面侧重建"..."菜单宿主(原 `actionsHost.value = _songActions.buildHost()`)。
  final void Function() rebuildActionsHost;

  /// 搜索忙碌态(原 `_search.setBusy`; 打开"我喜欢的音乐"要转圈)。
  final void Function(bool busy) setSearchBusy;

  /// 当前曲目 id(详情页"定位正在播放"要用)。
  final BigInt? Function() currentTrackIdOf;

  /// 记录"最近一次交互"(原 `_touchInteraction`: 我的页收藏栏排序)。
  final void Function(String kind, BigInt id) touchInteraction;

  // ---------------- 列表态(歌单浏览态)的真相 ----------------

  /// 歌单浏览态标题: 非空时列表显示"正在播放/心动模式"而不是搜索结果。
  ///
  /// 唯一写入口在下面的 apply/enter/leave 方法里(见类头注释); 页面、
  /// [QueueSheetController]、[PlaybackCoordinator] 只读。
  String? get libraryTitle => _libraryTitle;
  String? _libraryTitle;

  // 心动队列已不属于原歌单（不能再定位），但续播仍要用原歌单作种子。
  BigInt? _heartPlaylistId;

  /// 搜索和返回只影响浏览态。手动插入的种子和其他账号的队列不继承歌单。
  BigInt? heartPlaylistIdFor(rust.SongDto seed) {
    if (!accountReady ||
        _queueEpoch != accountEpoch ||
        _manualEntries[seed] == true) {
      return null;
    }
    return _queuePlaylistId ?? _heartPlaylistId;
  }

  /// 当前播放队列的来源歌单 id(详情页"定位正在播放"用;
  /// 搜索/心动模式/推荐流等非歌单队列为 null)
  BigInt? get queuePlaylistId => _queuePlaylistId;
  BigInt? _queuePlaylistId;

  /// "我喜欢的音乐"这个歌单的 id(懒解析: 从"我的"页点播时要用它标记队列来源)
  BigInt? get likedPlaylistId => _likedPlaylistId;
  BigInt? _likedPlaylistId;

  /// 当前播放队列的来源(决定歌曲详情页"..."里能否出现"不感兴趣":
  /// 后端只接受每日推荐(dislike_recommend_song)与私人FM(fm_trash)这两个来源)。
  ///
  /// 之前这里是个粘性的 `_fmActive` 布尔: 播过一次 FM 就永远为 true, 之后从
  /// 每日推荐播的歌也走 fm_trash; 详情页的菜单来源又硬编码成 other,
  /// 所以日推歌曲在详情页里根本看不到"不感兴趣"(用户回归反馈)。
  /// 现在每次开始播放都显式记来源, 详情页菜单直接读这个字段。
  SongActionSource get playSource {
    if (_playSource.allowsDislike &&
        (!accountReady || _queueEpoch != accountEpoch)) {
      return SongActionSource.other;
    }
    // 日期检查不依赖零点定时器及时触发；刷新信号还覆盖恢复前台和清缓存。
    if (_playSource == SongActionSource.dailyRecommend &&
        (_dailyDay != DailyRefresh.todayKey() ||
            _dailyVersion != DailyRefresh.tick.value)) {
      return SongActionSource.other;
    }
    return _playSource;
  }

  SongActionSource _playSource = SongActionSource.other;
  int? _queueEpoch;
  String? _dailyDay;
  int? _dailyVersion;

  /// 同日主动移除一首只刷新列表，不撤销同批其余推荐的权限。
  void dailySongRemoved() {
    if (playSource == SongActionSource.dailyRecommend) {
      _dailyVersion = DailyRefresh.tick.value + 1;
    }
    DailyRefresh.bump();
  }

  // 手动插入的歌曲不属于日推/FM。按对象标记, 删除后由 provider 重新推荐同 ID
  // 不受影响; 换队列也要重置, 因为列表可能复用同一份 SongDto。
  Expando<bool> _manualEntries = Expando<bool>();

  void markManualEntry(rust.SongDto song) => _manualEntries[song] = true;

  SongActionSource queueSourceFor(rust.SongDto song) =>
      _manualEntries[song] == true ? SongActionSource.other : playSource;

  // 其他页面（如正播 FM 时打开日推）有自己的来源，不能用后台队列一概否决。
  bool staleQueueSource(rust.SongDto song, SongActionSource source) =>
      _playSource == source && queueSourceFor(song) != source;

  /// 是否处于"歌单浏览态"(顶栏返回键/返回策略用, 等价于 `libraryTitle != null`)
  bool get libraryOpen => _libraryTitle != null;

  /// 账号身份代际: 切号 / 登出 / 清凭据各 +1。
  ///
  /// 页面的 [ValueKey] 必须带上它: 「我的」页与推荐页以前的 key 只拼
  /// `loggedIn + vip`, 两个账号都登录、都不是会员时组合**完全相同** ⇒ 框架认为
  /// 还是同一个页面, 保留上一个账号的歌单/日推(2026-12-01 复查发现)。
  /// 它和 `DailyRefresh` 分工不同: 这里解决"换人看", 那里解决"同一个人跨天看"。
  int get accountEpoch => _accountEpoch;
  int _accountEpoch = 0;

  /// 会话异步守卫代际: 账号提交成功那一刻立刻 +1, 用来作废旧账号在飞的
  /// syncAccount/refreshInfo/loadLiked/歌单回包; 与 UI 重挂载的 [accountEpoch]
  /// 分开(UI 换代按「身份落定后才重挂载」放到最后, 但异步守卫必须立刻失效旧回包)。
  int get sessionGeneration => _sessionGeneration;
  int _sessionGeneration = 0;

  /// 红心拉取的请求序号(同一代账号内也按「最新发起优先」丢弃旧回包)。
  int _likedSeq = 0;
  final likeUpdates = LikeUpdates();

  // 冷启动仍可显式喜欢，迟到的整表与本地写入合并。换人则必须先拿到新快照，
  // 不能从清空后的占位集合推断出“未喜欢”。
  bool _changingAccount = false;
  bool _awaitingLikes = false;
  BigInt? _expectedUid;
  bool get accountReady => !_changingAccount;
  bool get canToggleLike => accountReady && !_awaitingLikes;

  void _clearLikes({BigInt? expectedUid}) {
    _expectedUid = expectedUid;
    _awaitingLikes = true;
    if (isMounted()) clearLiked();
  }

  void _finishAccountChange(int gen) {
    if (gen != _sessionGeneration || !_changingAccount) return;
    _changingAccount = false;
    if (!isMounted()) return;
    // 包括同账号刷新或切号失败：旧菜单已经失效，重新发布当前代的宿主。
    rebuildActionsHost();
    notifyListeners();
  }

  /// 记一次账号身份变化并通知页面重挂载(切号/登出/清凭据/登录成功的内部调用点)。
  ///
  /// 同时清掉「我喜欢的音乐」歌单 id 缓存: 它属于上一个账号, 留着会让新账号
  /// 的队列来源指向旧账号的歌单; 在飞的账号域异步回包也靠 [accountEpoch]
  /// 守卫丢弃(见 loadLiked / syncAccount / resolveLikedPlaylistId)。
  void bumpAccountEpoch() {
    _accountEpoch += 1;
    _invalidateInFlightSession();
    _finishAccountChange(_sessionGeneration);
  }

  /// 立刻作废旧会话在飞的异步回包(不触发 UI 重挂载/不 bump 日推)。
  ///
  /// 用于 login/switch/logout 刚提交成功、profile 还在同步的落定窗口: 旧账号的
  /// `syncAccount` 若此时回 auth 错, 不能把刚切换/登录的新账号登出并删凭据。
  void _invalidateInFlightSession() {
    _sessionGeneration += 1;
    _likedSeq += 1;
    _likedPlaylistId = null;
    _changingAccount = true;
    likeUpdates.invalidate(markLiked);
  }

  // ---------------- 浏览态写入口(全部单写于此) ----------------

  /// 起播一批曲目后的列表态(原 `_onPlaybackStarted` 里的那一处 setState)。
  void applyPlaybackStarted(BigInt? playlistId, SongActionSource source) {
    // 搜索点播和联想点播也走统一换队列流程, 但保留搜索结果, 不切到队列视图。
    _libraryTitle = source == SongActionSource.search ? null : tr('正在播放');
    _queuePlaylistId = playlistId;
    _setPlaySource(source);
    notifyListeners();
  }

  /// 启动恢复播放现场后的页面态: 不进"歌单浏览态"(与原 `_onPlaybackRestored` 同一批字段)。
  void applyPlaybackRestored() {
    _libraryTitle = null;
    _queuePlaylistId = null;
    _setPlaySource(SongActionSource.other);
    notifyListeners();
  }

  /// 退出歌单浏览态回到搜索(原 `_onLeaveLibrary` 与 `_closeLibrary` 同一动作:
  /// 搜索、返回键、顶栏返回按钮三处都走这里)。
  void leaveLibrary() {
    _libraryTitle = null;
    notifyListeners();
  }

  /// 心动模式接管列表态，记录本次实际请求用的种子歌单。
  /// 必须与 [QueueSheetController.enterGuide] 一起调用。
  void enterHeartMode({required BigInt? seedPlaylistId}) {
    _libraryTitle = tr('心动模式');
    _queuePlaylistId = null;
    _setPlaySource(SongActionSource.other);
    _heartPlaylistId = seedPlaylistId;
    notifyListeners();
  }

  /// 退出心动模式(2026-11-18): 队列还在(就是心动那批推荐), 所以标题回到
  /// 「正在播放」而不是清成 null —— null 会把页面踢回搜索态, 用户丢掉当前列表。
  ///
  /// 必须与**引导态**一起改(2026-11-19 起 [QueueSheetController.guide] 才是
  /// 「心动模式/私人FM」的判定依据, 这个标题只是展示面): 只改一处会出现
  /// 「图标还是心动 / 列表标题还是心动模式 / 再点只弹列表循环」(用户反馈 2026-11-18)。
  /// 两条入口已合并成一个: [QueueSheetController.exitGuide]。
  void exitHeartMode() {
    // 返回搜索后标题已清空，但仍可从播放条退出引导。
    _heartPlaylistId = null;
    if (_libraryTitle != tr('心动模式')) return;
    _libraryTitle = tr('正在播放');
    notifyListeners();
  }

  /// 记队列来源(原 `_playSource = ...`; 不重建界面, 与拆分前一致)。
  void _setPlaySource(SongActionSource source) {
    _playSource = source;
    _heartPlaylistId = null;
    _queueEpoch = accountReady ? accountEpoch : null;
    _dailyDay = DailyRefresh.todayKey();
    _dailyVersion = DailyRefresh.tick.value;
    _manualEntries = Expando<bool>();
  }

  // ---------------- 登录 / 账号 ----------------

  /// 黑胶会员(只读)页面; 未登录时页面内给「登录」入口。
  /// 入口:「我的」页的「黑胶会员」行 / 账号与会员页的「会员」分组(审查 P1-7.9)。
  Future<void> openVip() => showVipPage(contextOf(), onLogin: login);

  /// 红心归属只能用会话中的正 uid，不可回退到账号簿的旧 active。
  Future<BigInt?> readUid() async {
    try {
      final uid = await rust.myUid();
      return uid > BigInt.zero ? uid : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> login() async {
    if (!accountReady) return;
    var gen = _sessionGeneration;
    bool isCurrent() => isMounted() && gen == _sessionGeneration;
    // 登录弹层返回成功时 Rust 已提交，必须在打开它之前记住原账号。
    final previousUid = infoOf()?.loggedIn == true ? await readUid() : null;
    if (!isCurrent()) return;
    if (auth.usesLoginSheet) {
      final webViewAvailable = await auth.webViewAvailable();
      if (!isCurrent()) return;
      await showLoginSheet(
        contextOf(),
        onLoggedIn: () async {
          if (isCurrent()) await _finishLogin(previousUid);
        },
        webLogin: auth.loginWeb,
        webLoginAvailable: webViewAvailable,
        openWebLogin: () =>
            PlatformBridge.openUrl('https://music.163.com/#/login'),
      );
      return;
    }
    try {
      final cookie = await auth.loginWeb();
      if (cookie == null || !isCurrent()) return;
      // 在提交窗口就禁止旧操作，不能等 WebView 同步完成。
      _invalidateInFlightSession();
      gen = _sessionGeneration;
      final ok = await auth.commitCookie(cookie, isCurrent: isCurrent);
      if (!isCurrent()) return;
      if (ok) {
        if (!await _finishLogin(previousUid)) return;
      } else {
        await refreshInfo();
        if (!isCurrent()) return;
      }
      if (!isMounted()) return;
      toast(ok ? tr('登录成功, 账号已记住') : tr('cookie 里没有 MUSIC_U, 登录未生效'));
    } catch (e) {
      if (isCurrent()) {
        toastError(trArgs('登录失败: {0}', <Object?>[friendlyError(e)]));
      }
    } finally {
      _finishAccountChange(gen);
    }
  }

  /// 网页、扫码和导入凭据共用。先隔离旧快照，只有确认同一 uid 才可复用。
  Future<bool> _finishLogin(BigInt? previousUid) async {
    _invalidateInFlightSession();
    final gen = _sessionGeneration;
    bool isCurrent() => isMounted() && gen == _sessionGeneration;
    final previous = _awaitingLikes ? null : likedOf().toSet();
    _clearLikes();
    try {
      await syncAccount();
      if (!isCurrent()) return false;
      if (previousUid != null) {
        final uid = await readUid();
        if (!isCurrent()) return false;
        if (uid == previousUid && previous != null) {
          _awaitingLikes = false;
          setLiked(previous);
        } else if (uid != null && uid != previousUid) {
          unawaited(
            purgeDailyCache(DailySongsCache.accountKeyFor(previousUid)),
          );
        }
      }
      await refreshInfo();
      if (!isCurrent()) return false;
      // 新身份落定后才让推荐页、我的页换代，避免读回旧分区。
      bumpAccountEpoch();
      DailyRefresh.bump();
      return true;
    } finally {
      _finishAccountChange(gen);
    }
  }

  /// 账号管理页 —— 全 App 唯一账号面(账号簿/切换/添加/退出登录/清除凭据).
  /// 入口: 设置 → 账号管理 + 「我的」页资料头(资料本身可点进账号页)。
  Future<void> openAccountPage() {
    return showAccountPage(
      contextOf(),
      info: infoOf(),
      usesLoginSheet: auth.usesLoginSheet,
      onLogin: login,
      onLogout: () => logout(),
      onSwitchAccount: switchAccount,
      onRemoveAccount: (account) async {
        await rust.accountRemove(userId: account.userId);
        await purgeDailyCache(DailySongsCache.accountKeyFor(account.userId));
        await refreshInfo();
        if (!isMounted()) return;
        toast(tr('已从账号簿移除'));
      },
      // 隐私: 退出登录 + 删掉本机所有账号凭据(设备指纹保留).
      onPurgeLocal: () async {
        _invalidateInFlightSession();
        final gen = _sessionGeneration;
        try {
          await auth.logout();
          if (gen != _sessionGeneration) return false;
          for (final account in await rust.accounts()) {
            await rust.accountRemove(userId: account.userId);
          }
          // 隐私动作一并清掉日推缓存(所有账号 + 匿名), 不留推荐痕迹。
          final dir = infoOf()?.dataDir;
          if (dir != null && dir.isNotEmpty) {
            await DailySongsCache.purgeAll(dataDir: dir);
            await PlaylistSearch.purge(dir);
          }
          if (gen != _sessionGeneration) return false;
          await refreshInfo();
          if (gen != _sessionGeneration) return false;
          // 身份落定后统一换代 + 让已打开的推荐页/历史日推重取(缓存已清, 不会读回旧数据)。
          DailyRefresh.bump();
          bumpAccountEpoch();
          if (isMounted()) toast(tr('已清除本机登录凭据'));
          return true;
        } catch (e) {
          if (isMounted()) {
            toastError(trArgs('退出登录失败: {0}', <Object?>[friendlyError(e)]));
          }
          return false;
        } finally {
          _finishAccountChange(gen);
        }
      },
    );
  }

  /// 切换/重新登录账号(未登录时点账号簿里的一行也走这里).
  /// 返回是否真的切成功, 账号页据此把登录态翻成"已登录"。
  Future<bool> switchAccount(rust.AccountDto account) async {
    // 切号动作一开始就作废旧账号在飞回包(含下面 resolveAccountKey 前的窗口)。
    _invalidateInFlightSession();
    final name = account.nickname.isEmpty
        ? account.userId.toString()
        : account.nickname;
    var gen = _sessionGeneration;
    try {
      if (auth.capabilities.isApple) await auth.requireLoginStorage();
      // 切号前先记下**上一个账号**的缓存键: accountSwitch 之后就变成新账号了。
      final previousKey = await DailySongsCache.resolveAccountKey();
      if (gen != _sessionGeneration) return false;
      final ok = await rust.accountSwitch(userId: account.userId);
      if (gen != _sessionGeneration) return false;
      final changed =
          ok && previousKey != DailySongsCache.accountKeyFor(account.userId);
      if (changed) {
        // Rust 已换人: 清快照并作废切号请求期间才发出的旧账号操作。
        // 不能等到新红心加载成功, 也不能在同账号刷新/切号失败时清空。
        _invalidateInFlightSession();
        gen = _sessionGeneration;
        _clearLikes(expectedUid: account.userId);
        unawaited(purgeDailyCache(previousKey));
      }
      if (ok) {
        await WebCookieProjector.sync(capabilities: auth.capabilities);
        if (gen != _sessionGeneration) return false;
        await syncAccount();
        if (gen != _sessionGeneration) return false;
      }
      await refreshInfo();
      if (gen != _sessionGeneration) return false;
      if (changed) {
        // 推荐页/我的页的 key 只看登录态/会员(两个账号都登录时它不变), 旧数据会
        // 留在树上: 换一代身份让这些页面重挂载, 按**新账号**重取。
        bumpAccountEpoch();
        DailyRefresh.bump();
      }
      if (!isMounted()) return ok;
      toast(ok ? trArgs('已切换到 {0}', <Object?>[name]) : tr('这个账号没存过凭据, 请重新登录'));
      return ok;
    } catch (e) {
      if (!isMounted() || gen != _sessionGeneration) return false;
      toastError(trArgs('切换账号失败: {0}', <Object?>[friendlyError(e)]));
      return false;
    } finally {
      _finishAccountChange(gen);
    }
  }

  /// refresh init 信息(登录态/设备 id/会员状态)
  Future<void> refreshInfo() async {
    final gen = _sessionGeneration;
    try {
      final dir = await dataDirOf();
      final info = await rust.init(dataDir: dir);
      // 旧代 refreshInfo 晚到不能把新账号的登录态快照盖回去。
      if (gen != _sessionGeneration) return;
      if (isMounted()) setInfo(info);
      // 只有旧 Keystore 通道桥兜底路径才需要 drain; 主路径(主密钥单文件后端)
      // 已由 Rust 同步落盘, 不再经过 Dart 异步 hop.
      if (credentialSync.usesLegacyBackend) {
        unawaited(credentialSync.drainPending());
      }
      if (accountReady) rebuildActionsHost();
      if (info.loggedIn) {
        await loadLiked();
      } else {
        _clearLikes();
      }
    } catch (_) {
      // init 失败保持旧状态
    }
  }

  /// 记账号资料(昵称/uid/会员)进账号簿; 离线拉不到只是没名字, 不影响登录态.
  ///
  /// 同时兼作**登录态校验**: 本地有 MUSIC_U 字符串不代表凭据还有效(过期/被踢/从别处
  /// 拷了数据目录). 只有服务端明确回 auth 错才清登录态 —— 网络/风控失败不动, 免得
  /// 一次网络抖动就把人踢下线.
  Future<void> syncAccount() async {
    final gen = _sessionGeneration;
    try {
      await rust.accountSyncActive();
    } catch (e) {
      // 结构化错误直接看 kind(FfiError.auth); 不再靠文本前缀 contains
      if (errorKind(e) != 'auth') return;
      // 校验期间已切号/登出/重新登录(会话代际变了): 这个 auth 错属于旧账号,
      // 不能把新登录的账号登出。
      if (gen != _sessionGeneration) return;
      _invalidateInFlightSession();
      final nextGen = _sessionGeneration;
      try {
        await rust.logout();
        if (nextGen != _sessionGeneration) return;
        await WebCookieProjector.sync(capabilities: auth.capabilities);
        if (nextGen != _sessionGeneration) return;
        await refreshInfo();
        if (nextGen != _sessionGeneration) return;
        bumpAccountEpoch();
        DailyRefresh.bump();
        toast(tr('登录状态已失效, 请重新登录'));
      } catch (_) {
        // 登出失败不让本轮校验锁住后续操作。
      } finally {
        _finishAccountChange(nextGen);
      }
    }
  }

  /// 退出登录; thenLogin=true 表示切换账号(退出后立刻再开授权页)
  Future<bool> logout({bool thenLogin = false}) async {
    // 登出动作一开始就作废旧账号在飞回包(含 resolveAccountKey 前的窗口)。
    _invalidateInFlightSession();
    final gen = _sessionGeneration;
    try {
      // 同 switchAccount: 先抓上一个账号的缓存键, 登出后 session 里就查不到了。
      final previousKey = await DailySongsCache.resolveAccountKey();
      if (gen != _sessionGeneration) return false;
      await auth.logout();
      if (gen != _sessionGeneration) return false;
      // 本来就没登录时 previousKey 是匿名分区: 没别人的数据要清, 留着还省一次网络。
      if (previousKey != DailySongsCache.anonymousKey) {
        unawaited(purgeDailyCache(previousKey));
      }
      await refreshInfo();
      if (gen != _sessionGeneration) return false;
      // 登录态落定后统一换代 + 通知日推重取: 登出后 loggedIn 通常会变 false
      // 从而重挂载, 但刷新失败时 key 不变 —— 换代兜底, 日推按新身份(匿名)重取。
      bumpAccountEpoch();
      DailyRefresh.bump();
      if (!isMounted()) return true;
      toast(thenLogin ? tr('已退出, 请登录另一个账号') : tr('已退出登录(账号仍留在账号簿)'));
      if (thenLogin) await login();
      return true;
    } catch (e) {
      if (!isMounted()) return false;
      toastError(trArgs('退出登录失败: {0}', <Object?>[friendlyError(e)]));
      return false;
    } finally {
      _finishAccountChange(gen);
    }
  }

  /// 拉一次"我喜欢的音乐"的 id 集合. 失败不影响播放, 只是红心状态未知。
  Future<void> loadLiked() async {
    final gen = _sessionGeneration;
    final seq = ++_likedSeq;
    likeUpdates.beginRead();
    try {
      final ids = await retryNetwork(rust.likedIds);
      if (_awaitingLikes) {
        final uid = await readUid();
        if (uid == null || (_expectedUid != null && uid != _expectedUid)) {
          return;
        }
      }
      if (!isMounted() || gen != _sessionGeneration || seq != _likedSeq) {
        return;
      }
      final snapshot = ids.toSet();
      likeUpdates.merge(snapshot, likedOf());
      _awaitingLikes = false;
      setLiked(snapshot);
    } catch (_) {
      // 取不到时保留同账号的已知状态。
    } finally {
      if (seq == _likedSeq) likeUpdates.endRead();
    }
  }

  // ---------------- 日推缓存(按账号分区) ----------------

  /// 每日推荐歌单: **不落盘, 每次现取**(2026-12-03 用户口径)。
  ///
  /// 以前歌单也按天缓存, 但上游这份清单高度稳定(「私人雷达」这类常驻歌单天天在),
  /// 缓存只让「历史日推」里多出一堆和曲目无关、逐天重复的歌单条目。现在歌单只由
  /// 这一页现取, 缓存模块(`daily_cache.dart`)只存曲目。
  Future<List<rust.Playlist>> dailyPlaylists() =>
      rust.dailyRecommendPlaylists();

  /// 每日推荐**歌曲**(带本地缓存)。
  ///
  /// 为什么首页也要走这里(2026-11 用户反馈⑥): 以前只有「每日推荐」页的加载器
  /// 写单曲缓存, 用户不进那个页面的那天就**一首也没缓存**。首页推荐区块本来就
  /// 拉了同一份清单, 走缓存后只要 App 打开过就一定有当天索引, 与"当天听没听过"
  /// 彻底解耦。
  Future<List<rust.SongDto>> dailySongs() async {
    final dir = infoOf()?.dataDir;
    if (dir == null || dir.isEmpty) return rust.dailyRecommendSongs();
    return DailySongsCache(
      dataDir: dir,
      accountKey: await DailySongsCache.resolveAccountKey(),
    ).loadSongs(
      fetchSongs: rust.dailyRecommendSongs,
      keepDays: AppSettings.instance.dailyCacheDays,
    );
  }

  /// 历史日推里要合并的本地缓存天(设置 → 日推缓存; 0 天 = 关闭时返回空)。
  Future<List<DailyCacheDay>> dailyLocalDays() async {
    final dir = infoOf()?.dataDir;
    if (dir == null || dir.isEmpty) return const [];
    if (AppSettings.instance.dailyCacheDays <= 0) return const [];
    // 历史日推只合并**当前账号**的本地天: 别的账号的天不算"我的历史"。
    return DailySongsCache(
      dataDir: dir,
      accountKey: await DailySongsCache.resolveAccountKey(),
    ).days();
  }

  /// 清掉**某个账号**的每日推荐曲目缓存(登出/切号时对上一个账号做一次)。
  ///
  /// 缓存本身已按 uid 分区(见 `daily_cache.dart`), 这里再删一遍是为了不把上一个
  /// 账号的日推清单留在这台设备上 —— 换人用同一台机器时不该翻得到别人的推荐。
  Future<void> purgeDailyCache(String accountKey) async {
    final dir = infoOf()?.dataDir;
    if (dir == null || dir.isEmpty) return;
    await DailySongsCache.purgeAccount(dataDir: dir, accountKey: accountKey);
    await PlaylistSearch.purge(dir, accountKey: accountKey);
  }

  // ---------------- 二级页导航(原 G9) ----------------

  /// 打开"关注/粉丝"列表(当前账号)
  Future<void> openUserList({required bool startOnFans}) async {
    if (infoOf()?.loggedIn != true) {
      toast(tr('登录后才能查看关注与粉丝'));
      return;
    }
    await showUserList(contextOf(), startOnFans: startOnFans);
  }

  PlaylistPlayback get _playlistPlayback => (
    changes: this,
    trackId: currentTrackIdOf,
    playlistId: () => queuePlaylistId,
  );

  /// 打开歌单详情页(全屏路由): 曲目/收藏/分享/评论都在详情页里,
  /// 不再把曲目塞进搜索页列表。
  Future<void> openPlaylist(rust.Playlist pl) async {
    touchInteraction('playlist', pl.id);
    await showPlaylistDetail(
      contextOf(),
      playlistId: pl.id,
      dataDir: infoOf()?.dataDir,
      name: pl.name,
      coverUrl: pl.coverUrl,
      special: pl.special,
      loggedIn: infoOf()?.loggedIn == true,
      likedIds: likedOf(),
      // D06: 传访问器而不是快照 —— 分栏里打开期间从播放条/菜单改的红心也能回流
      likedOf: (id) => likedOf().contains(id),
      playback: _playlistPlayback,
      onLikeChanged: markLiked,
    );
  }

  /// 解析"我喜欢的音乐"歌单 id(缓存). 失败静默: 只是"定位正在播放"少一个依据.
  Future<void> resolveLikedPlaylistId() async {
    if (_likedPlaylistId != null) return;
    final gen = _sessionGeneration;
    try {
      final pls = await rust.myPlaylists();
      // 回包晚到且账号已换代: 这个 id 属于旧账号, 丢弃。
      if (gen != _sessionGeneration) return;
      for (final p in pls) {
        if (p.special) {
          if (isMounted()) {
            _likedPlaylistId = p.id;
            notifyListeners();
          }
          return;
        }
      }
    } catch (_) {
      // 未登录/网络异常: 下次进"我喜欢的音乐"详情时再试
    }
  }

  /// 从"我的"页打开"我喜欢的音乐"详情(要用 myPlaylists 找到这个歌单的 id)
  Future<void> openLikedDetail() async {
    if (infoOf()?.loggedIn != true) {
      toast(tr('登录后才能查看我喜欢的音乐'));
      return;
    }
    final gen = _sessionGeneration;
    setSearchBusy(true);
    try {
      var id = _likedPlaylistId;
      String? cover;
      if (id == null) {
        final pls = await retryNetwork(rust.myPlaylists);
        if (!isMounted() || gen != _sessionGeneration) return;
        for (final p in pls) {
          if (!p.special) continue;
          id = p.id;
          cover = p.coverUrl;
          break;
        }
        if (id == null) {
          toast(tr('没有找到"我喜欢的音乐"歌单'));
          return;
        }
        _likedPlaylistId = id;
      }
      await showPlaylistDetail(
        contextOf(),
        playlistId: id,
        dataDir: infoOf()?.dataDir,
        name: tr('我喜欢的音乐'),
        coverUrl: cover,
        special: true,
        loggedIn: infoOf()?.loggedIn == true,
        likedIds: likedOf(),
        likedOf: (id) => likedOf().contains(id),
        playback: _playlistPlayback,
        onLikeChanged: markLiked,
      );
    } catch (e) {
      if (!isMounted()) return;
      toast(friendlyError(e));
    } finally {
      if (isMounted()) setSearchBusy(false);
    }
  }
}
