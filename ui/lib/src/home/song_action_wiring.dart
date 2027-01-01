import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../album_preview.dart';
import '../app_sheet.dart';
import '../app_settings.dart';
import '../artist_lookup.dart'
    show pickArtistName, resolveArtistIdByName, splitArtistLine;
import '../artist_page.dart';
import '../comment_thread.dart' show commentSourceKindLabel;
import '../cover_art.dart' show CoverArt, kImageUserAgent;
import '../daily_cache.dart' show DailySongsCache;
import '../daily_refresh.dart' show DailyRefresh;
import '../detail/comments_sheet.dart' show showCommentsSheet;
import '../format.dart' show formatCountMagnitude;
import '../layout.dart' show AppMetrics;
import '../local_audio.dart' show isLocalAudioTrackId;
import '../lru.dart' show LruMap;
import '../mv_page.dart' show showMvPage;
import '../net_retry.dart' show friendlyError, retryNetwork;
import '../playback.dart' show preferHttpsStreamUrl;
import '../file_platform.dart' show FileActionException;
import '../platform.dart' show PlatformBridge;
import '../queue.dart';
import '../rust/api_all.dart' as rust;
import '../sheet_header.dart' show SheetHeader;
import '../similar_sheet.dart' show showSimilarSongs;
import '../song_actions.dart';
import '../song_wiki.dart' show showSongWiki;
import '../i18n/i18n.dart';

/// 歌曲动作宿主装配(从 main.dart 的 `_HomePageState` 搬出, 2026-11 拆壳 S5)。
///
/// 搬的是什么(逐行等价搬运, 不改菜单项/不改 enabled 判定):
/// - `_buildActionsHost` 的宿主构建([buildHost])与歌曲菜单的三项计数([loadCounts]);
/// - 所有歌曲/艺人/专辑动作闭包: 喜欢([toggleLikeFor]/[toggleCurrentLike])、
///   下一首播放([playNextSong])、加队列([appendSongToQueue])、收藏到歌单(含新建)、
///   分享、查看评论、艺人/专辑信息、下载、不感兴趣。
///
/// 所有权边界(为什么这些仍留在页面):
/// - **红心集合 / 登录态 / 播放来源 / 队列** 都是页面状态, 这里只拿访问器与队列
///   引用(与 [PlaybackCoordinator] 同一口径, 不复制), 变更回灌 [markLiked] /
///   [queueChanged] 同步页面与队列面板。
/// - **播放动作**落到注入的 [playSongsList](PlaybackCoordinator) 与队列上, 这里
///   不碰播放器/歌词/搜索。
/// - **需要 BuildContext 的东西**一律不进来: 面板/对话框/路由跳转都经 [contextOf]
///   在调用瞬间取, 本类不持有 BuildContext。
///
/// 除在飞请求与 MV 缓存外不持有页面状态: 登录态变化时由页面重新
/// [buildHost](原 `actionsHost.value = _buildActionsHost()` 的时机不变)。
class SongActionWiring {
  SongActionWiring({
    required this.contextOf,
    required this.toast,
    required this.isMounted,
    required this.loggedIn,
    required this.isLiked,
    required this.markLiked,
    required this.queueChanged,
    required this.queue,
    required this.playSongsList,
    required this.currentSong,
    required this.markManualEntry,
    required this.syncActionState,
    required this.openPlaylist,
    this.sessionGeneration,
    this.canToggleLike,
    this.accountReady,
    this.onDailyRemoved,
    this.staleQueueSource,
    LikeUpdates? likeUpdates,
    this.now = DateTime.now,
    this.resolveArtistId,
    this.onOpenArtist,
  }) : _likes = likeUpdates ?? LikeUpdates();

  /// 当前页面的 BuildContext(面板/对话框/路由跳转用; 调用瞬间取, 不缓存)。
  final BuildContext Function() contextOf;

  /// 普通提示(页面实现: mounted 判断 + `showToast`)。
  final void Function(String message) toast;

  /// 页面是否还挂在树上(原 `mounted` 判定)。
  final bool Function() isMounted;

  /// 是否已登录(原 `_info?.loggedIn == true`)。
  final bool Function() loggedIn;

  /// 切号一开始就失效旧操作, 不等依赖 profile 落定的页面换代。
  final int Function()? sessionGeneration;
  final bool Function()? accountReady;
  final bool Function()? canToggleLike;
  final VoidCallback? onDailyRemoved;
  final bool Function(rust.SongDto, SongActionSource)? staleQueueSource;
  final DateTime Function() now;

