#!/usr/bin/env python3
"""门禁(i18n-live): 界面文案不许被顶层/static `final` 缓存 —— 切语言后必须跟着变。

背景(2026-12-08 两次同型事故):
  · 5d97879: 顶层 `final String kShareWatermarkText = tr(…)` 等 7 处 —— 首次访问时
    初始化一次, 把当时语言钉到进程结束; 应用内切到英文后分享图水印、精确匹配标题、
    动态类型词、周几标签仍停在旧语言。
  · 1588adf: `static final lyricSourceOptions = { … tr(…) }` 等 —— 外观设置切英文后
    两个下拉框仍显示中文(同型第二次)。

机制: `tr()` / `trArgs()` 查的是进程级可变的 [I18n.languageCode]; 而 Dart 的
顶层 `final` 与类的 `static final` 都是**惰性只求值一次**(首次访问后缓存)。只要
初始化表达式(含 map/list 字面量与字符串插值 `${…}`)里调了 `tr`/`trArgs`, 那次
访问时的语言就会被钉死, 之后根 MaterialApp 虽然按语言码换了 key, 这些值也不会重算。

判据(只读源码, 不需要 Flutter/Rust):
  · 扫 `ui/lib/src/**/*.dart`(排除生成代码 `ui/lib/src/rust/`);
  · 命中条件: 声明是**顶层** `final`/`late final`(花括号深度 0), 或类成员
    `static final`/`static late final`, 且它的初始化语句(分号前的整段, 跨行与
    集合字面量都算)里出现 `tr(` / `trArgs(` 调用;
  · 不算命中: getter(`String get x => tr(…)`)、实例字段(每次构造重新求值)、
    函数体内的局部 `final`(每次调用重新求值)、注释/字符串字面量里出现的 "tr("
    (扫描器会剥注释并把字符串内容抹空, 但保留 `${…}` 插值里的代码)。
  · 例外: 极少数确实"调用时才求值"的闭包缓存, 在声明行或上一行写
    `// i18n-final-ok: <理由>` 显式豁免; 不写理由会被当违规报出来。
  · 已知边界: 初始化语句是闭包(`final f = () => tr(…)`)时静态上仍会被判命中
    (tr 的文本在初始化器里), 这正是上面例外标记的用途; 全仓当前 0 处。

历史同类缺陷与本门的区别:
  · `ui/test/i18n_coverage_test.dart` 守「漏翻键 / 死键 / 相邻字面量拼键」;
  · 本门守「翻译查表结果被静态缓存 —— 切语言后不刷新」, 两者互补(前者跑在
    flutter-test, 本门是 Python 标准库秒级静态扫描, 进 CI/本地同一入口)。

用法:
  tools/check-i18n-live.py              # 门禁模式: 有违规退出 1, 全绿退出 0
  tools/check-i18n-live.py --selftest   # 负控: 临时树里造夹具, 断言判红/判绿
  tools/check-i18n-live.py --root DIR   # 扫指定仓库根(selftest / 历史回放)
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

TR_CALL = re.compile(r"(?<![A-Za-z0-9_])(?:tr|trArgs)\s*\(")
ALLOW_MARK = re.compile(r"i18n-final-ok\s*:(.*)")
# Dart 的 final class 是类型声明，不是 final 变量。若吞下整个类体，既会
# 把实例方法里的 tr() 误报为初始化，又会跳过类内真正的 static final。
TOP_FINAL = re.compile(r"^\s*(?:late\s+)?final\b(?!\s+class\b)")
STATIC_FINAL = re.compile(r"^\s*static\s+(?:late\s+)?final\b")


def clean_source(text: str) -> str:
    """把注释与字符串内容抹成空格(等长、保留换行), 但保留 `${…}` 里的代码。

    这样 `tr(` 只会在真实的 Dart 代码里被匹配到: 注释里的反例、普通字符串里的
    "tr(" 文字都不会误伤; 而 `'${tr('…')}'` 这种插值调用仍会被抓到。
    """
    n = len(text)
    out = list(text)

    def blank(a: int, b: int) -> None:
        for k in range(a, min(b, n)):
            if out[k] != "\n":
                out[k] = " "

    def code(i: int, until_brace: bool = False) -> int:
        depth = 0
        while i < n:
            if text.startswith("//", i):
                j = text.find("\n", i)
                j = n if j < 0 else j
                blank(i, j)
                i = j
                continue
            if text.startswith("/*", i):
                j, nest = i + 2, 1
                while j < n and nest:
                    if text.startswith("/*", j):
                        nest += 1
                        j += 2
                    elif text.startswith("*/", j):
                        nest -= 1
                        j += 2
                    else:
                        j += 1
                blank(i, j)
                i = j
                continue
            c = text[i]
            if c in "'\"":
                raw = (
                    i > 0
                    and text[i - 1] in "rR"
                    and (i < 2 or not (text[i - 1].isalnum() or text[i - 1] == "_"))
                )
                i = string(i, raw)
                continue
            if until_brace:
                if c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                    if depth == 0:
                        return i + 1
            i += 1
        return i

    def string(i: int, raw: bool) -> int:
        q = text[i]
        qlen = 3 if text.startswith(q * 3, i) else 1
        blank(i, i + qlen)
        i += qlen
        while i < n:
            if not raw and text[i] == "\\":
                blank(i, i + 2)
                i += 2
                continue
            if text.startswith(q * qlen, i):
                blank(i, i + qlen)
                return i + qlen
            if not raw and text[i] == "$" and i + 1 < n and text[i + 1] == "{":
                # 保留 ${...} 里的代码(含成对花括号)；$ 本身抹掉, 其余字符串继续抹空。
                blank(i, i + 1)
                i = code(i + 1, until_brace=True)
                continue
            if out[i] != "\n":
                out[i] = " "
            i += 1
        return i

    code(0)
    return "".join(out)


def scan_file(path: Path, root: Path) -> list[tuple[Path, int, str, str]]:
    """返回 [(文件, 行号(1-based), 原始声明片段, 失败原因)]。"""
    try:
        text = path.read_text(errors="ignore")
    except OSError:
        return []
    cleaned = clean_source(text)
    orig_lines = text.splitlines()
    lines = cleaned.splitlines()
    if len(lines) != len(orig_lines):
        # clean_source 保留换行, 理论上不会走到; 兜底按较短一侧对齐, 宁可不漏也不越界。
        m = min(len(lines), len(orig_lines))
        lines, orig_lines = lines[:m], orig_lines[:m]

    depth_at = []
    depth = 0
    for line in lines:
        depth_at.append(depth)
        depth += line.count("{") - line.count("}")

    found: list[tuple[Path, int, str, str]] = []
    i = 0
    while i < len(lines):
        line = lines[i]
        is_top = depth_at[i] == 0 and TOP_FINAL.match(line)
        is_static = STATIC_FINAL.match(line)
        if not (is_top or is_static):
            i += 1
            continue

        # 收集整条声明: 到括号配平后的第一个 `;` 为止(含多行 map/list/三元表达式)。
        nest = 0
        j = i
        while j < len(lines):
            stop = False
            for ch in lines[j]:
                if ch in "([{":
                    nest += 1
                elif ch in ")]}":
                    nest = max(0, nest - 1)
                elif ch == ";" and nest == 0:
                    stop = True
                    break
            if stop or j == len(lines) - 1:
                break
            j += 1

        blob = "\n".join(lines[i : j + 1])
        if TR_CALL.search(blob):
            marker = None
            for ln in ([orig_lines[i - 1]] if i > 0 else []) + [orig_lines[i]]:
                m = ALLOW_MARK.search(ln)
                if m:
                    marker = m.group(1).strip()
                    break
            if marker is None:
                found.append(
                    (
                        path,
                        i + 1,
                        orig_lines[i].strip(),
                        "顶层/static final 缓存了 tr()/trArgs() 的返回值",
                    )
                )
            elif not marker:
                found.append(
                    (
                        path,
                        i + 1,
                        orig_lines[i].strip(),
                        "i18n-final-ok 例外必须写理由(冒号后不能为空)",
                    )
                )
        i = j + 1
    return found


def scan_tree(root: Path) -> tuple[list[tuple[Path, int, str, str]], int]:
    src = root / "ui" / "lib" / "src"
    if not src.is_dir():
        raise SystemExit(f"ERROR: 找不到 {src}(--root 应指向仓库根)")
    files = [
        f
        for f in sorted(src.rglob("*.dart"))
        if "/rust/" not in f.as_posix()
    ]
    violations: list[tuple[Path, int, str, str]] = []
    for f in files:
        violations.extend(scan_file(f, root))
    return violations, len(files)


def report(root: Path) -> int:
    violations, count = scan_tree(root)
    if not violations:
        print(
            f"OK: i18n-live 全绿({count} 个 Dart 文件, 0 处顶层/static final 缓存 tr()/trArgs())"
        )
        return 0
    for path, lineno, snippet, reason in violations:
        try:
            rel = path.relative_to(root)
        except ValueError:
            rel = path
        print(f"::error::{rel}:{lineno}: {reason}")
        print(f"    {snippet}")
    print()
    print(
        "i18n-live 门失败: 界面文案必须每次按当前语言求值; 顶层/static final 只在首次访问时\n"
        "初始化一次, 切语言后会把旧语言钉到进程结束(历史: 5d97879 / 1588adf)。\n"
        "改法: 改成 getter —— `String get x => tr('…')` / `static String get x => tr('…')`\n"
        "（map/list 用 `static Map<…> get x => { … }`）；极少数确实调用时才求值的闭包缓存，\n"
        "在声明行或上一行写 `// i18n-final-ok: <理由>`。"
    )
    return 1


def selftest() -> int:
    tmp = Path(tempfile.mkdtemp(prefix="ncm-i18n-live-"))
    cases: list[tuple[str, dict[str, str], int]] = []

    good = """\
