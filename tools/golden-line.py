#!/usr/bin/env python3
"""最优线(golden line) —— 一条**机检**的验收基准线, 用来判「接线是否完整」「这次审查有没有放走回归」。

它不新增门禁, 也不跑构建: 只把**已经存在**的质量资产数一遍(测试用例/视觉基线/FFI 出口/门禁
子命令/例外条数), 和一条被 git 审过的基线比。历史教训是「门存在 ≠ 会被调用」(365b067)与
「统计脚本口径漂了, 静默读到 0 还一路抄旧数字」(tools/api-coverage.sh 2026-12-13 修), 所以
这里有两类判据:

  A 接线完整性 (wiring)  —— 门禁子命令必须至少有一个真调用方(ci.sh / ci.yml / release.yml /
     .githooks / verify); `verify` 里的默认离线门还必须逐项出现在 ci.yml 与 release.yml，
     即使两条 workflow 为并行 job 也不能只在本地总闸里存在; FFI 导出必须要么有 UI 调用点、要么在白名单里写明理由。
  B 回归棘轮 (ratchet)   —— 测试用例数/视觉基线数/覆盖率只许涨不许跌; 例外条数只许跌不许涨。

三态退出码(规则: SKIP 不是绿):
  0 PASS          基准线全部满足
  1 FAIL          有指标跌破基线 / 新出口没人调 / 统计读到空(口径漂了)
  3 SKIP          树里没有基线文件(老 tag 回放), 或根本不是本项目

用法:
  tools/golden-line.py snapshot [--root DIR]      # 打印当前树快照(JSON)
  tools/golden-line.py check                      # 当前树 vs 基线(默认 tools/golden-line.baseline.json)
  tools/golden-line.py check --ref v0.49.6        # 历史回放: 在临时 worktree 里算快照再对比
  tools/golden-line.py history [--limit 14]       # 逐 release tag 打表, 标出「哪一步掉了」(统计口径)
  tools/golden-line.py write-baseline [--ref X]   # 按当前树重写基线(必须说明理由, 见文件头 note)
  tools/golden-line.py selftest                   # 负控: 空夹具/坏值/掉数/新死出口 必须红

口径边界(别拿它当「全量门禁」):
  · 计数是**静态可数**的代理值(#[test] / test(/testWidgets( / @Test / golden png), 不跑测试。
    代理值只用于**趋势与断裂判定**, 真数字仍以 `tools/ci-gates.sh verify` 的实测为准(PROGRESS 门禁表)。
  · 覆盖率复用 tools/api-coverage.sh --json(唯一实现), 本文件不重复实现口径。
  · 基线是**棘轮**: 有意精简测试/门禁时改基线并写明理由, 不要为了让这次变绿而调低数字。
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
BASELINE = HERE / "golden-line.baseline.json"
SCHEMA = 1


# ---------------------------------------------------------------- 基础工具
def sh(args, cwd=None) -> str:
    return subprocess.run(
        args, cwd=cwd, check=True, capture_output=True, text=True
    ).stdout


def rel(root: Path, p: Path) -> str:
    try:
        return str(p.relative_to(root))
    except ValueError:
        return str(p)


def read(p: Path) -> str:
    try:
        return p.read_text(errors="ignore")
    except OSError:
        return ""


def count_rs(root: Path, pattern: str) -> int:
    n = 0
    rx = re.compile(pattern, re.M)
    for f in (root / "core").rglob("*.rs"):
        s = str(f)
        if "/vendor/" in s or "/target/" in s:
            continue
        n += len(rx.findall(read(f)))
    return n


def count_dart(root: Path, pattern: str) -> int:
    rx = re.compile(pattern, re.M)
    return sum(len(rx.findall(read(f))) for f in (root / "ui").rglob("*.dart")
               if "/src/rust/" not in str(f) and "/.dart_tool/" not in str(f))


# ---------------------------------------------------------------- 快照
def static_invariant_violations(root: Path) -> int:
    """静态不变量门 R1(static 遮蔽)的违规**条数**: 复用 check-static-invariants.sh 的唯一实现。

    为什么是数而不是布尔: 布尔只能表达"门红没红", 数能看趋势(例外只许收敛)。判红仍由
    那条门自己做(它带 --selftest); 这里只取 --count, 口径漂了(脚本崩/输出不是数字)
    就抛 —— 静默读成 0 正是 api-coverage 那次「口径漂了还一路抄旧数字」的形状。
    老 tag 回放时树里没有这个脚本(门当时还不存在) ⇒ 0, 不能因此判红。
    """
    script = root / "tools/check-static-invariants.sh"
    if not script.exists():
        return 0
    cp = subprocess.run(["bash", str(script), "--count", "--root", str(root)],
                        capture_output=True, text=True)
    out = (cp.stdout or "").strip()
    if cp.returncode != 0 or not out.isdigit():
        raise RuntimeError(
            f"check-static-invariants.sh --count 读不到数(rc={cp.returncode}): "
            f"{(cp.stderr or out).strip()[:200]}")
    return int(out)


def gate_cases(script: str) -> list[str]:
    """从 dispatch 的 case arms 读取真实可接受的门禁名。

    旧实现只匹配 ``foo) cmd_foo``，会静默漏掉两个真实形状：
    ``docs|doc) cmd_docs`` 的别名，以及直接调用 helper 的
    ``apple-native) bash ...`` / ``apple-release-gate) ...``。历史上“门存在
    但没人调”的检查不能再因为实现写法不同而放过它们；别名组只保留首个
    canonical 名，避免把同一条门算两次。
    """
    m = re.search(r'^case "\$sub" in\n(.*?)^esac$', script, re.M | re.S)
    if not m:
        return []
    names: list[str] = []
    for line in m.group(1).splitlines():
        arm = re.match(r'^\s*((?:[a-z][a-z0-9-]*)(?:\|[a-z][a-z0-9-]*)*)\)\s+', line)
        if not arm:
            continue
        canonical = arm.group(1).split('|')[0]
        if canonical != 'list':
            names.append(canonical)
    return names


def gate_matrix(root: Path) -> dict:
    """门禁子命令 × 调用方。判「门存在 ≠ 会被调用」的唯一机检。"""
    script = root / "tools/ci-gates.sh"
    if not script.exists():
        return {"subcommands": [], "callers": {}, "orphans": [], "verify": []}
    s = read(script)
    # 按 dispatch 的真实 case arms 取名，而不是只猜 cmd_<name> 的 helper 形状。
    # 否则 docs|doc、apple-native 和 apple-release-gate 会从接线矩阵消失。
    subs = gate_cases(s)
    m = re.search(r"^cmd_verify\(\)\s*\{(.*?)^\}", s, re.M | re.S)
    verify = [x.replace("_", "-") for x in re.findall(r"^\s*cmd_([a-z0-9_]+)", m.group(1), re.M)] if m else []

    files = sorted(root.glob("tools/*.sh")) + sorted(root.glob(".github/workflows/*.yml"))
    files += sorted((root / ".githooks").glob("*")) if (root / ".githooks").is_dir() else []
    callers: dict[str, list[str]] = {}
    for f in files:
        if f.name == script.name:
            continue
        for line in read(f).splitlines():
            if line.lstrip().startswith("#"):
                continue
            if "ci-gates.sh" not in line and "for gate in" not in line:
                continue
            for name in subs:
                if re.search(r"(?<![\w-])" + re.escape(name) + r"(?![\w-])", line):
                    callers.setdefault(name, []).append(rel(root, f))
    orphans = [
        n for n in subs
        if n != "list" and n not in verify and not callers.get(n)
    ]
    return {
        "subcommands": subs,
        "verify": verify,
        "callers": {k: sorted(set(v)) for k, v in sorted(callers.items())},
        "orphans": orphans,
        "workflow_missing": workflow_missing(root, verify),
    }


def workflow_gate_calls(root: Path, workflow: str) -> set[str]:
    """读取一个 workflow 的真实 ci-gates.sh 调用，不把注释当接线。"""
    path = root / workflow
    if not path.exists():
        return set()
    calls: set[str] = set()
    for line in read(path).splitlines():
        code = line.split("#", 1)[0]
        match = re.search(r"ci-gates\.sh\s+([a-z][a-z0-9-]*)", code)
        if match:
            calls.add(match.group(1))
    return calls


def workflow_missing(root: Path, verify: list[str]) -> dict[str, list[str]]:
    """默认 verify 门必须在 CI 与 Release 各有真实调用。

    CI/Release 为并行 job，不能直接调用 verify；这里检查等价的子命令集合。
    ``icons`` 是本地 verify 的字节精确口径，两个 workflow 用跨 runner 稳定的
    ``icons-pixels``，是同一条图标门的有意别名。设备/桌面门在 verify 中是显式
    环境开关，不能要求普通 workflow 伪跑它们。
    """
    optional = {"android-instrumented", "desktop-smoke"}
    aliases = {"icons": {"icons", "icons-pixels"}}
    required = [gate for gate in verify if gate not in optional]
    missing: dict[str, list[str]] = {}
    for label, workflow in (("ci", ".github/workflows/ci.yml"),
                            ("release", ".github/workflows/release.yml")):
        if not (root / workflow).exists():
            missing[label] = [f"<缺少 {workflow}>"]
            continue
        calls = workflow_gate_calls(root, workflow)
        missing[label] = [gate for gate in required
                          if not (calls & aliases.get(gate, {gate}))]
    return {label: gates for label, gates in missing.items() if gates}


def coverage(root: Path) -> dict:
    """复用 tools/api-coverage.sh 的唯一实现(它自己会因口径漂移退 3)。

    注意用**当前树**的脚本 + --root 指向被回放的老树: 老 tag 里的 api-coverage.sh 还没有
    --json/--root(老口径还会静默读到 0), 直接跑老脚本只会把历史噪音带进来。
    """
    script = HERE / "api-coverage.sh"
    if not script.exists():
        return {"ok": False, "reason": "没有 tools/api-coverage.sh"}
    cp = subprocess.run(
        ["bash", str(script), "--json", "--root", str(root)],
        capture_output=True, text=True,
    )
    if cp.returncode != 0:
        return {"ok": False, "reason": (cp.stderr or cp.stdout).strip().splitlines()[-1:] and
                (cp.stderr or cp.stdout).strip().splitlines()[-1] or f"rc={cp.returncode}"}
    return {"ok": True, **json.loads(cp.stdout)}


def snapshot(root: Path = ROOT) -> dict:
    root = root.resolve()
    cov = coverage(root)
    goldens = len(list((root / "ui/test/goldens").glob("*.png"))) if (root / "ui/test/goldens").is_dir() else 0
    docs_root = sorted(p.name for p in (root / "docs").glob("*.md")) if (root / "docs").is_dir() else []
    index = read(root / "docs/README.md")
    unindexed = [n for n in docs_root if n != "README.md" and n not in index]
    token_ok = count_dart(root, r"//\s*token-ok")
    allow = [ln for ln in read(root / "tools/docs-gate-allowlist.txt").splitlines()
             if re.match(r"^(dead-link|index)\s*\|", ln)]

    metrics = {
        "tests.rust_attrs": {"v": count_rs(root, r"^\s*#\[(?:tokio::)?test\]"), "kind": "min",
                             "desc": "Rust #[test] 注解数(含同时属性写法)"},
        "tests.dart_cases": {"v": count_dart(root, r"^\s*(?:test|testWidgets)\("), "kind": "min",
                             "desc": "Dart test(/testWidgets( 用例数"},
        "tests.kotlin_attrs": {"v": sum(len(re.findall(r"^\s*@Test", read(f), re.M))
                                        for f in root.glob("ui/android/app/src/test/**/*.kt")), "kind": "min",
                               "desc": "Kotlin @Test 数(JVM 单测)"},
        "tests.golden_pngs": {"v": goldens, "kind": "min", "desc": "视觉基线 golden png 张数"},
        # 导出总数只报不判: 删死出口是好事, 涨出口也可能是正经功能 —— 方向性判据在下面那条。
        "wiring.ffi_exports": {"v": cov.get("ffi_exports", 0), "kind": "info",
                               "desc": "FFI 导出函数数(api-coverage.sh 口径; 只报不棘轮)"},
        "wiring.ffi_dead": {"v": len(cov.get("ffi_no_ui_entry", [])), "kind": "max",
                            "desc": "无 UI 入口的 FFI 导出数(只许收敛; 明细与理由在白名单)"},
        "wiring.service_used": {"v": cov.get("service_used", 0), "kind": "min",
                                "desc": "已接入 vendor endpoint 数"},
        "docs.root_unindexed": {"v": len(unindexed), "kind": "max", "desc": "docs 根未进索引的篇数"},
        "hygiene.token_ok": {"v": token_ok, "kind": "max", "desc": "// token-ok 例外条数(设计口径越界)"},
        "hygiene.docs_allowlist": {"v": len(allow), "kind": "max", "desc": "文档门白名单条数"},
        "hygiene.static_shadowing_violations": {
            "v": static_invariant_violations(root), "kind": "max",
            "desc": "静态不变量门 R1(static 遮蔽)违规条数(只许收敛; 判红由该门自己做)"},
    }
    return {
        "schema": SCHEMA,
        "root": str(root),
        "ok": cov.get("ok", False),
        "metrics": metrics,
        "gates": gate_matrix(root),
        "coverage": cov,
        "detail": {
            "docs_root": docs_root,
            "docs_root_unindexed": unindexed,
            "ffi_no_ui_entry": cov.get("ffi_no_ui_entry", []),
            "service_source": cov.get("service_source"),
        },
    }


# ---------------------------------------------------------------- 判定
def evaluate(snap: dict, base: dict) -> tuple[int, list[str], list[str], list[str]]:
    """返回 (rc, fails, warns, oks)。纯函数 —— selftest 直接喂坏值。"""
    fails: list[str] = []
    warns: list[str] = []
    oks: list[str] = []

    # A0 空夹具不许 PASS(规则 30): 统计读到 0 = 口径漂了, 不是「覆盖率 0%」
    if not snap.get("ok", False):
        fails.append(f"口径自检失败: {snap.get('coverage', {}).get('reason', 'api-coverage 读不到数')}")
    elif snap["metrics"]["wiring.service_used"]["v"] == 0 and snap["metrics"]["wiring.ffi_exports"]["v"]:
        fails.append("空夹具: service_used=0 而 FFI 导出非 0 —— 统计口径漂了(见 api-coverage.sh 的 SERVICE_CANDIDATES)")

    # A1 门禁孤儿: 实现了但没人调 = 那个门等于不存在
    manual_ok = base.get("gates", {}).get("manual_ok", {})
    if isinstance(manual_ok, list):  # 兼容旧格式
        manual_ok = {g: "" for g in manual_ok}
    for g in snap["gates"]["orphans"]:
        if g in manual_ok and not str(manual_ok[g]).startswith("待"):
            warns.append(f"门禁孤儿(已登记手动): {g} —— {manual_ok[g]}")
        elif g in manual_ok:
            warns.append(f"门禁孤儿(待接): {g} —— {manual_ok[g]}")
        else:
            fails.append(f"门禁孤儿: ci-gates.sh `{g}` 没有任何调用方(ci.sh / ci.yml / release.yml / .githooks / verify)")

    # A1b 默认门的三方接线：历史上门实现了却没被触发，单看“有任意调用方”仍会漏掉
    # “只接 verify、没接 CI/Release”的回归。两条 workflow 采用并行子命令，逐项核对。
    for workflow, missing in snap["gates"].get("workflow_missing", {}).items():
        for gate in missing:
            fails.append(f"默认门漏接: `{gate}` 在 {workflow} workflow 没有实际 ci-gates.sh 调用")

    # A2 FFI 出口没有 UI 入口(白名单要带理由, 只许缩不许涨)
    allow = base.get("wiring", {}).get("ffi_no_ui_entry_allow", {})
    for f in snap["detail"]["ffi_no_ui_entry"]:
        if f not in allow:
            fails.append(f"接线不完整: FFI `{f}` 有导出但没有 UI 调用点, 也不在基线白名单里(删掉或接上, 别让它沉淀)")
        elif not str(allow[f]).strip():
            fails.append(f"白名单条目 `{f}` 没写理由")
        elif str(allow[f]).startswith("待"):
            warns.append(f"接线债务(已登记): FFI `{f}` 无 UI 入口 —— {allow[f]}")

    # B 棘轮
    bm = base.get("metrics", {})
    for name, cur in snap["metrics"].items():
        spec = bm.get(name)
        if spec is None:
            warns.append(f"新指标未入基线: {name}={cur['v']}(确认后在基线里补一条)")
            continue
        b, kind = spec["value"], spec.get("kind", cur["kind"])
        if kind == "min" and cur["v"] < b:
            fails.append(f"回归棘轮: {name} {b} → {cur['v']}(Yes 掉数; 有意精简就改基线并写理由)")
        elif kind == "max" and cur["v"] > b:
            fails.append(f"回归棘轮: {name} {b} → {cur['v']}(例外只许收敛)")
        elif kind == "info":
            oks.append(f"{name}={cur['v']}(仅记录)")
        else:
            oks.append(f"{name}={cur['v']}")

    # B2 子命令集合只许增(删门要在基线里显式删, 并写进提交正文)
    gone = sorted(set(base.get("gates", {}).get("subcommands", [])) - set(snap["gates"]["subcommands"]))
    for g in gone:
        fails.append(f"门禁被删: ci-gates.sh 子命令 `{g}` 基线里有、现在没有")

    return (1 if fails else 0), fails, warns, oks


# ---------------------------------------------------------------- 历史回放
def with_worktree(ref: str):
    """在临时 worktree 里算快照(只读; 老树里没有本脚本也没关系 —— 度量的都是老树的文件)。"""
    tmp = tempfile.mkdtemp(prefix="golden-line-")
    target = Path(tmp) / "t"
    sh(["git", "-C", str(ROOT), "worktree", "add", "--detach", str(target), ref])
    return target


def cmd_check(args) -> int:
    base = json.loads(read(BASELINE)) if BASELINE.exists() else None
    root = ROOT
    cleanup = None
    if args.ref:
        root = with_worktree(args.ref)
        cleanup = root
    try:
        snap = snapshot(root)
    finally:
        if cleanup:
            subprocess.run(["git", "-C", str(ROOT), "worktree", "remove", "--force", str(cleanup)],
                           capture_output=True)
            sh(["rm", "-rf", str(cleanup.parent)])
    if base is None:
        print("SKIP: 没有基线文件 tools/golden-line.baseline.json(先 `write-baseline`)")
        return 3
    rc, fails, warns, oks = evaluate(snap, base)
    label = f"@{args.ref}" if args.ref else ""
    print(f"最优线检查{label} · 基线 {base.get('ref', '?')} ({base.get('date', '?')})")
    for w in warns:
        print(f"  WARN {w}")
    for f in fails:
        print(f"  FAIL {f}")
    print(f"  PASS {len(oks)} 项指标满足基线" + (f" · FAIL {len(fails)} / WARN {len(warns)}" if (fails or warns) else ""))
    return rc


def cmd_history(args) -> int:
    tags = sh(["git", "-C", str(ROOT), "tag", "--list", "v*", "--sort=v:refname"]).split()
    if args.refs:
        refs = [r for r in args.refs.split(",") if r]
    else:
        refs = tags[-args.limit:] + ["HEAD"]
    rows = []
    for ref in refs:
        root = with_worktree(ref)
        try:
            snap = snapshot(root)
        finally:
            subprocess.run(["git", "-C", str(ROOT), "worktree", "remove", "--force", str(root)],
                           capture_output=True)
            sh(["rm", "-rf", str(root.parent)])
        date = sh(["git", "-C", str(ROOT), "log", "-1", "--format=%ad", "--date=short", ref]).strip()
        rows.append((ref, date, snap))

    cols = ["tests.rust_attrs", "tests.dart_cases", "tests.golden_pngs",
            "wiring.service_used", "wiring.ffi_exports"]
    names = {"tests.rust_attrs": "rust", "tests.dart_cases": "dart", "tests.golden_pngs": "golden",
             "wiring.service_used": "svc", "wiring.ffi_exports": "ffi"}
    head = f"{'ref':<12}{'date':<12}" + "".join(f"{names[c]:>8}" for c in cols) \
        + f"{'死出口':>7}{'孤儿门':>7}"
    print(head)
    print("-" * len(head))
    prev: dict[str, int] = {}
    flags = 0
    for ref, date, snap in rows:
        cells = ""
        for c in cols:
            v = snap["metrics"][c]["v"]
            mark = ""
            if c in prev and v < prev[c]:
                mark = "↓"
                flags += 1
            cells += f"{v:>7}{mark}"
            prev[c] = v
        dead = len([f for f in snap["detail"]["ffi_no_ui_entry"]])
        orph = len(snap["gates"]["orphans"])
        print(f"{ref:<12}{date:<12}{cells}{dead:>7}{orph:>7}")
    print(f"\n↓ = 相对上一行掉数(共 {flags} 处)。注: 老 tag 的 golden 数与 golden_pages_test 的页数同步演进,"
          "\n  单次下降只要能在 PROGRESS 版本时间线里找到「一律删除/合并」的解释就算合法, 否则按回归候选查。")
    return 0


def cmd_snapshot(args) -> int:
    print(json.dumps(snapshot(Path(args.root) if args.root else ROOT), ensure_ascii=False, indent=2))
    return 0


def cmd_write_baseline(args) -> int:
    root = ROOT
    if args.ref:
        root = with_worktree(args.ref)
    snap = snapshot(root)
    cov = snap["coverage"]
    base = {
        "schema": SCHEMA,
        "ref": args.ref or sh(["git", "-C", str(ROOT), "rev-parse", "--short", "HEAD"]).strip(),
        "date": sh(["git", "-C", str(ROOT), "log", "-1", "--format=%ad", "--date=short"]).strip(),
        "note": args.note or "初始基线: 取 v0.50.1 后实测值。改基线必须写明理由(哪一项、为什么合法下降)。",
        "metrics": {k: {"value": v["v"], "kind": v["kind"], "desc": v["desc"]}
                    for k, v in snap["metrics"].items()},
        "gates": {
            "manual_ok": {
                "verify": "人工总闸: CI 只调具体子命令(这是有意的), 收尾/发版前由人跑它",
            },
            "subcommands": snap["gates"]["subcommands"],
        },
        "wiring": {
            "ffi_no_ui_entry_allow": {
                "cache_stats": "宿主/排障口: 缓存页开关与诊断用, UI 走 cacheStats 的不同入口(有意保留)",
                "cloud_song_url": "宿主口: 网盘取链由 CLI/插件用, 产品 UI 不暴露",
                "consent_plaintext_storage": "宿主口: 明文凭据开关只在设置页的确认流里以文案出现",
                "eq_profile_normalize": "宿主口: EQ 归一化给插件/CLI 校验, UI 用 normalizeEqProfile 之外的同值入口",
                "player_tuning": "宿主口: 播放器调参由 CLI 与实验性设置用",
                # 处置: 删 FFI 导出(provider 能力保留, 有单测锁老行为), 走 codegen 三步; 见 PLAN §待办.
                "local_recent_songs": "保留: 宿主口(离线/未登录可直读本地库), UI 已收敛到 recent_songs 单一入口(v0.46.0)",
            },
            "pending_cleanup": [f for f in cov.get("ffi_no_ui_entry", [])],
        },
    }
    if args.ref:
        subprocess.run(["git", "-C", str(ROOT), "worktree", "remove", "--force", str(root)],
                       capture_output=True)
        sh(["rm", "-rf", str(root.parent)])
    BASELINE.write_text(json.dumps(base, ensure_ascii=False, indent=2) + "\n")
    print(f"已写 {rel(ROOT, BASELINE)} · ref={base['ref']} · 指标 {len(base['metrics'])} 项")
    return 0


def cmd_selftest(args) -> int:
    """负控: 每条判据都要在坏输入上红, 在好输入上绿(否则「检查器」是装饰)。"""
    base = {
        "metrics": {
            "tests.dart_cases": {"value": 100, "kind": "min"},
            "hygiene.token_ok": {"value": 5, "kind": "max"},
        },
        "gates": {"manual_ok": [], "subcommands": ["verify", "dart-format"]},
        "wiring": {"ffi_no_ui_entry_allow": {"cache_stats": "宿主口"}},
    }

    def snap(dart=100, tok=5, orphans=(), dead=("cache_stats",), used=10, exports=190,
             ok=True, workflow_missing=None):
        return {
            "ok": ok,
            "coverage": {"reason": "synthetic"},
            "metrics": {
                "tests.dart_cases": {"v": dart, "kind": "min"},
                "hygiene.token_ok": {"v": tok, "kind": "max"},
                "wiring.service_used": {"v": used, "kind": "min"},
                "wiring.ffi_exports": {"v": exports, "kind": "min"},
            },
            "gates": {
                "subcommands": ["verify", "dart-format"],
                "orphans": list(orphans),
                "workflow_missing": workflow_missing or {},
            },
            "detail": {"ffi_no_ui_entry": list(dead)},
        }

    cases = [
        ("好样本(全满足)", snap(), 0),
        ("测试掉数", snap(dart=99), 1),
        ("例外涨数", snap(tok=6), 1),
        ("门禁孤儿", snap(orphans=["docs"]), 1),
        ("新死出口", snap(dead=("cache_stats", "brand_new_export")), 1),
        ("白名单没写理由", snap(dead=("cache_stats",)) | {"detail": {"ffi_no_ui_entry": ["cache_stats"]}}, 0),
        ("统计读到 0(空夹具)", snap(used=0), 1),
        ("口径自检失败", snap(ok=False), 1),
        ("门禁被删", {**snap(), "gates": {"subcommands": ["verify"], "orphans": []}}, 1),
        ("门禁漏接 CI/Release", snap(workflow_missing={"ci": ["docs"]}), 1),
    ]
    bad = 0
    for name, s, want in cases:
        rc, fails, _, _ = evaluate(s, base)
        got = 1 if fails else 0
        ok = got == want
        bad += 0 if ok else 1
        print(f"  {'OK  ' if ok else 'BAD '} {name:<20} want={want} got={got}"
              + ("" if ok else f"  fails={fails}"))
    # 白名单空理由那条要单独构造(上面那条只是占位, 真判据在 evaluate 里)
    b2 = json.loads(json.dumps(base))
    b2["wiring"]["ffi_no_ui_entry_allow"]["empty_reason"] = "  "
    rc, fails, _, _ = evaluate(snap(dead=("empty_reason",)), b2)
    ok = bool(fails)
    bad += 0 if ok else 1
    print(f"  {'OK  ' if ok else 'BAD '} {'白名单空理由(真)':<20} want=1 got={1 if fails else 0}")
    parser_script = '''case "$sub" in
  docs|doc)       cmd_docs ;;
  apple-native)   bash "$ROOT/tools/apple-native.sh" ;;
  apple-release-gate) apple_release_gate ;;
  list)           sed -n x ;;
esac'''
    parser_names = gate_cases(parser_script)
    parser_ok = parser_names == ["docs", "apple-native", "apple-release-gate"]
    bad += 0 if parser_ok else 1
    print(f"  {'OK  ' if parser_ok else 'BAD '} dispatch parser sees aliases/helpers")
    print(f"selftest: {len(cases) + 2 - bad}/{len(cases) + 2} 负控符合预期" + ("  ✗" if bad else ""))
    return 0 if bad == 0 else 1


def main() -> int:
    ap = argparse.ArgumentParser(description="最优线(golden line): 接线完整性 + 回归棘轮")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("snapshot"); p.add_argument("--root")
    p = sub.add_parser("check"); p.add_argument("--ref")
    p = sub.add_parser("history"); p.add_argument("--limit", type=int, default=14)
    p.add_argument("--refs", help="逗号分隔, 覆盖默认的 tag 列表")
    p = sub.add_parser("write-baseline"); p.add_argument("--ref"); p.add_argument("--note")
    sub.add_parser("selftest")
    args = ap.parse_args()
    return {
        "snapshot": cmd_snapshot,
        "check": cmd_check,
        "history": cmd_history,
        "write-baseline": cmd_write_baseline,
        "selftest": cmd_selftest,
    }[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
