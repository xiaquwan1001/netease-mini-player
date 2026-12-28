#include "webview_host.h"

#include <algorithm>
#include <cstdlib>
#include <memory>
#include <string>
#include <utility>

#include <objbase.h>

#ifdef NCM_HAVE_WEBVIEW2
#pragma warning(push, 0)
#include <WebView2.h>
#include <wrl.h>
#pragma warning(pop)
#endif

namespace {

#ifdef NCM_HAVE_WEBVIEW2

constexpr wchar_t kLoginUrl[] = L"https://y.music.163.com/m/login";
// 与 Android LoginActivity 同口径: 必须移动 UA 才会进官方移动授权页.
constexpr wchar_t kMobileUserAgent[] =
    L"Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
    L"(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36";
// 与 Linux 活动页宿主同口径(ui/linux/runner/webview_host.cc): 移动 UA 会被
// 年度报告页识别成外部浏览器, 整页套「打开 App」唤醒壳并把 actions 置空,
// 所有按钮点不动; 桌面客户端 UA(>=3.1.45) 走桌面分支, 保留页面自身交互。
constexpr wchar_t kReportDesktopUserAgent[] =
    L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    L"(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 "
    L"NeteaseMusicDesktop/3.1.45";
// 活动页用桌面 UA 后会经 window.parent 请求桌面 jsbridge(user.isLogin /
// annualReport.saveImage 等), 文档起点注入同源隐藏 iframe 仿桌面协议桥。
constexpr wchar_t kReportDesktopBridgeScript[] =
    L"(function () {"
    L"  var proxy = null;"
    L"  function ensureParent() {"
    L"    if (proxy) return proxy;"
    L"    var host = document.body || document.documentElement;"
    L"    if (!host) return window;"
    L"    var frame = document.createElement('iframe');"
    L"    frame.setAttribute('aria-hidden', 'true');"
    L"    frame.style.cssText = 'display:none;width:0;height:0;border:0;';"
    L"    host.appendChild(frame);"
    L"    proxy = frame.contentWindow;"
    L"    var doc = proxy.document;"
    L"    doc.open();"
    L"    doc.write('<!doctype html><html><body><script>' +"
    L"      'window.addEventListener("message", function (e) {' +"
    L"      '  var d;' +"
    L"      '  try { d = JSON.parse(e.data); } catch (err) { return; }' +"
    L"      '  if (!d || d.type !== "jsbridge" || !d.isFromMnb) return;' +"
    L"      '  var result;' +"
    L"      '  if (d.method === "user.isLogin") result = {code: 200, login: true};' +"
    L"      '  else if (d.method === "annualReport.saveImage") result = {code: 200, status: "success"};' +"
    L"      '  else result = {code: 200};' +"
    L"      '  e.source.postMessage(JSON.stringify({' +"
    L"      '    type: "jsbridge", isFromMnb: false, seq: d.seq, result: result' +"
    L"      '  }), "*");' +"
    L"      '});' +"
    L"      '</script></body></html>');"
    L"    doc.close();"
    L"    return proxy;"
    L"  }"
    L"  try {"
    L"    Object.defineProperty(window, 'parent', {"
    L"      get: function () { return ensureParent(); },"
    L"      configurable: true"
    L"    });"
    L"  } catch (e) {}"
    L"})();";
constexpr UINT_PTR kPollTimerId = 1;
constexpr UINT kPollIntervalMs = 1500;
constexpr wchar_t kWindowClass[] = L"MiniNCMWebView2Host";

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

struct WebViewState {
  HWND hwnd = nullptr;
  HWND parent = nullptr;
  bool login = false;
  bool done = false;
  bool querying = false;
  int pending_queries = 0;
  std::wstring url;
  std::string collected;
  std::string result;
  std::function<void(std::string)> on_done;
  ComPtr<ICoreWebView2Environment> environment;
  ComPtr<ICoreWebView2Controller> controller;
  ComPtr<ICoreWebView2> webview;
  ComPtr<ICoreWebView2_2> webview2;
  ComPtr<ICoreWebView2CookieManager> cookie_manager;
};

std::shared_ptr<WebViewState> g_active;
bool g_class_registered = false;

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

std::string Utf8FromWide(const wchar_t* text) {
  if (text == nullptr || text[0] == L'\0') return std::string();
  int len = ::WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr,
                                  nullptr);
  if (len <= 1) return std::string();
  std::string out(static_cast<size_t>(len - 1), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, text, -1, out.data(), len, nullptr,
                        nullptr);
  return out;
}

