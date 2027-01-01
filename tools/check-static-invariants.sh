#!/usr/bin/env bash
# 静态不变量门(回归考古 G 类: 「只在"对的机器"上错」, 2026-12-14)。
#
# 为什么需要: 这三类回归都**只在特定平台/特定产物上**才暴露, x64 CI 上全绿 ——
# 平均潜伏 4~25 天, 最后都是用户/实机发现的。它们不靠跑代码, 只靠"代码里的位置与口径"
# 就能判, 所以做成一条只读 grep 级门(全仓 ≈1s, 主要是 python3 启动), 接进 verify / ci.sh /
# ci.yml / release.yml(GitHub CI 与本地同一段代码)。
#
#   R1 static-shadowing
#     判据: 同一个 crate(core/crates/ncm-*/src/**)里, 某模块的 `static X` 与**祖先模块**的
#     同名 `static X` 撞名 ⇒ 红。兄弟模块各有一个同名 static 是合法且无害的(互不可见),
#     不报 —— 遮蔽只可能发生在 ancestor/descendant 这一对上。
#     机制与后果: Rust 的项按模块作用域解析, 子模块写 `use super::*` 后自己又声明一个同名
#     static, **引用会静默改指向自己那份**(不报错、clippy 全绿), 于是那份"本应共享"的全局量
#     变成该子模块私有的未初始化副本。x64 CI 上完全看不出(能编译、能跑单测), 只有真正走
#     那条链路时才炸。
#     历史(b0a8778 v0.29.0 → 8042b65 v0.38.3, 潜伏 4 天): FFI 按域拆分时 `api.rs` 的
#     `static DATA_DIR` 被 `api/playback.rs` 里重复声明的那一份遮蔽 ⇒ arm64 Linux 上
#     播放/缓存/歌词同时报 "core not initialized", 只在平板上被看到。
#     排除两类无害重复: 函数**体内**的 static(Rust 把作用域限死在该函数, 不可能遮蔽别人;
#     全仓 6 处, 都是"每个 http_client() 一个 OnceLock / 每个 tmp_name() 一个 SEQ");
#     测试专用(`*_tests.rs` 与 `#[cfg(test)]` 模块)的计数器。
#     (本判据取代了最初写的"同 crate 同名即红"字面版: 那个版本会误伤兄弟模块的
#     `WRITE_LOCK`——fsutil.rs 与 loudness_store.rs 互不可见。放宽本身有判据: --selftest 里
#     "兄弟同名 ⇒ 绿"与"祖先同名 ⇒ 红"成对存在, 谁改回字面口径都会被自证抓住。)
#
#   R2 maximize-after-first-frame
#     判据: `gtk_window_maximize` 只许出现在 ui/linux/runner/my_application.cc 的
#     `first_frame_cb` 函数体内。
#     历史(eb5bebd v0.38.6 → c9653a0 v0.46.1, 潜伏 11 天): activate 里对**未映射**的窗口
#     调 maximize, 在 phosh/phoc 上互相等死 —— 进程活着、日志有首帧, 但窗口永远不出现
#     (用户: 「点图标毫无反应」)。主线桌面(GNOME/KDE)对此宽容, 所以只有平板能测出来。
#
#   R3 split-per-abi-parity
#     判据: tools/build-android.sh 与 .github/workflows/{ci,release}.yml 里每一条
#     `flutter build apk` 都必须同时带 `--split-per-abi` 与 `--target-platform`。
#     历史(2026-11-13 → 2026-12-08, 潜伏 25 天): 本地链不带 split, 发布链带 ——
#     Flutter 会给 split 包加 1000*ABI 的 versionCode 偏移, 于是"从本地包升上来的用户"
#     被系统判成降级, 装不上新版本(0.47.1 → 0.47.2 用户反馈)。
#
# 用法:
#   tools/check-static-invariants.sh              # 门禁模式: 有违规退出 1, 全绿退出 0
#   tools/check-static-invariants.sh --selftest   # 负控: 在 mktemp -d 里造坏夹具, 断言三条各自变红
#   tools/check-static-invariants.sh --count      # 只打印违规**条数**(golden-line 取指标用)
#   tools/check-static-invariants.sh --root DIR   # 扫别的树(selftest / golden-line 的历史回放用)
#
# 只读: 不写仓库任何文件(selftest 只写 mktemp -d)。依赖 bash + python3(标准库), 不依赖 rg。
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

