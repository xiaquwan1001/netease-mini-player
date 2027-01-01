#!/usr/bin/env bash
# 网易云接口覆盖率: vendor/ncm-api 里有多少 endpoint, 我们实际用了多少, 差集是什么.
# 用法: bash tools/api-coverage.sh [--list] [--json] [--root DIR]
#   --json     机读口径(给 tools/golden-line.py 与收尾统计用; 字段名是契约, 改前先搜调用方)
#              unused 保留完整差集; intentional_unused 为接口→理由, unclassified_unused 待审计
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
TOOLS=$(cd "$(dirname "$0")" && pwd)
cd "$ROOT"
PYTHONPATH="$TOOLS" python3 - "${args[@]+${args[@]}}" <<'PY'
import os, re, sys, json
from pathlib import Path
from dart_source import rust_consumers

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

# 只分类本次差集，不把有意弃用的接口算作调用，也不影响旧 tag 的实测覆盖率。
# 依据: ncm-service/src/content/netease/vip.rs 的 vip_overview。
INTENTIONAL_UNUSED = {
    "vip_sign_info": "旧签到来源已废弃：仅记录乐签成长值，会员总览改用 signin_progress（云贝签到）",
}
intentional = {m: INTENTIONAL_UNUSED[m] for m in unused if m in INTENTIONAL_UNUSED}
unclassified = [m for m in unused if m not in intentional]

# FFI 导出 vs UI 调用(Dart 侧是 camelCase)
ffi = sorted(set(re.findall(r"^pub (?:async )?fn ([a-z0-9_]+)", ffi_src(), re.M)))
def camel(s):
    p = s.split("_")
    return p[0] + "".join(x[:1].upper() + x[1:] for x in p[1:])

# 每个文件单独清理，避免把注释、字符串或 DTO 构造误计成入口。
# FRB 对缩写的大小写并不固定（如 lyricLinesI18N），只在过滤完类型后转小写。
ui_idents = {
    name.lower() for p in Path(UI).rglob("*.dart") if "/src/rust/" not in p.as_posix()
    for name in rust_consumers(p.read_text())
}
no_ui = [f for f in ffi if camel(f).lower() not in ui_idents]

report = {
    "vendor_endpoints": len(all_endpoints),
    "service_used": len(used),
    "unused": unused,
    "intentional_unused": intentional,
    "unclassified_unused": unclassified,
    "ffi_exports": len(ffi),
    "ffi_no_ui_entry": no_ui,
    "service_source": str(SERVICE),
}
if "--json" in sys.argv:
    print(json.dumps(report, ensure_ascii=False, indent=2))
else:
    print(f"vendor endpoint 模块 : {len(all_endpoints)}")
    print(f"service 已调用        : {len(used)}  ({len(used) * 100 // max(len(all_endpoints), 1)}%)  <- {SERVICE}")
    print(f"未接入               : {len(unused)}  (有意未接入 {len(intentional)}，待审计 {len(unclassified)})")
    print(f"FFI 导出函数          : {len(ffi)}")
    print(f"其中 UI 没有入口      : {len(no_ui)} -> {' '.join(no_ui) if no_ui else '(无)'}")

# 非空性自检(规则 30): endpoint 有货、service 却 0 命中 = 口径漂了, 不是「覆盖率 0%」.
# 交给调用方当红: 空夹具不许 PASS.
if all_endpoints and not used:
    print("ERROR: service 侧读到 0 个 client 调用 —— 统计口径已漂(见 SERVICE_CANDIDATES), 不当作 0% 覆盖率", file=sys.stderr)
    sys.exit(3)

if "--list" in sys.argv and "--json" not in sys.argv:
    print()
    print("== 已接入 ==")
    print(" ".join(used))
    print()
    print("== 未接入 ==")
    for i, m in enumerate(unused, 1):
        reason = f"有意未接入: {intentional[m]}" if m in intentional else "待审计"
        print(f"{i:>3}. {m}  [{reason}]")
PY