  final LikeUpdates _likes;
  final _dailyWrites = <BigInt, Object>{};

  /// 该歌曲当前是否已喜欢(红心集合的唯一真相在页面)。
  final bool Function(BigInt? trackId) isLiked;

  /// 页面侧改动红心集合(原 `setState(() => _liked.add/remove)`)。
  final void Function(BigInt trackId, bool liked) markLiked;

  /// 队列变动必须通知面板, 仅重建首页不能更新已打开的路由。
  final void Function() queueChanged;

  /// 播放队列(真相在页面, 这里只持有引用)。
  final PlayQueue<rust.SongDto> queue;

  /// 用一批曲目重置队列并起播(PlaybackCoordinator.playSongsList)。
  final Future<void> Function(List<rust.SongDto> songs, int index)
  playSongsList;

  /// 当前曲目(通知栏红心只同步当前曲目)。
  final rust.SongDto? Function() currentSong;

  /// 手动插入的歌不继承所在队列的日推/FM 操作权限。
  final void Function(rust.SongDto song) markManualEntry;

  /// 换曲/喜欢后把红心状态回传原生通知栏(页面的 `_syncActionState`)。
  final Future<void> Function() syncActionState;

  /// 打开歌单详情(相似歌单点进去用; 页面持有浏览态与红心集合)。
  final Future<void> Function(rust.Playlist playlist) openPlaylist;

  /// 测试注入: 按艺人名解析 id(默认走 [resolveArtistIdByName] 的两级兜底)。
  final Future<BigInt> Function(String name)? resolveArtistId;

  /// 测试注入: 打开艺人主页(默认 [showArtistDetail])。
  final void Function(BigInt artistId, String name)? onOpenArtist;

  /// "..." 菜单的回调宿主(登录态变化时由页面重建)
  SongActionHost buildHost() {
    // 菜单是独立路由，可能跨越切号或零点；执行时不能用新会话认领旧菜单。
    final sameSession = _sessionGuard();
    final day = DailyRefresh.todayKey(now());
    final dailyVersion = DailyRefresh.tick.value;
    return SongActionHost(
      loggedIn: loggedIn(),
      isLiked: isLiked,
      toggleLike: (song) async {
        if (sameSession()) await toggleLikeFor(song);
      },
      playNext: playNextSong,
      addToPlaylist: (song) async {
        if (sameSession()) await _showAddToPlaylist(song);
      },
      share: _showShareSong,
      comments: _showSongComments,
      openArtist: _openSongArtist,
      openAlbum: _openSongAlbum,
      download: _downloadSong,
      dislike: (song, source) async {
        if (!sameSession()) return;
        if (source == SongActionSource.dailyRecommend &&
            (day != DailyRefresh.todayKey(now()) ||
                dailyVersion != DailyRefresh.tick.value)) {
          return;
        }
        // 只核对队列中同一个对象，不能因 ID 相同误伤新账号的推荐行。
        if (staleQueueSource?.call(song, source) == true &&
            queue.items.any((entry) => identical(entry, song))) {
          return;
        }
        await _dislikeSong(song, source);
      },
      songWiki: (song) => showSongWiki(contextOf(), song: song),
      counts: loadCounts,
      mvId: loadMvId,
      openMv: openSongMv,
      similarSongs: (song) => showSimilarSongs(
        contextOf(),
        song: song,
        onOpenPlaylist: openPlaylist,
      ),
    );
  }

  /// 曲目 id → 官方 MV id 的进程内缓存(含"没有 MV"的否定结果).
  ///
  /// 菜单打开就预取(不等用户点), 所以同一首歌反复开菜单必须命中缓存 ——
  /// 不能每开一次菜单就多打一次 song/detail。
  final MvIdCache _mvIds = MvIdCache(
    request: (trackId) => rust.songMvId(trackId: trackId),
  );

  /// 该曲目的官方 MV id(None = 没有官方 MV; 失败由面板当空态处理)。
  ///
  /// 未登录也能查: MV 与播放权限是两件事。
  Future<BigInt?> loadMvId(rust.SongDto song) => _mvIds.of(song.id);

  /// 打开官方 MV 播放页(Android 内嵌 VideoView, 桌面用系统播放器)。
  Future<void> openSongMv(rust.SongDto song, BigInt mvId) =>
      showMvPage(contextOf(), mvId: mvId, name: '${song.name} MV');

