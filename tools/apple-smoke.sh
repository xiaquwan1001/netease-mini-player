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
export SIMCTL_CHILD_APPLE_SMOKE_RUN="$APPLE_SMOKE_RUN"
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
    missing_run|bad_phase|not_apple|data_dir_unavailable|data_dir_invalid|\
    probe_dir_link|probe_dir_missing|probe_dir_unavailable|\
    write_probe_mismatch|sandbox_not_writable|rust_lib_init_failed|\
    ffi_ping_mismatch|ffi_ping_failed|rust_init_failed|missing_device_id|\
    unexpected_logged_in|rust_data_dir_mismatch|digest_write_failed|\
    digest_missing|digest_read_failed|device_identity_changed)
      return 0 ;;
    *) return 1 ;;
  esac
}

# simctl 可能带时间戳或 CRLF。先查整份日志中的 FAIL，它优先于任何 PASS。
# 只显示白名单内的失败码或固定的阶段名，不回显原始行。
run_phase_checks() {
  local target=$1 phase=$2 rc=$3 out=$4 line code='' stage identity diag=''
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
  if [ "$rc" -ne 0 ]; then
    die "$target $phase: 探针退出码 $rc${diag:+ [$diag]}"
  fi
  [ -z "$diag" ] || die "$target $phase: 初始化/校验标记不完整或失败 [$diag]"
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
  flutter build ios --simulator --debug -t integration_test/apple_startup_smoke.dart >"$tmpdir/ios-build.log" 2>&1 || die "ios-simulator: 测试入口构建失败"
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
  for phase in first second; do
    rc=0
    export SIMCTL_CHILD_APPLE_SMOKE_PHASE="$phase"
    # 非交互采集不依赖 pty：用 --console 保持附加到进程退出并收集 stdout/stderr；
    # 关闭 stdin 避免等待终端输入。
    run_with_timeout "$timeout_sec" "$tmpdir/ios-$phase.log" \
      xcrun simctl launch --console --terminate-running-process "$udid" "$bundle_id" || rc=$?
    if [ "$rc" -eq 124 ]; then
      xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
      die "ios-simulator $phase: 探针超时(${timeout_sec}s)"
    fi
    run_phase_checks ios-simulator "$phase" "$rc" "$tmpdir/ios-$phase.log"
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
