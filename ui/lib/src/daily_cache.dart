import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'playback_state.dart' show songFromJson, songToJson;
import 'rust/api_all.dart' as rust;

/// 磁盘上某一天的每日推荐**曲目**缓存(「历史日推」里按天展示用)。
///
/// 2026-12-03 起**只存曲目**(用户口径): 每日推荐歌单由上游高度稳定、逐天整份
/// 重复, 落盘既占地方又让「历史日推」的条目里塞满和曲目无关的歌单列表。歌单改为
/// 每次现取(`AccountActions.dailyPlaylists` 直连接口, 不再读缓存)。
///
/// [songs] 为空的天不出现在历史里([DailySongsCache.days] 会跳过)。
class DailyCacheDay {
  const DailyCacheDay({
    required this.date,
    this.songs = const <rust.SongDto>[],
  });

  /// `YYYY-MM-DD`(本地时区), 与历史日推接口返回的日期串同一格式。
  final String date;

  /// 当天缓存的推荐曲目(按写入顺序; 已按 id 去重)。
  final List<rust.SongDto> songs;

  bool get isEmpty => songs.isEmpty;
}

/// 每日推荐曲目的本地缓存(按天落盘, 保留 N 天)。
///
/// 为什么放在 Dart 侧而不是 Rust: 每日推荐本身要带账号身份, 但"今天这份已经
/// 拿到了"这件事是纯 UI 层的显示状态, 落一份清单就够; 放 Dart 可以完全不碰
/// 网络层, 也让离线冷启动能先出内容。
///
/// 目录布局(都在 Rust 用的同一个 dataDir 下, 双端不依赖平台插件):
/// - `<dataDir>/cache/daily-playlists/<账号键>/YYYY-MM-DD.json`: 当天的曲目
/// - `<dataDir>/cache/daily-playlists/<账号键>/last-cleanup`: 上次清理时间(epoch ms)
///
/// **目录名沿用 `daily-playlists`**(2026-12-03 起里面只有曲目): 改名会把升级前
/// 的历史整批丢掉, 而目录名只是实现细节; 文件里不再有 `playlists` 这一节。
///
/// **文件格式**: v3 = `{"version":3,"fetchedAt":<epoch ms>,"songs":[...]}`;
/// v2 = 歌单 + 曲目(旧版), v1 = 顶层裸数组(只有歌单, 2026-11 之前)。
/// 读取时 v2 只取 `songs`(歌单不再需要, 也不重写文件); v1 **没有任何曲目**,
/// 内容对我们已无用, 直接删掉(否则它会永远占着历史列表的一天)。
/// 单曲里只留渲染 + 点播必需字段(见 `playback_state.dart` 的 `songToJson`):
/// id/名字/艺人/专辑/时长/封面/版权标记, 直链与时链一律不落盘,
/// 也不含 device_id / cookie / token 之类凭据。
///
/// **账号隔离(2026-11 隐私修复)**: 每日推荐是**按账号算**的(日推接口带 uid 上下文),
/// 所以目录必须带账号维度 —— 否则切号后 B 会直接读到 A 的日推清单。账号键由
/// [resolveAccountKey] 给出: `uid-<数字 uid>`, 未登录用 [anonymousKey]。
/// 登出/切号时由调用方删掉上一个账号的目录(见 [purgeAccount])。
///
/// **旧布局(无账号维度)一律丢弃**: 早期写在 `daily-playlists/` 顶层的
/// `YYYY-MM-DD.json` 属于哪个账号已无从判断, 既不能归给某个 uid 也不能算匿名,
/// 因此 [_purgeLegacyOnce] 首次运行时就地删掉(留 `legacy-purged` 标记, 只扫一遍)。
///
/// **「索引只增不减」**: 上游偶发只回 1~2 首(风控截断/半截响应), 若直接覆盖,
/// 已缓存的 30 首索引就被截成 2 首 —— 现场就是「历史日推某天只有两三首歌」。
/// 所以写入是**按 id 单调合并**([_growById]): 新响应只做增量补充, 已落盘的索引
/// 永远不被更短的响应截断。用户主动「不感兴趣」是**唯一例外**, 走 [removeSong]。
///
/// **短响应/零点边界不再被"锁死"(2026-12-03)**:
/// 1. 单调合并只保证"不更短", 但如果**当天第一次**取到的就是 2 首, 旧实现会命中
///    缓存直到零点 ⇒ 一整天都只有 2 首(用户反馈的「留档只有两三首」)。现在
///    [_isTrustworthy] 把「曲目数 < [kMinPlausibleSongs]」的缓存当作**可疑**,
///    下次加载会再取一次并合并 —— 上游恢复后索引自己长回来。
/// 2. 本地零点刚过就取数时, 服务端可能还没翻篇(返回的还是昨天那份), 旧实现把
///    它当成"今天的日推"缓存一整天 ⇒ 用户说的「刷新有概率不是最新」。现在
///    两条判据都算可疑: `fetchedAt` 落在当天前 [kBoundaryGuard] 内, 或**内容跟
///    昨天那份逐 id 相同**([_repeatsPreviousDay]); 拿到**可信**的新清单时是
///    **替换**这份可疑清单(不是并进去 —— 否则历史里会出现"一天 60 首、隔天整份重复")。
/// 3. 用户主动下拉刷新([requestFreshFetch])必须真的联网: 旧实现下拉只是重建
///    组件, 曲目仍然命中缓存 ⇒ 「刷新了还是旧清单」。
/// 4. **刷新/翻篇都必须以新清单为准(2026-12-07 现场「每日不刷新 + 存储错位」)**:
///    历史日推里 2026-12-07 显示「68 首」= 昨天 34 + 今天 34, 点进去前 34 首
///    全是 12-06 的歌。根因两件:
///    (a) 翻篇延迟超过 [kBoundaryGuard] 就锁一整天(时间窗口猜不准服务端行为);
///    (b) 下拉刷新只把新清单**并**进旧索引 —— 旧索引若其实是昨天那份, 于是一天
///        里出现两份日推。现在: 可疑类型决定方向([loadSongs] 的 `staleDay`),
///        "太短"才合并(不截断已落盘索引), "不是今天这份/明显超量"一律替换;
///        用户主动刷新只要响应不像截断, 同样以新清单为准。
class DailySongsCache {
  DailySongsCache({required this.dataDir, required String accountKey})
    : accountKey = _safeSegment(accountKey) {
    // 记下最近一次由外壳接线创建的实例(带 dataDir + 账号键), 供 discover 页的
    // 默认单曲加载器复用同一分区 —— 见 [loadSongsForActive]。
    if (dataDir.isNotEmpty) _active = this;
  }

