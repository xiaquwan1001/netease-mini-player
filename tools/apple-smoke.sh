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
  "$@" >"$out" 2>&1 &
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

check_markers() {
  local phase=$1 out=$2 stage
  for stage in data_dir sandbox_write rust_lib_init frb_hash ffi_ping rust_init; do
    grep -Fq "APPLE_SMOKE_STAGE $stage PASS" "$out" || return 1
  done
  if [ "$phase" = first ]; then
    stage=device_identity_first_launch
  else
    stage=device_identity_reused
  fi
  grep -Fq "APPLE_SMOKE_STAGE $stage PASS" "$out" || return 1
  if grep -Eq 'APPLE_SMOKE_(RESULT FAIL|STAGE [^ ]+ FAIL)' "$out"; then
    return 1
  fi
  grep -Fq "APPLE_SMOKE_RESULT PASS phase=$phase" "$out" || return 1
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
    [ "$rc" -eq 0 ] || die "macos $phase: 探针退出码 $rc"
    if ! check_markers "$phase" "$tmpdir/macos-$phase.log"; then
      die "macos $phase: 初始化/校验标记不完整或失败"
    fi
  done
  echo "PASS apple-smoke: macos (two cold launches, device identity reused)"
}

smoke_ios_simulator() {
  local udid="" list app bin phase rc
  if [ -n "${APPLE_SMOKE_IOS_DEVICE:-}" ]; then
    udid=$APPLE_SMOKE_IOS_DEVICE
  else
    list=$(xcrun simctl list devices available)
    udid=$(printf '%s\n' "$list" | sed -n -E \
      's/^[[:space:]]+iPhone[^()]*\(([0-9A-Fa-f-]{36})\)[[:space:]]+\(Booted\).*/\1/p' | head -1)
    if [ -z "$udid" ]; then
      udid=$(printf '%s\n' "$list" | sed -n -E \
        's/^[[:space:]]+iPhone[^()]*\(([0-9A-Fa-f-]{36})\)[[:space:]]+\(Shutdown\).*/\1/p' | head -1)
    fi
  fi
  [ -n "$udid" ] || die "ios-simulator: 找不到可用 arm64 iPhone 模拟器"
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
    run_with_timeout "$timeout_sec" "$tmpdir/ios-$phase.log" \
      xcrun simctl launch --console-pty --terminate-running-process "$udid" "$bundle_id" || rc=$?
    if [ "$rc" -eq 124 ]; then
      xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
      die "ios-simulator $phase: 探针超时(${timeout_sec}s)"
    fi
    [ "$rc" -eq 0 ] || die "ios-simulator $phase: 探针退出码 $rc"
    if ! check_markers "$phase" "$tmpdir/ios-$phase.log"; then
      die "ios-simulator $phase: 初始化/校验标记不完整或失败"
    fi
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
