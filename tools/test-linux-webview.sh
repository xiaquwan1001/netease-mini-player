#!/usr/bin/env bash
# 需先生成 Flutter Linux ephemeral 目录, 并安装 libwebkit2gtk-4.1-dev、xvfb、xauth。
set -euo pipefail
cd "$(dirname "$0")/.."
ephemeral="$PWD/ui/linux/flutter/ephemeral"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# 只链接 GTK + Flutter, 与 runner 一样运行时加载 WebKitGTK。
g++ -std=c++14 -Wall -Werror -DNCM_HAVE_WEBKIT2GTK=1 \
  -I"$ephemeral" $(pkg-config --cflags webkit2gtk-4.1) \
  ui/linux/test/webview_host_test.cc -L"$ephemeral" -Wl,-rpath,"$ephemeral" \
  -lflutter_linux_gtk $(pkg-config --libs gtk+-3.0) -ldl -o "$tmp/webview-test"
timeout 45s xvfb-run -a -s '-screen 0 1024x600x24' env GDK_BACKEND=x11 WEBKIT_DISABLE_DMABUF_RENDERER=1 \
  G_DEBUG=fatal-criticals "$tmp/webview-test"
