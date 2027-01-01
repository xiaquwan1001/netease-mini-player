#!/usr/bin/env bash
# Apple 启动/目录重启冒烟探针(仅测试入口 + 离线夹具可测).
#
# 用法:
#   bash tools/apple-smoke.sh [--required] [macos|ios-simulator ...]
# 环境变量:
#   APPLE_SMOKE_TIMEOUT=60          单次冷启动超时(秒)
#   APPLE_SMOKE_IOS_DEVICE=<udid>   指定 iOS 模拟器(不打印)
#
# 行为: 用测试入口 integration_test/apple_startup_smoke.dart 构建无签名测试包,
# 冷启动两次(first/second), 校验实际 RustLib.init / FRB hash / rust.init /
# 沙盒可写 / 同目录第二次启动复用设备标识的阶段标记; 任意缺失、FAIL 标记、非零
# 退出或超时都必须非零退出. 只输出阶段名与错误码, 不打印路径/设备标识/凭据.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

die() { echo "ERROR: $*" >&2; exit 1; }

required=0
targets=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --required) required=1 ;;
    macos|ios-simulator) targets+=("$1") ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) echo "用法: $0 [--required] [macos|ios-simulator ...]" >&2; exit 2 ;;
  esac
  shift
done

if [ "$(uname -s)" != Darwin ]; then
  if [ "$required" -eq 1 ]; then
    die "apple-smoke 需要 macOS + Xcode/Flutter/simctl"
  fi
  echo "SKIP apple-smoke: 需要 macOS + Xcode/Flutter/simctl"
  exit 0
fi

command -v flutter >/dev/null || die "apple-smoke: 找不到 flutter"
command -v xcrun >/dev/null || die "apple-smoke: 找不到 xcrun"

timeout_sec=${APPLE_SMOKE_TIMEOUT:-60}
case "$timeout_sec" in
  ''|*[!0-9]*) die "APPLE_SMOKE_TIMEOUT 必须是正整数秒" ;;
esac
[ "$timeout_sec" -gt 0 ] || die "APPLE_SMOKE_TIMEOUT 必须大于 0"

[ "${#targets[@]}" -gt 0 ] || targets=(macos ios-simulator)

tmpdir=$(mktemp -d)
# 每次执行使用同一对随机标记，避免第二个目录中残留的上次摘要误过门。
export APPLE_SMOKE_RUN="${tmpdir##*/}"
bundle_id=io.github.xiaquwan1001.minincm.ios.dev
installed_device=''
cleanup() {
  # 仅在本次安装成功后才接管清理；启动失败或超时也不能污染下次运行。
  if [ -n "$installed_device" ]; then
    xcrun simctl uninstall "$installed_device" "$bundle_id" >/dev/null 2>&1 ||
      echo "ERROR: ios-simulator: 清理测试包失败" >&2
  fi
  rm -rf "$tmpdir"
}
trap cleanup EXIT

run_with_timeout() {
  local limit=$1 out=$2
  shift 2
  # 关闭标准输入，避免 simctl --console 系交互路径等待终端输入。
  "$@" </dev/null >"$out" 2>&1 &
  local pid=$!
  local waited=0
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$limit" ]; then
      kill -TERM "$pid" 2>/dev/null || true
      sleep 1
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      return 124
    fi
    sleep 1
    waited=$((waited + 1))
  done
  wait "$pid"
}

# 仅允许静态白名单中的失败码进入输出，避免把日志中的任意动态值带出。
is_known_failure_code() {
  case "$1" in
    missing_run|bad_phase|invalid_prior_receipt|not_apple|data_dir_unavailable|data_dir_invalid|\
    probe_dir_link|probe_dir_missing|probe_dir_unavailable|\
    write_probe_mismatch|sandbox_not_writable|rust_lib_init_failed|\
    ffi_ping_mismatch|ffi_ping_failed|rust_init_failed|missing_device_id|\
    unexpected_logged_in|rust_data_dir_mismatch|digest_write_failed|\
    digest_missing|digest_read_failed|device_identity_changed)
      return 0 ;;
    *) return 1 ;;
  esac
}

