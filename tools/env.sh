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
case ":$PATH:" in *":$HOME/bin:"*) ;; *) export PATH="$HOME/bin:$PATH" ;; esac
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
# Flutter Android 侧需要 cargo（rust_lib_minincm 走 cargokit）
case ":$PATH:" in *":$HOME/.cargo/bin:"*) ;; *) export PATH="$HOME/.cargo/bin:$PATH" ;; esac
