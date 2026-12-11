#!/usr/bin/env bash
# 统一开发环境变量. 用法: source tools/env.sh
#
# 2026-12-09 收敛：SDK/JDK/NDK/Flutter/镜像的**单一口径**在全局 `~/bin/dev-env`
# （`source ~/bin/dev-env` 或 `eval "$(dev-env --export)"`）。本文件只保留本仓特有覆盖。
if [ -f "$HOME/bin/dev-env" ]; then
  . "$HOME/bin/dev-env"
else
  echo "env.sh: 缺 ~/bin/dev-env（全局环境入口），回退到旧内联口径" >&2
  export ANDROID_DEV_ROOT="${ANDROID_DEV_ROOT:-$HOME/android-dev}"
  export JAVA_HOME="$ANDROID_DEV_ROOT/jdk"
  export ANDROID_HOME="$ANDROID_DEV_ROOT/sdk"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
  export FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/flutter/sdks/3.50.1}"
  export PATH="$FLUTTER_ROOT/bin:$JAVA_HOME/bin:$HOME/.cargo/bin:$ANDROID_HOME/platform-tools:$PATH"
fi

# ---- 本仓特有（不要上提到 dev-env）----
# `~/bin` 必须在 platform-tools 之前：`~/bin/adb` 是纪律包装器，`dev`/`shotmap`/`cropmap`
# 是 tools/devui/* 薄封装的实现所在（dev-env 假定登录 shell 已有 `~/bin`，脚本里没有）。
case ":$PATH:" in *":$HOME/bin:"*) ;; *) export PATH="$HOME/bin:$PATH" ;; esac
# tools/devui/* 是全局 `dev` 的薄封装（实现在 ~/bin/dev，跨项目唯一一份），缺了要早说
command -v dev >/dev/null 2>&1 || echo "env.sh: 警告：PATH 里没有 dev，tools/devui/* 薄封装不可用（见 tools/devui/README.md）" >&2
# 本项目独占设备（规则 11）：唯一测试机 P40 Pro，缺省即它；调用方 `-s` 仍可覆盖。
# 跨项目独占仍由 `dev-lease` 管（本仓不租约时不外借）。
export DEV="${DEV:-MDX5T20730009849}"
export PI_ADB_SERIAL="${PI_ADB_SERIAL:-$DEV}"
# Flutter Android 侧需要 cargo（rust_lib_minincm 走 cargokit）
case ":$PATH:" in *":$HOME/.cargo/bin:"*) ;; *) export PATH="$HOME/.cargo/bin:$PATH" ;; esac