apple_smoke_receipt_name='apple_smoke_receipt.txt'

# 回执只产生静态诊断标签, 绝不回显其内容/路径/运行标记.
receipt_label() {
  local status=$1 code=''
  case "$status" in
    no_receipt) echo '无Dart入口回执' ;;
    ok) echo '回执完整' ;;
    dart_main_before_binding) echo '进入Dart但绑定未就绪' ;;
    binding_before_data_dir) echo '绑定就绪但未请求目录' ;;
    data_dir_request_no_response) echo '目录请求无响应' ;;
    data_dir_responded_no_stage) echo '目录已响应' ;;
    partial_after_data_dir) echo '目录后阶段不完整' ;;
    stale) echo '回执过期' ;;
    phase_mismatch) echo '回执阶段不符' ;;
    conflict) echo '回执冲突' ;;
    invalid) echo '回执无效' ;;
    link) echo '回执链接非法' ;;
    container_unavailable) echo '回执容器不可用' ;;
    fail:*)
      code=${status#fail:}
      if is_known_failure_code "$code"; then echo "回执失败 $code"; else echo '回执无效'; fi
      ;;
    *) echo '回执无效' ;;
  esac
}

# 只接受 get_app_container data 给出的绝对容器, 拒绝换行/点段/符号链接.
ios_container_tmp() {
  local udid=$1 container
  container=$(xcrun simctl get_app_container "$udid" "$bundle_id" data 2>/dev/null) || return 1
  case "$container" in /*) ;; *) return 1 ;; esac
  case "$container" in
    *$'\n'*|*$'\r'*|*/../*|*/..|*/./*|*/.|*//*) return 1 ;;
  esac
  [ ! -L "$container" ] || return 1
  [ -d "$container" ] || return 1
  [ ! -L "$container/tmp" ] || return 1
  [ -d "$container/tmp" ] || return 1
  printf '%s' "$container/tmp"
}

# 仅在本次新装的应用中读文件，不在宿主机按容器路径删除文件。
# 第二次启动未覆盖的首轮回执会被 phase 检查拒绝。

