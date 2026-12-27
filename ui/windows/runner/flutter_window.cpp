#include "flutter_window.h"

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "webview_host.h"

namespace {

std::wstring Utf16FromUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  int len = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                  static_cast<int>(text.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(len), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                        static_cast<int>(text.size()), out.data(), len);
  return out;
}

std::string MapStringArg(const flutter::EncodableValue* args, const char* key) {
  if (args == nullptr) return std::string();
  const auto* map = std::get_if<flutter::EncodableMap>(args);
  if (map == nullptr) return std::string();
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) return std::string();
  const auto* value = std::get_if<std::string>(&it->second);
  return value != nullptr ? *value : std::string();
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  auth_channel_ = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "ncm/auth",
      &flutter::StandardMethodCodec::GetInstance());
  auth_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleAuthMethodCall(call, std::move(result)); });

  open_channel_ = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "ncm/open",
      &flutter::StandardMethodCodec::GetInstance());
  open_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleOpenMethodCall(call, std::move(result)); });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  auth_channel_.reset();
  open_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::HandleAuthMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "webViewAvailable") {
    result->Success(flutter::EncodableValue(WebViewHost::Available()));
    return;
  }
  if (method == "loginWeb") {
    if (!WebViewHost::Available()) {
      result->Error("webview_unavailable",
                    "system WebView2 Runtime is missing");
      return;
    }
    std::string title = MapStringArg(call.arguments(), "title");
    if (title.empty()) title = "MiniNCM";
    auto result_ptr = std::shared_ptr<
        flutter::MethodResult<flutter::EncodableValue>>(std::move(result));
    bool opened = WebViewHost::OpenLogin(
        GetHandle(), Utf16FromUtf8(title),
        [result_ptr](std::string cookie) {
          if (cookie.empty()) {
            result_ptr->Success(flutter::EncodableValue());
          } else {
            result_ptr->Success(flutter::EncodableValue(cookie));
          }
        });
    if (!opened) {
      result_ptr->Error("login_busy", "login window is already open");
    }
    return;
  }
  result->NotImplemented();
}

void FlutterWindow::HandleOpenMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  if (method == "openWebPage") {
    std::string url = MapStringArg(call.arguments(), "url");
    std::string title = MapStringArg(call.arguments(), "title");
    std::string cookie = MapStringArg(call.arguments(), "cookie");
    if (title.empty()) title = "MiniNCM";
    bool opened = false;
    if (!url.empty() && WebViewHost::Available()) {
      opened = WebViewHost::OpenPage(GetHandle(), Utf16FromUtf8(title), url,
                                     cookie);
    }
    result->Success(flutter::EncodableValue(opened));
    return;
  }
  result->NotImplemented();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
