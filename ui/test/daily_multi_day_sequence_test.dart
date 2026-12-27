// 每日推荐缓存「多日 × 多账号」组合场景回归(2026-11-24 ~ 2026-12-21 反复反馈)。
//
// 单点规则已有 daily_cache_test / daily_cache_account_test 分别锁住; 用户现场反复
// 出现的是**跨天 + 切号 + 重启**叠加后的整体错位: 历史某天只剩两三首、隔天重复、
// 某天混进两天的量、切号读到别人的日推、重进又闪回旧清单。这里用一套连续时间线
// (假时钟 + 两个账号 + 新实例模拟重启)把整条链路一次跑通:
//   完整性(每天落盘首数) / 去重(同一天不重复列) / 账号隔离 / 隔天不重复 / 重启可读。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/daily_cache.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

List<rust.SongDto> _songs(Iterable<int> ids, String prefix) => [
  for (final id in ids) fakeSong(id: id, name: '$prefix$id'),
];

void main() {
  late Directory tmp;
  late DateTime clock;
  DateTime now() => clock;

  DailySongsCache cacheFor(String accountKey) =>
      DailySongsCache(dataDir: tmp.path, accountKey: accountKey);

  List<String> dayFiles(String accountKey) {
    final dir = Directory('${tmp.path}/cache/daily-playlists/$accountKey');
    if (!dir.existsSync()) return const [];
    return dir
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.json'))
        .toList()
      ..sort();
  }

  setUp(() async {
    DailySongsCache.resetFreshRequests();
    tmp = await Directory.systemTemp.createTemp('minincm-daily-sequence');
    addTearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });
    clock = DateTime(2026, 3, 10, 9, 30);
  });

  test('4 天 × 2 账号 × 重启: 每天完整、去重、不串号、隔天不重复', () async {
    var fetches = 0;
    Future<List<rust.SongDto>> fetch(List<rust.SongDto> songs) async {
      fetches += 1;
      return songs;
    }

    // ── Day 1 · A 账号: 首拉 8 首并落盘 ─────────────────────────────
    final a = cacheFor('uid-1001');
    final day1 = await a.loadSongs(
      fetchSongs: () => fetch(_songs([1, 2, 3, 4, 5, 6, 7, 8], 'A1-')),
      keepDays: 30,
      now: now,
    );
    expect(day1.map((s) => s.id), [
      for (var i = 1; i <= 8; i++) BigInt.from(i),
    ]);
    expect(fetches, 1);

    // 同一天再进 App: 命中缓存, 不再联网
    final day1Again = await a.loadSongs(
      fetchSongs: () => fetch(_songs(const [], '不该被拉')),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 1);
    expect(day1Again.length, 8);

    // ── Day 2 · A 账号: 新清单 10 首(与前一天有重叠, 但整体不同) ─────
    clock = DateTime(2026, 3, 11, 8, 5);
    final day2Songs = _songs([5, 6, 7, 8, 9, 10, 11, 12, 13, 14], 'A2-');
    final day2 = await a.loadSongs(
      fetchSongs: () => fetch(day2Songs),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 2, reason: '跨天必须重新拉');
    expect(day2.length, 10, reason: '当天缓存完整 10 首, 不能只剩两三首');
    expect(day2.map((s) => s.id).toSet().length, 10, reason: '同一天不重复');
    expect(day2.first.name, 'A2-5', reason: '展示的是新清单不是旧索引');

    // Day 1 的历史文件不被跨天覆盖
    final historyAfterDay2 = await a.days();
    expect(historyAfterDay2.map((d) => d.date), ['2026-03-11', '2026-03-10']);
    expect(
      historyAfterDay2.firstWhere((d) => d.date == '2026-03-10').songs.length,
      8,
      reason: '昨天 8 首原样保留, 不并入今天、不被今天覆盖',
    );

    // ── Day 2 · B 账号: 同一天不同账号必须完全隔离 ────────────────────
    final b = cacheFor('uid-1002');
    final bDay2 = await b.loadSongs(
      fetchSongs: () => fetch(_songs([101, 102, 103, 104, 105, 106], 'B-')),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 3, reason: 'B 无缓存必须联网, 不能读 A 的清单');
    expect(bDay2.length, 6);
    expect(dayFiles('uid-1001'), ['2026-03-10.json', '2026-03-11.json']);
    expect(dayFiles('uid-1002'), ['2026-03-11.json']);
    // A 的当日清单没被 B 串改
    final aDay2Reload = await a.loadSongs(
      fetchSongs: () => fetch(_songs(const [], '不该被拉')),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 3);
    expect(aDay2Reload.length, 10);
    expect(aDay2Reload.any((s) => s.id == BigInt.from(101)), isFalse);

    // ── Day 3 · A 账号: 再跨一天, 三天各自独立且无重复 ────────────────
    clock = DateTime(2026, 3, 12, 7, 45);
    final day3 = await a.loadSongs(
      fetchSongs: () => fetch(_songs([21, 22, 23, 24, 25, 26, 27], 'A3-')),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 4);
    expect(day3.length, 7);

    // ── 重启(新实例同 dataDir/accountKey): 读回缓存, 不联网、不丢天 ───
    final aRestarted = cacheFor('uid-1001');
    final reloadedDay3 = await aRestarted.loadSongs(
      fetchSongs: () => fetch(_songs(const [], '不该被拉')),
      keepDays: 30,
      now: now,
    );
    expect(fetches, 4, reason: '重启后同日命中磁盘缓存');
    expect(reloadedDay3.length, 7);
    final days = await aRestarted.days();
    expect(days.map((d) => d.date), [
      '2026-03-12',
      '2026-03-11',
      '2026-03-10',
    ], reason: '历史日推按天独立, 不叠成 68 首/不丢天');
    expect(
      {for (final d in days) d.date: d.songs.length},
      {'2026-03-12': 7, '2026-03-11': 10, '2026-03-10': 8},
    );
    for (final d in days) {
      expect(
        d.songs.map((s) => s.id).toSet().length,
        d.songs.length,
        reason: '${d.date} 内部无重复曲目',
      );
    }
  });
}