mode=gate
root=$ROOT
while [ $# -gt 0 ]; do
  case "$1" in
    --selftest) mode=selftest; shift ;;
    --count)    mode=count; shift ;;
    --root)     root=${2:-}; [ -n "$root" ] || { echo "ERROR: --root 需要目录" >&2; exit 2; }; shift 2 ;;
    -h|--help)  sed -n '2,45p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

# 三条规则的唯一实现。$1 = 被扫的树根, $2 = all|R1|R2|R3; 每条违规打一行 "R<n> <细节>"。
scan() {
  MODE=$1 SCAN_ROOT="$2" python3 - <<'PY'
import os, re, sys
from pathlib import Path

root = Path(os.environ["SCAN_ROOT"]).resolve()
only = os.environ["MODE"]
out = []


def read(p):
    try:
        return p.read_text(errors="ignore")
    except OSError:
        return ""


def strip_comments(text):
    """去掉 // 与 /* */ 注释: 文档里引用 `gtk_window_maximize()` 当反例是常态。"""
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"//[^\n]*", "", text)


STATIC_RX = re.compile(
    r"^\s*(?:pub(?:\([^)]*\))?\s+)?static\s+(?:mut\s+)?([A-Za-z_][A-Za-z0-9_]*)"
)
FN_RX = re.compile(r"\bfn\s+[A-Za-z_][A-Za-z0-9_]*")


MOD_RX = re.compile(r"^\s*(?:pub(?:\([^)]*\))?\s+)?mod\s+([A-Za-z_][A-Za-z0-9_]*)")


def static_decls(path, base_module):
    """[(name, lineno, module_path)] —— 模块路径由文件布局 + 内联 mod 推出来。

    函数**体内**的 static 直接丢掉: Rust 把它作用域限定在该函数内, 不可能遮蔽别人的同名
    项(全仓有 6 处这类: 每个 http_client() 一个 OnceLock、每个 tmp_name() 一个 SEQ 等)。
    """
    decls, stack, pending = [], [], None
    for lineno, line in enumerate(strip_comments(read(path)).splitlines(), 1):
        m = STATIC_RX.match(line)
        if m and not any(e[0] == "fn" for e in stack):
            mods = [e[1] for e in stack if e[0] == "mod"]
            decls.append((m.group(1), lineno, "::".join(base_module + mods)))
        mm = MOD_RX.match(line)
        if mm:
            pending = ("mod", mm.group(1))
        elif FN_RX.search(line):
            pending = ("fn",)
        # 字符串字面量必须先剥掉再数花括号: `let s = "{";` 会让 fn 作用域在解析器眼里
        # 永不闭合, 于是后面真正撞祖先同名的 static 被当成"函数体内"静默放过(假阴性,
        # 2026-12-14 reviewer 用 /tmp/probe3 实测)。剥的是 `"…"` 与 `r"…"`/`r#"…"#`,
        # 单引号仍是字符字面量(lifetime 的 `'a` 也在下一步被清掉)。
        for ch in re.sub(r"'(?:\\.|[^'\\])'", "",
                         re.sub(r'r#*"[^"]*"#*|"(?:\\.|[^"\\])*"', '""', line)):
            if ch == "{":
                stack.append(pending or ("block",))
                pending = None
            elif ch == "}" and stack:
                stack.pop()
    return decls


def file_module(path, src):
    """src/foo/bar.rs → ["foo", "bar"]; src/foo/mod.rs → ["foo"]; src/lib.rs/main.rs → []。"""
    rel = path.relative_to(src).with_suffix("").parts
    if rel and rel[-1] in ("lib", "main", "mod"):
        rel = rel[:-1]
    return list(rel)