  final String dataDir;

  /// 账号分区键: `uid-<uid>` 或 [anonymousKey]; 已消毒成单一路径片段。
  final String accountKey;

  /// 未登录时用的账号键。匿名日推是**另一份数据**, 不能和任何登录账号共用目录。
  static const String anonymousKey = 'anonymous';

  /// 当前文件格式版本(v1 是顶层裸数组, 没有这个字段; v2 带 playlists+songs)。
  static const int formatVersion = 3;

  /// 低于这个曲目数的当天缓存视为**可疑**(上游截断/半截响应), 下次加载重取。
  ///
  /// 实测正常日推是 30~33 首(本机 uid-1822714196 的 4 份缓存与匿名那份都是
  /// 30/33), 所以 5 是个很宽松的下限: 它只拦"明显不完整", 不会把正常的小列表
  /// 当成坏缓存反复重取。
  static const int kMinPlausibleSongs = 5;

  /// 高于这个曲目数的当天缓存视为**可疑**(多半是两天的清单被叠加在一起)。
  ///
  /// 实测正常日推是 30~33 首, 60 已经很宽松; 2026-12-07 现场那份 68 首正是
  /// 34 + 34 —— 它一旦落盘就既不该继续信任, 也不该被继续合并, 只能替换。
  static const int kMaxPlausibleSongs = 60;

  /// 本地零点后的「服务端还没翻篇」保护窗口。
  ///
  /// 客户端零点 = 本地时区零点; 服务端的日推在翻篇瞬间可能还返回上一份清单。
  /// 这个窗口内取到的缓存标记为可疑, 窗口过后会再取一次(单调合并不会丢东西)。
  /// 10 分钟只为覆盖"零点刚过就打开 App"这一种情况, 不影响正常使用。
  static const Duration kBoundaryGuard = Duration(minutes: 10);

  /// 最近一次创建的实例(外壳接线时带真实 dataDir/账号键)。
  ///
  /// 用途只有一个: [loadSongsForActive] 让 `discover/` 的默认单曲加载器能在
  /// **不改动外壳接线**的前提下读写同一分区。null = 还没接线 ⇒ 缓存全透传。
  static DailySongsCache? _active;

  /// 最近一次创建的实例(见 [loadSongsForActive])。
  static DailySongsCache? get active => _active;

  /// 缓存根目录(所有账号的父目录): `<dataDir>/cache/daily-playlists`
  Directory get root => Directory('$dataDir/cache/daily-playlists');

  /// 当前账号的缓存目录: `<root>/<账号键>`
  Directory get dir => Directory('${root.path}/$accountKey');

  /// 清理标记文件: 与日期文件同目录, 但文件名不匹配日期模式, 不会被 [cleanup] 删掉。
  static const String _cleanupFile = 'last-cleanup';

  /// 旧布局清理标记(放 root, 不含账号信息): 存在即表示顶层旧文件已经扫过一遍。
  static const String _legacyMarker = 'legacy-purged';

  /// 只认 `YYYY-MM-DD.json`: 目录里可能还有 .tmp、别的模块的附属文件,
  /// 通配删除会误伤。
  static final RegExp _dayFile = RegExp(r'^(\d{4})-(\d{2})-(\d{2})\.json$');

