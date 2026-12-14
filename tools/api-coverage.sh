#!/usr/bin/env bash
# 网易云接口覆盖率: vendor/ncm-api 里有多少 endpoint, 我们实际用了多少, 差集是什么.
# 用法: bash tools/api-coverage.sh [--list] [--json] [--root DIR]
#   --json     机读口径(给 tools/golden-line.py 与收尾统计用; 字段名是契约, 改前先搜调用方)
#   --root DIR 在别的树里统计(老 tag 回放用; 三个路径都是相对该根的)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    --root) ROOT=$(cd "$2" && pwd); shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
cd "$ROOT"
python3 - "${args[@]+${args[@]}}" <<'PY'
import os, re, sys, json
from pathlib import Path

VENDOR = "core/vendor/ncm-api/src/api"
# provider 实现 2026-11-13 起按能力域拆成模块目录; 单文件时代遗留路径仍兼容, 便于对老 tag
# 跑同一份统计. 打的端点**不只在 content/netease/**: social/media/cache 等域也直调 client
# (实测只扫 content/netease 得 105/137, 扫整个 src 得 136/137 —— 后一个才是「service 已调用」).
# 2026-12-13 修: 旧常量指 `src/netease.rs`(R2 后只剩兼容层), 读了零调用 ⇒ 统计静默退化成
# 0/137 并一路瞒到 v0.50.1(文档还在抄 136/137 的历史数字); 现在按新→旧挑第一个存在且**真命中**的源.
SERVICE_CANDIDATES = [
    Path("core/crates/ncm-service/src"),                # 现行: 全部域(content/social/media/...)
    Path("core/crates/ncm-service/src/netease"),        # T2 时期
    Path("core/crates/ncm-service/src/netease.rs"),     # 单文件时代
]
FFI = Path("core/crates/ncm-ffi/src/api.rs")
# 与 SERVICE 同口径: T2(2026-11-20, v0.29.0) 把 api.rs 按域拆成 api/*.rs, 单文件只剩 init;
# 老 tag 仍是单文件, 两处都收(否则统计会静默退化成「FFI 导出函数 2」).
def ffi_src() -> str:
    parts = [FFI.with_suffix("").rglob("*.rs")] if FFI.with_suffix("").is_dir() else []
    text = FFI.read_text() if FFI.is_file() else ""
    return text + "".join(p.read_text() for g in parts for p in sorted(g))
UI = "ui/lib"

# mod.rs 是模块清单本身, 不是 endpoint, 不计入统计
all_endpoints = sorted(f[:-3] for f in os.listdir(VENDOR) if f.endswith(".rs") and f != "mod.rs")
SERVICE = next((p for p in SERVICE_CANDIDATES if p.exists()), SERVICE_CANDIDATES[0])
if SERVICE.is_file():
    src = SERVICE.read_text()
else:
    src = "".join(p.read_text() for p in sorted(SERVICE.rglob("*.rs")))
# 跨行也认: client \n  .method(
used = sorted(set(re.findall(r"client\s*\.\s*([a-z0-9_]+)\s*\(", src)))
used = [m for m in used if m in all_endpoints]
unused = [m for m in all_endpoints if m not in used]

# FFI 导出 vs UI 调用(Dart 侧是 camelCase)
ffi = sorted(set(re.findall(r"^pub (?:async )?fn ([a-z0-9_]+)", ffi_src(), re.M)))
def camel(s):
    p = s.split("_")
    return p[0] + "".join(x[:1].upper() + x[1:] for x in p[1:])
def strip_dart_comments(src: str) -> str:
    """剥离 Dart 注释(`//` 行尾/整行、`///` doc、`/* */` 块), 字符串字面量内的 `//` 保留.

    2026-12-02 修: 注释里的调用形态也算「有 UI 入口」—— 实测 `rust.feedEvents)`
    (feed_view_body.dart 行尾注释) 与 `rust.followCounts)`(profile_header.dart 注释)
    把两个死导出的调用点算成 1。统计前先剥注释, 再跑原规则.
    """
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c in "'\"":
            raw = i > 0 and src[i - 1] == "r"
            q = c * 3 if src.startswith(c * 3, i) else c
            j = i + len(q)
            while j < n and not src.startswith(q, j):
                j += 2 if (not raw and src[j] == "\\") else 1
            j = min(j + len(q), n)
            out.append(src[i:j])
            i = j
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)

