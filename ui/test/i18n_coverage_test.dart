// 界面文案的「翻译覆盖率」门（2026-12-08，AppImage 目录收录要求英文界面）。
//
// 守两件事：
//   ① 源码里每一个 `tr('…')` / `trArgs('…')` 的中文键，要么在 [kEnStrings] 里，
//      要么显式列在 [kUntranslatedAllowlist]（带理由）；
//   ② 反向：表里没有源码不再使用的死键（防止改文案后表里留一堆对不上的旧串）。
//
// 键就是中文原文（见 lib/src/i18n/i18n.dart 的头注释），所以这里不需要 ARB/代码生成，
// 直接把 lib 下的源码读一遍抽出字面量比对即可 —— 口径唯一、没有第二份清单。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/i18n/strings_en.dart';

import 'i18n_allowlist.dart';

/// 从 Dart 源码里抽出所有 `tr('…')` / `trArgs('…', …)` 的**运行时**键（已解转义）。
///
/// 关键是「相邻字面量拼接」：源码里为了排版把长句写成 `'甲。\n' '乙'`，运行时键
/// 是拼好的整句 `甲。\n乙`。早先这里只取第一段字面量，于是 startup.dart 那种换行
/// 拆开的长句在源码侧抽到前半截、表里也只登了前半截 —— 两边错得一致，门禁看不出来，
/// 真机英文界面却回落中文（2026-12-08 实测：AppImage 首启「集成到应用菜单」弹窗正文）。
Set<String> extractKeys(String source) {
  final keys = <String>{};
  final call = RegExp(r'(?<![A-Za-z0-9_])(tr|trArgs)\(');
  for (final m in call.allMatches(source)) {
    final buf = StringBuffer();
    var i = _skipTrivia(source, m.end);
    var found = false;
    while (i < source.length) {
      final q = source[i];
      if (q != "'" && q != '"') break;
      found = true;
      i++;
      while (i < source.length && source[i] != q) {
        if (source[i] == '\\' && i + 1 < source.length) {
          buf.write(source.substring(i, i + 2));
          i += 2;
          continue;
        }
        buf.write(source[i]);
        i++;
      }
      i = _skipTrivia(source, i + 1); // 越过收尾引号
      // 相邻字面量拼接（也容忍显式 `+`）: '甲' '乙' ⇒ 运行时 '甲乙'
      if (i < source.length && source[i] == '+') {
        i = _skipTrivia(source, i + 1);
      }
    }
    if (!found) continue;
    keys.add(unescapeDart(buf.toString()));
  }
  return keys;
}

/// 跳过空白与注释（相邻字面量之间可能夹着换行和 `//` 说明）。
int _skipTrivia(String source, int i) {
  while (i < source.length) {
    if (' \t\r\n'.contains(source[i])) {
      i++;
      continue;
    }
    if (source.startsWith('//', i)) {
      final end = source.indexOf('\n', i);
      i = end < 0 ? source.length : end + 1;
      continue;
    }
    if (source.startsWith('/*', i)) {
      final end = source.indexOf('*/', i + 2);
      i = end < 0 ? source.length : end + 2;
      continue;
    }
    break;
  }
  return i;
}

/// Dart 转义 → 运行时字符串（只需要覆盖源码里实际出现的那些转义）。
String unescapeDart(String s) {
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c != '\\' || i + 1 >= s.length) {
      out.write(c);
      i++;
      continue;
    }
    final n = s[i + 1];
    switch (n) {
      case 'n':
        out.write('\n');
        i += 2;
      case 't':
        out.write('\t');
        i += 2;
      case 'r':
        out.write('\r');
        i += 2;
      case '\\':
        out.write(r'\');
        i += 2;
      case "'":
        out.write("'");
        i += 2;
      case '"':
        out.write('"');
        i += 2;
      case '\$':
        out.write(r'$');
        i += 2;
      case 'u':
        if (s.startsWith('{', i + 2)) {
          final end = s.indexOf('}', i + 3);
          out.writeCharCode(int.parse(s.substring(i + 3, end), radix: 16));
          i = end + 1;
        } else {
          out.writeCharCode(int.parse(s.substring(i + 2, i + 6), radix: 16));
          i += 6;
        }
      default:
        out.write(n);
        i += 2;
    }
  }
  return out.toString();
}

void main() {
  test('相邻字面量拼接按运行时整句取键（长句被换行拆开也要拼回去）', () {
    // 阴性对照: 拿旧实现（只取第一段字面量）跑这段 fixture 会得到前半截。
    const src = '''
      Text(tr(
        '当前以 AppImage 方式运行。\\n'
        '是否写入菜单入口与图标?',
      ));
    ''';
    expect(extractKeys(src), <String>{'当前以 AppImage 方式运行。\n是否写入菜单入口与图标?'});
  });

  test('每个中文 key 都有英文：源码里的键 ⊆ 表 + 白名单', () {
    final missing = <String>[];
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => !f.path.contains('/src/rust/'))
        .where((f) => !f.path.contains('/src/i18n/'));
    for (final file in files) {
      for (final key in extractKeys(file.readAsStringSync())) {
        if (kEnStrings.containsKey(key)) continue;
        if (kUntranslatedAllowlist.containsKey(key)) continue;
        missing.add('${file.path}: $key');
      }
    }
    expect(
      missing,
      isEmpty,
      reason:
          '这些界面文案还没有英文（补 kEnStrings，或进 i18n_allowlist.dart）:\n'
          '${missing.join('\n')}',
    );
  });

  test('表里没有死键：kEnStrings 的键都还在源码里用着', () {
    final used = <String>{};
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .where((f) => !f.path.contains('/src/rust/'))
        .where((f) => !f.path.contains('/src/i18n/'));
    for (final file in files) {
      used.addAll(extractKeys(file.readAsStringSync()));
    }
    final dead = kEnStrings.keys.where((k) => !used.contains(k)).toList();
    expect(
      dead,
      isEmpty,
      reason: '英文表里这些键源码已不用了（改文案时把旧键删掉）:\n${dead.join('\n')}',
    );
  });

  test('值里没有漏翻的中文（允许白名单键）', () {
    final cjk = RegExp(r'[\u4e00-\u9fff]');
    final offenders = <String>[];
    for (final entry in kEnStrings.entries) {
      if (!cjk.hasMatch(entry.value)) continue;
      if (kUntranslatedAllowlist.containsKey(entry.key)) continue;
      // 专有名词/歌名/分类型键可以用中文字符（如「网易云音乐」→ NetEase Cloud Music 已译）
      offenders.add('${entry.key} => ${entry.value}');
    }
    expect(offenders, isEmpty, reason: '英文值里还有中文:\n${offenders.join('\n')}');
  });
}