# 校验本次启动的阶段回执: 绑定 run/phase, 拒绝旧文件/错容器/链接/冲突.
# 输出固定状态标记; ok 表示完整有效且 result=PASS. 不打印文件内容.
read_ios_receipt() {
  local udid=$1 expected_phase=$2 expected_run=$3 tmp receipt line
  local first=1 invalid=0 conflict=0 have_run=0 have_phase=0
  local run_val='' phase_val='' result='' code='' identity_seen=''
  local last_idx=0 idx name size
  tmp=$(ios_container_tmp "$udid") || { echo 'container_unavailable'; return 0; }
  receipt="$tmp/$apple_smoke_receipt_name"
  if [ -L "$receipt" ]; then echo 'link'; return 0; fi
  if [ ! -e "$receipt" ]; then echo 'no_receipt'; return 0; fi
  if [ ! -f "$receipt" ]; then echo 'invalid'; return 0; fi
  size=$(wc -c < "$receipt" 2>/dev/null | tr -d ' ') || { echo 'invalid'; return 0; }
  case "$size" in ''|*[!0-9]*) echo 'invalid'; return 0 ;; esac
  [ "$size" -le 4096 ] || { echo 'invalid'; return 0; }
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    if [ "$first" -eq 1 ]; then
      first=0
      if [ "$line" != "APPLE_SMOKE_RECEIPT v1" ]; then echo 'invalid'; return 0; fi
      continue
    fi
    if [ -n "$result" ] && { [ "$result" != FAIL ] || [[ $line != code=* ]]; }; then
      echo 'conflict'; return 0
    fi
    case "$line" in
      run=*)
        if [ "$have_run" -ne 0 ]; then conflict=1; continue; fi
        have_run=1; run_val=${line#run=}
        ;;
      phase=*)
        if [ "$have_phase" -ne 0 ]; then conflict=1; continue; fi
        have_phase=1; phase_val=${line#phase=}
        ;;
      step=*)
        name=${line#step=}
        case "$name" in
          dart_main) idx=1 ;;
          binding_ready) idx=2 ;;
          data_dir_request) idx=3 ;;
          data_dir_response) idx=4 ;;
          data_dir) idx=5 ;;
          sandbox_write) idx=6 ;;
          rust_lib_init) idx=7 ;;
          frb_hash) idx=8 ;;
          ffi_ping) idx=9 ;;
          rust_init) idx=10 ;;
          device_identity_first_launch|device_identity_reused)
            idx=11; identity_seen=$name ;;
          *) idx=0 ;;
        esac
        if [ "$idx" -eq 0 ] || [ "$idx" -ne $((last_idx + 1)) ]; then conflict=1; continue; fi
        last_idx=$idx
        ;;
      result=*)
        if [ -n "$result" ]; then conflict=1; continue; fi
        result=${line#result=}
        case "$result" in PASS|FAIL) ;; *) invalid=1 ;; esac
        ;;
      code=*)
        if [ "$result" != FAIL ] || [ -n "$code" ]; then conflict=1; continue; fi
        code=${line#code=}
        ;;
      *) invalid=1 ;;
    esac
  done < "$receipt"
  if [ "$first" -eq 1 ]; then echo 'invalid'; return 0; fi
  if [ "$invalid" -eq 1 ] || [ "$have_run" -eq 0 ] || [ "$have_phase" -eq 0 ]; then
    echo 'invalid'; return 0
  fi
  if [ "$conflict" -eq 1 ]; then echo 'conflict'; return 0; fi
  if [ -z "$run_val" ] || [ -z "$phase_val" ]; then echo 'invalid'; return 0; fi
  if [ "$phase_val" != first ] && [ "$phase_val" != second ]; then echo 'invalid'; return 0; fi
  if [ -n "$identity_seen" ]; then
    case "$phase_val" in
      first) [ "$identity_seen" = device_identity_first_launch ] || conflict=1 ;;
      second) [ "$identity_seen" = device_identity_reused ] || conflict=1 ;;
    esac
  fi
  if [ "$conflict" -eq 1 ]; then echo 'conflict'; return 0; fi
  if [ "$run_val" != "$expected_run" ]; then echo 'stale'; return 0; fi
  if [ "$phase_val" != "$expected_phase" ]; then echo 'phase_mismatch'; return 0; fi
  if [ "$result" = FAIL ]; then
    if [ -z "$code" ] || ! is_known_failure_code "$code"; then echo 'invalid'; return 0; fi
    echo "fail:$code"; return 0
  fi
  if [ "$result" = PASS ]; then
    if [ -n "$code" ] || [ "$last_idx" -ne 11 ]; then echo 'conflict'; return 0; fi
    echo 'ok'; return 0
  fi
  if [ -n "$code" ]; then echo 'conflict'; return 0; fi
  case "$last_idx" in
    0) echo 'invalid' ;;
    1) echo 'dart_main_before_binding' ;;
    2) echo 'binding_before_data_dir' ;;
    3) echo 'data_dir_request_no_response' ;;
    4) echo 'data_dir_responded_no_stage' ;;
    *) echo 'partial_after_data_dir' ;;
  esac
  return 0
}