  /// 歌曲菜单里的数量级: 评论数 / 分享数(与原版对齐).
  ///
  /// 数据来源: 评论线程统计 `R_SO_4_<id>`(`comment_info_list`)的
  /// `commentCountDesc` 与 `shareCount`。
  ///
  /// **不显示喜欢数**(2026-12-12 实测): 以前这里读 `rust.songLikeState().likedCount`,
  /// 但 `/api/song/like/get` 根本不回这个字段 —— 它应传 `id=歌曲id` 但服务端
  /// **忽略 id**, 固定返回「当前账号红心歌曲 id 列表」`{ids, checkPoint}`
  /// (GET/eapi/POST 三种通道实测一致), 于是 `likedCount` 恒 0。单曲红心总数
  /// 在公开接口里没有(api-enhanced / netstart 全量接口表都无), 所以那一项干脆不显示,
  /// 不再拿一个恒 0 的假数字占位。
  ///
  /// 任何一项失败都只是"这一项不显示", 绝不让菜单报错。
  Future<SongActionCounts> loadCounts(rust.SongDto song) async {
    final id = song.id;

    Future<rust.CommentStats?> stats() async {
      try {
        return await rust.commentStats(threadId: 'R_SO_4_$id');
      } catch (_) {
        return null;
      }
    }

    final s = await stats();
    String? comments;
    if (s != null) {
      // 上游自带官方文案("100w+"/"999+")优先, 没有才用我们的量级口径
      final desc = s.commentCountDesc.trim();
      comments = desc.isNotEmpty
          ? desc
          : formatCountMagnitude(s.commentCount.toInt());
    }
    final shares = s == null
        ? null
        : formatCountMagnitude(s.shareCount.toInt());
    return SongActionCounts(comments: comments, shares: shares);
  }

  bool Function() _sessionGuard() {
    final gen = sessionGeneration?.call();
    return () =>
        isMounted() &&
        gen == sessionGeneration?.call() &&
        (accountReady?.call() ?? true);
  }

  /// 任意曲目的红心切换(列表/播放条共用; 先乐观更新, 失败回滚)
  Future<void> toggleLikeFor(rust.SongDto song) async {
    if (isLocalAudioTrackId(song.id)) return;
    if (!loggedIn()) {
      toast(tr('收藏需要先登录'));
      return;
    }
    await _writeLike(song, addToFavorites: false);
  }

  Future<void> _writeLike(
    rust.SongDto song, {
    required bool addToFavorites,
  }) async {
    final id = song.id;
    final sameSession = _sessionGuard();
    if (!sameSession() || canToggleLike?.call() == false) return;
    final wasLiked = isLiked(id);
    final target = addToFavorites || !wasLiked;
    final writes = _likes._begin(id, wasLiked);
    final seq = ++writes.latest;
    if (!addToFavorites) _markAndSync(id, target);
    try {
      final ok = await rust.setLiked(trackId: id, liked: target);
      if (!ok) throw StateError(tr('收藏未生效, 请稍后重试'));
      if (!sameSession()) return;
      // 较早的成功仍是后续失败时的回滚基准，但绝不能盖过更新的成功。
      if (seq > writes.confirmedSeq) {
        writes.confirmedSeq = seq;
        writes.confirmed = target;
        _likes._confirmedDuringRead?.add(id);
      }
      if (seq != writes.latest) return;
      if (addToFavorites) {
        toast(tr('已加入我喜欢的音乐'));
      } else if (wasLiked) {
        toast(trArgs('已取消喜欢《{0}》', <Object?>[song.name]));
      }
    } catch (_) {
      if (!sameSession() || seq != writes.latest) return;
      rethrow;
    } finally {
      if (identical(_likes._pending[id], writes)) {
        if (--writes.inFlight == 0) _likes._pending.remove(id);
        if (seq == writes.latest) writes.latestPending = false;
        if (sameSession() &&
            !writes.latestPending &&
            isLiked(id) != writes.confirmed) {
          _markAndSync(id, writes.confirmed);
        }
      }
    }
  }

  void _markAndSync(BigInt id, bool liked) {
    markLiked(id, liked);
    if (id == currentSong()?.id) unawaited(syncActionState());
  }

