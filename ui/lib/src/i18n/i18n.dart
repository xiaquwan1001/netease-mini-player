// 界面文案的中/英切换（唯一实现，UI 代码里只调 [tr] / [trArgs]）。
//
// 设计口径（2026-12-08，AppImage 目录收录请求：非中文系统默认英文）:
//   · **中文原文就是查表键**：源码里写 `tr('播放')`，英文表 [kEnStrings] 用同一串中文做键。
//     好处是改英文不用动调用点、漏翻时自动回落到中文（不会出现 `?? key` 的空文案），
//     代价是中文原文一旦改写，英文表的键要跟着改 —— 由 `test/i18n_coverage_test.dart`
//     机械守着（源码里每个中文键都必须在表里或显式列入白名单）。
//   · 语言选择：设置项 [AppLanguage] > 环境变量 `NCM_LANG`（桌面冒烟/测试用）> 测试进程默认中文
//     > 系统语言（`zh*` 用中文，其余一律英文）。见 [I18n.configure] / [I18n.resolve]。
//   · 文案表是 `const` map，切换语言不需要异步；重建由根 `MaterialApp` 的 key（语言码）
//     触发 —— 见 app_shell.dart 的注释（否则 const 子树会留着旧语言）。
//   · 只有**界面文案**走这里：歌词/歌名/评论等用户内容、以及 Rust 侧给的错误 detail 不翻。
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter/widgets.dart' show Locale, WidgetsBinding;

import 'strings_en.dart';

/// 界面语言偏好（持久化值 = [id]）。
enum AppLanguage {
  /// 跟随系统（`zh*` → 中文，其余 → 英文）
  system,

  /// 强制中文
  zh,

  /// 强制英文
  en;

  /// 持久化用的稳定名字（不要改：改了老配置读不回来）
  String get id => name;

  /// 设置页的分段标题（本身也可能被翻译，所以走 tr 的口径由调用点决定）
  static AppLanguage fromId(String? raw) => switch (raw) {
    'zh' => AppLanguage.zh,
    'en' => AppLanguage.en,
    _ => AppLanguage.system,
  };
}

/// 语言解析与查表的唯一入口（状态是进程级的：设置面板改一次，全树跟着换）。
class I18n {
  I18n._();

  /// 当前生效的语言码：`'zh'` 或 `'en'`。
  ///
  /// 值变化时通知（根 MaterialApp 用它的 key 重建整棵树，见 app_shell.dart）。
  static final ValueNotifier<String> languageCode = ValueNotifier<String>('zh');

  static String _preference = AppLanguage.system.id;

  /// 由 [AppSettings] 在读取/写入 `language` 时调用（唯一写点，别从别处改）。
  static void configure(String preference) {
    _preference = AppLanguage.fromId(preference).id;
    final next = resolve();
    if (languageCode.value != next) languageCode.value = next;
  }

  /// 测试用：直接钉死当前语言（不走设置/系统语言），[reset] 回到自动解析。
  @visibleForTesting
  static void debugSetLanguage(String? code) {
    _debugCode = code;
    configure(_preference);
  }

  static String? _debugCode;

  static bool get isEnglish => languageCode.value == 'en';

  /// 当前语言对应的 `Locale`（显式交给 `MaterialApp.locale`，让 Material 自带文案
  /// 与我们的查表口径完全一致）。
  static Locale get materialLocale => Locale(languageCode.value);

  /// 生效语言码的解析顺序（每次调用都重算，进程内很快）。
  static String resolve() {
    if (_debugCode != null) return _debugCode!;
    List<Locale> locales;
    try {
      locales = WidgetsBinding.instance.platformDispatcher.locales;
    } catch (_) {
      // 还没有 binding（纯 Dart 单测）：按中文处理，与既有用例口径一致
      locales = const <Locale>[];
    }
    return resolveWith(
      preference: _preference,
      env: _env('NCM_LANG'),
      isTest: _env('FLUTTER_TEST') == 'true',
      locales: locales,
    );
  }

  /// [resolve] 的纯函数内核（判定顺序可单测，见 `test/i18n_test.dart`）。
  ///
  /// 顺序: 显式设置(zh/en) > `NCM_LANG` 环境变量 > `flutter test` 进程默认中文
  /// > 系统语言(`zh*` ⇒ 中文, 其余一律英文, 空列表兜底中文)。
  @visibleForTesting
  static String resolveWith({
    required String preference,
    String? env,
    bool isTest = false,
    required List<Locale> locales,
  }) {
    if (preference == AppLanguage.zh.id || preference == AppLanguage.en.id) {
      return preference;
    }
    if (env != null && env.isNotEmpty) {
      return env.toLowerCase().startsWith('zh') ? 'zh' : 'en';
    }
    // `flutter test` 的 locale 是 en_US；现有用例与金图都按中文断言，
    // 所以测试进程默认中文（要测英文的用例自己 debugSetLanguage('en')）。
    if (isTest) return 'zh';
    if (locales.isEmpty) return 'zh';
    return locales.first.languageCode.toLowerCase() == 'zh' ? 'zh' : 'en';
  }

  static String? _env(String key) {
    try {
      return Platform.environment[key];
    } catch (_) {
      return null;
    }
  }
}

/// 单条界面文案：英文生效时查表，查不到（或中文生效）原样返回中文。
String tr(String zh) => I18n.isEnglish ? (kEnStrings[zh] ?? zh) : zh;

/// 带插值的界面文案：源码里写成 `trArgs('已保存到 {0}', [path])`。
///
/// 占位符固定是 `{0}`、`{1}`…（顺序与 args 一致；同一个占位符可重复出现）。
/// 英文表里的值是复数对时写作 `单数|复数`（例：`'{0} track|{0} tracks'`），
/// 取 [args] 里第一个 num 决定用哪一支（这类文案都只有一个数量参数）。
String trArgs(String zh, List<Object?> args) {
  if (!I18n.isEnglish) return _fill(zh, args);
  var value = kEnStrings[zh];
  if (value == null) return _fill(zh, args);
  final bar = value.indexOf('|');
  if (bar > 0) {
    final one = value.substring(0, bar);
    final many = value.substring(bar + 1);
    final count = args.whereType<num>().isEmpty
        ? null
        : args.whereType<num>().first;
    value = (count == 1) ? one : many;
  }
  return _fill(value, args);
}

String _fill(String template, List<Object?> args) {
  var out = template;
  for (var i = 0; i < args.length; i++) {
    out = out.replaceAll('{$i}', '${args[i]}');
  }
  return out;
}
