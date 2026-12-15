#!/usr/bin/env bash
# 【已退役 / retired】多分辨率 UI 目视矩阵(安卓; 会改 wm size/density ⇒ **只用模拟器**, 真机 serial 一律拒绝)。
#
# **2026-12-09 起本机模拟器已全部退役**(AVD/system-image/emulator 包全删, `~/bin/avd` 只打退役提示)
# ⇒ 本脚本在本机**跑不了**(需要任一台 `emulator-*`), 仅保留代码与能力说明, 不改行为/不静默改真机。
# 替代入口: 设备级验证走 `tools/devui/androidtest`(真机 P40 Pro) 或按次租约 `dev-lease run ncm:<任务> -- <cmd>`;
# 分辨率覆盖改用 widget test(`tester.view.physicalSize`)或 Release 上目视。
#
# 为什么需要它: 版面回归(面板高度 / 拖拽条安全区 / 分享卡排版 / 上下黑边)在
# 362x797 上看不出来, 换一组分辨率就现形 —— 2026-12-02 实测同一份 0.6 屏高面板在
# 362x797 上留 129dp 空白、800x1280 上留 419dp(屏高 33%)。
#
# 用法:
#   bash tools/verify-ui-resolutions.sh                       # 用已连的模拟器 + 现有 APK
#   bash tools/verify-ui-resolutions.sh --serial emulator-5556
#   bash tools/verify-ui-resolutions.sh --apk ui/build/app/outputs/flutter-apk/app-x86_64-debug.apk
#   bash tools/verify-ui-resolutions.sh --only 411x914         # 只跑一组
#   bash tools/verify-ui-resolutions.sh --shots 3              # 每组抓几张(默认 2: 冷启动 + 点开队列)
#
# 产物: dist/ui-matrix/<标签>.png + index.txt(每组的 wm size/density/逻辑 dp)
#
# 纪律(全局规则 11): 必须显式 -s <serial>; 默认拒绝 physical 设备(会改用户手机的
# wm size/density); 结束后无条件 `wm size reset` + `wm density reset`(trap 兜底)。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP_ID=com.minincm.minincm
OUT=$ROOT/dist/ui-matrix
SERIAL=""
APK=""
ONLY=""
SHOTS=2
WAIT=6

# 分辨率矩阵: 物理尺寸 x 物理密度 ⇒ 逻辑 dp = size / (density/160)
# 覆盖三档常见手机(窄/标准/大屏)+ 平板 + 比价矮屏 800x1280。
MATRIX=(
  "1080x2400:420"   # 411x914  标准大屏手机(a34 原生)
  "1200x2640:530"   # 362x797  真机 ELS-AN00 口径(最窄档)
  "1080x1920:480"   # 360x640  小屏/老机
  "1600x2560:320"   # 800x1280 平板
  "1080x2340:440"   # 393x851  Pixel 类
)

while [ $# -gt 0 ]; do
  case "$1" in
    --serial) SERIAL=$2; shift 2 ;;
    --apk) APK=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    --only) ONLY=$2; shift 2 ;;
    --shots) SHOTS=$2; shift 2 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

# 自动挑唯一在线的模拟器(不允许"取第一台": 同型号 USB id 会撞)
if [ -z "$SERIAL" ]; then
  mapfile -t DEVS < <(adb devices | awk '$2=="device" && $1 ~ /^emulator-/ {print $1}')
  if [ "${#DEVS[@]}" -ne 1 ]; then
    echo "ERROR: 需要 1 台在线模拟器, 当前 ${#DEVS[@]} 台; 用 --serial 指定" >&2
    adb devices >&2
    exit 2
  fi
  SERIAL=${DEVS[0]}
fi
case "$SERIAL" in
  emulator-*) ;;
  *) echo "ERROR: 拒绝在真机($SERIAL)上改 wm size/density; 只能用模拟器" >&2; exit 2 ;;
esac

ADB=(adb -s "$SERIAL")
"${ADB[@]}" get-state >/dev/null

if [ -z "$APK" ]; then
  APK=$ROOT/ui/build/app/outputs/flutter-apk/app-x86_64-debug.apk
fi
[ -f "$APK" ] || { echo "ERROR: 缺少 APK: $APK(先 bash tools/build-android.sh)" >&2; exit 2; }

mkdir -p "$OUT"
: > "$OUT/index.txt"

restore() {
  "${ADB[@]}" shell wm size reset >/dev/null 2>&1 || true
  "${ADB[@]}" shell wm density reset >/dev/null 2>&1 || true
}
trap restore EXIT INT TERM

echo "== 安装 $APK"
"${ADB[@]}" install -r -d "$APK" >/dev/null

run_one() {
  local spec=$1 size=${1%%:*} dpi=${1##*:}
  local tag="${size}_${dpi}"
  local lw=$(( ${size%%x*} * 160 / dpi )) lh=$(( ${size##*x} * 160 / dpi ))
  if [ -n "$ONLY" ] && [ "$ONLY" != "$tag" ] && [ "$ONLY" != "$size" ]; then return 0; fi
  echo "== $tag (逻辑 ${lw}x${lh}dp)"
  "${ADB[@]}" shell wm size "$size" >/dev/null
  "${ADB[@]}" shell wm density "$dpi" >/dev/null
  "${ADB[@]}" shell am force-stop "$APP_ID"
  sleep 1
  "${ADB[@]}" shell am start -n "$APP_ID/.MainActivity" >/dev/null
  sleep "$WAIT"
  "${ADB[@]}" exec-out screencap -p > "$OUT/${tag}_1.png"
  # 第二张: 点播放条右侧「队列」键(坐标按比例算, 不写死像素)
  if [ "$SHOTS" -ge 2 ]; then
    "${ADB[@]}" shell input tap $(( lw * 93 / 100 )) $(( lh * 93 / 100 ))
    sleep 2
    "${ADB[@]}" exec-out screencap -p > "$OUT/${tag}_2.png"
    "${ADB[@]}" shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
  fi
  printf '%s\t物理 %s @%sdpi\t逻辑 %sx%sdp\n' "$tag" "$size" "$dpi" "$lw" "$lh" >> "$OUT/index.txt"
}

for spec in "${MATRIX[@]}"; do run_one "$spec"; done

echo "== 还原默认分辨率"
restore
echo "产物: $OUT"; cat "$OUT/index.txt"