bool HasMusicU(const std::string& cookie) {
  size_t pos = 0;
  while ((pos = cookie.find("MUSIC_U=", pos)) != std::string::npos) {
    size_t value_start = pos + 8;
    if (value_start < cookie.size() && cookie[value_start] != ';' &&
        cookie[value_start] != ' ') {
      return true;
    }
    pos = value_start;
  }
  return false;
}

std::wstring UserDataFolder() {
  wchar_t buffer[MAX_PATH] = {0};
  DWORD len = ::GetEnvironmentVariableW(L"LOCALAPPDATA", buffer, MAX_PATH);
  std::wstring base;
  if (len > 0 && len < MAX_PATH) {
    base.assign(buffer, len);
  } else {
    wchar_t temp[MAX_PATH] = {0};
    DWORD tlen = ::GetTempPathW(MAX_PATH, temp);
    if (tlen > 0 && tlen < MAX_PATH) base.assign(temp, tlen);
  }
  if (base.empty()) base = L".";
  std::wstring app_dir = base + L"\\MiniNCM";
  std::wstring data_dir = app_dir + L"\\WebView2";
  ::CreateDirectoryW(app_dir.c_str(), nullptr);
  ::CreateDirectoryW(data_dir.c_str(), nullptr);
  return data_dir;
}

std::shared_ptr<WebViewState>* StateHolderFromHwnd(HWND hwnd) {
  return reinterpret_cast<std::shared_ptr<WebViewState>*>(
      ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));
}

std::shared_ptr<WebViewState> StateFromHwnd(HWND hwnd) {
  auto* holder = StateHolderFromHwnd(hwnd);
  return holder != nullptr ? *holder : nullptr;
}

void ResizeController(const std::shared_ptr<WebViewState>& state) {
  if (state == nullptr || state->hwnd == nullptr || state->controller == nullptr)
    return;
  RECT bounds = {0, 0, 0, 0};
  ::GetClientRect(state->hwnd, &bounds);
  state->controller->put_Bounds(bounds);
}

void AppendCookies(const std::shared_ptr<WebViewState>& state,
                   ICoreWebView2CookieList* list) {
  UINT count = 0;
  if (list == nullptr || FAILED(list->get_Count(&count))) return;
  for (UINT i = 0; i < count; i++) {
    ComPtr<ICoreWebView2Cookie> cookie;
    if (FAILED(list->GetValueAtIndex(i, cookie.GetAddressOf())) || !cookie)
      continue;
    LPWSTR name = nullptr;
    LPWSTR value = nullptr;
    if (SUCCEEDED(cookie->get_Name(&name)) &&
        SUCCEEDED(cookie->get_Value(&value)) && name != nullptr &&
        value != nullptr && name[0] != L'\0' && value[0] != L'\0') {
      if (!state->collected.empty()) state->collected += "; ";
      state->collected += Utf8FromWide(name);
      state->collected += "=";
      state->collected += Utf8FromWide(value);
    }
    if (name != nullptr) ::CoTaskMemFree(name);
    if (value != nullptr) ::CoTaskMemFree(value);
  }
}

