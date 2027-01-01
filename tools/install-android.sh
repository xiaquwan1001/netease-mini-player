#!/usr/bin/env bash
# 装到真机并抓首屏日志.
# 安装过程中可能需要在设备上确认。
# 未点确认(或屏幕锁着)时报 INSTALL_FAILED_ABORTED: User rejected permissions, 不是脚本问题.
# 走 push + pm install 只是避开 streamed install 的额外弹窗, 二次确认仍然存在.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
source tools/env.sh

APK="${1:-ui/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk}"
[ -f "$APK" ] || { echo "missing $APK (先跑 tools/build-android.sh)"; exit 1; }

source tools/devui/lease.sh
ncm_lease exclusive "$ROOT/tools/install-android.sh" "$@"
ncm_online || { echo "设备 $ANDROID_SERIAL 不在线" >&2; exit 3; }
SERIAL=$ANDROID_SERIAL
PKG=com.minincm.minincm
case "${APK##*/}" in
  *-debug.apk|MiniNCM-debug-*.apk) PKG+=.dev ;;
esac

echo "device: $SERIAL"
echo "==> 马上会在手机上弹出安装确认, 请点「安装/继续安装」(脚本会一直等)"
adb -s "$SERIAL" push "$APK" /data/local/tmp/minincm.apk
adb -s "$SERIAL" shell pm install -r -t /data/local/tmp/minincm.apk
adb -s "$SERIAL" shell am force-stop "$PKG"
adb -s "$SERIAL" logcat -c
adb -s "$SERIAL" shell am start -n "$PKG/com.minincm.minincm.MainActivity"
sleep 5
adb -s "$SERIAL" logcat -d | grep -iE 'flutter|ncm|MediaSession|ExoPlayer|AndroidRuntime|FATAL' | tail -30
