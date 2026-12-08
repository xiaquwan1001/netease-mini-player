#!/usr/bin/env bash
# 构建 Linux 桌面版(debug). 产物: ui/build/linux/x64/debug/bundle/minincm
#
# 维护期（2026-12-03 起）本地打包默认不做：发布产物一律取 CI（gh release download -D dist/），
# 只验代码就用 `tools/ci-gates.sh verify`；编译输出已外置（core/target、ui/build 是指向
# ~/.cache/ncm 的符号链接），不会在仓库目录里堆积。
set -euo pipefail
cd "$(dirname "$0")/.."
source tools/env.sh
# vendor 的 integration 测试要打真接口(并发/连跑会被风控挂), 不是我们的回归范围
cargo test --manifest-path core/Cargo.toml --workspace --exclude ncm-api-rs
cd ui
flutter test
flutter build linux --debug
echo "OK -> ui/build/linux/x64/debug/bundle/minincm"
