cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "utils.cpp"
  "webview_host.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# WebView2 SDK(内嵌官方登录页 / 年度报告 H5 宿主)是**可选构建依赖**:
# 找到 WebView2.h 才编入真实实现并静态链接 WebView2LoaderStatic.lib;
# 找不到时照样能构建, 运行期 webViewAvailable 恒 false(登录降级为扫码/导入 Cookie).
# 获取方式(Windows CI windows-latest 已接):
#   nuget 包 Microsoft.Web.WebView2 -> 解压后设 WEBVIEW2_SDK_DIR 指向包根目录.
set(WEBVIEW2_SDK_DIR "$ENV{WEBVIEW2_SDK_DIR}")
if(WEBVIEW2_SDK_DIR AND EXISTS "${WEBVIEW2_SDK_DIR}/build/native/include/WebView2.h")
  message(STATUS "WebView2 SDK found (${WEBVIEW2_SDK_DIR}): in-app WebView host enabled")
  target_compile_definitions(${BINARY_NAME} PRIVATE NCM_HAVE_WEBVIEW2=1)
  target_include_directories(${BINARY_NAME} PRIVATE "${WEBVIEW2_SDK_DIR}/build/native/include")
  target_link_libraries(${BINARY_NAME} PRIVATE "${WEBVIEW2_SDK_DIR}/build/native/x64/WebView2LoaderStatic.lib")
else()
  message(STATUS "WebView2 SDK not found (set WEBVIEW2_SDK_DIR): in-app WebView host disabled; desktop login falls back to QR / cookie import")
endif()

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
