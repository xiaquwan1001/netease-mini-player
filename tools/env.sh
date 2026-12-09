#!/usr/bin/env bash
# 统一开发环境变量. 用法: source tools/env.sh
# 全部用户级: JDK21 / Gradle / Android SDK / Flutter 都在 ~/android-dev
export ANDROID_DEV_ROOT="${ANDROID_DEV_ROOT:-$HOME/android-dev}"
export JAVA_HOME="$ANDROID_DEV_ROOT/jdk"
export ANDROID_HOME="$ANDROID_DEV_ROOT/sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
# 2026-12-09 Flutter 物理归并: 主 SDK 从 `~/android-dev/flutter` 迁到 `~/flutter/sdks/3.50.1`
# (唯一索引 `~/flutter/INDEX.md`); `~/android-dev` 只留 jdk/sdk/gradle。
export FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/flutter/sdks/3.50.1}"
export PATH="$FLUTTER_ROOT/bin:$JAVA_HOME/bin:$HOME/.cargo/bin:$ANDROID_HOME/platform-tools:$PATH"
# 国内镜像(Flutter 引擎/pub)
export FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-https://storage.flutter-io.cn}"
export PUB_HOSTED_URL="${PUB_HOSTED_URL:-https://pub.flutter-io.cn}"
# rustup 走 USTC 镜像(否则 cargokit 自动装 target 会卡在 static.rust-lang.org)
export RUSTUP_DIST_SERVER="${RUSTUP_DIST_SERVER:-https://mirrors.ustc.edu.cn/rust-static}"
export RUSTUP_UPDATE_ROOT="${RUSTUP_UPDATE_ROOT:-https://mirrors.ustc.edu.cn/rust-static/rustup}"