  // ---------------------------------------------------------------------------
  // 读取 / 写入
  // ---------------------------------------------------------------------------

  /// 取当日推荐**曲目**: 今天已有一份可信缓存就直接读, 否则调 [fetchSongs] 并写入。
  ///
  /// [keepDays] <= 0 表示关闭缓存(直接透传 fetch, 不读不写)。
  /// [now] 供测试注入(判断"今天"以及日期文件的命名)。
  /// [force] = true 时**跳过缓存**直接联网(用户主动刷新); 联网失败时若已有缓存,
  /// 返回缓存而不是抛错(下拉刷新失败不该把已经看得好好的列表打成错误态)。
  ///
  /// 缓存是否可信见 [_isTrustworthy]: 曲目太少(上游截断)、曲目明显超量(两天叠加)、
  /// 零点窗口内写的或与昨天逐 id 相同(服务端还没翻篇)都会重取。
  Future<List<rust.SongDto>> loadSongs({
    required Future<List<rust.SongDto>> Function() fetchSongs,
    required int keepDays,
    DateTime Function()? now,
    bool force = false,
  }) async {
    if (keepDays <= 0) return fetchSongs();

    await _purgeLegacyOnce();

    final clock = now ?? DateTime.now;
    // 同旧实现: 距上次清理超过 1 天则顺手清理(幂等、失败静默)。
    await _cleanupIfDue(keepDays, clock);

    final at = clock();
    final file = _fileFor(at);

    final cached = await _readDay(file);
    // 用户刷新信号**只消费一次**: 无论本次是否命中缓存, 请求都已经兑现。
    final wantFresh = force || _consumeFreshRequest();
    // 今天这份是不是**昨天那份的复印件**(服务端还没翻篇)。纯内容判据, 不依赖
    // 时间窗口, 见 [_repeatsPreviousDay]。
    final repeatsPrev = cached != null && await _repeatsPreviousDay(at, cached);
    if (!wantFresh &&
        cached != null &&
        _isTrustworthy(cached, repeatsPrev: repeatsPrev)) {
      return cached.songs;
    }

    // 上一份**不是今天这份**: 零点窗口内取的(可能是昨天那份)、与昨天逐 id 相同,
    // 或明显超量(两天叠加)。这一份可信时应当**替换**而不是合并 —— 合并会把
    // "昨天那份"并进今天, 历史日推里就会看到一天 60 首、隔天整份重复(用户反馈
    // 的那类观感)。
    final staleDay =
        cached != null &&
        (_isBoundaryFetched(cached) ||
            repeatsPrev ||
            cached.songs.length > kMaxPlausibleSongs);

    final List<rust.SongDto> fresh;
    try {
      fresh = dedupeSongs(await fetchSongs());
    } catch (_) {
      // 主动刷新失败但手里有缓存: 用缓存兜住, 别把页面打成错误态。
      if (cached != null && cached.songs.isNotEmpty) return cached.songs;
      rethrow;
    }
    // 响应明显比已落盘的索引短(不到 80%)⇒ 大概率是上游截断, 这种仍然合并,
    // 免得把已经存好的 34 首换成风控截断的 20 首。
    final looksTruncated =
        cached != null &&
        cached.songs.length >= kMinPlausibleSongs &&
        fresh.length < cached.songs.length * 4 ~/ 5;
    // 替换的两种来源:
    // - `staleDay`: 手里这份根本不是今天那份(时间窗口/昨天复印件/两天叠加);
    // - `wantFresh`: 用户主动刷新 = "以这次响应为准"(否则旧索引里的错日子数据
    //   永远并着不走, 就是 68 首那种错位)。
    final replace =
        (staleDay || (wantFresh && !looksTruncated)) &&
        fresh.length >= kMinPlausibleSongs;
    // 锁内重读 + 按 id 合并: 与并发的另一条加载器交错也不会互相截断。
    // - 正常路径 = 单调合并(短响应不截断已落盘索引);
    // - 不是今天那份 = 替换(可信的新清单才允许);
    //   **新清单也可疑时保留旧 fetchedAt**, 让缓存继续被视为可疑(下次再取),
    //   不能把"可能是昨天的清单"洗白成今天的。
    final merged = await _commit(
      file,
      songs: fresh,
      fetchedAt: staleDay && !replace ? cached.fetchedAt! : at,
      replace: replace,
    );
    return merged.songs;
  }

