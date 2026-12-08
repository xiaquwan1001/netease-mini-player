// 封面清晰度档位 + 全屏看图「保存原图」的离线单测(不联网, 不落盘)。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/cover_art.dart';
import 'package:minincm/src/cover_quality_sheet.dart';
import 'package:minincm/src/profile_banner.dart';

/// 在指定 devicePixelRatio 下取 coverRequestPx 的结果
Future<double> pxAt(
  WidgetTester tester, {
  required double dpr,
  required double size,
  CoverQuality? quality,
}) async {
  late double px;
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(devicePixelRatio: dpr),
        child: Builder(
          builder: (context) {
            px = coverRequestPx(context, size, quality: quality);
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return px;
}

void main() {
  setUp(() {
    AppSettings.instance.coverQuality = CoverQuality.standard;
  });

  group('coverRequestPx: 按设备像素 × 档位取图', () {
    testWidgets('标准档 = 显示尺寸 x DPR 后吸附档位(不再拿逻辑尺寸当像素)', (tester) async {
      expect(await pxAt(tester, dpr: 1, size: 44), 64, reason: '1x 屏也至少一小档');
      expect(await pxAt(tester, dpr: 2, size: 44), 96, reason: '88 向上吸附到 96');
      expect(
        await pxAt(tester, dpr: 3, size: 44),
        192,
        reason: '132 向上吸附到 192',
      );
      expect(
        await pxAt(tester, dpr: 2.75, size: 118),
        384,
        reason: '324.5 → 384',
      );
    });

    // C9(2026-11-28 缓存审计 / P1-6): 同一张封面在不同截面算出十几种相近像素 ⇒
    // 每种都是一个独立 URL(各下各解各缓存)。吸附到固定档位后, 相近尺寸共用一份。
    testWidgets('cover_request_px_snaps_to_fixed_tiers: 相近尺寸共用同一档', (
      tester,
    ) async {
      // 40dp @3 = 120, 44dp @2.75 = 121, 44dp @3 * 省流(0.75) = 99 —— 改前是三个
      // 不同的 param, 改后都是 128(笔下一种最常见的「列表/播放条/详情小图」混用)
      expect(await pxAt(tester, dpr: 3, size: 40), 128);
      expect(await pxAt(tester, dpr: 2.75, size: 44), 128);
      expect(
        await pxAt(tester, dpr: 3, size: 44, quality: CoverQuality.dataSaver),
        128,
      );
      // 极小图也收在同一档(14dp 头像 / 16dp 角标等在 2.75~3x 上都是 64)
      expect(await pxAt(tester, dpr: 2.75, size: 14), 64);
      expect(await pxAt(tester, dpr: 3, size: 20), 64);
      // 大图档: 84~120dp 在 2.75~3x 只落两档(256 / 384)
      expect(await pxAt(tester, dpr: 3, size: 84), 256);
      expect(await pxAt(tester, dpr: 2.75, size: 88), 256);
      expect(await pxAt(tester, dpr: 3, size: 112), 384);
      expect(await pxAt(tester, dpr: 3, size: 120), 384);
    });

    test('档位永远不小于所需像素, 且向上放大量 ≤ 1.5 倍', () {
      // 调用点真实用到的逻辑尺寸(grep "size: [0-9]" 统计)+ 三种 DPR + 三档清晰度
      const sizes = [
        13.0,
        14.0,
        16.0,
        18.0,
        20.0,
        22.0,
        26.0,
        32.0,
        36.0,
        38.0,
        40.0,
        44.0,
        48.0,
        56.0,
        64.0,
        84.0,
        88.0,
        100.0,
        112.0,
        118.0,
        120.0,
      ];
      final seen = <double>{};
      for (final dpr in [2.0, 2.75, 3.0]) {
        for (final tier in CoverQuality.values) {
          for (final size in sizes) {
            final raw = size * dpr * tier.multiplier;
            final px = snapCoverRequestPx(raw);
            expect(
              px,
              greaterThanOrEqualTo(raw),
              reason: '$size@$dpr x${tier.multiplier}: 不能小于所需像素',
            );
            expect(
              px,
              lessThanOrEqualTo(math.max(raw * 1.5, kCoverRequestTiers.first)),
              reason: '$size@$dpr x${tier.multiplier}: 向上吸附最多 1.5 倍',
            );
            expect(kCoverRequestTiers, contains(px));
            seen.add(px);
          }
        }
      }
      // 改前这 189 组会算出三十多种像素值(每个都是独立 URL); 档位表只有 10 档
      expect(seen.length, lessThanOrEqualTo(kCoverRequestTiers.length));
      expect(kCoverRequestTiers.length, 10);
    });

    test('snapCoverRequestPx: 非有限值返回 0, 极大/极小回到首末档', () {
      expect(snapCoverRequestPx(double.infinity), 0);
      expect(snapCoverRequestPx(double.nan), 0);
      expect(snapCoverRequestPx(-10), 64);
      expect(snapCoverRequestPx(0), 64);
      expect(snapCoverRequestPx(1e6), 1600);
    });

    testWidgets('省流 0.75x / 超清 2x, 相对标准单调', (tester) async {
      final saver = await pxAt(
        tester,
        dpr: 3,
        size: 100,
        quality: CoverQuality.dataSaver,
      );
      final std = await pxAt(
        tester,
        dpr: 3,
        size: 100,
        quality: CoverQuality.standard,
      );
      final ultra = await pxAt(
        tester,
        dpr: 3,
        size: 100,
        quality: CoverQuality.ultra,
      );
      expect(saver, 256, reason: '225 → 256');
      expect(std, 384, reason: '300 → 384');
      expect(ultra, 768, reason: '600 → 768');
      expect(saver < std && std < ultra, isTrue);
    });

    testWidgets('上下限: 最小一档 64, 最大 1600', (tester) async {
      expect(await pxAt(tester, dpr: 1, size: 8), 64);
      expect(
        await pxAt(tester, dpr: 4, size: 1200, quality: CoverQuality.ultra),
        1600,
      );
    });

    test('neteaseThumbUrl 把像素写进 param', () {
      const url = 'https://p1.music.126.net/a/b.jpg';
      expect(
        neteaseThumbUrl(url, width: 132, height: 132),
        '$url?param=132y132',
      );
      expect(
        neteaseThumbUrl('$url?x=1', width: 60, height: 60),
        '$url?x=1&param=60y60',
      );
      expect(
        neteaseThumbUrl(url, width: double.infinity),
        url,
        reason: '全宽不算 param',
      );
    });
  });

  // S2(2026-11-28 缓存审计): 首档缩略失败时先退"次一档缩略", 而不是直接拉原图 ——
  // 否则一张 1080 的缩略被 CDN 403, 整屏就开始拉 1–2MB 的原图。
  test('S2: 降级链先降档再退原图', () {
    const url = 'https://p1.music.126.net/a/b.jpg';
    final square = imageCandidates(url, width: 400, height: 400);
    expect(square[0], '$url?param=400y400');
    expect(square[1], '$url?param=200y200', reason: '第二档应为次一档缩略');
    expect(square[2], url, reason: '原图必须排在两档缩略之后');

    final rect = sizedImageCandidates(url, widthPx: 1000, heightPx: 500);
    expect(rect[0], '$url?param=1000y500');
    expect(rect[1], '$url?param=500y250', reason: '矩形链的次一档要保持宽高比');
    expect(rect[2], url);

    // 没有有效边长时不会多出"降档"候选(全宽图片走这条):
    // 只剩 https 原图 + http 原图两级协议降级
    expect(imageCandidates(url), <String>[
      url,
      'http://p1.music.126.net/a/b.jpg',
    ]);
  });

  group('CoverArt 组件级: 真正请求的 URL 像素', () {
    Future<String?> renderedUrl(WidgetTester tester, double dpr) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(devicePixelRatio: dpr),
            child: const Center(
              child: CoverArt(
                url: 'https://p3.music.126.net/a/b.jpg',
                size: 44,
              ),
            ),
          ),
        ),
      );
      final images = find.byType(Image).evaluate().toList();
      if (images.isEmpty) return null;
      return (images.first.widget as Image).image.toString();
    }

    testWidgets('44dp @3x 标准档 -> 请求 192px(132 向上吸附)', (tester) async {
      AppSettings.instance.coverQuality = CoverQuality.standard;
      final url = await renderedUrl(tester, 3);
      expect(url, isNotNull);
      expect(url!, contains('param=192y192'));
    });

    testWidgets('切到超清后同一个封面改请求 384px(不重启)', (tester) async {
      AppSettings.instance.coverQuality = CoverQuality.standard;
      await renderedUrl(tester, 3);
      AppSettings.instance.coverQuality = CoverQuality.ultra;
      await tester.pump();
      final images = find.byType(Image).evaluate().toList();
      final url = (images.first.widget as Image).image.toString();
      expect(url, contains('param=384y384'), reason: '44*3*2 = 264 → 384');
    });
  });

  group('档位持久化', () {
    test('id 往返 + 未知值回落标准', () {
      for (final tier in CoverQuality.values) {
        expect(CoverQualityX.fromId(tier.id), tier);
      }
      expect(CoverQualityX.fromId('nope'), CoverQuality.standard);
      expect(CoverQualityX.fromId(null), CoverQuality.standard);
    });

    test('写盘后读回: coverQuality 跟着走', () async {
      final dir = Directory.systemTemp.createTempSync('minincm-cover');
      addTearDown(() => dir.deleteSync(recursive: true));
      final settings = AppSettings.instance;
      await settings.load(dir.path);
      await settings.update(
        coverQuality: CoverQuality.ultra,
        showHotSearch: true,
      );
      final raw = jsonDecode(
        File('${dir.path}/settings.json').readAsStringSync(),
      ) as Map;
      expect(raw['coverQuality'], 'ultra');

      // 读回(同一个 dataDir)
      settings.coverQuality = CoverQuality.dataSaver; // 先污染成别的值
      await settings.load(dir.path);
      expect(settings.coverQuality, CoverQuality.ultra);
    });
  });

  group('设置面板 UI', () {
    testWidgets('三档都列出来, 点「超清」写设置并关闭面板', (tester) async {
      AppSettings.instance.coverQuality = CoverQuality.standard;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showCoverQualitySheet(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      for (final tier in CoverQuality.values) {
        expect(find.text(tier.label), findsOneWidget);
      }
      expect(find.text(CoverQuality.standard.hint), findsOneWidget);

      await tester.tap(find.text('超清'));
      await tester.pumpAndSettle();
      expect(AppSettings.instance.coverQuality, CoverQuality.ultra);
      expect(find.text('省流'), findsNothing, reason: '选完面板应关闭');
    });
  });

  group('全屏看图: 保存原图', () {
    Future<void> openViewer(
      WidgetTester tester, {
      required Future<Uint8List> Function(String) fetch,
      required Future<String> Function(Uint8List, {required String filename})
      save,
      List<String> urls = const ['http://p3.music.126.net/a/cover.jpg'],
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showImageViewer(
                    context,
                    urls: urls,
                    fetchOverride: fetch,
                    saveOverride: save,
                  ),
                  child: const Text('view'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('view'));
      await tester.pump();
    }

    testWidgets('点下载: 取原图字节并保存, 文件名带扩展名', (tester) async {
      final fetched = <String>[];
      final saved = <String, int>{};
      await openViewer(
        tester,
        fetch: (url) async {
          fetched.add(url);
          return Uint8List.fromList(List<int>.filled(2048, 7));
        },
        save: (bytes, {required String filename}) async {
          saved[filename] = bytes.length;
          return '/tmp/$filename';
        },
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('保存原图'), findsOneWidget);
      await tester.tap(find.byTooltip('保存原图'));
      await tester.pumpAndSettle();

      expect(fetched, [
        'https://p3.music.126.net/a/cover.jpg',
      ], reason: 'http 直链要升级成 https');
      expect(saved.length, 1);
      final name = saved.keys.first;
      expect(name.endsWith('.jpg'), isTrue);
      expect(saved[name], 2048, reason: '存的是原图字节(不是缩略图)');
      expect(find.textContaining('原图已保存'), findsOneWidget);
    });

    testWidgets('取图失败: 提示保存失败, 不抛异常', (tester) async {
      await openViewer(
        tester,
        fetch: (url) async => throw const SocketException('boom'),
        save: (bytes, {required String filename}) async => '/tmp/$filename',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('保存原图'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存失败'), findsOneWidget);
    });

    testWidgets('关闭按钮直接退出, 多图显示序号', (tester) async {
      await openViewer(
        tester,
        fetch: (url) async => Uint8List(0),
        save: (bytes, {required String filename}) async => filename,
        urls: const [
          'https://p3.music.126.net/a/1.jpg',
          'https://p3.music.126.net/a/2.jpg',
        ],
      );
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭图片'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('保存原图'), findsNothing);
    });
  });

  group('banner 跟随档位(不再是固定 170y170)', () {
    Future<String?> bannerUrl(WidgetTester tester, double dpr) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(devicePixelRatio: dpr),
            child: const Center(
              child: SizedBox(
                width: 360,
                child: ProfileBannerImage(
                  url: 'https://p3.music.126.net/a/b.jpg',
                ),
              ),
            ),
          ),
        ),
      );
      final images = find.byType(Image).evaluate().toList();
      if (images.isEmpty) return null;
      return (images.first.widget as Image).image.toString();
    }

    testWidgets('省流 540y330 / 标准 720y440 / 超清 1080y660(等比 clamp)', (
      tester,
    ) async {
      for (final (tier, expected) in [
        (CoverQuality.dataSaver, 'param=540y330'),
        (CoverQuality.standard, 'param=720y440'),
        (CoverQuality.ultra, 'param=1080y660'),
      ]) {
        AppSettings.instance.coverQuality = tier;
        final url = await bannerUrl(tester, 2);
        expect(url, isNotNull, reason: tier.label);
        expect(url!, contains(expected), reason: tier.label);
        expect(url, isNot(contains('170y170')), reason: '旧 bug: 方图 170px');
      }
    });
  });

  testWidgets('300dp + 1.25 字号: 档位面板不溢出且三档可见', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    AppSettings.instance.coverQuality = CoverQuality.standard;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.25)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showCoverQualitySheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    for (final tier in CoverQuality.values) {
      expect(find.text(tier.label), findsOneWidget);
    }
  });
}

/// 窄屏 + 大字号回归宿主: 300dp 宽 + 1.25 字号(builder 层注入, 对弹层也生效).
Future<void> pumpNarrow(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(300, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.25)),
        child: child!,
      ),
      home: home,
    ),
  );
}