ui_text = strip_dart_comments("".join(
    p.read_text() for p in __import__("pathlib").Path(UI).rglob("*.dart")
    if "/src/rust/" not in str(p)
))
# 大小写不敏感匹配: frb 生成名不总是严格 camelCase(实测 lyric_lines_i18n -> lyricLinesI18N,
# 大写 N), 按 camel 精确匹配会把它误判成"无 UI 入口"。这里统一小写化后比对标识符集合。
# **只认「调用形态」**, 不认「类型注解里出现过」(2026-11-18 修):
# 旧写法取 `rust\.(\w+)` 的全部标识符再小写化比对, 于是 DTO 类型名会把同名导出函数顶替成
# 「有入口」—— 实测 `rust.SigninStatus`(vip_page.dart) 让 signin_status 逃过统计, `rust.PodcastRadio`
# 同理, 少报 2 个。现在只收两种形态:
#   ① 直接调用 `rust.name(`;
#   ② 当值传递 `rust.name` 后面紧跟 , ) ] ; (tearoff / 回调 / 列表项)。
# 类型注解(`rust.SongDto`、`Future<rust.EqValidationDto>`、`rust.X x`)后面跟的是 > 或空白+标识符, 不入集合。
# **首字母必须小写**(2026-11-18 第二次修): 生成的 DTO 类名大写开头, 而 rust.PodcastRadio( 是\n# **构造调用**不是导出函数调用 —— 配合下面的大小写不敏感比对, 它把真死导出 podcast_radio 顶替成\n# 「有入口」。两条正则都改成 [a-z] 开头即可, 导出函数的 camel 名一定小写开头。\n# 大小写仍不敏感: frb 生成名不总是严格 camelCase(实测 lyric_lines_i18n -> lyricLinesI18N 大写 N)。
ui_calls = {m.lower() for m in re.findall(r"rust\.([a-z][A-Za-z0-9_]*)\s*\(", ui_text)}
ui_refs = {m.lower() for m in re.findall(r"rust\.([a-z][A-Za-z0-9_]*)\s*(?=[,)\];])", ui_text)}
ui_idents = ui_calls | ui_refs
no_ui = [f for f in ffi if camel(f).lower() not in ui_idents]

report = {
    "vendor_endpoints": len(all_endpoints),
    "service_used": len(used),
    "unused": unused,
    "ffi_exports": len(ffi),
    "ffi_no_ui_entry": no_ui,
    "service_source": str(SERVICE),
}
if "--json" in sys.argv:
    print(json.dumps(report, ensure_ascii=False, indent=2))
else:
    print(f"vendor endpoint 模块 : {len(all_endpoints)}")
    print(f"service 已调用        : {len(used)}  ({len(used) * 100 // max(len(all_endpoints), 1)}%)  <- {SERVICE}")
    print(f"未接入               : {len(unused)}")
    print(f"FFI 导出函数          : {len(ffi)}")
    print(f"其中 UI 没有入口      : {len(no_ui)} -> {' '.join(no_ui) if no_ui else '(无)'}")

# 非空性自检(规则 30): endpoint 有货、service 却 0 命中 = 口径漂了, 不是「覆盖率 0%」.
# 交给调用方当红: 空夹具不许 PASS.
if all_endpoints and not used:
    print("ERROR: service 侧读到 0 个 client 调用 —— 统计口径已漂(见 SERVICE_CANDIDATES), 不当作 0% 覆盖率", file=sys.stderr)
    sys.exit(3)

if "--list" in sys.argv:
    print()
    print("== 已接入 ==")
    print(" ".join(used))
    print()
    print("== 未接入 ==")
    for i, m in enumerate(unused, 1):
        print(f"{i:>3}. {m}")
PY