# simctl 可能带时间戳或 CRLF。先查整份日志中的 FAIL，它优先于任何 PASS。
# 只显示白名单内的失败码或固定的阶段名，不回显原始行。
run_phase_checks() {
  local target=$1 phase=$2 rc=$3 out=$4 receipt=${5:-} line code='' stage identity diag='' note=''
  local fail='APPLE_SMOKE_(RESULT|STAGE [^ ]+) FAIL'
  if line=$(LC_ALL=C grep -aEm1 "$fail" "$out"); then
    line=${line%$'\r'}
    if [[ $line =~ APPLE_SMOKE_STAGE[[:space:]]+[^[:space:]]+[[:space:]]+FAIL[[:space:]]+([^[:space:]]+) ]]; then
      code=${BASH_REMATCH[1]}
    elif [[ $line =~ APPLE_SMOKE_RESULT[[:space:]]+FAIL.*code=([^[:space:]]+) ]]; then
      code=${BASH_REMATCH[1]}
    fi
    is_known_failure_code "$code" || code=unknown_code
    diag="明确失败 $code"
  elif ! LC_ALL=C grep -aq '[^[:space:]]' "$out"; then
    diag='空输出'
  else
    identity=device_identity_first_launch
    if [ "$phase" = second ]; then identity=device_identity_reused; fi
    for stage in data_dir sandbox_write rust_lib_init frb_hash ffi_ping rust_init "$identity"; do
      if ! grep -aFq "APPLE_SMOKE_STAGE $stage PASS" "$out"; then
        diag="缺失阶段 $stage"
        break
      fi
    done
    if [ -z "$diag" ] && ! grep -aFq "APPLE_SMOKE_RESULT PASS phase=$phase" "$out"; then
      diag='缺失阶段 result_pass'
    fi
  fi
  if [ "$target" = ios-simulator ]; then
    if [ -n "$code" ]; then
      case "$receipt" in
        ok) note='[回执冲突]' ;;
        fail:*)
          [ "${receipt#fail:}" = "$code" ] || note='[回执冲突]'
          ;;
        *) ;;
      esac
    elif [ -n "$diag" ]; then
      case "$receipt" in
        ok) note='[回执有效但控制台缺标]' ;;
        *) note="[$(receipt_label "$receipt")]" ;;
      esac
    elif [ "$receipt" != ok ]; then
      case "$receipt" in
        stale|phase_mismatch|conflict|invalid|link|container_unavailable)
          note="[$(receipt_label "$receipt")]" ;;
        *) note='[回执冲突]' ;;
      esac
    fi
  fi
  if [ "$rc" -ne 0 ]; then
    die "$target $phase: 探针退出码 $rc${diag:+ [$diag]}${note:+ $note}"
  fi
  if [ -n "$diag" ] || [ -n "$note" ]; then
    die "$target $phase: 初始化/校验标记不完整或失败${diag:+ [$diag]}${note:+ $note}"
  fi
}

smoke_macos() {
  echo "+ flutter build macos --debug -t integration_test/apple_startup_smoke.dart"
  cd "$ROOT/ui"
  flutter pub get >"$tmpdir/pub.log" 2>&1 || die "macos: pub get 失败"
  flutter build macos --debug -t integration_test/apple_startup_smoke.dart >"$tmpdir/macos-build.log" 2>&1 || die "macos: 测试入口构建失败"
  local bin="$ROOT/ui/build/macos/Build/Products/Debug/MiniNCM.app/Contents/MacOS/MiniNCM"
  [ -x "$bin" ] || die "macos: 未找到测试入口可执行文件"
  local phase rc
  for phase in first second; do
    rc=0
    export APPLE_SMOKE_PHASE="$phase"
    run_with_timeout "$timeout_sec" "$tmpdir/macos-$phase.log" "$bin" || rc=$?
    if [ "$rc" -eq 124 ]; then
      die "macos $phase: 探针超时(${timeout_sec}s)"
    fi
    run_phase_checks macos "$phase" "$rc" "$tmpdir/macos-$phase.log"
  done
  echo "PASS apple-smoke: macos (two cold launches, device identity reused)"
}

