"""Dart 静态门共用的轻量词法清理；保留位置及插值里的代码。"""

import re


# FRB 函数小写开头；大写 DTO 构造调用不能顶替同名导出（如 PodcastRadio）。
RUST_REF = re.compile(r'\brust\s*\.\s*([a-z][A-Za-z0-9_]*)')
CALL_OR_TEAR_OFF = re.compile(r'\s*[(,)\];]')


def rust_consumers(text: str) -> set[str]:
    """统计直接调用与作为参数、列表项或赋值传递的函数引用，不计注释和字符串示例。"""
    src = clean_source(text)
    return {m[1] for m in RUST_REF.finditer(src) if CALL_OR_TEAR_OFF.match(src, m.end())}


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