def cfg_test_spans(text):
    """`#[cfg(test)]` 覆盖到的行号集合(1-based, 已先剥注释)。

    两种真实形态都要处理, 否则会**吃掉文件尾部的产品代码**:
      · `#[cfg(test)] mod tests { ... }` —— 括号配对到模块结尾;
      · `#[cfg(test)] #[path = "x_tests.rs"] mod tests;` —— **只有声明行**(项目里
        `src/api.rs` / `src/api/playback.rs` 都是这种), 覆盖范围就到分号为止。
    早期实现把第二种一路扫到 EOF, 于是"文件末尾的 static 撞祖先同名"会漏报
    (selftest 的夹具⑪就是这条的回归用例)。
    """
    spans, lines, i = set(), text.splitlines(), 0
    while i < len(lines):
        if not re.match(r"^\s*#\[cfg\(test\)\]", lines[i]):
            i += 1
            continue
        depth, opened, j = 0, False, i
        while j + 1 < len(lines):
            j += 1
            line = lines[j]
            depth += line.count("{") - line.count("}")
            opened = opened or "{" in line
            if opened and depth <= 0:
                break
            if not opened and re.search(r"\bmod\s+\w+\s*;", line):
                break  # 只有声明、没有函数体
        spans.update(range(i, j + 1))
        i = j + 1
    return spans


def r1():
    """同 crate 里 static 与**祖先模块**的同名 static 撞名 ⇒ 违规(正是遮蔽, 不是"同名都算")。

    兄弟模块各有一个同名 static 是合法且无害的(全仓现有一例: ncm-service 的
    fs/fsutil.rs 与 store/loudness_store.rs 各有 `static WRITE_LOCK: Mutex<()>`, 两者
    互不可见) —— 判据只盯 ancestor/descendant 这一对, 因为遮蔽只可能发生在这里:
    子模块 `use super::*` 时, 自己声明的同名项会把祖先那一份静默吃掉(b0a8778 的形态)。
    测试专用代码(*_tests.rs 文件与 #[cfg(test)] 模块)整段跳过: 每个测试文件一个同名
    `static SEQ` 是刻意的(唯一 tmp 名), 判它们只会训练人忽略这道门。
    """
    for crate in sorted(p for p in (root / "core/crates").glob("ncm-*") if (p / "src").is_dir()):
        decls = {}  # (name, module_path) → ["file:line", ...]
        for f in sorted((crate / "src").rglob("*.rs")):
            if f.name.endswith("_tests.rs"):
                continue
            text = strip_comments(read(f))
            test_lines = cfg_test_spans(text)
            for name, lineno, modpath in static_decls(f, file_module(f, crate / "src")):
                if lineno in test_lines:
                    continue
                decls.setdefault((name, modpath), []).append(f"{f.relative_to(root)}:{lineno}")
        for (name, modpath), where in sorted(decls.items()):
            if not modpath:
                continue  # crate 根的 static 没有祖先模块可遮蔽
            owner = modpath.split("::")
            for depth in range(len(owner)):
                anc = "::".join(owner[:depth])
                if (name, anc) in decls:
                    out.append(
                        f"R1 static-shadowing: crate {crate.name} 的模块 {modpath} 声明了 "
                        f"static {name}({', '.join(where)}), 而祖先模块 {anc or '<crate root>'} 也有同名 "
                        f"static({', '.join(decls[(name, anc)])}) —— 子模块里 `use super::*` 会静默读到"
                        "自己那份(未初始化), 正是 arm64 `core not initialized` 的形态; 改名字"
                    )


def r2():
    """gtk_window_maximize 只许在 my_application.cc 的 first_frame_cb 体内。"""
    target = root / "ui/linux/runner/my_application.cc"
    allowed = {}
    if target.is_file():
        allowed = first_frame_span(strip_comments(read(target)))
    for f in sorted((root / "ui/linux").rglob("*")) if (root / "ui/linux").is_dir() else []:
        if not f.is_file() or "/build/" in str(f):
            continue
        for lineno, line in enumerate(strip_comments(read(f)).splitlines(), 1):
            if "gtk_window_maximize" not in line:
                continue
            if f != target:
                out.append(f"R2 maximize-after-first-frame: {f.relative_to(root)}:{lineno} "
                           "调了 gtk_window_maximize —— 只许在 ui/linux/runner/my_application.cc 的 "
                           "first_frame_cb 里(未映射就最大化 ⇒ phosh/phoc 永远不出首帧)")
            elif lineno not in allowed:
                out.append(f"R2 maximize-after-first-frame: {f.relative_to(root)}:{lineno} "
                           "在 first_frame_cb 之外调用 —— 必须等 gtk_widget_show(窗口) 之后再最大化")