void QueryCookies(const std::shared_ptr<WebViewState>& state) {
  if (state == nullptr || state->hwnd == nullptr ||
      state->cookie_manager == nullptr || state->querying) {
    return;
  }
  state->querying = true;
  state->collected.clear();
  state->pending_queries = 2;
  const wchar_t* uris[] = {L"https://music.163.com", L"https://163.com"};
  auto manager = state->cookie_manager;
  for (const wchar_t* uri : uris) {
    manager->GetCookies(
        uri, Callback<ICoreWebView2GetCookiesCompletedHandler>(
                 [state](HRESULT error,
                         ICoreWebView2CookieList* list) -> HRESULT {
                   if (state == nullptr || state->hwnd == nullptr) return S_OK;
                   if (SUCCEEDED(error)) AppendCookies(state, list);
                   if (state->pending_queries > 0) state->pending_queries--;
                   if (state->pending_queries == 0) {
                     state->querying = false;
                     if (state->login && !state->done &&
                         HasMusicU(state->collected)) {
                       state->done = true;
                       state->result = state->collected;
                       HWND hwnd = state->hwnd;
                       if (hwnd != nullptr) {
                         ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
                       }
                     }
                   }
                   return S_OK;
                 })
                 .Get());
  }
}

void StartPage(const std::shared_ptr<WebViewState>& state,
               const std::string& cookie) {
  if (state == nullptr || state->webview == nullptr ||
      state->cookie_manager == nullptr) {
    return;
  }
  state->cookie_manager->DeleteAllCookies();
  size_t start = 0;
  while (start < cookie.size()) {
    size_t end = cookie.find(';', start);
    std::string pair = end == std::string::npos
                           ? cookie.substr(start)
                           : cookie.substr(start, end - start);
    start = end == std::string::npos ? cookie.size() : end + 1;
    size_t eq = pair.find('=');
    if (eq == std::string::npos) continue;
    std::string name = pair.substr(0, eq);
    std::string value = pair.substr(eq + 1);
    auto trim = [](std::string* s) {
      const char* ws = " \t\r\n";
      size_t b = s->find_first_not_of(ws);
      if (b == std::string::npos) {
        s->clear();
        return;
      }
      size_t e = s->find_last_not_of(ws);
      *s = s->substr(b, e - b + 1);
    };
    trim(&name);
    trim(&value);
    if (name.empty() || value.empty()) continue;
    std::wstring name_w = Utf16FromUtf8(name);
    std::wstring value_w = Utf16FromUtf8(value);
    ComPtr<ICoreWebView2Cookie> webview_cookie;
    if (SUCCEEDED(state->cookie_manager->CreateCookie(
            name_w.c_str(), value_w.c_str(), L".music.163.com", L"/",
            webview_cookie.GetAddressOf())) &&
        webview_cookie) {
      webview_cookie->put_IsHttpOnly(FALSE);
      webview_cookie->put_IsSecure(TRUE);
      state->cookie_manager->AddOrUpdateCookie(webview_cookie.Get());
    }
  }
  state->webview->AddScriptToExecuteOnDocumentCreated(
      kReportDesktopBridgeScript,
      Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>(
          [state](HRESULT, LPCWSTR) -> HRESULT {
            if (state != nullptr && state->webview != nullptr) {
              state->webview->Navigate(state->url.c_str());
            }
            return S_OK;
          })
          .Get());
}