  /// 用 [active] 写/读"今天"的曲目; 没有接线或分区键已过期时**按当前账号重建**。
  ///
  /// 为什么要比对账号键: [active] 是进程级静态指针, 切号后若外壳还没来得及重建
  /// 推荐页, 它会短暂指向**上一个账号**的分区。这时不能直接放弃缓存(那样这些天
  /// 就"一首也没缓存"): 用**当前账号键**新开一个实例读写今天的位置 —— 既不会把
  /// B 的日推写进 A 的目录, 又不会漏掉当天的索引。
  static Future<List<rust.SongDto>> loadSongsForActive({
    required Future<List<rust.SongDto>> Function() fetch,
    required int keepDays,
    bool force = false,
  }) async {
    final cache = _active;
    if (cache == null || keepDays <= 0) return fetch();
    final key = await resolveAccountKey();
    final target = key == cache.accountKey
        ? cache
        : DailySongsCache(dataDir: cache.dataDir, accountKey: key);
    return target.loadSongs(
      fetchSongs: fetch,
      keepDays: keepDays,
      force: force,
    );
  }

  /// 请求下一次 [loadSongs] **必须联网**(用户下拉刷新)。
  ///
  /// 为什么需要: 下拉刷新在旧实现里只是重建组件, 曲目加载器仍然命中当天缓存,
  /// 于是"刷了还是旧清单"(用户 2026-12-03 反馈)。这是个一次性信号: 谁先读到谁
  /// 兑现, 之后的加载照常走缓存, 不会一直联网烧风控。
  static void requestFreshFetch() {
    _freshGeneration += 1;
  }

  /// 信号代数(请求方 +1, 兑现方记下已读到的代数)。
  static int _freshGeneration = 0;
  static int _servedGeneration = 0;

  /// 兑现一次刷新请求: 返回 true = 本次加载应当跳过缓存。
  static bool _consumeFreshRequest() {
    if (_freshGeneration <= _servedGeneration) return false;
    _servedGeneration = _freshGeneration;
    return true;
  }

  /// 清掉刷新信号(测试用; 生产代码不调)。
  @visibleForTesting
  static void resetFreshRequests() {
    _freshGeneration = 0;
    _servedGeneration = 0;
  }

  /// 把一首歌从 [active] 的**今天**那段索引里删掉(用户点了「不感兴趣」)。
  ///
  /// 为什么必须动磁盘: 当天的曲目索引一旦落盘, [loadSongs] 就命中缓存不再联网,
  /// 而 "不感兴趣" 只对**当天**的日推有效(服务端只排掉未来的推荐)。
  /// 只删内存/界面上的那一行不够 —— 下次进页从缓存读回来它还在, 用户会觉得
  /// "点了没反应"; 过了零点它又成了"旧歌", 再点就会拿到 `code=432` 失败
  /// (2026-12-01 用户反馈)。
  ///
  /// 固定在操作发起时的账号和日期, 不能在回包时重新选择当前分区。
  /// 未接线/没缓存/本来就没这首 ⇒ false; 同账号当天仍应刷新列表。
  static Future<bool> removeSongFromToday(
    BigInt songId, {
    required String accountKey,
    required DateTime day,
    required bool Function() isCurrent,
  }) async {
    final cache = _active;
    if (cache == null || !isCurrent()) return false;
    final target = accountKey == cache.accountKey
        ? cache
        : DailySongsCache(dataDir: cache.dataDir, accountKey: accountKey);
    return target.removeSong(songId, now: () => day, isCurrent: isCurrent);
  }

  /// 从**今天**的日期文件里删掉一条曲目。
  ///
  /// 这是「按 id 单调合并」([_growById]) 的**唯一例外**, 而且是显式的: 合并只增
  /// 不减是为了不让上游的短响应把索引截短, 而这里是用户主动删掉一首歌 ——
  /// 两件事不能混为一谈, 所以这里直接在锁内重读/过滤/写回, 不走 [_commit]。
  Future<bool> removeSong(
    BigInt songId, {
    DateTime Function()? now,
    bool Function()? isCurrent,
  }) {
    final clock = now ?? DateTime.now;
    final file = _fileFor(clock());
    return _withLock(file.path, () async {
      final current = await _readDay(file);
      if (current == null || isCurrent?.call() == false) return false;
      final left = current.songs
          .where((song) => song.id != songId)
          .toList(growable: false);
      if (left.length == current.songs.length) return false;
      return _write(
        file,
        songs: left,
        fetchedAt: current.fetchedAt,
        isCurrent: isCurrent,
      );
    });
  }

