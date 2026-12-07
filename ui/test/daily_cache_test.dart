import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/daily_cache.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

/// 造 [n] 首曲目(id 从 1 开始)。
///
/// 默认取 6 首: 高于 [DailySongsCache.kMinPlausibleSongs], 这样"同日命中缓存"
/// 的用例不会被"曲目太少 ⇒ 可疑 ⇒ 重取"这条新纪律误伤。
List<rust.SongDto> _songs(int n, {String prefix = '歌', int from = 1}) => [
  for (var i = from; i < from + n; i++) fakeSong(id: i, name: '$prefix$i'),
];

/// 等某天文件里 `songs` 达到 [length] 条(有界轮询)。
///
/// "只增不减" 用例需要**确定的提交顺序**: 两个 fetch 互等只保证都过了读盘阶段
/// (否则慢的一方会命中缓存而不 fetch), 真正的先后要靠落盘后的内容来判 —— 用固定
/// `delay` 赌时序已经让 CI 随机变红过一次(2026-11-29)。
Future<void> _waitForSongs(DailySongsCache cache, int length) async {
  final file = File('${cache.dir.path}/2026-03-10.json');
  for (var i = 0; i < 600; i++) {
    if (await file.exists()) {
      try {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          final section = decoded['songs'];
          if (section is List && section.length == length) return;
        }
      } catch (_) {
        // 原子写的中间态: 下一轮再读。
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待 songs 落盘到 $length 条超时');
}

void main() {
  late Directory tmp;
  late DailySongsCache cache;

  /// 假时钟: 数值可变, 模拟跨天/跨周。
  late DateTime clock;
  DateTime now() => clock;

  /// 计数器: 断言"有没有真的走 fetch"。
  late int songFetchCount;
  late List<rust.SongDto> songFetched;
  late Object? fetchError;

  Future<List<rust.SongDto>> doFetchSongs() async {
    songFetchCount += 1;
    final err = fetchError;
    if (err != null) throw err;
    return songFetched;
  }

  List<String> cacheFiles() {
    final dir = cache.dir;
    if (!dir.existsSync()) return const [];
    return dir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.json'))
        .toList()
      ..sort();
  }

  String dayFile(String day) => '${cache.dir.path}/$day.json';

  setUp(() async {
    DailySongsCache.resetFreshRequests();
    tmp = await Directory.systemTemp.createTemp('minincm-daily-cache');
    addTearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });
    // 账号隔离后构造函数必须带账号键: 这里固定用 A 的键, 分区行为另见
    // daily_cache_account_test.dart。
    cache = DailySongsCache(dataDir: tmp.path, accountKey: 'uid-1');
    clock = DateTime(2026, 3, 10, 9, 30);
    songFetchCount = 0;
    songFetched = _songs(6);
    fetchError = null;
  });

  test('首次 loadSongs 走 fetch 并落盘; 同日再读命中缓存', () async {
    final first = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 1);
    expect(first.map((s) => s.name), _songs(6).map((s) => s.name));
    expect(cacheFiles(), ['2026-03-10.json']);

    songFetched = _songs(6, prefix: '不该被拉到');
    final second = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 1, reason: '同日第二次必须命中缓存');
    expect(second.first.id, BigInt.from(1));
    expect(second.first.artist, '艺人');
    expect(second.first.playable, isTrue);
  });

  test('落盘格式 v3 只含曲目与写入时间(歌单不再入盘, 也不含凭据)', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    final decoded = jsonDecode(
      await File(dayFile('2026-03-10')).readAsString(),
    ) as Map<String, dynamic>;
    expect(decoded['version'], DailySongsCache.formatVersion);
    expect(decoded.containsKey('playlists'), isFalse, reason: '只存曲目');
    expect(decoded['fetchedAt'], clock.millisecondsSinceEpoch);
    final songs = decoded['songs'] as List<dynamic>;
    expect(songs, hasLength(6));
    final song =
        songs.singleWhere((s) => s['id'] == '1') as Map<String, dynamic>;
    // 只留渲染 + 点播必需字段, 直链/凭据一律不落盘
    expect(song.keys.toSet(), {
      'id',
      'name',
      'artist',
      'artistId',
      'album',
      'albumId',
      'coverUrl',
      'durationMs',
      'fee',
      'vip',
      'paid',
      'playable',
    });
    expect(song.values.whereType<String>(), isNot(contains('token')));
  });

  test('keepDays=0: 不落盘, 每次都 fetch', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 0, now: now);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 0, now: now);
    expect(songFetchCount, 2, reason: '缓存关闭时必须直连 fetch');
    expect(cache.dir.existsSync(), isFalse, reason: '关闭缓存连目录都不建');
  });

  test('跨天: 注入第二天 ⇒ 重新 fetch 并生成新文件', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    clock = DateTime(2026, 3, 11, 8, 0);
    songFetched = _songs(6, prefix: '第二天');
    final second = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2);
    expect(second.first.name, '第二天1');
    expect(cacheFiles(), ['2026-03-10.json', '2026-03-11.json']);
  });

  test('fetch 抛错且无可用缓存 ⇒ 错误原样抛出(交给 UI 进 error 四态)', () async {
    fetchError = StateError('网络断了');
    await expectLater(
      cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now),
      throwsA(isA<StateError>()),
    );
    expect(cacheFiles(), isEmpty);
    // 昨天的缓存不能兜今天: 每日推荐是当日内容, 拿旧的会误导。
    fetchError = null;
    clock = DateTime(2026, 3, 11, 9, 0);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    fetchError = StateError('网络断了');
    clock = DateTime(2026, 3, 12, 9, 0);
    await expectLater(
      cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now),
      throwsA(isA<StateError>()),
    );
  });

  test('离线且当天缓存可信 ⇒ 直接命中缓存, 压根不联网', () async {
    final first = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 1);

    fetchError = StateError('网络断了');
    final offline = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(offline, first);
    expect(songFetchCount, 1);
  });

  test('强制刷新失败 + 有缓存 ⇒ 返回缓存(别把页面打成错误态)', () async {
    final first = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    fetchError = StateError('网络断了');
    final offline = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
      force: true,
    );
    expect(songFetchCount, 2, reason: 'force 必须真的联网');
    expect(offline, first);
  });

  // -------------------------------------------------------------------------
  // 2026-12-03 用户反馈: 历史日推"某天只有两三首歌"
  // -------------------------------------------------------------------------

  test('短响应不被"锁死": 少于 kMinPlausibleSongs 的缓存下次加载会重取并长回来', () async {
    // 当天第一次取到的就是 2 首(上游风控截断/半截响应)。
    songFetched = _songs(2);
    final first = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(first, hasLength(2));
    expect(songFetchCount, 1);

    // 旧实现: 命中缓存 ⇒ 一整天都是 2 首。现在: 数量可疑 ⇒ 再取一次。
    songFetched = _songs(30);
    final healed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2, reason: '可疑缓存必须重取');
    expect(healed, hasLength(30), reason: '重取是单调合并, 旧的 2 首也不丢');
    expect(
      DailySongsCache.kMinPlausibleSongs,
      lessThanOrEqualTo(30),
      reason: '阈值必须远低于正常的 30 首',
    );

    // 长回来之后就是可信缓存, 再读不再联网。
    final cached = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2);
    expect(cached, hasLength(30));
  });

  test('上游短响应不截断已落盘索引(只增不减)', () async {
    // 场景: 首页区块 + 日推页同时加载, 一个拿到完整的 30 首, 另一个拿到上游截断
    // 的 2 首。锁 + 单调合并之后, 最终索引必须是两者的并集, 而不是"后写的那个"。
    final full = [for (var i = 1; i <= 30; i++) fakeSong(id: i, name: '歌$i')];
    final short = [fakeSong(id: 1, name: '歌1'), fakeSong(id: 31, name: '新歌31')];

    // 两个 fetch 必须**都已经进场**才放行: `loadSongs` 命中缓存就不 fetch, 用固定
    // delay 赌时序会让断言随机器负载随机变红(CI 已踩过)。用两个 Completer 互等。
    final fullEntered = Completer<void>();
    final shortEntered = Completer<void>();

    Future<List<rust.SongDto>> fetchFull() async {
      fullEntered.complete();
      await shortEntered.future;
      return full;
    }

    Future<List<rust.SongDto>> fetchShort() async {
      shortEntered.complete();
      await fullEntered.future;
      // 顺序确定: 等 30 首真的落盘再返回, 合并基线一定是 30 首。
      await _waitForSongs(cache, 30);
      return short;
    }

    final results = await Future.wait([
      cache.loadSongs(fetchSongs: fetchFull, keepDays: 7, now: now),
      cache.loadSongs(fetchSongs: fetchShort, keepDays: 7, now: now),
    ]);
    expect(results.first, hasLength(30));
    expect(results.last, hasLength(31), reason: '短响应只做增量补充, 已缓存的不丢');

    final days = await cache.days();
    expect(days.single.songs, hasLength(31));
    expect(days.single.songs.map((s) => s.id).toSet(), hasLength(31));
  });

  test('并发 loadSongs 同一实例不抛异常, 只出一个文件', () async {
    final results = await Future.wait([
      cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now),
      cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now),
      cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now),
    ]);
    expect(results, hasLength(3));
    expect(results.every((list) => list.length == 6), isTrue);
    expect(cacheFiles(), ['2026-03-10.json']);
  });

  // -------------------------------------------------------------------------
  // 2026-12-03 用户反馈: 刷新"有概率不是最新"
  // -------------------------------------------------------------------------

  test('requestFreshFetch: 下一次加载必须联网(一次性信号)', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);

    DailySongsCache.requestFreshFetch();
    songFetched = _songs(6, prefix: '刷新后');
    final refreshed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2, reason: '下拉刷新必须真的联网, 不能命中缓存');
    // 2026-12-07 起: 主动刷新以新清单为准(同 id 的条目也换成新响应的),
    // 不再"保留旧条目" —— 那正是「刷了还是旧清单」/一天两份日推的来源。
    expect(refreshed, hasLength(6));
    expect(refreshed.first.name, '刷新后1');

    // 信号只兑现一次: 紧接着的加载回到缓存, 不重复烧风控。
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 2);
  });

  test('零点窗口内写下的缓存视为可疑: 过了窗口会再取一次', () async {
    // 00:03 取数: 服务端可能还没翻篇(返回的还是昨天那份)。
    clock = DateTime(2026, 3, 10, 0, 3);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);

    expect(DailySongsCache.inBoundaryGuard(clock), isTrue);
    // 09:30 再进页面: 窗口已过 ⇒ 重取(单调合并不会丢东西)。
    clock = DateTime(2026, 3, 10, 9, 30);
    songFetched = _songs(6, prefix: '翻篇后');
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 2, reason: '零点窗口内的缓存不能锁定一整天');

    // 这次写入在 09:30(窗口外) ⇒ 之后照常命中缓存。
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 2);
  });

  test('零点窗口内取到的其实是昨天那份 ⇒ 可信的新清单**替换**它, 不并成 60 首', () async {
    // 00:03 取到昨天的清单(6 首)。
    clock = DateTime(2026, 3, 10, 0, 3);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

    // 09:30 服务端已翻篇, 给的是今天那份(完全不重叠的 6 首)。
    clock = DateTime(2026, 3, 10, 9, 30);
    songFetched = _songs(6, prefix: '今天', from: 11);
    final replaced = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2);
    expect(
      replaced.map((s) => s.id),
      [11, 12, 13, 14, 15, 16].map(BigInt.from).toList(),
      reason: '昨天那份必须被替换掉(否则历史日推里一天 12 首、隔天整份重复)',
    );
    final days = await cache.days();
    expect(days.single.songs, hasLength(6));
  });

  test('零点窗口内 + 新清单也不完整 ⇒ 仍合并, 且缓存保持"可疑"等下次再取', () async {
    clock = DateTime(2026, 3, 10, 0, 3);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

    clock = DateTime(2026, 3, 10, 9, 30);
    songFetched = _songs(2, prefix: '截断', from: 11);
    final partial = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(partial, hasLength(8), reason: '不完整的响应不许把已有索引截短');

    // fetchedAt 仍是 00:03(在窗口内) ⇒ 下一次加载还会再取, 不会被洗白。
    final decoded = jsonDecode(
      await File(dayFile('2026-03-10')).readAsString(),
    ) as Map<String, dynamic>;
    expect(
      DailySongsCache.inBoundaryGuard(
        DateTime.fromMillisecondsSinceEpoch(decoded['fetchedAt'] as int),
      ),
      isTrue,
    );

    // 之后拿到完整清单: 替换成今天这份。
    clock = DateTime(2026, 3, 10, 10, 0);
    songFetched = _songs(6, prefix: '今天', from: 11);
    final healed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 3, reason: '第三次加载(10:00)才拿到完整清单');
    expect(healed, hasLength(6));
    expect(healed.first.name, '今天11');
  });

  // -------------------------------------------------------------------------
  // 2026-12-07 现场: 历史日推里 2026-12-07 显示「68 首」(= 34 + 34),
  // 点进去前 34 首全是 12-06 的歌; 同时「每日推荐」一整天不刷新。
  // 根因两件: 翻篇延迟超过 kBoundaryGuard 就锁一整天; 下拉刷新只会把新清单
  // **并**进旧索引(旧索引其实是昨天那份)。
  // -------------------------------------------------------------------------

  test('用户主动刷新(force)拿到今天那份 ⇒ 替换, 不并成两份(68 首现场)', () async {
    // 零点后 20 分钟取到的是**昨天那份**(翻篇延迟 > kBoundaryGuard)。
    clock = DateTime(2026, 3, 11, 0, 20);
    songFetched = _songs(30, prefix: '昨天');
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);

    // 15:10 用户下拉刷新: 服务端已经翻篇, 给的是今天那份(完全不重叠)。
    clock = DateTime(2026, 3, 11, 15, 10);
    songFetched = _songs(30, prefix: '今天', from: 101);
    final refreshed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
      force: true,
    );
    expect(songFetchCount, 2, reason: 'force 必须真的联网');
    expect(
      refreshed.map((s) => s.name),
      _songs(30, prefix: '今天', from: 101).map((s) => s.name),
      reason: '主动刷新要以新清单为准(旧索引里的错日子数据不能继续并着)',
    );
    final days = await cache.days();
    expect(days.single.songs, hasLength(30), reason: '一天只能有一份日推');
  });

  test('与昨天逐 id 相同 ⇒ 视为可疑, 不必等用户刷新也会重取并替换', () async {
    // 12-06 22:00: 正常取到 12-06 那份。
    clock = DateTime(2026, 3, 10, 22, 0);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);

    // 12-07 00:20(已过零点窗口): 服务端还没翻篇, 返回的还是昨天那份。
    clock = DateTime(2026, 3, 11, 0, 20);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 2);

    // 09:30 再进页面: 手里这份与昨天逐 id 相同 ⇒ 不能当今天的缓存用。
    clock = DateTime(2026, 3, 11, 9, 30);
    songFetched = _songs(30, prefix: '今天', from: 101);
    final healed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 3, reason: '与昨天一样的缓存必须重取(否则一整天不刷新)');
    expect(healed.first.name, '今天101');
    expect(healed, hasLength(30), reason: '替换, 不是并成 60 首');
  });

  test('当天索引被叠成两天的量(超 kMaxPlausibleSongs) ⇒ 下次加载替换回一份', () async {
    clock = DateTime(2026, 3, 11, 9, 0);
    // 已被污染的现场: 昨天 34 + 今天 34 = 68 首。
    songFetched = [
      ..._songs(34, prefix: '昨天'),
      ..._songs(34, prefix: '今天', from: 101),
    ];
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);

    songFetched = _songs(34, prefix: '今天', from: 101);
    final healed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2, reason: '超量的当天缓存不可信');
    expect(healed, hasLength(34));
    expect(
      healed.every((s) => s.name.startsWith('今天')),
      isTrue,
      reason: '错日子的那 34 首必须被替换掉',
    );
  });

  test('主动刷新遇到明显更短的响应(风控截断)仍只合并, 不拿 20 首换掉 34 首', () async {
    clock = DateTime(2026, 3, 10, 9, 0);
    songFetched = _songs(34);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

    songFetched = _songs(20, prefix: '截断', from: 101);
    final merged = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
      force: true,
    );
    expect(songFetchCount, 2);
    expect(merged, hasLength(54), reason: '截断响应只做增量补充');
  });

  test('inBoundaryGuard: 纯函数边界(窗口内/窗口外)', () {
    expect(
      DailySongsCache.inBoundaryGuard(DateTime(2026, 3, 10, 0, 0)),
      isTrue,
    );
    expect(
      DailySongsCache.inBoundaryGuard(DateTime(2026, 3, 10, 0, 9, 59)),
      isTrue,
    );
    expect(
      DailySongsCache.inBoundaryGuard(DateTime(2026, 3, 10, 0, 10)),
      isFalse,
    );
    expect(
      DailySongsCache.inBoundaryGuard(DateTime(2026, 3, 10, 9, 30)),
      isFalse,
    );
  });

  // -------------------------------------------------------------------------
  // 旧格式 / 坏数据
  // -------------------------------------------------------------------------

  test('v1(只有歌单的裸数组)已无可用内容 ⇒ 删文件并回落 fetch', () async {
    await cache.dir.create(recursive: true);
    final file = File(dayFile('2026-03-10'));
    await file.writeAsString(
      jsonEncode([
        {
          'id': 42,
          'name': '旧格式歌单',
          'coverUrl': null,
          'trackCount': 5,
          'special': false,
          'subscribed': false,
        },
      ]),
    );

    final songs = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 1, reason: 'v1 没有曲目 ⇒ 必须联网');
    expect(songs, hasLength(6));
    final decoded =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    expect(decoded['version'], DailySongsCache.formatVersion);
    expect(decoded.containsKey('playlists'), isFalse);
  });

  test('v2(歌单 + 曲目)只取曲目, 不因歌单字段缺失而丢缓存', () async {
    await cache.dir.create(recursive: true);
    await File(dayFile('2026-03-10')).writeAsString(
      jsonEncode({
        'version': 2,
        'playlists': [
          {
            'id': 1,
            'name': '旧格式歌单',
            'coverUrl': null,
            'trackCount': 1,
            'special': false,
            'subscribed': false,
          },
        ],
        'songs': _songs(6).map(_songToJson).toList(),
      }),
    );

    final songs = await cache.loadSongs(
      fetchSongs: () async => throw StateError('曲目已缓存, 不该联网'),
      keepDays: 7,
      now: now,
    );
    expect(songs, hasLength(6));
    expect((await cache.days()).single.songs, hasLength(6));
  });

  test('v2 里"只有歌单没有 songs 一节"的那一天 ⇒ 删文件(对现在无价值)', () async {
    await cache.dir.create(recursive: true);
    final file = File(dayFile('2026-03-10'));
    await file.writeAsString(
      jsonEncode({
        'version': 2,
        'playlists': [
          {
            'id': 1,
            'name': '只有歌单',
            'coverUrl': null,
            'trackCount': 1,
            'special': false,
            'subscribed': false,
          },
        ],
      }),
    );

    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    expect(songFetchCount, 1);
    expect(await file.exists(), isTrue);
    final decoded =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    expect(decoded['songs'], hasLength(6));
  });

  test('缓存 JSON 损坏 ⇒ 删文件并回落 fetch', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    final file = File(dayFile('2026-03-10'));
    await file.writeAsString('{"oops": [1,2,');

    songFetched = _songs(6, prefix: '重新拉到');
    final fixed = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 2, reason: '坏缓存必须回落 fetch');
    expect(fixed.first.name, '重新拉到1');
    final decoded =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    expect(decoded['songs'], hasLength(6));
  });

  test('曲目逐条容错: 一条脏歌只跳过它, 不拖掉当天全部索引', () async {
    await cache.dir.create(recursive: true);
    final good = _songs(6).map(_songToJson).toList();
    await File(dayFile('2026-03-10')).writeAsString(
      jsonEncode({
        'version': DailySongsCache.formatVersion,
        'fetchedAt': clock.millisecondsSinceEpoch,
        'songs': [
          ...good,
          {'id': 'not-a-number', 'name': '脏数据'},
        ],
      }),
    );

    final songs = await cache.loadSongs(
      fetchSongs: () async => throw StateError('不该联网'),
      keepDays: 7,
      now: now,
    );
    expect(songs, hasLength(6));
  });

  // -------------------------------------------------------------------------
  // days() / 清理
  // -------------------------------------------------------------------------

  test('days() 列出磁盘上的缓存天(倒序), 坏文件跳过并删除, 无曲目的天不列', () async {
    clock = DateTime(2026, 3, 9, 8);
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    clock = DateTime(2026, 3, 10, 9);
    songFetched = _songs(6, prefix: '十号');
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    await File('${cache.dir.path}/2026-03-08.json').writeAsString('{not json');
    // 空内容文件(合法但"这天没有内容")不该列出来
    await File('${cache.dir.path}/2026-03-07.json').writeAsString(
      jsonEncode({
        'version': DailySongsCache.formatVersion,
        'songs': <Object>[],
      }),
    );
    await File('${cache.dir.path}/notes.txt').writeAsString('keep me');

    final days = await cache.days();
    expect(days.map((d) => d.date), ['2026-03-10', '2026-03-09']);
    expect(days.first.songs.first.name, '十号1');
    expect(days.last.songs, hasLength(6));
    expect(
      File('${cache.dir.path}/2026-03-08.json').existsSync(),
      isFalse,
      reason: '损坏的日期文件读不出来时顺手删掉',
    );
    expect(File('${cache.dir.path}/notes.txt').existsSync(), isTrue);
  });

  test('目录为空/不存在时 days() 返回空表', () async {
    expect(await cache.days(), isEmpty);
    await cache.dir.create(recursive: true);
    expect(await cache.days(), isEmpty);
  });

  test('cleanup(3): 删 4 天前(及更早), 保留今天与 3 天内; lastCleanup 可读回', () async {
    await cache.dir.create(recursive: true);
    for (final day in [
      '2026-03-06',
      '2026-03-05',
      '2026-03-07',
      '2026-03-10',
    ]) {
      await File('${cache.dir.path}/$day.json').writeAsString('[]');
    }
    // 非日期文件不该被清理
    await File('${cache.dir.path}/notes.txt').writeAsString('keep me');
    await File('${cache.dir.path}/2026-03-06.json.tmp').writeAsString('{}');

    expect(await cache.lastCleanup(), isNull);

    final removed = await cache.cleanup(keepDays: 3, now: now);
    expect(removed, 2, reason: '只该删 03-05 与 03-06');
    expect(cacheFiles(), ['2026-03-07.json', '2026-03-10.json']);
    expect(File('${cache.dir.path}/notes.txt').existsSync(), isTrue);
    expect(File('${cache.dir.path}/2026-03-06.json.tmp').existsSync(), isTrue);

    final marked = await cache.lastCleanup();
    expect(marked, isNotNull);
    expect(marked!.millisecondsSinceEpoch, clock.millisecondsSinceEpoch);
  });

  test('cleanup(0) 清空全部日期缓存, 目录里其它东西不动', () async {
    await cache.dir.create(recursive: true);
    for (final day in ['2026-03-09', '2026-03-10', '2025-12-31']) {
      await File('${cache.dir.path}/$day.json').writeAsString('[]');
    }
    await File('${cache.dir.path}/notes.txt').writeAsString('keep me');

    expect(await cache.cleanup(keepDays: 0, now: now), 3);
    expect(cacheFiles(), isEmpty);
    expect(File('${cache.dir.path}/notes.txt').existsSync(), isTrue);
    expect(await cache.lastCleanup(), isNotNull);
  });

  test('目录不存在时 cleanup 也不抛, 返回 0', () async {
    expect(await cache.cleanup(keepDays: 3, now: now), 0);
    expect(await cache.lastCleanup(), isNotNull);
  });

  // -------------------------------------------------------------------------
  // C12(2026-11-28 缓存审计): loadSongs 距上次清理超过 1 天则顺手清理。
  // -------------------------------------------------------------------------

  test('loadSongs 时 lastCleanup 距今超过 1 天 ⇒ 顺手清理, 超期文件消失', () async {
    await cache.dir.create(recursive: true);
    // clock = 2026-03-10, keepDays = 7 ⇒ cutoff = 03-03:
    // 02-28 / 03-01 / 03-02 超期(3 个), 其余在保留窗口内。
    const days = [
      '2026-02-28',
      '2026-03-01',
      '2026-03-02',
      '2026-03-03',
      '2026-03-04',
      '2026-03-05',
      '2026-03-07',
      '2026-03-08',
      '2026-03-09',
      '2026-03-10',
    ];
    for (final (i, day) in days.indexed) {
      // 每天都给**不同**的曲目 id: 这是真实情况, 也让「与昨天逐 id 相同 ⇒ 可疑」
      // (2026-12-07 修的翻篇判据)不会误伤这几份测试文件。
      await File('${cache.dir.path}/$day.json').writeAsString(
        jsonEncode({
          'version': DailySongsCache.formatVersion,
          'songs': _songs(6, from: 1 + i * 10).map(_songToJson).toList(),
        }),
      );
    }
    final twoDaysAgo = clock.subtract(const Duration(days: 2));
    await File('${cache.dir.path}/last-cleanup')
        .writeAsString('${twoDaysAgo.millisecondsSinceEpoch}');

    // 当天的缓存(v2 无 fetchedAt, 6 首 ⇒ 可信)直接命中, 不该触发 fetch
    final songs = await cache.loadSongs(
      fetchSongs: doFetchSongs,
      keepDays: 7,
      now: now,
    );
    expect(songFetchCount, 0);
    expect(songs, hasLength(6));

    expect(cacheFiles().contains('2026-02-28.json'), isFalse);
    expect(cacheFiles().contains('2026-03-01.json'), isFalse);
    expect(cacheFiles().contains('2026-03-02.json'), isFalse);
    expect(cacheFiles().length, 7, reason: '只保留窗口内的 7 天');
    expect(cacheFiles().contains('2026-03-10.json'), isTrue);
    expect((await cache.lastCleanup())!.isAtSameMomentAs(clock), isTrue);
  });

  test('loadSongs 时 lastCleanup 距今不足 1 天 ⇒ 不动目录(幂等)', () async {
    await cache.dir.create(recursive: true);
    await File('${cache.dir.path}/2026-02-28.json').writeAsString('[]');
    await File('${cache.dir.path}/2026-03-10.json').writeAsString('[]');
    final anHourAgo = clock.subtract(const Duration(hours: 1));
    await File('${cache.dir.path}/last-cleanup')
        .writeAsString('${anHourAgo.millisecondsSinceEpoch}');

    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

    expect(
      cacheFiles(),
      containsAll(['2026-02-28.json', '2026-03-10.json']),
      reason: '清理刚做过就不重复扫目录',
    );
  });

  test('usage(): 只数日期文件与它们自己的字节(不含 last-cleanup/临时文件)', () async {
    await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
    await File('${cache.dir.path}/last-cleanup').writeAsString('123');
    await File('${cache.dir.path}/2026-03-10.json.tmp')
        .writeAsString('x' * 100);
    final usage = await cache.usage();
    expect(usage.days, 1);
    final dayFile = File('${cache.dir.path}/2026-03-10.json');
    expect(usage.bytes, await dayFile.length());
    // 没有目录时是 (0, 0) 而不是抛异常
    final empty = DailySongsCache(
      dataDir: '${tmp.path}/nope',
      accountKey: 'uid-1',
    );
    expect(await empty.usage(), (days: 0, bytes: 0));
  });

  // 2026-12-01 用户反馈: 在日推里点「不感兴趣」, 服务端成功了但列表里的歌仍在
  // (下一次读的是当天缓存, 而缓存是"只增不减"的)。修法 = 显式删当天缓存里的那一首。
  group('不感兴趣: 从当天缓存里删掉一首歌', () {
    test('删掉后 loadSongs 读回不含它', () async {
      songFetched = _songs(7);
      await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

      final removed = await cache.removeSong(BigInt.from(7), now: now);
      expect(removed, isTrue);

      // 删到 6 首仍然 >= kMinPlausibleSongs ⇒ 可信, 不该再联网
      final songs = await cache.loadSongs(
        fetchSongs: () async => throw StateError('删完仍应命中缓存'),
        keepDays: 7,
        now: now,
      );
      expect(
        songs.map((s) => s.id),
        [1, 2, 3, 4, 5, 6].map(BigInt.from).toList(),
      );
      expect(songs.any((s) => s.id == BigInt.from(7)), isFalse);
    });

    test('本来就没这首 / 没有缓存 ⇒ 返回 false 且不改文件', () async {
      expect(await cache.removeSong(BigInt.from(9), now: now), isFalse);
      await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
      expect(
        await cache.removeSong(BigInt.from(9), now: now),
        isFalse,
        reason: '不存在的 id 不算删成功',
      );
    });

    test('跨天后删的是**今天**的文件, 昨天的索引不动', () async {
      await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);
      clock = DateTime(2026, 3, 11, 8, 0);
      songFetched = _songs(6, prefix: '稻香');
      await cache.loadSongs(fetchSongs: doFetchSongs, keepDays: 7, now: now);

      expect(await cache.removeSong(BigInt.from(1), now: now), isTrue);
      final today = await File(dayFile('2026-03-11')).readAsString();
      expect(today, isNot(contains('"name":"稻香1"')));
      final yesterday = await File(dayFile('2026-03-10')).readAsString();
      expect(yesterday, contains('"name":"歌1"'));
    });
  });
}

/// 与 `playback_state.songToJson` 同口径的最小写入(测试里只需要回读)。
Map<String, Object?> _songToJson(rust.SongDto s) => {
  'id': s.id.toInt(),
  'name': s.name,
  'artist': s.artist,
  'artistId': s.artistId.toInt(),
  'album': s.album,
  'albumId': s.albumId.toInt(),
  'coverUrl': s.coverUrl,
  'durationMs': s.durationMs.toInt(),
  'fee': s.fee,
  'vip': s.vip,
  'paid': s.paid,
  'playable': s.playable,
};
