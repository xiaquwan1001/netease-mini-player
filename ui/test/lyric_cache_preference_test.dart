import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/home/lyric_controller.dart';
import 'package:minincm/src/lyric_source.dart';
import 'package:minincm/src/rust/api/lyric.dart' as rust;

/// C7①(2026-11-28 缓存审计): 歌词会话 LRU 的 key 必须带上「歌词来源」偏好。
///
/// 旧实现 key 只有 trackId: 用户改「歌词来源」设置后, LRU 里已缓存的歌仍然
/// 显示旧来源 —— 设置像没生效。现在 key = `'$trackId|$preference'`, 偏好变了
/// key 就变了, 不依赖任何调用方记得清缓存。
///
/// A→B→A(同一偏好内命中)的既有断言在 lyric_prefetch_test.dart, 那条不受影响。
void main() {
  test('A 播 → B → 改歌词来源偏好 → 回 A ⇒ loader 再取一次(缓存不命中)', () async {
    var fetches = <BigInt>[];
    Future<List<rust.LyricLineDto>?> lineLoader(BigInt id) async {
      fetches.add(id);
      return <rust.LyricLineDto>[
        rust.LyricLineDto(timeMs: BigInt.zero, text: 'A${id.toInt()}'),
      ];
    }

    final c = LyricController(
      player: () => null,
      pollPlayer: () async {},
      itemExtentOf: () => 56,
      toast: (_) {},
      loaders: LyricSourceLoaders(
        yrc: (id) async => null,
        ttml: (id) async => null,
        lineLevel: lineLoader,
      ),
      rawLyricOf: (id) async => '',
    );
    addTearDown(c.dispose);
    // 测试改了全局设置, 收尾必须还原默认, 免得污染同进程的其它测试
    addTearDown(() => AppSettings.instance.lyricSourcePreference = 'amll');

    final a = BigInt.from(11);
    final b = BigInt.from(22);

    await c.load(a);
    expect(fetches, <BigInt>[a]);

    await c.load(b);
    expect(fetches, <BigInt>[a, b]);

    // 改偏好: key 变了 ⇒ 回 A 必须重新取, 而不是吐旧偏好下的缓存
    AppSettings.instance.lyricSourcePreference = 'netease';
    await c.load(a);
    expect(fetches, <BigInt>[a, b, a], reason: '偏好变了 ⇒ 缓存 key 变了 ⇒ 必须重新取');
    expect(c.lines.single.text, 'A11');
    expect(c.error, isNull);

    // B 只在旧偏好下缓存过: 新偏好下同样是新 key ⇒ 重新取一次
    await c.load(b);
    expect(fetches, <BigInt>[a, b, a, b]);
    expect(c.lines.single.text, 'A22');
  });
}