void ConfigureController(const std::shared_ptr<WebViewState>& state,
                         ICoreWebView2Controller* controller,
                         const std::string& cookie) {
  if (state == nullptr || state->hwnd == nullptr || controller == nullptr) {
    return;
  }
  state->controller = controller;
  state->controller->put_IsVisible(TRUE);
  ResizeController(state);
  state->controller->get_CoreWebView2(state->webview.GetAddressOf());
  if (!state->webview) {
    ::DestroyWindow(state->hwnd);
    return;
  }
  ComPtr<ICoreWebView2Settings> settings;
  if (SUCCEEDED(state->webview->get_Settings(settings.GetAddressOf())) &&
      settings) {
    settings->put_IsScriptEnabled(TRUE);
    settings->put_AreDefaultScriptDialogsEnabled(TRUE);
    settings->put_IsStatusBarEnabled(FALSE);
    settings->put_IsZoomControlEnabled(FALSE);
    ComPtr<ICoreWebView2Settings2> settings2;
    if (SUCCEEDED(settings.As(&settings2)) && settings2) {
      settings2->put_UserAgent(state->login ? kMobileUserAgent
                                            : kReportDesktopUserAgent);
    }
  }
  if (FAILED(state->webview.As(&state->webview2)) || !state->webview2) {
    ::DestroyWindow(state->hwnd);
    return;
  }
  if (FAILED(state->webview2->get_CookieManager(
          state->cookie_manager.GetAddressOf())) ||
      !state->cookie_manager) {
    ::DestroyWindow(state->hwnd);
    return;
  }
  if (state->login) {
    state->cookie_manager->DeleteAllCookies();
    state->webview->Navigate(kLoginUrl);
    ::SetTimer(state->hwnd, kPollTimerId, kPollIntervalMs, nullptr);
    QueryCookies(state);
  } else {
    StartPage(state, cookie);
  }
}

void StartEnvironment(const std::shared_ptr<WebViewState>& state,
                      const std::string& cookie) {
  std::wstring user_data = UserDataFolder();
  HRESULT hr = ::CreateCoreWebView2EnvironmentWithOptions(
      nullptr, user_data.c_str(), nullptr,
      Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
          [state, cookie](HRESULT result,
                          ICoreWebView2Environment* env) -> HRESULT {
            if (state == nullptr || state->hwnd == nullptr) return S_OK;
            if (FAILED(result) || env == nullptr) {
              ::DestroyWindow(state->hwnd);
              return S_OK;
            }
            state->environment = env;
            env->CreateCoreWebView2Controller(
                state->hwnd,
                Callback<
                    ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [state, cookie](HRESULT controller_result,
                                    ICoreWebView2Controller* controller)
                        -> HRESULT {
                      if (state == nullptr || state->hwnd == nullptr) {
                        return S_OK;
                      }
                      if (FAILED(controller_result) || controller == nullptr) {
                        ::DestroyWindow(state->hwnd);
                        return S_OK;
                      }
                      ConfigureController(state, controller, cookie);
                      return S_OK;
                    })
                    .Get());
            return S_OK;
          })
          .Get());
  if (FAILED(hr) && state->hwnd != nullptr) {
    ::DestroyWindow(state->hwnd);
  }
}

void DestroySession(const std::shared_ptr<WebViewState>& state) {
  if (state == nullptr) return;
  if (state->hwnd != nullptr) {
    ::KillTimer(state->hwnd, kPollTimerId);
  }
  if (state->controller != nullptr) {
    state->controller->Close();
    state->controller.Reset();
  }
  state->webview.Reset();
  state->webview2.Reset();
  state->cookie_manager.Reset();
  state->environment.Reset();
  state->hwnd = nullptr;
  if (state->login && state->on_done) {
    auto callback = std::move(state->on_done);
    state->on_done = nullptr;
    callback(state->done ? state->result : std::string());
  }
  if (state->parent != nullptr && ::IsWindow(state->parent)) {
    ::EnableWindow(state->parent, TRUE);
    ::SetForegroundWindow(state->parent);
  }
  if (g_active == state) g_active.reset();
}

