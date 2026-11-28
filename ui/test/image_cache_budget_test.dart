import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/image_cache_budget.dart';

/// C3(2026-11-28 缓存审计): 解码图缓存(ImageCache)必须有显式预算。
///
/// Flutter 默认 1000 条 / 100MiB, 与 cover_art 的 16MB 原始字节池叠加,
/// 峰值上限 ≈ 116MB。启动时(main() 紧跟 ensureInitialized)调
/// [applyImageCacheBudget] 收到 48MiB / 400 条。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('applyImageCacheBudget 把 ImageCache 收到 48MiB / 400 条', () {
    // 先故意改回引擎默认值, 证明函数真的会写(而不是断言碰巧相等)
    final cache = PaintingBinding.instance.imageCache
      ..maximumSizeBytes = 100 << 20
      ..maximumSize = 1000;

    applyImageCacheBudget();

    expect(cache.maximumSizeBytes, 48 << 20);
    expect(cache.maximumSize, 400);
  });

  test('重复调用幂等(值不会被越调越大/越调越小)', () {
    applyImageCacheBudget();
    applyImageCacheBudget();

    final cache = PaintingBinding.instance.imageCache;
    expect(cache.maximumSizeBytes, 48 << 20);
    expect(cache.maximumSize, 400);
  });
}
