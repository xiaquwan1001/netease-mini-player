#!/usr/bin/env bash
set -e

# Resolve the CocoaPods plugin symlink before interpreting the relative manifest path.
BASEDIR=$(cd -P "$(dirname "$0")" && pwd -P)

# Remove XCode SDK from path. Otherwise this breaks tool compilation when building iOS project
NEW_PATH=$(printf '%s' "$PATH" | tr ":" "\n" | grep -v "Contents/Developer/" | tr "\n" ":")

export PATH="${NEW_PATH%:}" # remove trailing :

# Platform name (macosx, iphoneos, iphonesimulator)
export CARGOKIT_DARWIN_PLATFORM_NAME="$PLATFORM_NAME"

# Active architectures (arm64, x86_64), space separated.
export CARGOKIT_DARWIN_ARCHS="$ARCHS"

# Current build configuration (Debug, Release)
export CARGOKIT_CONFIGURATION="$CONFIGURATION"

# Path to directory containing Cargo.toml. Resolve through symlinks (pods may be
# symlinked into the project) before walking up to core/crates/ncm-ffi.
CARGOKIT_MANIFEST_DIR=$(cd -P "$PODS_TARGET_SRCROOT/$1" && pwd -P)
export CARGOKIT_MANIFEST_DIR

# Temporary directory for build artifacts.
export CARGOKIT_TARGET_TEMP_DIR="$TARGET_TEMP_DIR"

# Output directory for final artifacts: the build tool writes libncm_ffi.a here.
export CARGOKIT_OUTPUT_DIR="$BUILT_PRODUCTS_DIR"

# Directory to store built tool artifacts.
export CARGOKIT_TOOL_TEMP_DIR="$TARGET_TEMP_DIR/build_tool"

# Directory inside root project. Not necessarily the top level directory of root project.
export CARGOKIT_ROOT_PROJECT_DIR="$SRCROOT"

FLUTTER_EXPORT_BUILD_ENVIRONMENT=(
  "$PODS_ROOT/../Flutter/ephemeral/flutter_export_environment.sh" # macOS
  "$PODS_ROOT/../Flutter/flutter_export_environment.sh" # iOS
)

for path in "${FLUTTER_EXPORT_BUILD_ENVIRONMENT[@]}"
do
  if [[ -f "$path" ]]; then
    # shellcheck disable=SC1090
    source "$path"
  fi
done

# bindgen maps Cargo's TARGET to the device/simulator clang triple. Only the
# SDK must be supplied here; quote it for bindgen's shlex parser.
case "$PLATFORM_NAME" in
  iphoneos|iphonesimulator)
    if [[ ! -d "${SDKROOT:-}" ]]; then
      SDKROOT=$(xcrun --sdk "$PLATFORM_NAME" --show-sdk-path)
    fi
    export SDKROOT
    printf -v BINDGEN_EXTRA_CLANG_ARGS -- '-isysroot %q' "$SDKROOT"
    export BINDGEN_EXTRA_CLANG_ARGS
    ;;
esac

bash "$BASEDIR/run_build_tool.sh" build-pod

# Make a symlink from built framework to phony file, which will be used as input to
# build script. This should force rebuild (podspec currently doesn't support alwaysOutOfDate
# attribute on custom build phase)
ln -fs "$OBJROOT/XCBuildData/build.db" "${BUILT_PRODUCTS_DIR}/cargokit_phony"
ln -fs "${BUILT_PRODUCTS_DIR}/${EXECUTABLE_PATH}" "${BUILT_PRODUCTS_DIR}/cargokit_phony_out"
