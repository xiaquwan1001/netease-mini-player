import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/library_view.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/fakes.dart';

class _Api implements RustLibApi {
  BigInt uid = BigInt.one;
  final offsets = <int>[];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();

  @override
  Future<BigInt> crateApiSocialMyUid() async => uid;

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryLikedSongsPage({
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    offsets.add(offset);
    expect(descending, isFalse);
    expect(limit, 100);
    return rust.PlaylistSongPageDto(
      songs: [fakeSong(id: offset + 1)],
      offset: offset,
      total: 1407,
      hasMore: true,
      missing: 99,
    );
  }
}

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));

  test('我喜欢只取首屏，保留总数，点播各自续页且不跨账号', () async {
    final preview = (await LikedPreview.load(null))!;
    expect(preview.total, 1407);
    expect(api.offsets, [0]);
    final first = preview.continuation()!;
    expect((await first()).single.id, BigInt.from(101));
    expect((await first()).single.id, BigInt.from(201));
    await preview.continuation()!();
    expect(api.offsets, [0, 100, 200, 100]);
    api.uid = BigInt.two;
    expect(await first(), isEmpty);
    expect(api.offsets.length, 4);
  });
}
