#ifndef RUNNER_WEBVIEW_HOST_H_
#define RUNNER_WEBVIEW_HOST_H_

#include <windows.h>

#include <functional>
#include <string>

// Windows 内嵌 WebView2 宿主(登录页 / 年度报告 H5 共用).
//
// 构建期可选: 找到 WebView2 SDK(环境变量 WEBVIEW2_SDK_DIR, 见 CMakeLists.txt)才编入
// 真实实现; 否则 Available() 恒 false。运行期缺 Microsoft Edge WebView2 Runtime 时
// Available() 同样返回 false —— UI 明示降级为扫码/导入 Cookie, 不静默失败。
class WebViewHost {
 public:
  static bool Available();

  // 打开模态登录窗(官方移动端授权页, 移动 UA), 轮询 cookie 拿到 MUSIC_U 后回调
  // cookie(UTF-8); 用户关闭窗口回调空串。返回 false = 不可用/已有窗口在打开。
  static bool OpenLogin(HWND parent, const std::wstring& title,
                        std::function<void(std::string)> on_done);

  // 打开只读 H5 页面(打开前注入 Rust 当前会话 cookie, 清掉旧 cookie;
  // 用桌面客户端 UA + 隐藏 iframe 桌面协议桥, 避免被当外部移动浏览器清空 actions).
  // 返回 false = 不可用/正忙/参数缺失, 调用方降级到系统浏览器。
  static bool OpenPage(HWND parent, const std::wstring& title,
                       const std::string& url, const std::string& cookie);
};

#endif  // RUNNER_WEBVIEW_HOST_H_