smoke_ios_simulator() {
  local udid="" list="" app bin phase rc runtime
  if [ -n "${APPLE_SMOKE_IOS_DEVICE:-}" ]; then
    udid=$APPLE_SMOKE_IOS_DEVICE
  else
    list=$(xcrun simctl list devices available 2>/dev/null) || die "ios-simulator: 无法列出模拟器"
    udid=$(printf '%s\n' "$list" | sed -n -E \
      's/^[[:space:]]+iPhone[^()]*\(([0-9A-Fa-f-]{36})\)[[:space:]]+\(Booted\).*/\1/p' | head -1)
    if [ -z "$udid" ]; then
      udid=$(printf '%s\n' "$list" | sed -n -E \
        's/^[[:space:]]+iPhone[^()]*\(([0-9A-Fa-f-]{36})\)[[:space:]]+\(Shutdown\).*/\1/p' | head -1)
    fi
  fi
  [ -n "$udid" ] || die "ios-simulator: 找不到可用 arm64 iPhone 模拟器"
  # 仅报告选中设备所属的数字版本，不输出设备名、UDID 或完整清单。
  if [ -n "${list:-}" ]; then
    runtime=$(awk -v id="($udid)" '
      /^-- / { version = ($2 == "iOS" && $3 ~ /^[0-9]+([.][0-9]+)+$/) ? $3 : "" }
      index($0, id) { print version; exit }' <<< "$list")
    if [ -n "$runtime" ]; then echo "ios-simulator: iOS $runtime"; fi
  fi
  echo "+ flutter build ios --simulator --debug -t integration_test/apple_startup_smoke.dart"
  cd "$ROOT/ui"
  flutter pub get >"$tmpdir/pub.log" 2>&1 || die "ios-simulator: pub get 失败"
  # simctl 子进程的环境变量未必能传到 Dart。两次冷启动复用同一个带本轮标记的包，
  # Dart 仅凭完整的首轮回执进入第二阶段；宿主仍独立逐轮校验输出与回执。
  flutter build ios --simulator --debug -t integration_test/apple_startup_smoke.dart \
    --dart-define="APPLE_SMOKE_RUN=$APPLE_SMOKE_RUN" >"$tmpdir/ios-build.log" 2>&1 || die "ios-simulator: 测试入口构建失败"
  app="$ROOT/ui/build/ios/Debug-iphonesimulator/Runner.app"
  bin="$app/Runner"
  [ -d "$app" ] && [ -x "$bin" ] || die "ios-simulator: 未找到模拟器产物"
  xcrun simctl boot "$udid" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1 || die "ios-simulator: 启动失败"
  # 不卸载或覆盖已有的开发包，避免删除本地用户的沙盒。CI 使用空模拟器。
  if xcrun simctl get_app_container "$udid" "$bundle_id" >/dev/null 2>&1; then
    die "ios-simulator: 请指定未安装开发包的专用模拟器"
  fi
  xcrun simctl install "$udid" "$app" >/dev/null 2>&1 || die "ios-simulator: 安装失败"
  installed_device=$udid
  local receipt_status
  for phase in first second; do
    rc=0
    # 非交互采集不依赖 pty：用 --console 保持附加到进程退出并收集 stdout/stderr；
    # 关闭 stdin 避免等待终端输入。
    run_with_timeout "$timeout_sec" "$tmpdir/ios-$phase.log" \
      xcrun simctl launch --console --terminate-running-process "$udid" "$bundle_id" || rc=$?
    receipt_status=$(read_ios_receipt "$udid" "$phase" "$APPLE_SMOKE_RUN" 2>/dev/null) || receipt_status=invalid
    if [ "$rc" -eq 124 ]; then
      xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
      die "ios-simulator $phase: 探针超时(${timeout_sec}s) [$(receipt_label "$receipt_status")]"
    fi
    run_phase_checks ios-simulator "$phase" "$rc" "$tmpdir/ios-$phase.log" "$receipt_status"
  done
  xcrun simctl uninstall "$udid" "$bundle_id" >/dev/null 2>&1 || die "ios-simulator: 清理测试包失败"
  installed_device=''
  echo "PASS apple-smoke: ios-simulator (two cold launches, device identity reused)"
}

for target in "${targets[@]}"; do
  case "$target" in
    macos) smoke_macos ;;
    ios-simulator) smoke_ios_simulator ;;
  esac
done
