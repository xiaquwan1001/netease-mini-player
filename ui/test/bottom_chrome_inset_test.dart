// 底部导航栏高度 / 系统手势区归属的纯函数回归(2026-12-03 用户口径:
// 「底部导航栏高度适当缩减 + 手势区留白过大导致播放条悬浮」)。
//
// 口径全在 lib/src/layout.dart:
//   · kBottomNavHeight = 64(Material 3 默认 80, 图标+文字点击目标仍 >= 48);
//   · bottomChromeInset(手势 inset) = min(inset, 4) —— 手势条不与导航点击冲突;
//   · bottomChromeInset(三键导航 inset, >= 32) = 整条让出 —— 那是 48dp 实体按钮区。
//
// 只喂数字, 不 pump widget(实际渲染口径见 bottom_chrome_padding_test.dart)。
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/layout.dart';

void main() {
  group('bottomChromeInset: 手势机只留视觉呼吸', () {
    test('典型手势条 24 ⇒ 4(旧值 8, 用户要求导航贴住屏幕底边)', () {
      expect(bottomChromeInset(24), kBottomNavGestureInsetCap);
    });

    test('其它手势条读数(16 / 20 / 28)一律夹到 4', () {
      for (final inset in <double>[16, 20, 28, 31]) {
        expect(
          bottomChromeInset(inset),
          kBottomNavGestureInsetCap,
          reason: '$inset 是手势条读数, 只该让出 4dp 呼吸',
        );
      }
    });

    test('小于上限的 inset 原样让(3 ⇒ 3), 大于上限的一律夹到 4(5 ⇒ 4)', () {
      expect(bottomChromeInset(5), kBottomNavGestureInsetCap);
      expect(bottomChromeInset(3), 3);
    });
  });

  group('bottomChromeInset: 三键导航整条让出(实体按钮, 压进去就点不到)', () {
    test('三键导航 48 ⇒ 48', () {
      expect(bottomChromeInset(48), 48);
    });

    test('分界值 32 算三键导航(>=)', () {
      expect(bottomChromeInset(32), 32);
      expect(bottomChromeInset(31), kBottomNavGestureInsetCap);
    });
  });

  group('bottomChromeInset: 非理想输入', () {
    test('0 / 负值 / NaN ⇒ 0(没有系统 inset)', () {
      expect(bottomChromeInset(0), 0);
      expect(bottomChromeInset(-10), 0);
      expect(bottomChromeInset(double.nan), 0);
    });

    test('无限大 ⇒ 手势上限(不能因为错误的 MediaQuery 把导航挤出屏幕)', () {
      expect(bottomChromeInset(double.infinity), kBottomNavGestureInsetCap);
    });
  });

  group('kBottomNavHeight: 缩了高度但触控不回退', () {
    test('比 Material 3 默认 80 矮, 但仍 >= 48 的触控下限', () {
      // 48 是 Material 的最小点击目标; 80 是 NavigationBar 的默认内容高。
      expect(kBottomNavHeight, greaterThanOrEqualTo(48));
      expect(kBottomNavHeight, lessThan(80));
      // 与需求口径「约 60~64」锁在一起: 再矮会在 1.3 倍字号下把标签贴到边
      expect(kBottomNavHeight, inInclusiveRange(60, 64));
    });

    test('标签间距比默认 4 更紧(高度收紧后不许把呼吸量吃光)', () {
      expect(kBottomNavLabelPadding, lessThan(4));
      expect(kBottomNavLabelPadding, greaterThanOrEqualTo(0));
    });
  });
}
