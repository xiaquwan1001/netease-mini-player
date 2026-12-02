// 自适应留白 helper 的纯函数回归(2026-12-02, 设计稿 `.pi/plans/adaptive-metrics-20261202.md`)。
//
// 只喂 MediaQueryData, 不 pump widget —— AppMetrics.fromMediaQuery 就是为了这一步存在的。
// 盯四件事:
//  1. **锚点锁**: 800dp 及以下(含 22 张 golden 的 360x800 / 300x640 / 1280x720)呼吸量
//     必须逐字段等于旧常量 8 / 24 / 16, 否则 golden 会重出;
//  2. 曲线随屏高**单调不减**且被 clamp 封顶(4K 竖屏也不会半屏空白);
//  3. sheetHeightFor 三段夹取: 内容驱动 → 比例上限 → 可用高, **永远不超屏、不超比例上限**,
//     且对内容高单调;
//  4. 系统字号 / 键盘 / 3 键导航 / NaN / 无限高这些非理想输入的保守口径。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:minincm/src/layout.dart';

/// 交付要求覆盖的五组视口(前四组来自设计稿 ① 的量化表, 第五组是 golden 窄屏基准)。
const Map<String, Size> _sizes = {
  '362x797 (ELS-AN00 真机)': Size(362, 797),
  '411x914 (Pixel 类)': Size(411, 914),
  '800x1280 (10 寸平板)': Size(800, 1280),
  '1280x720 (桌面窗口)': Size(1280, 720),
  '360x640 (窄屏 golden)': Size(360, 640),
};