  /// 本账号缓存目录的占用: 日期文件个数 + 它们的字节数。
  ///
  /// 只数 `YYYY-MM-DD.json`(`last-cleanup`/临时文件不算), 口径与 [cleanup] 的扫描
  /// 一致 —— 设置页那一行"占用多大"必须和"清理会动哪些"是同一批文件。
  Future<({int days, int bytes})> usage() async {
    var days = 0;
    var bytes = 0;
    try {
      if (!await dir.exists()) return (days: 0, bytes: 0);
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!_dayFile.hasMatch(_name(entity.path))) continue;
        days += 1;
        try {
          bytes += await entity.length();
        } on FileSystemException {
          // 单条读不到长度(被占用/权限): 少算这一条的字节, 不中断统计。
        }
      }
    } on FileSystemException {
      // 列目录失败: 返回已数到的部分。
    }
    return (days: days, bytes: bytes);
  }

  /// 距上次 [lastCleanup] 超过 1 天则顺手 [cleanup] 一次(2026-11-28 缓存审计 C12)。
  ///
  /// 以前清理只有一个入口(设置页手动), 从不打开设置的用户永远不删: 一天 1 个文件,
  /// 三年 ≈ 1000 个文件, [days] 每次全量解析。现在 loadSongs 也带一次:
  /// cleanup 内部会重写 `last-cleanup` 标记, 所以同一批并发/连续 load 只会真扫一遍
  /// (幂等); 任何失败都吞掉 —— 磁盘只读/占用不影响当天缓存的读写。
  Future<void> _cleanupIfDue(int keepDays, DateTime Function() clock) async {
    try {
      final last = await lastCleanup();
      if (last != null && clock().difference(last) <= const Duration(days: 1)) {
        return;
      }
      await cleanup(keepDays: keepDays, now: clock);
    } catch (_) {
      // 顺手清理失败静默: 它是搭车做的, 不该影响 loadSongs 的主流程。
    }
  }

  /// 删除早于 keepDays 天的缓存文件, 返回删除个数。keepDays<=0 时清理**全部**缓存。
  ///
  /// 边界按"天"算: keepDays=3 时保留今天及前 3 天, 4 天前(及更早)删除。
  /// 这里不抛异常: 清理是后台顺带做的事, 磁盘只读/文件被占用都不该影响推荐页。
  Future<int> cleanup({required int keepDays, DateTime Function()? now}) async {
    // 只走设置页清理的用户也要能把旧布局的残留扫掉。
    await _purgeLegacyOnce();

    final clock = now ?? DateTime.now;
    final today = _dayStart(clock());
    final cutoff = today.subtract(Duration(days: keepDays));

    var removed = 0;
    try {
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final day = _parseDayFile(entity.path);
          if (day == null) continue;
          final stale = keepDays <= 0 || day.isBefore(cutoff);
          if (!stale) continue;
          if (await _deleteQuietly(entity)) removed += 1;
        }
      }
    } on FileSystemException {
      // 列目录失败(权限/磁盘)时保留已删计数, 不影响调用方。
    }

    await _markCleaned(clock());
    return removed;
  }

  /// 磁盘上已有缓存的天(按日期倒序), 供「历史日推」合并展示。
  ///
  /// 损坏/旧格式/半截写入的文件由 [_readDay] 顺手删掉并跳过, 不会让整份清单报错:
  /// 这里的结果只用来在 UI 里多列几行, 任何一天读不出来都只是少一行。
  /// **没有曲目的天不返回**: 文件存在不等于"这天有内容", 无条件占位会让历史里
  /// 凭空多出一天空白行。
  Future<List<DailyCacheDay>> days() async {
    final out = <DailyCacheDay>[];
    try {
      if (!await dir.exists()) return const [];
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && _dayFile.hasMatch(_name(entity.path))) {
          files.add(entity);
        }
      }
      for (final file in files) {
        final day = _parseDayFile(file.path);
        if (day == null) continue;
        final content = await _readDay(file);
        if (content == null || content.songs.isEmpty) continue;
        out.add(DailyCacheDay(date: _dayName(day), songs: content.songs));
      }
    } on FileSystemException {
      // 列目录/读文件失败(权限/磁盘): 返回已读到的部分。
    }
    out.sort((a, b) => b.date.compareTo(a.date));
    return out;
  }

  /// 上次清理时间(没有则 null), 存在 `<dir>/last-cleanup`(epoch ms)。
  Future<DateTime?> lastCleanup() async {
    try {
      final file = File('${dir.path}/$_cleanupFile');
      if (!await file.exists()) return null;
      final ms = int.tryParse((await file.readAsString()).trim());
      if (ms == null) return null;
      return DateTime.fromMillisecondsSinceEpoch(ms);
    } on FileSystemException {
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // 账号维度(身份解析 / 清理)
  // ---------------------------------------------------------------------------

  /// 已登录但 profile 尚未落定时的隔离分区键。
  /// 此时不能回落旧 active(会串到上一个账号), 也不能当匿名(会命中匿名缓存)。
  static const String loggedInUnsettledKey = 'logged-in-unsettled';

  /// 当前账号的缓存分区键: `uid-<uid>`, 未登录或查不到时 [anonymousKey]。
  ///
  /// 身份来源都不触网(纯本地状态), 按可信度排:
  /// 1. `rust.myUid()`: 会话里的 profile, 登录/切号时立刻刷新, 最准;
  /// 2. 已登录但 profile 未落定: 用 [loggedInUnsettledKey] 隔离, 不误读旧
  ///    active 账号也不误判匿名 (2026-12-21 reviewer P2);
  /// 3. 账号簿里的 `active` 标记: 离线冷启动、profile 还没同步时兜底
  ///    (账号簿是持久化的, 重启后仍然知道当前是哪个账号);
  /// 4. 都没有 ⇒ 匿名(匿名日推与任何登录账号的数据分开)。
  static Future<String> resolveAccountKey() async {
    try {
      final uid = await rust.myUid();
      if (uid > BigInt.zero) return accountKeyFor(uid);
    } catch (_) {
      // FFI 还没初始化/引擎异常: 继续回落, 不把异常抛给推荐页。
    }
    try {
      if (rust.loggedIn()) return loggedInUnsettledKey;
    } catch (_) {
      // 同上: 拿不到登录态判据就继续用账号簿兜底。
    }
    try {
      for (final account in await rust.accounts()) {
        if (account.active) return accountKeyFor(account.userId);
      }
    } catch (_) {
      // 同上: 查不到就当未登录。
    }
    return anonymousKey;
  }

  /// 账号键的格式定义(`uid-<uid>` / [anonymousKey])。
  /// 需要判断"是不是同一个账号"时用它, 不要在调用方自己拼字符串。
  static String accountKeyFor(BigInt uid) =>
      uid > BigInt.zero ? 'uid-$uid' : anonymousKey;

  /// 删除指定账号的日推缓存目录(连同里面的 `last-cleanup` 标记)。
  ///
  /// 只删 `<root>/<账号键>` 这一层: 别的账号的目录、root 本身都不动, 所以
  /// 切回老账号只是"要重新拉一次", 不会把别人的数据一起端掉。
  /// 目录本来不存在也算成功; 失败(权限/占用)返回 false 而不抛 —— 登出流程
  /// 不该因为清缓存失败而报错。
  static Future<bool> purgeAccount({
    required String dataDir,
    required String accountKey,
  }) async {
    final target = Directory(
      '$dataDir/cache/daily-playlists/${_safeSegment(accountKey)}',
    );
    try {
      if (!await target.exists()) return true;
      await target.delete(recursive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// 删掉**所有**账号(含匿名)的日推缓存: 设置里"清除本机登录凭据"这类隐私操作。
  static Future<bool> purgeAll({required String dataDir}) async {
    final root = Directory('$dataDir/cache/daily-playlists');
    try {
      if (!await root.exists()) return true;
      await root.delete(recursive: true);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // 去重
  // ---------------------------------------------------------------------------

  /// 按 id 去重, 保留首次出现的顺序。
  ///
  /// 用在写入前(上游可能重复返回同一首)、读取时(手改文件/旧文件)、历史页合并时
  /// (在线 + 本地两份来源)。都用同一个函数, 口径不会各写一份。
  static List<rust.SongDto> dedupeSongs(Iterable<rust.SongDto> src) {
    final seen = <BigInt>{};
    final out = <rust.SongDto>[];
    for (final song in src) {
      if (seen.add(song.id)) out.add(song);
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  /// 账号键只允许当单一路径片段: 去掉分隔符/空白, `.`/`..` 也不能当键。
  static String _safeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return anonymousKey;
    }
    return cleaned;
  }

  /// 清理**旧布局**(顶层、无账号维度的)日期文件与旧 `last-cleanup`, 只做一次。
  ///
  /// 为什么删而不是留着: 这些文件属于哪个账号无从判断, 读进来就是串号; 留着又
  /// 永久占盘, 因为新布局的 [cleanup] 只扫账号目录, 永远扫不到它们。
  /// `legacy-purged` 标记保证只列一次目录, 之后每次 load 只多一次 `exists()`。
  Future<void> _purgeLegacyOnce() async {
    try {
      if (!await root.exists()) return;
      final marker = File('${root.path}/$_legacyMarker');
      if (await marker.exists()) return;
      await for (final entity in root.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _name(entity.path);
        final legacy =
            _dayFile.hasMatch(name) ||
            name == _cleanupFile ||
            name == '$_cleanupFile.tmp' ||
            name.endsWith('.json.tmp');
        if (legacy) await _deleteQuietly(entity);
      }
      await marker.writeAsString(
        '${DateTime.now().millisecondsSinceEpoch}',
        flush: true,
      );
    } on FileSystemException {
      // 列目录/写标记失败: 下次 load/cleanup 再试, 不影响本次缓存读写。
    }
  }

  File _fileFor(DateTime at) => File('${dir.path}/${_dayName(at)}.json');

  static String _dayName(DateTime at) {
    final y = at.year.toString().padLeft(4, '0');
    final m = at.month.toString().padLeft(2, '0');
    final d = at.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  static DateTime _dayStart(DateTime at) => DateTime(at.year, at.month, at.day);

  static String _name(String path) => path.split(Platform.pathSeparator).last;

  /// 从文件名解析日期(本地时区零点); 不匹配返回 null。
  static DateTime? _parseDayFile(String path) {
    final match = _dayFile.firstMatch(_name(path));
    if (match == null) return null;
    return DateTime(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  /// 当天的缓存是否可信(可信 ⇒ 命中即返回, 不联网)。
  ///
  /// 两种"可疑"情形(见类头第 2/3 条):
  /// - **曲目太少**: 上游截断/半截响应, 下次加载再取一次(单调合并只增不减,
  ///   所以重取不会丢已有条目, 上游恢复后索引会自己长回来);
  /// - **零点窗口内取的**: 服务端可能还没翻篇, 返回的其实是昨天那份。
  ///
  /// [fetchedAt] 缺失(旧版 v2 文件)时只看曲目数: 旧文件的写入时机已无从判断,
  /// 但"数量正常"就够当一份可用缓存。
  bool _isTrustworthy(_DayContent day, {required bool repeatsPrev}) {
    if (day.songs.length < kMinPlausibleSongs) return false;
    // 明显多过一份日推 ⇒ 多半是两天的清单叠加(见 [kMaxPlausibleSongs])。
    if (day.songs.length > kMaxPlausibleSongs) return false;
    // 与昨天那份逐 id 相同 ⇒ 服务端还没翻篇, 不能当今天的缓存锁一整天。
    if (repeatsPrev) return false;
    return !_isBoundaryFetched(day);
  }

  /// 今天这份缓存是否**逐 id 等于昨天那份**(= 服务端日推还没翻篇)。
  ///
  /// 为什么不能只靠 [kBoundaryGuard] 那 10 分钟: 上游翻篇延迟常常超过 10 分钟
  /// (2026-12-07 现场: 零点刚过取到昨天的清单, 20 分钟后重取仍是它 ⇒ 被当成
  /// 可信缓存锁一整天, 用户看到的就是「每日推荐不刷新」)。内容比对不依赖时间
  /// 也不依赖客户端时钟, 只要今天这份和昨天那份一模一样就继续当可疑, 翻篇后
  /// 自然被替换掉。昨天文件不存在(首次使用/已被清理)时返回 false —— 没有参照
  /// 就不下结论, 别把"两天碰巧同曲目"当成故障。
  Future<bool> _repeatsPreviousDay(DateTime at, _DayContent today) async {
    if (today.songs.isEmpty) return false;
    final prev = await _readDay(
      _fileFor(_dayStart(at).subtract(const Duration(days: 1))),
    );
    if (prev == null || prev.songs.isEmpty) return false;
    final mine = today.songs.map((s) => s.id).toSet();
    final theirs = prev.songs.map((s) => s.id).toSet();
    return mine.length == theirs.length && mine.containsAll(theirs);
  }

  /// 这份缓存是否是在零点保护窗口内写的([kBoundaryGuard]); 旧文件没有写入时间 ⇒ false。
  bool _isBoundaryFetched(_DayContent day) {
    final fetchedAt = day.fetchedAt;
    return fetchedAt != null && inBoundaryGuard(fetchedAt);
  }

  /// [fetchedAt] 是否落在当天零点后的保护窗口内([kBoundaryGuard])。
  ///
  /// 纯函数(公开给单测): 生产代码只在 [_isTrustworthy] 里用。
  @visibleForTesting
  static bool inBoundaryGuard(DateTime fetchedAt) {
    final dayStart = _dayStart(fetchedAt);
    return fetchedAt.difference(dayStart) < kBoundaryGuard;
  }

  /// 读一天的缓存; 缺失/损坏/没有曲目返回 null(无可用的文件顺手删掉)。
  ///
  /// 之所以删: 不删的话每次冷启动都会重新解析同一个坏文件, 而用户手改过的
  /// 文件永远不会自己好起来。**v1(只有歌单)与"没写 songs 一节"的 v2** 现在都
  /// 没有可用内容(我们只存曲目), 留着只会在历史里占一天, 所以直接删。
  ///
  /// 容错: 曲目逐条容错 —— 一条脏歌只跳过它, 不拖掉当天全部索引。
  Future<_DayContent?> _readDay(File file) async {
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      // v1: 顶层裸数组 = 只有歌单, 没有曲目 ⇒ 对现在的缓存没有价值。
      if (decoded is List) {
        await _deleteQuietly(file);
        return null;
      }
      if (decoded is! Map) {
        throw const FormatException('daily songs cache: not list or object');
      }
      final rawSongs = decoded['songs'];
      if (rawSongs is! List) {
        // v2 里"只有歌单"的那一天: 曲目未知, 也没有留存价值。
        await _deleteQuietly(file);
        return null;
      }
      final songs = dedupeSongs(
        rawSongs.map(songFromJson).whereType<rust.SongDto>(),
      );
      return _DayContent(
        songs: songs,
        fetchedAt: _epochMs(decoded['fetchedAt']),
      );
    } catch (_) {
      // 解析失败/字段缺失/半截写入: 一律当没缓存, 回落到 fetch。
      await _deleteQuietly(file);
      return null;
    }
  }

  static DateTime? _epochMs(Object? raw) {
    final ms = raw is int ? raw : (raw is String ? int.tryParse(raw) : null);
    if (ms == null || ms <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// 把一个日期文件的进程内串行锁(key = 文件路径)。
  ///
  /// 为什么需要: 首页「每日推荐」区块与日推页各自拉取, 冷启动时几乎同时, 它们
  /// 各自"读整份 → 合并 → 写整份"。不加锁就会时交错时把对方刚写好的条目回退成
  /// 旧快照 —— 现场就是"某天只缓存了 1~2 首"。锁只在**写入阶段**拿, fetch 仍在
  /// 锁外(不阻塞网络)。
  static final Map<String, Future<void>> _fileLocks = <String, Future<void>>{};

  /// 按文件路径串行执行 [body]; 前一个任务结束(无论成败)才放行下一个。
  static Future<T> _withLock<T>(String path, Future<T> Function() body) async {
    final previous = _fileLocks[path] ?? Future<void>.value();
    final gate = Completer<void>();
    _fileLocks[path] = gate.future;
    await previous;
    try {
      return await body();
    } finally {
      // 队列尾已走到自己: 摘掉 table 项, 进程长跑不会积累空 entry。
      if (identical(_fileLocks[path], gate.future)) _fileLocks.remove(path);
      gate.complete();
    }
  }

  /// 按 id **单调合并**: 先老后新, id 重复只留首次出现(即保留旧条目)。
  ///
  /// 为什么不是直接覆盖: 上游偶发只回 1~2 首(风控截断/半截响应), 若直接落盘,
  /// 已缓存的 30 首索引就被截成 2 首。一天内的日推本来就是当日固定内容, 因此
  /// "只增不减"是安全的方向: 新响应只做增量补充, 已落盘的索引永远不丢。
  static List<T> _growById<T>(
    List<T>? old,
    Iterable<T> incoming,
    BigInt Function(T item) idOf,
  ) {
    final seen = <BigInt>{};
    final out = <T>[];
    for (final item in <T>[...?old, ...incoming]) {
      if (seen.add(idOf(item))) out.add(item);
    }
    return out;
  }

  /// 锁内重读 → 合并(默认**单调只增**, [replace] 时替换) → 原子写。
  ///
  /// **必须重读**: 调用方手上的快照可能是在 fetch 之前拿的, 期间另一条加载器
  /// 可能已经写过文件。
  Future<_DayContent> _commit(
    File file, {
    required List<rust.SongDto> songs,
    required DateTime fetchedAt,
    bool replace = false,
  }) {
    return _withLock(file.path, () async {
      final current = await _readDay(file);
      final merged = replace
          ? dedupeSongs(songs)
          : _growById<rust.SongDto>(current?.songs, songs, (s) => s.id);
      await _write(file, songs: merged, fetchedAt: fetchedAt);
      return _DayContent(songs: merged, fetchedAt: fetchedAt);
    });
  }

  /// 原子写: 先写 .tmp 再 rename, 避免进程被杀留下半截 JSON 被当成有效缓存。
  Future<bool> _write(
    File file, {
    required List<rust.SongDto> songs,
    required DateTime? fetchedAt,
    bool Function()? isCurrent,
  }) async {
    final tmp = File('${file.path}.tmp');
    try {
      await dir.create(recursive: true);
      await tmp.writeAsString(
        jsonEncode({
          'version': formatVersion,
          if (fetchedAt != null) 'fetchedAt': fetchedAt.millisecondsSinceEpoch,
          'songs': dedupeSongs(songs).map(songToJson).toList(growable: false),
        }),
        flush: true,
      );
      // 等锁、读文件或写临时文件期间也可能切号/跨天, 提交前再核一次。
      if (isCurrent?.call() == false) {
        await _deleteQuietly(tmp);
        return false;
      }
      await tmp.rename(file.path);
      return true;
    } catch (_) {
      // 落盘失败(磁盘满/只读)不该让推荐页报错: 本次结果照常返回给 UI。
      await _deleteQuietly(tmp);
      return false;
    }
  }

  static Future<bool> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
        return true;
      }
    } on FileSystemException {
      // 删不掉就算了: 下次读还是会走"损坏回落 fetch"这条路径。
    }
    return false;
  }

  Future<void> _markCleaned(DateTime at) async {
    try {
      await dir.create(recursive: true);
      await File('${dir.path}/$_cleanupFile')
          .writeAsString('${at.millisecondsSinceEpoch}', flush: true);
    } on FileSystemException {
      // 标记失败只影响诊断, 不影响缓存本身。
    }
  }
}

/// 一个日期文件的解析结果([fetchedAt] = 写入时间, 旧文件可能没有)。
class _DayContent {
  const _DayContent({required this.songs, required this.fetchedAt});

  final List<rust.SongDto> songs;
  final DateTime? fetchedAt;
}
