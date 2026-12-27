# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "minincm")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
#
# P-18 后半(2026-11-17): 与 AppStream/metainfo id、deb/AppImage 的 .desktop 文件名统一成
# 同一个反 DNS 名。三个后果(都已在同批处理, 改这里要一起看):
#   1. GApplication 的单实例名变了 ⇒ 新旧版本互不可见, 迁移窗口期允许一旧一新同时跑;
#   2. 桌面端默认数据目录跟着变成 ~/.local/share/io.github.xiaquwan1001.MiniNCM
#      (旧目录 ~/.local/share/ncm 由 ncm_service::fsutil 一次性迁移);
#   3. 任务栏/窗口归属靠 WM_CLASS(= 本 id, 见 runner/my_application.cc 的 g_set_prgname),
#      所以 .desktop 里的 StartupWMClass 必须写成同一个字符串。
# 二进制名 BINARY_NAME(minincm)与 Android applicationId(com.minincm.minincm.dev)不动。
set(APPLICATION_ID "io.github.xiaquwan1001.MiniNCM")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# 构建期 GLib 基线: Ubuntu 22.04(jammy) 只带 GLib 2.72, 而 CI(ubuntu-24.04) / 开发机的
# 头文件是 2.80+, 此时 gobject/gtype.h 里的 G_DEFINE_TYPE(见 runner/my_application.cc)
# 会展开成 g_once_init_enter_pointer —— 该符号 Since: 2.80, 产物在 22.04 上启动即
# "symbol lookup error: undefined symbol: g_once_init_enter_pointer"(issue #2)。
# 把允许的最高 GLib 版本钉到 2.72, GObject 宏就会回退到 g_once_init_enter,
# 运行时只要求 libglib-2.0.so.0 >= 2.72, deb 与 AppImage 都能在 jammy 上跑。
# 注意: 这里改的是"引用的符号", 与新 glib 打印的 deprecation 无关。
# MIN 也要一起钉: 新版 glib 头文件把默认 MIN_REQUIRED 抬到了 2.74+,
# 只钉 MAX 会直接报 "GLIB_VERSION_MAX_ALLOWED must be >= GLIB_VERSION_MIN_REQUIRED"。
add_compile_definitions(GLIB_VERSION_MIN_REQUIRED=GLIB_VERSION_2_72
                        GLIB_VERSION_MAX_ALLOWED=GLIB_VERSION_2_72)

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# WebKitGTK 4.1(桌面内嵌登录页 / 年度报告 H5 宿主)是**可选构建依赖**:
# 只用来拿头文件与 ABI 类型, 运行期由 runner 里 dlopen libwebkit2gtk-4.1.so.0 +
# libsoup-3.0.so.0 调用(缺库时仍能启动并降级为扫码/导入 Cookie).
# 没装 libwebkit2gtk-4.1-dev 的机器照样能 `flutter build linux`.
pkg_check_modules(WEBKIT2GTK QUIET webkit2gtk-4.1)
if(WEBKIT2GTK_FOUND)
  message(STATUS "WebKitGTK 4.1 found (${WEBKIT2GTK_VERSION}): in-app WebView host enabled (runtime dlopen)")
else()
  message(STATUS "WebKitGTK 4.1 not found: in-app WebView host disabled; desktop login falls back to QR / cookie import")
endif()

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