  /// 红心/取消红心(当前曲目). 先乐观更新, 失败回滚。
  Future<void> toggleCurrentLike() async {
    final song = currentSong();
    if (song == null) return;
    // 本地音频(哨兵 id)在云端没有对应曲目: 红心对它没有意义, 别拿 -1 去调接口
    if (isLocalAudioTrackId(song.id)) return;
    final sameSession = _sessionGuard();
    try {
      await toggleLikeFor(song);
    } catch (e) {
      if (!sameSession()) return;
      toast(trArgs('收藏失败: {0}', <Object?>[friendlyError(e)]));
    }
  }

  /// 歌单内搜索后"只添加当前歌": 保留现有队列, 追加到队尾(已在队列则不重复)
  Future<void> appendSongToQueue(rust.SongDto song) async {
    if (queue.isEmpty) {
      await playSongsList([song], 0);
      return;
    }
    if (queue.items.any((s) => s.id == song.id)) {
      if (isMounted()) toast(tr('这首歌已在播放队列中'));
      return;
    }
    markManualEntry(song);
    queue.append(song);
    if (!isMounted()) return;
    queueChanged();
    toast(tr('已添加到播放队列'));
  }

  Future<void> playNextSong(rust.SongDto song) async {
    // SongDto 的相等性包含全部元数据。按 ID 找回在队项, 保留其来源和完整信息。
    if (queue.current?.id == song.id) {
      if (isMounted()) toast(tr('这首歌已在播放队列中'));
      return;
    }
    final existing = queue.items.where((s) => s.id == song.id).firstOrNull;
    if (existing == null) markManualEntry(song);
    queue.insertNext(existing ?? song);
    if (isMounted()) {
      queueChanged();
      toast(tr('已添加到下一首播放'));
    }
  }