import 'i18n/i18n.dart';

String get liveTitle => tr('实时标题');

final String plain = '不翻译';
final Map<String, String> staticData = <String, String>{'k': 'v'};

final class LiveMessage {
  String describe() => tr('调用时才翻译');
}

class GoodWidget {
  final String label = tr('实例字段: 每次构造按当前语言求值');

  static Map<String, String> get options => <String, String>{
    'a': tr('选项'),
  };

  void build() {
    final local = tr('局部变量: 每次调用现取');
    print(local);
  }
}
"""
    # 注释/普通字符串里的 "tr(" 不是调用; 生成代码目录不在扫描范围。
    ignored_literals = """\
// 文档里举例 final x = tr('反例') 不算
/* static final y = tr('反例') 也不算 */
final String text = "写法是 tr('…') 不是调用";
final String raw = r"tr('也不是调用')";
"""
    rust_gen = """\
static final String generated = tr('生成代码不是手写 UI 文案');
"""
    marker_ok = """\
// i18n-final-ok: 这个闭包只在点击时求值, 缓存的是函数引用不是文案
final String Function() lazyTop = () => tr('调用时求值');
"""
    cases.append(
        (
            "好夹具(全是 getter/实例字段/局部变量/豁免标记)",
            {
                "ui/lib/src/good.dart": good,
                "ui/lib/src/literals.dart": ignored_literals,
                "ui/lib/src/rust/generated.dart": rust_gen,
                "ui/lib/src/closure_ok.dart": marker_ok,
            },
            0,
        )
    )

    cases.append(
        (
            "顶层 final String = tr(...)(5d97879 形态)",
            {"ui/lib/src/bad.dart": "final String kTitle = tr('外层标题');\n"},
            1,
        )
    )
    cases.append(
        (
            "顶层 final 多行 map 里调 tr(…)",
            {
                "ui/lib/src/bad.dart": """\