LRESULT CALLBACK HostWndProc(HWND hwnd, UINT message, WPARAM wparam,
                             LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    ::SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    return ::DefWindowProcW(hwnd, message, wparam, lparam);
  }
  auto state = StateFromHwnd(hwnd);
  switch (message) {
    case WM_SIZE:
      ResizeController(state);
      return 0;
    case WM_TIMER:
      if (wparam == kPollTimerId && state != nullptr) QueryCookies(state);
      return 0;
    case WM_CLOSE:
      ::DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      DestroySession(state);
      return 0;
    case WM_NCDESTROY: {
      auto* holder = StateHolderFromHwnd(hwnd);
      ::SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
      delete holder;
      return ::DefWindowProcW(hwnd, message, wparam, lparam);
    }
    default:
      break;
  }
  return ::DefWindowProcW(hwnd, message, wparam, lparam);
}

bool RegisterHostClass() {
  if (g_class_registered) return true;
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = HostWndProc;
  wc.hInstance = ::GetModuleHandleW(nullptr);
  wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
  wc.hbrBackground =
      reinterpret_cast<HBRUSH>(static_cast<INT_PTR>(COLOR_WINDOW + 1));
  wc.lpszClassName = kWindowClass;
  if (::RegisterClassExW(&wc) == 0 &&
      ::GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    return false;
  }
  g_class_registered = true;
  return true;
}

HWND CreateHostWindow(const std::shared_ptr<WebViewState>& state,
                      const std::wstring& title) {
  if (!RegisterHostClass()) return nullptr;
  auto* holder = new std::shared_ptr<WebViewState>(state);
  HWND hwnd = ::CreateWindowExW(
      0, kWindowClass, title.c_str(), WS_OVERLAPPEDWINDOW, CW_USEDEFAULT,
      CW_USEDEFAULT, 520, 820, state->parent, nullptr,
      ::GetModuleHandleW(nullptr), holder);
  if (hwnd == nullptr) {
    delete holder;
    return nullptr;
  }
  state->hwnd = hwnd;
  ::ShowWindow(hwnd, SW_SHOW);
  ::UpdateWindow(hwnd);
  ::SetForegroundWindow(hwnd);
  return hwnd;
}

#endif  // NCM_HAVE_WEBVIEW2

}  // namespace

bool WebViewHost::Available() {
#ifdef NCM_HAVE_WEBVIEW2
  LPWSTR version = nullptr;
  HRESULT hr = ::GetAvailableCoreWebView2BrowserVersionString(nullptr, &version);
  if (SUCCEEDED(hr) && version != nullptr) {
    ::CoTaskMemFree(version);
    return true;
  }
  return false;
#else
  return false;
#endif
}

bool WebViewHost::OpenLogin(HWND parent, const std::wstring& title,
                            std::function<void(std::string)> on_done) {
#ifdef NCM_HAVE_WEBVIEW2
  if (!Available() || g_active != nullptr) return false;
  auto state = std::make_shared<WebViewState>();
  state->parent = parent;
  state->login = true;
  state->on_done = std::move(on_done);
  if (parent != nullptr) ::EnableWindow(parent, FALSE);
  if (CreateHostWindow(state, title) == nullptr) {
    if (parent != nullptr) ::EnableWindow(parent, TRUE);
    return false;
  }
  g_active = state;
  StartEnvironment(state, std::string());
  return true;
#else
  (void)parent;
  (void)title;
  (void)on_done;
  return false;
#endif
}

bool WebViewHost::OpenPage(HWND parent, const std::wstring& title,
                           const std::string& url, const std::string& cookie) {
#ifdef NCM_HAVE_WEBVIEW2
  if (!Available() || g_active != nullptr || url.empty()) return false;
  auto state = std::make_shared<WebViewState>();
  state->parent = parent;
  state->login = false;
  state->url = Utf16FromUtf8(url);
  if (parent != nullptr) ::EnableWindow(parent, FALSE);
  if (CreateHostWindow(state, title) == nullptr) {
    if (parent != nullptr) ::EnableWindow(parent, TRUE);
    return false;
  }
  g_active = state;
  StartEnvironment(state, cookie);
  return true;
#else
  (void)parent;
  (void)title;
  (void)url;
  (void)cookie;
  return false;
#endif
}