  /// 收藏到歌单: 先选歌单, 再调接口. "我喜欢的音乐"走红心接口.
  Future<void> _showAddToPlaylist(rust.SongDto song) async {
    if (!loggedIn()) {
      toast(tr('收藏到歌单需要先登录'));
      return;
    }
    final isCurrent = _sessionGuard();
    final List<rust.Playlist> lists;
    try {
      lists = await retryNetwork(rust.myPlaylists);
    } catch (_) {
      if (!isCurrent()) return;
      rethrow;
    }
    if (!isCurrent()) return;
    final context = contextOf();
    if (!context.mounted) return;
    // 返回 PlaylistDto(选已有歌单) 或 'create'(新建歌单)
    final picked = await showAppSheet<Object>(
      context,
      // 迁移前没写 isScrollControlled(= showModalBottomSheet 的 false):
      // 面板高度 0.6 屏会被 9/16 屏上限夹住, 这里保持旧的夹取行为
      isScrollControlled: false,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          // 0.6 屏高的**上限**保留(调用点开了 `isScrollControlled: false`, route 本来就
          // 把面板夹在 9/16 屏内), 但不再自己乘屏高: 交给 AppMetrics 再与“可用高”
          // 取小 —— 3 键导航 / 键盘弹起时不会顶出屏幕。歌单行高由 ListTile 的
          // dense/visualDensity 隐式规则决定(算不出可靠内容高), 所以传
          // double.infinity = "比例上限与可用高取小"。
          height: AppMetrics.of(sheetContext)
              .sheetHeightFor(contentHeight: double.infinity, ratio: 0.6),
          child: Column(
            children: [
              SheetHeader(title: tr('收藏到歌单'), subtitle: song.name),
              const Divider(height: 1),
              ListTile(
                dense: true,
                leading: CircleAvatar(
                  radius: 20,
                  backgroundColor: Theme.of(sheetContext)
                      .colorScheme
                      .surfaceContainerHighest,
                  child: const Icon(Icons.add, size: 20),
                ),
                title: Text(tr('新建歌单')),
                subtitle: Text(tr('创建后把这首加进去')),
                onTap: () => Navigator.pop(sheetContext, 'create'),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: lists.length,
                  itemBuilder: (context, i) {
                    final pl = lists[i];
                    return ListTile(
                      dense: true,
                      leading: CoverArt(url: pl.coverUrl, size: 40, radius: 4),
                      title: Text(
                        pl.special ? tr('我喜欢的音乐') : pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(trArgs('{0} 首', <Object?>[pl.trackCount])),
                      onTap: () => Navigator.pop(sheetContext, pl),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !isCurrent()) return;
    if (picked is String) {
      await _createPlaylistAndAdd(song, isCurrent);
      return;
    }
    final pl = picked as rust.Playlist;
    if (pl.special) {
      await _writeLike(song, addToFavorites: true);
      return;
    }
    final ok = await rust.addToPlaylist(playlistId: pl.id, trackId: song.id);
    if (!isCurrent()) return;
    toast(ok ? trArgs('已收藏到《{0}》', <Object?>[pl.name]) : tr('收藏未生效, 请稍后重试'));
  }

  /// 新建歌单并把当前歌曲放进去
  Future<void> _createPlaylistAndAdd(
    rust.SongDto song,
    bool Function() isCurrent,
  ) async {
    final name = await showAppDialog<String>(
      contextOf(),
      builder: (_) => const _CreatePlaylistDialog(),
    );
    if (name == null || name.isEmpty || !isCurrent()) return;
    try {
      final id = await rust.createPlaylist(name: name, privacy: 0);
      if (!isCurrent()) return;
      final ok = await rust.addToPlaylist(playlistId: id, trackId: song.id);
      if (!isCurrent()) return;
      toast(ok ? trArgs('已新建《{0}》并收藏', <Object?>[name]) : tr('歌单已建, 收藏未生效'));
    } catch (e) {
      if (!isCurrent()) return;
      toast(trArgs('新建歌单失败: {0}', <Object?>[friendlyError(e)]));
    }
  }

  Future<void> _showShareSong(rust.SongDto song) async {
    final context = contextOf();
    final link = 'https://music.163.com/#/song?id=${song.id}';
    await showAppSheet<void>(
      context,
      // 迁移前没写 isScrollControlled(= false); 三行小列表, 保持旧口径
      isScrollControlled: false,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(title: tr('分享')),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: Text(tr('分享到动态')),
              onTap: () async {
                Navigator.pop(sheetContext);
                try {
                  final ok = await rust.shareResource(
                    kind: 'song',
                    resourceId: song.id,
                    msg: song.name,
                  );
                  toast(ok ? tr('已分享到动态') : tr('分享未生效'));
                } catch (e) {
                  toast(friendlyError(e));
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.link),
              title: Text(tr('复制链接')),
              onTap: () async {
                Navigator.pop(sheetContext);
                await Clipboard.setData(ClipboardData(text: link));
                toast(tr('链接已复制'));
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 「查看评论」的公共入口(歌曲"..."菜单 + 详情页封面面的评论按钮共用)。
  ///
  /// 详情面板只拿到"当前曲目", 不该自己拼 kind/resourceId/分享语境 —— 这条链路
  /// 已经在歌曲菜单里存在一份, 复制第二份必然会漂。
  Future<void> openComments(rust.SongDto song) => _showSongComments(song);

  Future<void> _showSongComments(rust.SongDto song) async {
    await showCommentsSheet(
      contextOf(),
      kind: 'song',
      resourceId: song.id,
      title: trArgs('《{0}》的评论', <Object?>[song.name]),
      // 评论分享卡片的语境(需求 10): 来自哪首歌
      shareSourceTitle: song.name,
      shareSourceKind: commentSourceKindLabel('song'),
    );
  }

  /// 曲目「艺人信息」入口: 与专辑详情同构的多艺人语义。
  ///
  /// 上游 `ar[]` 只保证给名字, 多艺人时 id 常常直接是 0(实测
  /// `Someday (feat. Kiri)` 的 Lvndr / Kiri), 所以"有名字就允许点": 拆名字 →
  /// 多艺人先让用户选一位 → 再按名字解析 id。曲目自带的 artistId 只对**第一个**
  /// 名字有效(其余艺人的 id 我们没保存), 选到别人必须重新解析。
  ///
  /// 名字拆不出来(空串/只有分隔符)但曲目带着 artistId 时仍按 id 打开 —— 与只看
  /// artistId 的旧口径一致, 展示名回落已有的通用文案「艺人」。
  Future<void> _openSongArtist(rust.SongDto song) async {
    final context = contextOf();
    final names = splitArtistLine(song.artist);
    final String name;
    final BigInt id;
    if (names.isEmpty) {
      if (song.artistId <= BigInt.zero) {
        toast(tr('这首歌没有关联艺人信息'));
        return;
      }
      name = tr('艺人');
      id = song.artistId;
    } else {
      final first = names.first;
      var pickedName = first;
      if (names.length > 1) {
        final picked = await pickArtistName(context, names);
        if (picked == null || !context.mounted) return;
        pickedName = picked;
      }
      name = pickedName;
      if (name == first && song.artistId > BigInt.zero) {
        id = song.artistId;
      } else {
        final resolve = resolveArtistId;
        var resolvedId = BigInt.zero;
        try {
          resolvedId = resolve != null
              ? await resolve(name)
              : await resolveArtistIdByName(name);
        } catch (_) {
          resolvedId = BigInt.zero;
        }
        if (!context.mounted) return;
        if (resolvedId == BigInt.zero) {
          toast(trArgs('没有找到艺人「{0}」', <Object?>[name]));
          return;
        }
        id = resolvedId;
      }
    }
    final open = onOpenArtist;
    if (open != null) {
      open(id, name);
      return;
    }
    await showArtistDetail(
      context,
      artistId: id,
      name: name,
      onOpenAlbum: (albumId, albumName, cover) => showAlbumPreview(
        context,
        albumId: albumId,
        albumName: albumName,
        coverUrl: cover,
      ),
    );
  }

  Future<void> _openSongAlbum(rust.SongDto song) async {
    await showAlbumPreview(
      contextOf(),
      albumId: song.albumId,
      albumName: song.album,
      coverUrl: song.coverUrl,
    );
  }

  Future<void> _downloadSong(rust.SongDto song) async {
    toast(tr('正在获取下载地址…'));
    try {
      final stream = await retryNetwork(
        () => rust.songUrl(
          trackId: song.id,
          level: AppSettings.instance.audioLevel,
          name: song.name,
          singer: song.artist,
          albumName: song.album,
          interval: song.durationMs ~/ BigInt.from(1000),
        ),
      );
      final raw = stream.url;
      if (raw == null || raw.isEmpty) {
        toast(tr('这首歌暂时没有可用直链(会员/版权限制)'));
        return;
      }
      final url = preferHttpsStreamUrl(raw);
      final ext = url.contains('.flac') ? 'flac' : 'mp3';
      final name = '${song.artist} - ${song.name}.$ext';
      // UA 必须透传(D12): 网易 CDN 对 `Dart/3.x` 默认 UA 回 403 —— 图片侧已在
      // cover_art 实测过同一件事, 下载走同一条 CDN。Android 的 DownloadManager
      // 与桌面 curl 都按这个值发 `User-Agent`, 与 Referer 一起才拿得到字节。
      final saved = await PlatformBridge.download(
        url: url,
        filename: name,
        userAgent: kImageUserAgent,
      );
      if (!isMounted()) return;
      toast(PlatformBridge.downloadMessage(saved));
    } on FileActionException catch (e) {
      if (isMounted()) toast(e.toString());
    } catch (e) {
      if (!isMounted()) return;
      toast(trArgs('下载失败: {0}', <Object?>[friendlyError(e)]));
    }
  }

  /// 不感兴趣: 按用户打开的菜单分流, 与后台正在播放什么无关。
  Future<void> _dislikeSong(rust.SongDto song, SongActionSource source) async {
    if (!source.allowsDislike || isLocalAudioTrackId(song.id)) return;
    if (!loggedIn()) {
      toast(tr('不感兴趣需要先登录'));
      return;
    }
    final sameSession = _sessionGuard();
    if (source == SongActionSource.personalFm) {
      try {
        await rust.trashFmSong(songId: song.id);
        if (!sameSession()) return;
        toast(trArgs('已从私人FM里去掉《{0}》', <Object?>[song.name]));
      } catch (e) {
        if (!sameSession()) return;
        toast(trArgs('操作失败: {0}', <Object?>[friendlyError(e)]));
      }
      return;
    }

    final id = song.id;
    final day = now();
    final dailyVersion = DailyRefresh.tick.value;
    final request = _dailyWrites[id] = Object();
    bool isCurrent() =>
        sameSession() &&
        identical(_dailyWrites[id], request) &&
        DailyRefresh.todayKey(now()) == DailyRefresh.todayKey(day);
    try {
      final key = await DailySongsCache.resolveAccountKey();
      if (!isCurrent() || dailyVersion != DailyRefresh.tick.value) return;
      await rust.dislikeRecommendSong(songId: id);
      // profile 也可能在同一会话里从未落定变为实际 uid; 只核对, 不改目标分区。
      if (!isCurrent() || await DailySongsCache.resolveAccountKey() != key) {
        return;
      }
      await DailySongsCache.removeSongFromToday(
        id,
        accountKey: key,
        day: day,
        isCurrent: isCurrent,
      );
      // 即使缓存缺失也要刷新, 但等文件 IO 期间换人/跨天就不再通知。
      if (!isCurrent()) return;
      (onDailyRemoved ?? DailyRefresh.bump)();
      toast(trArgs('已减少《{0}》这类推荐', <Object?>[song.name]));
    } catch (e) {
      if (!isCurrent()) return;
      toast(trArgs('操作失败: {0}', <Object?>[friendlyError(e)]));
    } finally {
      if (identical(_dailyWrites[id], request)) _dailyWrites.remove(id);
    }
  }
}

/// 只保存当前会话的在飞写入，以及最新一次整表读取需要保护的歌曲。
/// 普通红心与「加入我喜欢」共用；无关歌曲仍可从这次读取补齐。
class LikeUpdates {
  final _pending = <BigInt, _LikeWrites>{};
  Set<BigInt>? _confirmedDuringRead;

  _LikeWrites _begin(BigInt id, bool liked) {
    return (_pending[id] ??= _LikeWrites(liked))
      ..inFlight += 1
      ..latestPending = true;
  }

  void beginRead() => _confirmedDuringRead = {};

  void merge(Set<BigInt> ids, Set<BigInt> current) {
    final keep = _confirmedDuringRead!;
    _pending.forEach((id, writes) {
      // 在飞期间保留乐观显示。若还没有写成功，读回的快照才是失败回滚基准。
      if (writes.confirmedSeq == 0 && !keep.contains(id)) {
        writes.confirmed = ids.contains(id);
      }
      if (writes.latestPending || writes.confirmedSeq > 0) keep.add(id);
    });
    for (final id in keep) {
      current.contains(id) ? ids.add(id) : ids.remove(id);
    }
  }

  void endRead() => _confirmedDuringRead = null;

  void invalidate(void Function(BigInt, bool) markLiked) {
    endRead();
    // 切号被拒绝或同账号重登失败时也不能留下尚未确认的乐观值。
    _pending.forEach((id, writes) => markLiked(id, writes.confirmed));
    _pending.clear();
  }
}

class _LikeWrites {
  _LikeWrites(this.confirmed);
  bool confirmed;
  int confirmedSeq = 0;
  int latest = 0;
  int inFlight = 0;
  bool latestPending = false;
}

// pop 的 Future 先于退场动画完成，输入框卸载后才能销毁 controller。
class _CreatePlaylistDialog extends StatefulWidget {
  const _CreatePlaylistDialog();

  @override
  State<_CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<_CreatePlaylistDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('新建歌单')),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 40,
      decoration: InputDecoration(hintText: tr('歌单名称')),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: Text(tr('创建')),
      ),
    ],
  );
}

/// 曲目 id → 官方 MV id 的进程内缓存(含"没有 MV"的否定结果)。
///
/// 两个语义必须一起成立, 所以缓存的是 `Future` 本身:
/// - **同曲不重查**: 菜单每次打开都会预取, 连点/并发打开也只发一个请求
///   (`LruMap` 读即触碰, 上限 200 条);
/// - **失败不进缓存**: 缓存的是失败的那次 Future 会让入口"永久消失",
///   网络抖一下之后再打开菜单必须能重查。
class MvIdCache {
  MvIdCache({required this.request, int maxEntries = 200})
    : _pending = LruMap<BigInt, Future<BigInt?>>(maxEntries: maxEntries);

  /// 真正打接口取 mv id(生产: `rust.songMvId`)。
  final Future<BigInt?> Function(BigInt trackId) request;

  final LruMap<BigInt, Future<BigInt?>> _pending;

  /// 当前缓存条目数(测试用来断言上限淘汰)。
  int get length => _pending.length;

  Future<BigInt?> of(BigInt trackId) {
    final cached = _pending[trackId];
    if (cached != null) return cached;
    final pending = request(trackId);
    _pending.put(trackId, pending);
    unawaited(
      pending.then<void>(
        (_) {},
        onError: (Object _) {
          // 只删"还是这一次请求"的条目: 并发下可能已被后一次请求覆盖
          if (identical(_pending.peek(trackId), pending)) {
            _pending.remove(trackId);
          }
        },
      ),
    );
    return pending;
  }
}