def first_frame_span(text):
    """first_frame_cb 函数体的行号集合(用大括号配对, 不猜缩进)。"""
    lines = text.splitlines()
    spans = set()
    for i, line in enumerate(lines):
        if not re.search(r"\bfirst_frame_cb\s*\(", line):
            continue
        depth, started = 0, False
        for j in range(i, len(lines)):
            depth += lines[j].count("{") - lines[j].count("}")
            if "{" in lines[j]:
                started = True
            spans.add(j + 1)
            if started and depth <= 0:
                break
        break
    return spans


def r3():
    """build-android.sh + ci.yml/release.yml 的每条 flutter build apk 都要 split+target-platform。

    只认**同一行**上的参数: 三条链现在都是一行写完(含 `--target-platform` 与
    `--split-per-abi`)。谁把命令拆成续行(行尾反斜杠或 YAML 块), 这里就说"缺参数"——宁可
    报得啰嗦, 也不要因为解析不到而假绿。
    """
    files = [root / "tools/build-android.sh",
             root / ".github/workflows/ci.yml",
             root / ".github/workflows/release.yml"]
    for f in files:
        if not f.is_file():
            out.append(f"R3 split-per-abi-parity: 缺 {f.relative_to(root)} —— ABI 口径无法核对")
            continue
        for lineno, line in enumerate(read(f).splitlines(), 1):
            # YAML/bash 注释里引用命令当反例是常态(ci.yml 有一段解释
            # `flutter build apk --config-only` 由门内生成), 只有真命令行才判。
            if line.lstrip().startswith("#") or "flutter build apk" not in line:
                continue
            missing = [flag for flag in ("--split-per-abi", "--target-platform") if flag not in line]
            if missing:
                out.append(f"R3 split-per-abi-parity: {f.relative_to(root)}:{lineno} "
                           f"flutter build apk 缺 {' '.join(missing)} —— 与发布链 ABI/versionCode 口径分叉"
                           "(split 包才有 1000*ABI 的 versionCode 偏移, 缺了会让老用户升不上来)")


for rule in ("R1", "R2", "R3"):
    if only in ("all", rule):
        globals()[rule.lower()]()

for line in out:
    print(line)
sys.exit(1 if out else 0)
PY
}

count_violations() { scan all "$1" | grep -cE '^R[123] ' || true; }

if [ "$mode" = "count" ]; then
  count_violations "$root"
  exit 0
fi

if [ "$mode" = "gate" ]; then
  violations=$(scan all "$root") && rc=0 || rc=1
  if [ "$rc" != 0 ]; then
    echo "$violations"
    echo
    echo "静态不变量门失败: 上面每一条都对应一次只在特定平台/产物上暴露的历史回归(见文件头)。"
    exit 1
  fi
  echo "OK: 静态不变量全绿(R1 static 遮蔽 / R2 maximize 位置 / R3 split-per-abi 口径)"
  exit 0
fi

# ---- --selftest: 在临时树里造夹具, 断言三条各自变红、全部合规的夹具全绿 ----
# 每类夹具都是**历史回归的最小复刻**(不是随手编的语法错误), 所以这条负控同时证明
# "判据能抓到当年那次事故"。
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ncm-static-invariants.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fails=0
expect() { # expect <描述> <期望: 绿|红> <规则: all|R1|R2|R3> <树根>
  local desc=$1 want=$2 rule=$3 tree=$4 got
  got=$(scan "$rule" "$tree" >/tmp/ncm-static-selftest.txt 2>&1 && echo 绿 || echo 红)
  if [ "$got" = "$want" ]; then
    printf '  OK   %-46s %s\n' "$desc" "$got"
  else
    printf '  BAD  %-46s 期望 %s 实得 %s\n' "$desc" "$want" "$got"
    sed -n '1,6p' /tmp/ncm-static-selftest.txt | sed 's/^/         /'
    fails=$((fails + 1))
  fi
}