final Map<String, List<String>> kNotes = <String, List<String>>{
  'v1': <String>[
    tr('第一条'),
    tr('第二条'),
  ],
};
"""
            },
            1,
        )
    )
    cases.append(
        (
            "类内 static final String = tr(...)（1588adf 形态）",
            {
                "ui/lib/src/bad.dart": """\
class Settings {
  static final String hint = tr('旧语言会留在下拉里');
}
"""
            },
            1,
        )
    )
    cases.append(
        (
            "final class 中的静态缓存与后续顶层声明分别判红",
            {
                "ui/lib/src/bad.dart": """\
final class Message {
  String describe() => tr('方法调用不算缓存');
  static final String title = tr('静态标题');
}
final String classLabel = tr('顶层标题');
"""
            },
            2,
        )
    )
    cases.append(
        (
            "类内 static final 多行 list/记录里调 tr(…)",
            {
                "ui/lib/src/bad.dart": """\
class Steps {
  static final List<(String, String)> steps = [
    tr('第一步'),
    tr('第二步'),
  ];
}
"""
            },
            1,
        )
    )
    cases.append(
        (
            "顶层 late final = tr(...)",
            {"ui/lib/src/bad.dart": "late final String kLate = tr('延迟初始化也只求值一次');\n"},
            1,
        )
    )
    cases.append(
        (
            "类内 static late final = tr(...)",
            {
                "ui/lib/src/bad.dart": """\
class Late {
  static late final String hint = tr('同样只求值一次');
}
"""
            },
            1,
        )
    )
    cases.append(
        (
            "字符串插值 ${tr(…)} 也算初始化期调用",
            {
                "ui/lib/src/bad.dart": """\
final String kInterpolated = '前缀 ${tr('嵌入文案')} 后缀';
"""
            },
            1,
        )
    )
    cases.append(
        (
            "例外标记不写理由 ⇒ 仍红",
            {
                "ui/lib/src/bad.dart": "final String kTitle = tr('标题'); // i18n-final-ok:\n"
            },
            1,
        )
    )

    fails = 0
    for idx, (name, files, want) in enumerate(cases):
        tree = tmp / f"case{idx}"
        for rel, content in files.items():
            p = tree / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content, encoding="utf-8")
        violations, _ = scan_tree(tree)
        got = len(violations)
        ok = got == want
        if not ok:
            fails += 1
        print(f"  {'OK  ' if ok else 'BAD '} {name:<52} 期望 {want} 条, 实得 {got} 条")
        if not ok:
            for v in violations:
                print(f"       {v}")

    shutil.rmtree(tmp, ignore_errors=True)
    if fails:
        print(f"selftest 失败: {fails} 条负控不符合预期(判据是装饰)")
        return 1
    print(
        f"selftest OK: {len(cases)} 类夹具全部符合预期"
        "(好夹具全绿; 顶层/static/多行/插值/空理由例外各自变红)"
    )
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="i18n-live: 界面文案不许被顶层/static final 缓存")
    ap.add_argument("--root", help="仓库根(默认脚本所在仓库)")
    ap.add_argument("--selftest", action="store_true", help="负控自测")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    root = Path(args.root).resolve() if args.root else ROOT
    return report(root)


if __name__ == "__main__":
    sys.exit(main())
