#!/usr/bin/env bash
# Sourced by device entry points, never by a build.
ncm_lease() {
  local mode=$1 target
  shift
  target=$(dev-lease serial --group android-test) || exit 2
  if [[ -z ${DEV_LEASE_SERIAL:-} ]]; then
    exec dev-lease run "ncm:${1##*/}" -s "$target" --mode "$mode" -- bash "$@"
  fi
  [[ $target == "$DEV_LEASE_SERIAL" ]] || exit 2
  case "${DEV_LEASE_MODE:-}:$mode" in
    exclusive:*|critical:*|recover:*|ui:ui|read:read) ;;
    *) echo "设备租约模式不匹配，需要 $mode" >&2; exit 2 ;;
  esac
  export ANDROID_SERIAL="$target"
}

ncm_online() {
  local state
  state=$(adb -s "$ANDROID_SERIAL" get-state 2>/dev/null) && [[ ${state%$'\r'} == device ]]
}