# ---- 夹具 1: 好树(三条都合规) ----
good=$tmp/good
mkdir -p "$good/core/crates/ncm-demo/src/api" "$good/ui/linux/runner" "$good/tools" "$good/.github/workflows"
cat > "$good/core/crates/ncm-demo/src/api.rs" <<'RS'
static DATA_DIR: &str = "/tmp/ncm";
pub fn data_dir() -> &'static str { DATA_DIR }
RS
cat > "$good/core/crates/ncm-demo/src/api/playback.rs" <<'RS'
pub fn player_dir() -> &'static str { crate::api::data_dir() }
fn client() -> &'static str {
    static CLIENT: &str = "c";
    CLIENT
}
RS
cat > "$good/ui/linux/runner/my_application.cc" <<'CC'
static void first_frame_cb(MyApplication* self, FlView* view) {
  GtkWindow* window = GTK_WINDOW(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  gtk_widget_show(GTK_WIDGET(window));
  // 注释里提到 gtk_window_maximize() 不算调用(判据先剥注释)
  if (self->start_maximized) {
    gtk_window_maximize(window);
  }
}
CC
cat > "$good/tools/build-android.sh" <<'SH'
flutter build apk --debug --split-per-abi --target-platform android-arm64,android-x64
SH
for f in ci release; do
  cat > "$good/.github/workflows/$f.yml" <<'YML'
      - run: flutter build apk --release --split-per-abi --target-platform android-arm64
YML
done

# ---- 夹具 2: 祖先同名 static(b0a8778 的 DATA_DIR 遮蔽: 子模块重复声明祖先的那一份) ----
bad_static=$tmp/bad-static
cp -r "$good" "$bad_static"
cat >> "$bad_static/core/crates/ncm-demo/src/api/playback.rs" <<'RS'
static DATA_DIR: &str = "";
RS

# ---- 夹具 6: 兄弟模块同名 ⇒ 必须**绿**(真仓的 fsutil/loudness_store WRITE_LOCK 形态) ----
sibling=$tmp/sibling-same
cp -r "$good" "$sibling"
cat > "$sibling/core/crates/ncm-demo/src/store.rs" <<'RS'
static DATA_DIR: &str = "/tmp/ncm/store";
pub fn store_dir() -> &'static str { DATA_DIR }
RS

# ---- 夹具 7: 无关同名(另一个 crate 里同名) ⇒ 必须绿 ----
unrelated=$tmp/unrelated-same
cp -r "$good" "$unrelated"
mkdir -p "$unrelated/core/crates/ncm-other/src"
cat > "$unrelated/core/crates/ncm-other/src/lib.rs" <<'RS'
static DATA_DIR: &str = "/tmp/ncm/other";
pub fn dir() -> &'static str { DATA_DIR }
RS

# ---- 夹具 8: 子模块撞 **crate root** 的同名 ⇒ 必须红(祖先在图里的顶端) ----
bad_root=$tmp/bad-root-shadow
cp -r "$good" "$bad_root"
cat > "$bad_root/core/crates/ncm-demo/src/lib.rs" <<'RS'
static KERNEL_DIR: &str = "/tmp/ncm";
RS
cat > "$bad_root/core/crates/ncm-demo/src/outer.rs" <<'RS'
static KERNEL_DIR: &str = "";
RS

# ---- 夹具 9: 函数体内的同名 ⇒ 必须绿(作用域限死在该函数, 遮蔽不了别人) ----
fn_local=$tmp/fn-local-same
cp -r "$good" "$fn_local"
cat >> "$fn_local/core/crates/ncm-demo/src/api/playback.rs" <<'RS'
fn local_dir() -> &'static str {
    static DATA_DIR: &str = "/tmp/local";
    DATA_DIR
}
RS

# ---- 夹具 10: 测试专用的同名 ⇒ 必须绿(*_tests.rs 每个文件一个 SEQ 是刻意的) ----
test_only=$tmp/test-only-same
cp -r "$good" "$test_only"
cat > "$test_only/core/crates/ncm-demo/src/api_tests.rs" <<'RS'
static SEQ: usize = 0;
RS

# ---- 夹具 11: `#[cfg(test)] mod tests;` 之后的产品代码仍要判 ⇒ 必须红 ----
# (回归: 早期实现把 "只有声明、没有函数体" 的测试模块一路扫到 EOF, 于是文件末尾的
#  同名 static 被当成测试代码跳过 —— 直接假绿。真仓 api.rs / api/playback.rs 就是这个形态。)
tail_after_tests=$tmp/bad-after-test-decl
cp -r "$good" "$tail_after_tests"
cat >> "$tail_after_tests/core/crates/ncm-demo/src/api/playback.rs" <<'RS'
#[cfg(test)]
#[path = "playback_tests.rs"]
mod tests;

