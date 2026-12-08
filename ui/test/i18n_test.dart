// 界面语言解析与查表的单元测试（口径见 lib/src/i18n/i18n.dart 的头注释）。
//
// 这里只测**判据**：语言怎么选、查不到怎么回落、占位符/复数怎么填。
// 覆盖率（每个中文键都有英文）在 i18n_coverage_test.dart 里机械守着。
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/i18n/i18n.dart';

void main() {
  tearDown(() {
    I18n.debugSetLanguage(null);
    I18n.configure(AppLanguage.system.id);
  });

  test('测试进程默认中文（金图与既有用例都按中文断言）', () {
    expect(I18n.languageCode.value, 'zh');
    expect(I18n.isEnglish, isFalse);
    expect(tr('播放'), '播放');
  });

  test('显式选英文后查表生效，查不到的键回落到中文（不会变成空文案）', () {
    I18n.configure(AppLanguage.en.id);
    expect(I18n.languageCode.value, 'en');
    expect(I18n.isEnglish, isTrue);
    expect(tr('播放'), 'Play');
    // 故意不存在的键: 原样返回中文
    expect(tr('这个词表里没有'), '这个词表里没有');
  });

  test('切回中文后立刻恢复中文（拿同一份表，不做缓存）', () {
    I18n.configure(AppLanguage.en.id);
    expect(tr('取消'), 'Cancel');
    I18n.configure(AppLanguage.zh.id);
    expect(I18n.languageCode.value, 'zh');
    expect(tr('取消'), '取消');
  });

  test('未知的持久化值按「跟随系统」处理（老配置/手工改坏都不炸）', () {
    I18n.configure('klingon');
    expect(I18n.languageCode.value, I18n.resolve());
    expect(AppLanguage.fromId('klingon'), AppLanguage.system);
    expect(AppLanguage.fromId(null), AppLanguage.system);
    expect(AppLanguage.fromId('en'), AppLanguage.en);
  });

  test('语言 notifier 只在语言码真的变化时通知', () {
    var hits = 0;
    void listener() => hits++;
    I18n.languageCode.addListener(listener);
    addTearDown(() => I18n.languageCode.removeListener(listener));

    I18n.configure(AppLanguage.zh.id); // 已经是 zh
    expect(hits, 0);
    I18n.configure(AppLanguage.en.id);
    expect(hits, 1);
    I18n.configure(AppLanguage.en.id); // 再设一次同值
    expect(hits, 1);
  });

  test('trArgs 填占位符，中文与英文两侧都按同一份模板', () {
    expect(trArgs('已保存到 {0}', ['/tmp/a.png']), '已保存到 /tmp/a.png');
    I18n.configure(AppLanguage.en.id);
    expect(trArgs('已保存到 {0}', ['/tmp/a.png']), 'Saved to /tmp/a.png');
    expect(
      trArgs('{0} 个专辑 · {1} 首歌曲', [3, 42]),
      '3 albums · 42 songs',
      reason: '多占位符要按顺序填，单位跟着英文走',
    );
  });

  test('数量文案的「单数|复数」按第一个数字选一支', () {
    I18n.configure(AppLanguage.en.id);
    expect(trArgs('共 {0} 首', [1]), 'Total 1 song');
    expect(trArgs('共 {0} 首', [2]), 'Total 2 songs');
    expect(trArgs('共 {0} 首', [0]), 'Total 0 songs');
  });

  test('同一条文案在中文侧不需要进英文表也不出错', () {
    I18n.configure(AppLanguage.zh.id);
    expect(trArgs('共 {0} 首', [1]), '共 1 首');
  });

  // 回归: 两个选项表曾是 `static final` 且值里调 tr(), 首次访问就把当时语言钉死 ——
  // 应用内切到英文后下拉文字不再跟随(2026-12-08 CLOSE-KEY-SPLIT §6a)。
  test('设置项选项文字跟着语言切，不是首次访问就钉死', () {
    I18n.debugSetLanguage('zh');
    expect(AppSettings.fadeOptions[0], '关闭');
    expect(AppSettings.lyricSourceOptions['amll'], 'AMLL 优先');

    I18n.debugSetLanguage('en');
    expect(AppSettings.fadeOptions[0], 'Off');
    expect(AppSettings.lyricSourceOptions['amll'], 'Prefer AMLL');
  });

  group('resolveWith: 语言判定的纯函数口径', () {
    String r({
      String preference = 'system',
      String? env,
      bool isTest = false,
      List<Locale> locales = const <Locale>[],
    }) => I18n.resolveWith(
      preference: preference,
      env: env,
      isTest: isTest,
      locales: locales,
    );

    test('显式设置优先于环境变量与系统语言', () {
      expect(
        r(preference: 'en', env: 'zh_CN', locales: const [Locale('zh')]),
        'en',
      );
      expect(
        r(preference: 'zh', env: 'en_US', locales: const [Locale('en')]),
        'zh',
      );
    });

    test('NCM_LANG 覆盖系统语言（桌面冒烟用）', () {
      expect(r(env: 'en_US', locales: const [Locale('zh', 'CN')]), 'en');
      expect(r(env: 'zh_TW', locales: const [Locale('en', 'US')]), 'zh');
      expect(r(env: '', locales: const [Locale('en', 'US')]), 'en');
    });

    test('测试进程默认中文（金图/既有断言的口径）', () {
      expect(r(isTest: true, locales: const [Locale('en', 'US')]), 'zh');
    });

    test('非中文系统 ⇒ 英文；中文系统（含 zh_TW/zh_HK）⇒ 中文', () {
      expect(r(locales: const [Locale('en', 'US')]), 'en');
      expect(r(locales: const [Locale('de')]), 'en');
      expect(r(locales: const [Locale('ja', 'JP')]), 'en');
      expect(r(locales: const [Locale('zh', 'CN')]), 'zh');
      expect(r(locales: const [Locale('zh', 'TW')]), 'zh');
      expect(r(locales: const [Locale('zh', 'HK')]), 'zh');
    });

    test('拿不到系统语言时兜底中文（不会突然变英文）', () {
      expect(r(), 'zh');
    });
  });
}