AppMetrics _metrics(
  Size size, {
  TextScaler textScaler = TextScaler.noScaling,
  EdgeInsets viewPadding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) => AppMetrics.fromMediaQuery(
  MediaQueryData(
    size: size,
    textScaler: textScaler,
    viewPadding: viewPadding,
    viewInsets: viewInsets,
  ),
);

/// 6 首队列的内容高: 标题区 53 + 列表底部 8 + 6 × 行高(见 play_queue_sheet 的算式)。
double _queueContent(int songs, double rowExtent) => 53 + 8 + songs * rowExtent;

void main() {
  group('锚点锁(1.0 字号 + <= 800dp 屏高 = 旧常量, golden 零重出)', () {
    test('360x800 / 300x640 / 1280x720 的呼吸量与旧常量逐字段相等', () {
      for (final size in const [
        Size(360, 800),
        Size(300, 640),
        Size(1280, 720),
      ]) {
        final m = _metrics(size);
        expect(m.pageTopInset, 8, reason: '$size 顶部留白必须仍是 8');
        expect(
          m.listBottomBreathing,
          kListBottomBreathing,
          reason: '$size 底部呼吸量',
        );
        expect(m.sectionGap, kSectionGap, reason: '$size 区块间距');
        // 反向护栏: pageInsets / gridInsets 与两个老常量逐字段相等
        expect(
          m.pageInsets,
          kPageInsets,
          reason: '$size 页面 padding 必须等于 kPageInsets',
        );
        expect(
          m.gridInsets,
          kGridInsets,
          reason: '$size 网格 padding 必须等于 kGridInsets',
        );
      }
    });

    test('800dp 边上不跳变(799 / 800 / 801 的呼吸量连续)', () {
      double breathing(double h) => _metrics(Size(360, h)).listBottomBreathing;
      expect(breathing(799), 24);
      expect(breathing(800), 24);
      expect(breathing(801), 24, reason: 'sqrt 曲线在锚点处斜率为 0, 801 仍是 24');
      expect(breathing(0), 24, reason: '零高/异常高度退回锚点, 不缩');
    });
  });

  group('曲线: 亚线性 + 单向 + clamp', () {
    test('五组视口的呼吸量(按屏高单调不减, 值来自 sqrt(1, H/800))', () {
      final ordered = [..._sizes.values]
        ..sort((a, b) => a.height.compareTo(b.height));
      var previous = 0.0;
      for (final size in ordered) {
        final m = _metrics(size);
        expect(
          m.listBottomBreathing,
          greaterThanOrEqualTo(previous),
          reason: '$size 的底部呼吸量不该比更矮的屏小',
        );
        previous = m.listBottomBreathing;
      }
      // 表: 797/914/1280/720/640 ⇒ 24 / 26 / 30 / 24 / 24
      expect(_metrics(const Size(362, 797)).listBottomBreathing, 24);
      expect(_metrics(const Size(411, 914)).listBottomBreathing, 26);
      expect(_metrics(const Size(800, 1280)).listBottomBreathing, 30);
      expect(_metrics(const Size(1280, 720)).listBottomBreathing, 24);
      expect(_metrics(const Size(360, 640)).listBottomBreathing, 24);
      expect(_metrics(const Size(800, 1280)).pageTopInset, 10);
      expect(_metrics(const Size(800, 1280)).sectionGap, 20);
      expect(_metrics(const Size(411, 914)).sectionGap, 17);
    });

    test('screenAvailHeight 再高也被 clamps 封顶(4K 竖屏不会半屏空白)', () {
      final h4k = _metrics(const Size(2160, 3840));
      expect(h4k.listBottomBreathing, 40, reason: 'breathing 上限 40');
      expect(h4k.pageTopInset, 16, reason: '顶留白上限 16');
      expect(h4k.sectionGap, 24, reason: '区块间距上限 24');
    });

    test('无限高/NaN 尺寸不抛异常(NaN 退回锚点几何)', () {
      final infinite = _metrics(const Size(double.infinity, double.infinity));
      expect(infinite.listBottomBreathing, 40);
      expect(infinite.pageInsets.left, kPagePadding);
      expect(infinite.sheetHeightFor(contentHeight: 349), 349);

      final nan = _metrics(const Size(double.nan, double.nan));
      expect(nan.pageTopInset, 8);
      expect(nan.listBottomBreathing, kListBottomBreathing);
      expect(
        nan.tier,
        LayoutTier.compact,
        reason: '与 layoutTierFor 的 NaN 口径同源',
      );
      expect(
        nan.sheetHeightFor(contentHeight: 349),
        349,
        reason: 'NaN 尺寸按锚点 800 算, 内容驱动的高度照常给出(不是 0)',
      );
    });
  });

  group('sheetHeightFor: 内容驱动 → 比例上限 → 可用高', () {
    test('6 首队列: 五组视口全等于内容高(旧 0.6H 的空白黑带清零)', () {
      for (final entry in _sizes.entries) {
        final m = _metrics(entry.value);
        final extent = m.rowExtent(kQueueRowExtent);
        final content = _queueContent(6, extent);
        final h = m.sheetHeightFor(contentHeight: content);
        expect(
          h,
          closeTo(content, 0.001),
          reason: '${entry.key}: 内容驱动应精确贴合内容高',
        );
        expect(
          h,
          lessThanOrEqualTo(0.6 * entry.value.height + 0.001),
          reason: '${entry.key}: 只允许比旧的 0.6 屏高更矮',
        );
      }
    });

    test('长队列(34 首)几何零变化: 仍是 0.6 屏高', () {
      for (final entry in _sizes.entries) {
        final m = _metrics(entry.value);
        final content = _queueContent(34, m.rowExtent(kQueueRowExtent));
        expect(
          m.sheetHeightFor(contentHeight: content),
          closeTo(0.6 * entry.value.height, 0.001),
          reason: '${entry.key}: 内容超过比例上限时与改动前逐 dp 相同',
        );
      }
    });

    test('对内容高单调不减, 且永远不超过可用高/比例上限', () {
      for (final entry in _sizes.entries) {
        for (final scaler in const [1.0, 1.625]) {
          final m = _metrics(
            entry.value,
            textScaler: TextScaler.linear(scaler),
          );
          var previous = -1.0;
          for (final content in const [
            0.0,
            100.0,
            240.0,
            349.0,
            900.0,
            4000.0,
          ]) {
            final h = m.sheetHeightFor(contentHeight: content);
            expect(
              h,
              greaterThanOrEqualTo(previous),
              reason: '${entry.key}@$scaler: 内容更高时面板不该变矮',
            );
            expect(
              h,
              lessThanOrEqualTo(m.sheetAvailHeight + 0.001),
              reason: '${entry.key}@$scaler: 不许超过可用高',
            );
            expect(
              h,
              lessThanOrEqualTo(0.6 * entry.value.height + 0.001),
              reason: '${entry.key}@$scaler: 不许超过 0.6 屏的比例上限',
            );
            previous = h;
          }
        }
      }
    });

    test('横屏手机(780x360)+ 大字号不溢出: 被可用高/比例上限夹住', () {
      final m = _metrics(
        const Size(780, 360),
        textScaler: const TextScaler.linear(1.625),
      );
      final content = _queueContent(6, m.rowExtent(kQueueRowExtent));
      final h = m.sheetHeightFor(contentHeight: content);
      expect(h, closeTo(216, 0.001), reason: '0.6 × 360 = 216, 内容 529 被比例上限夹住');
      expect(h, lessThanOrEqualTo(m.sheetAvailHeight), reason: '不超过可用高(312)');
    });

    test('内容低估时用 minHeight 兜底, 但兜底也不越比例上限与可用高', () {
      final m = _metrics(const Size(362, 797));
      expect(
        m.sheetHeightFor(contentHeight: 0, minHeight: 160),
        160,
        reason: '空队列/单首也不能被压成一条缝',
      );
      final tiny = _metrics(const Size(362, 300));
      expect(
        tiny.sheetHeightFor(contentHeight: 0, minHeight: 240),
        closeTo(180, 0.001),
        reason: '300dp 高的窗口上 240 的兜底被比例上限(0.6×300)夹住',
      );
    });

    test('内容高算不出来(infinity)= min(比例上限, 可用高)', () {
      for (final entry in _sizes.entries) {
        for (final ratio in const [0.6, 0.75]) {
          final m = _metrics(entry.value);
          expect(
            m.sheetHeightFor(contentHeight: double.infinity, ratio: ratio),
            closeTo(
              [
                ratio * entry.value.height,
                m.sheetAvailHeight,
              ].reduce((a, b) => a < b ? a : b),
              0.001,
            ),
            reason: '${entry.key}@$ratio: 未知内容高时退回旧比例上限, 再被可用高夹住',
          );
        }
      }
    });

    test('键盘 / 3 键导航 / 大字号三组非理想输入', () {
      // 键盘 300 @800: 评论面板旧口径 0.75H − 键盘 = 300
      final keyboard = _metrics(
        const Size(400, 800),
        viewInsets: const EdgeInsets.only(bottom: 300),
      );
      expect(
        keyboard.sheetHeightFor(
          contentHeight: double.infinity,
          ratio: 0.75,
          minHeight: 200,
        ),
        300,
        reason: '键盘避让口径与改动前逐 dp 相同',
      );
      // 3 键导航(底部 48 安全区)@800: 可用高 = 800 − 48 − 48 = 704
      final navBar = _metrics(
        const Size(400, 800),
        viewPadding: const EdgeInsets.only(bottom: 48),
      );
      expect(navBar.sheetAvailHeight, 704);
      expect(
        navBar.sheetHeightFor(contentHeight: double.infinity, ratio: 0.75),
        600,
        reason: '0.75 × 800 = 600, 3 键导航下可用高 704 仍够, 故与改动前相同',
      );
      // 1.625 字号: 行高按 textScaler 放大(内容高必须用这个数, 不能用基准 48)
      final big = _metrics(
        const Size(362, 797),
        textScaler: const TextScaler.linear(1.625),
      );
      expect(big.rowExtent(kQueueRowExtent), closeTo(78, 0.001));
      expect(
        big.sheetHeightFor(
          contentHeight: _queueContent(6, big.rowExtent(kQueueRowExtent)),
        ),
        closeTo(478.2, 0.001),
        reason: '1.625 字号下 6 首的内容高(529)超过 0.6 屏高 ⇒ 退回比例上限, 不会竖溢',
      );
    });
  });

  group('其它口径', () {
    test('rowExtent 与 rowExtentFor 同一口径(基准 × 字号, 上限 2 倍)', () {
      for (final scaler in const [1.0, 1.3, 1.625, 3.0]) {
        final m = _metrics(
          const Size(360, 800),
          textScaler: TextScaler.linear(scaler),
        );
        expect(m.rowExtent(kRowExtent), kRowExtent * scaler.clamp(1.0, 2.0));
        expect(
          m.rowExtent(kQueueRowExtent),
          kQueueRowExtent * scaler.clamp(1.0, 2.0),
        );
      }
    });

    test('tier 复用 layoutTierFor(不新增宽度阈值)', () {
      expect(_metrics(const Size(362, 797)).tier, LayoutTier.compact);
      expect(_metrics(const Size(800, 1280)).tier, LayoutTier.medium);
      expect(_metrics(const Size(1280, 720)).tier, LayoutTier.wide);
    });
  });
}