static DATA_DIR: &str = "";
RS

# ---- 夹具 12: 字符串里的 `{` 之后的祖先同名 static ⇒ 必须红(解析器剥字符串的回归) ----
# (回归: R1 早期按原始行数花括号, `fn one_liner() { let s = "{"; }` 让 fn 作用域永不闭合,
#  后面的 `static DATA_DIR` 被当成"函数体内"放过 —— reviewer 2026-12-14 用 /tmp/probe3 实测。)
brace_in_string=$tmp/bad-brace-in-string
cp -r "$good" "$brace_in_string"
cat >> "$brace_in_string/core/crates/ncm-demo/src/api/playback.rs" <<'RS'
fn one_liner() -> &'static str { let s = "{"; s }
static DATA_DIR: &str = "";
RS

# ---- 夹具 3: maximize 出现在 first_frame_cb 之外(eb5bebd 的 activate 版本) ----
bad_max=$tmp/bad-maximize
cp -r "$good" "$bad_max"
cat >> "$bad_max/ui/linux/runner/my_application.cc" <<'CC'
static void my_application_activate(GApplication* application) {
  GtkWindow* window = GTK_WINDOW(gtk_window_new());
  gtk_window_maximize(window);
}
CC

# ---- 夹具 4: 缺 --split-per-abi(发布链与本地链分叉的那个版本) ----
bad_abi=$tmp/bad-split
cp -r "$good" "$bad_abi"
cat > "$bad_abi/tools/build-android.sh" <<'SH'
flutter build apk --debug --target-platform android-arm64,android-x64
SH

# ---- 夹具 5: 缺 --target-platform(split 但没有口径) ----
bad_abi2=$tmp/bad-target
cp -r "$good" "$bad_abi2"
cat > "$bad_abi2/.github/workflows/ci.yml" <<'YML'
      - run: flutter build apk --release --split-per-abi
YML

echo "check-static-invariants --selftest"
expect "好夹具(三条都合规)"                 绿 all "$good"
expect "好夹具 R1 单独"                     绿 R1  "$good"
expect "好夹具 R2 单独"                     绿 R2  "$good"
expect "好夹具 R3 单独"                     绿 R3  "$good"
expect "夹具②子模块撞祖先同名 ⇒ R1 变红"    红 R1  "$bad_static"
expect "夹具②对 R2/R3 无影响"               绿 R2  "$bad_static"
expect "夹具③maximize 在 first_frame_cb 外" 红 R2  "$bad_max"
expect "夹具③对 R1/R3 无影响"               绿 R1  "$bad_max"
expect "夹具④缺 --split-per-abi"            红 R3  "$bad_abi"
expect "夹具⑤缺 --target-platform"          红 R3  "$bad_abi2"
expect "夹具④对 R2 无影响"                  绿 R2  "$bad_abi"
# 「放宽」本身也要有判据: 谁把 R1 改回字面口径(同 crate 同名即红), 下面三条会当场变红。
expect "夹具⑥兄弟模块同名 ⇒ 绿(不许误伤)"  绿 R1  "$sibling"
expect "夹具⑦跨 crate 同名 ⇒ 绿"            绿 R1  "$unrelated"
expect "夹具⑧子模块撞 crate root ⇒ 红"      红 R1  "$bad_root"
expect "夹具⑨函数体内同名 ⇒ 绿(作用域排除)" 绿 R1  "$fn_local"
expect "夹具⑩测试专用同名 ⇒ 绿"             绿 R1  "$test_only"
expect "夹具⑪测试声明之后的产品 static ⇒ 红" 红 R1  "$tail_after_tests"
expect "夹具⑫字符串里的 { 之后的祖先同名 static ⇒ 红" 红 R1 "$brace_in_string"

if [ "$fails" != 0 ]; then
  echo "selftest 失败: $fails 条负控不符合预期(判据是装饰)"
  exit 1
fi
if [ "$(count_violations "$good")" != 0 ]; then
  echo "selftest 失败: 好夹具的违规计数不是 0(--count 口径漂了)"
  exit 1
fi
echo "selftest OK: 12 类夹具 / 18 条负控全部符合预期(好夹具全绿, 三条规则各自变红, R1 的放宽面与排除面各自有绿色对照)"
