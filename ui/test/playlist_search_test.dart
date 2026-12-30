import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/playlist_search.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/fakes.dart';

class _Api implements RustLibApi {
  BigInt uid = BigInt.one;
  final batches = <List<int>>[];
  List<int> members = [1, 2, 3, 4];
  bool offline = false;
  bool grey = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  @override
  Future<BigInt> crateApiSocialMyUid() async => uid;

  @override
  Future<rust.PlaylistSearchSource> crateApiLibraryPlaylistSearchSource({
    required BigInt playlistId,
    required bool special,
  }) async => rust.PlaylistSearchSource(
    ids: Uint64List.fromList(members),
    songs: [fakeSong(id: 2), fakeSong(id: 99)],
  );

  @override
  Future<List<rust.SongDto>> crateApiLibraryPlaylistSearchBatch({
    required Uint64List ids,
  }) async {
    batches.add([for (final id in ids) id.toInt()]);
    if (offline) throw StateError('failed');
    return [
      for (final id in ids.reversed)
        fakeSong(id: id.toInt(), name: 'Test-$id', playable: !grey),
    ];
  }
}

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('playlist-search');
    api.uid = BigInt.one;
    api.batches.clear();
    api.members = [1, 2, 3, 4];
    api.grey = false;
    api.offline = false;
  });
  tearDown(() => dir.delete(recursive: true));

  PlaylistSearch index({bool descending = false}) => PlaylistSearch(
    playlistId: BigInt.from(77),
    special: true,
    descending: descending,
    dataDir: dir.path,
    uid: api.uid,
  );

  Future<void> scan(PlaylistSearch search, String query) => search.scan(
    query: query,
    loaded: [fakeSong(id: 1)],
    expectedTotal: api.members.length,
    current: () => true,
    changed: () {},
  );

  test('冷启动仅补缺口，重开后只补新增与命中，复核权限并裁掉已移除成员', () async {
    final first = index();
    await scan(first, 'test-4');
    expect(api.batches.single, [3, 4]);
    expect(first.ordered.map((s) => s.id.toInt()), [1, 2, 3, 4]);
    api.batches.clear();
    api.members = [5, 1, 3, 4];
    api.grey = true;
    final next = index(descending: true);
    await scan(next, 'test-4');
    expect(api.batches.expand((b) => b), unorderedEquals([4, 5]));
    expect(next.ordered.map((s) => s.id.toInt()), [4, 1, 5]);
    expect(next.ordered.first.playable, isFalse);
    final all = await next.expand(() => true);
    expect(all.map((s) => s.id.toInt()), [4, 3, 1, 5]);
    expect(api.batches.last, [3]);
    final file = dir.listSync(recursive: true).whereType<File>().single;
    final data = await file.readAsString();
    expect(data, isNot(contains('playable')));
    expect(data, isNot(contains('"2":')));
    expect(data, isNot(contains('http')));
    await PlaylistSearch.purge(dir.path, accountKey: 'uid-1');
    expect(await file.exists(), isFalse);
  });

  test('批次失败可重试，已知无匹配不再取详情，切号不复用索引', () async {
    final first = index();
    api.offline = true;
    await expectLater(scan(first, 'none'), throwsStateError);
    api.offline = false;
    await scan(first, 'none');
    api.batches.clear();
    await scan(index(), 'none');
    expect(api.batches, isEmpty);
    api.uid = BigInt.two;
    await expectLater(scan(first, 'none'), throwsA(isA<PlaylistChanged>()));
    await scan(index(), 'none');
    expect(api.batches.single, [3, 4]);
  });
}
