#include "webview_host.h"

#include <dlfcn.h>

#include <cstring>

#ifdef NCM_HAVE_WEBKIT2GTK
#include <libsoup/soup.h>
#include <webkit2/webkit2.h>
#endif

namespace {

#ifdef NCM_HAVE_WEBKIT2GTK

// 两个域名都承载官方移动登录页, 但 y 域名的 CDN 在部分网络上会中断 TLS 握手。
constexpr const char* kLoginUrl = "https://music.163.com/m/login";
constexpr const char* kAlternateLoginUrl = "https://y.music.163.com/m/login";
// 与 Android LoginActivity 同口径: 必须用移动 UA 才会进官方移动授权页(桌面 UA
// 的 SPA 二级页加载不出来).
constexpr const char* kMobileUserAgent =
    "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36";
// 活动页(年度报告)用网易云桌面客户端 UA: 移动 UA 会被页面识别成外部浏览器，
// 整页套一层“唤醒 App”点击遮罩（且把页面 actions 置空），点击协议(同意/开启)
// 会被改写为 intent:// 或 orpheus:// 深链，WebKitGTK 无法展示该 scheme
// 就只能显示 “The URL can’t be shown”。带 NeteaseMusicDesktop/(≥3.1.45) 且
// 声明 Windows 时页面走桌面客户端分支，不包唤醒遮罩、保留 actions，并且仍
// 用注入的 MUSIC_U cookie 拉取报告。代价是页面会经 window.parent 走桌面协议
// (user.isLogin / annualReport.saveImage)，所以下面给它注入一个隐藏 iframe
// 仿的桌面桥。
constexpr const char* kReportDesktopUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 "
    "NeteaseMusicDesktop/3.1.45";

// 注入到活动页文档起点的桌面协议桥(见 kReportDesktopUserAgent 注释)。
// 用同源隐藏 iframe 当 window.parent: 页面 postMessage 请求 jsbridge，
// iframe 收到后按桌面客户端协议回包；user.isLogin 固定为已登录，
// 数据本身仍由页面带 MUSIC_U cookie 走 web API 拉取。
constexpr const char* kReportDesktopBridgeScript = R"JS((function () {
  if (window !== window.top || location.origin !== 'https://sg.music.163.com') return;
  var proxy = null;
  function ensureParent() {
    if (proxy) return proxy;
    var host = document.body || document.documentElement;
    if (!host) return window;
    var frame = document.createElement('iframe');
    frame.setAttribute('aria-hidden', 'true');
    frame.style.cssText = 'display:none;width:0;height:0;border:0;';
    host.appendChild(frame);
    proxy = frame.contentWindow;
    var doc = proxy.document;
    doc.open();
    doc.write('<!doctype html><html><body><script>' +
      'window.addEventListener("message", function (e) {' +
      '  var d;' +
      '  try { d = JSON.parse(e.data); } catch (err) { return; }' +
      '  if (!d || d.type !== "jsbridge" || !d.isFromMnb) return;' +
      '  var result;' +
      '  if (d.method === "user.isLogin") result = {code: 200, login: true};' +
      '  else if (d.method === "annualReport.saveImage") result = {code: 200, status: "success"};' +
      '  else result = {code: 200};' +
      '  e.source.postMessage(JSON.stringify({' +
      '    type: "jsbridge", isFromMnb: false, seq: d.seq, result: result' +
      '  }), "*");' +
      '});' +
      '</script></body></html>');
    doc.close();
    return proxy;
  }
  try {
    Object.defineProperty(window, 'parent', {
      get: function () { return ensureParent(); },
      configurable: true
    });
  } catch (e) {}
})();)JS";
constexpr guint kLoginPollIntervalMs = 1500;

/// 运行期 dlopen 的 WebKitGTK 4.1 / libsoup 3 函数表.
///
/// 为什么不用条件链接: 条件链接只在构建期生效, 产物一旦链上 libwebkit2gtk
/// 在没装该库的机器上会直接 "error while loading shared libraries"(连降级都不行).
/// 所以构建期只用 pkg-config 拿头文件/类型, 运行期再 dlsym 真函数.
struct WebKitApi {
  decltype(&webkit_web_context_new_ephemeral) context_new_ephemeral = nullptr;
  decltype(&webkit_web_context_get_cookie_manager) context_get_cookie_manager =
      nullptr;
  decltype(&webkit_web_view_new_with_context) web_view_new_with_context =
      nullptr;
  decltype(&webkit_web_view_get_settings) web_view_get_settings = nullptr;
  decltype(&webkit_web_view_load_uri) web_view_load_uri = nullptr;
  decltype(&webkit_settings_set_enable_javascript)
      settings_set_enable_javascript = nullptr;
  decltype(&webkit_settings_set_auto_load_images) settings_set_auto_load_images =
      nullptr;
  decltype(&webkit_settings_set_enable_html5_local_storage)
      settings_set_enable_html5_local_storage = nullptr;
  decltype(&webkit_settings_set_user_agent) settings_set_user_agent = nullptr;
  decltype(&webkit_cookie_manager_get_cookies) cookie_manager_get_cookies =
      nullptr;
  decltype(&webkit_cookie_manager_get_cookies_finish)
      cookie_manager_get_cookies_finish = nullptr;
  decltype(&webkit_cookie_manager_add_cookie) cookie_manager_add_cookie =
      nullptr;
  decltype(&webkit_cookie_manager_add_cookie_finish)
      cookie_manager_add_cookie_finish = nullptr;
  decltype(&soup_cookie_new) cookie_new = nullptr;
  decltype(&soup_cookie_set_secure) cookie_set_secure = nullptr;
  decltype(&soup_cookie_set_http_only) cookie_set_http_only = nullptr;
  decltype(&soup_cookie_free) cookie_free = nullptr;
  decltype(&soup_cookie_get_name) cookie_get_name = nullptr;
  decltype(&soup_cookie_get_value) cookie_get_value = nullptr;
  decltype(&webkit_policy_error_quark) policy_error_quark = nullptr;
  decltype(&webkit_web_view_get_user_content_manager)
      web_view_get_user_content_manager = nullptr;
  decltype(&webkit_user_content_manager_add_script)
      user_content_manager_add_script = nullptr;
  decltype(&webkit_user_script_new) user_script_new = nullptr;
  decltype(&webkit_user_script_unref) user_script_unref = nullptr;

  bool ready() const {
    return context_new_ephemeral != nullptr &&
           context_get_cookie_manager != nullptr &&
           web_view_new_with_context != nullptr &&
           web_view_get_settings != nullptr && web_view_load_uri != nullptr &&
           settings_set_enable_javascript != nullptr &&
           settings_set_auto_load_images != nullptr &&
           settings_set_enable_html5_local_storage != nullptr &&
           settings_set_user_agent != nullptr &&
           cookie_manager_get_cookies != nullptr &&
           cookie_manager_get_cookies_finish != nullptr &&
           cookie_manager_add_cookie != nullptr &&
           cookie_manager_add_cookie_finish != nullptr &&
           cookie_new != nullptr && cookie_set_secure != nullptr &&
           cookie_set_http_only != nullptr && cookie_free != nullptr &&
           cookie_get_name != nullptr && cookie_get_value != nullptr &&
           policy_error_quark != nullptr &&
           web_view_get_user_content_manager != nullptr &&
           user_content_manager_add_script != nullptr &&
           user_script_new != nullptr && user_script_unref != nullptr;
  }
};

template <typename T>
void load_symbol(void* handle, const char* name, T* out) {
  *out = reinterpret_cast<T>(dlsym(handle, name));
}

WebKitApi& webkit_api() {
  static WebKitApi api = [] {
    WebKitApi loaded;
    void* webkit =
        dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
    void* soup = dlopen("libsoup-3.0.so.0", RTLD_LAZY | RTLD_LOCAL);
    if (webkit == nullptr || soup == nullptr) {
      g_message("webview: 缺 libwebkit2gtk-4.1.so.0 或 libsoup-3.0.so.0, 内嵌 WebView 不可用");
      if (webkit != nullptr) dlclose(webkit);
      if (soup != nullptr) dlclose(soup);
      return loaded;
    }
    load_symbol(webkit, "webkit_web_context_new_ephemeral",
                &loaded.context_new_ephemeral);
    load_symbol(webkit, "webkit_web_context_get_cookie_manager",
                &loaded.context_get_cookie_manager);
    load_symbol(webkit, "webkit_web_view_new_with_context",
                &loaded.web_view_new_with_context);
    load_symbol(webkit, "webkit_web_view_get_settings",
                &loaded.web_view_get_settings);
    load_symbol(webkit, "webkit_web_view_load_uri",
                &loaded.web_view_load_uri);
    load_symbol(webkit, "webkit_settings_set_enable_javascript",
                &loaded.settings_set_enable_javascript);
    load_symbol(webkit, "webkit_settings_set_auto_load_images",
                &loaded.settings_set_auto_load_images);
    load_symbol(webkit, "webkit_settings_set_enable_html5_local_storage",
                &loaded.settings_set_enable_html5_local_storage);
    load_symbol(webkit, "webkit_settings_set_user_agent",
                &loaded.settings_set_user_agent);
    load_symbol(webkit, "webkit_cookie_manager_get_cookies",
                &loaded.cookie_manager_get_cookies);
    load_symbol(webkit, "webkit_cookie_manager_get_cookies_finish",
                &loaded.cookie_manager_get_cookies_finish);
    load_symbol(webkit, "webkit_cookie_manager_add_cookie",
                &loaded.cookie_manager_add_cookie);
    load_symbol(webkit, "webkit_cookie_manager_add_cookie_finish",
                &loaded.cookie_manager_add_cookie_finish);
    load_symbol(soup, "soup_cookie_new", &loaded.cookie_new);
    load_symbol(soup, "soup_cookie_set_secure", &loaded.cookie_set_secure);
    load_symbol(soup, "soup_cookie_set_http_only",
                &loaded.cookie_set_http_only);
    load_symbol(soup, "soup_cookie_free", &loaded.cookie_free);
    load_symbol(soup, "soup_cookie_get_name", &loaded.cookie_get_name);
    load_symbol(soup, "soup_cookie_get_value", &loaded.cookie_get_value);
    load_symbol(webkit, "webkit_policy_error_quark",
                &loaded.policy_error_quark);
    load_symbol(webkit, "webkit_web_view_get_user_content_manager",
                &loaded.web_view_get_user_content_manager);
    load_symbol(webkit, "webkit_user_content_manager_add_script",
                &loaded.user_content_manager_add_script);
    load_symbol(webkit, "webkit_user_script_new", &loaded.user_script_new);
    load_symbol(webkit, "webkit_user_script_unref", &loaded.user_script_unref);
    if (!loaded.ready()) {
      g_message("webview: WebKitGTK/libsoup 符号不完整, 内嵌 WebView 不可用");
      dlclose(webkit);
      dlclose(soup);
      return WebKitApi();
    }
    return loaded;
  }();
  return api;
}

/// 一次 WebView 模态窗会话. 显式引用计数: GTK 窗口销毁后异步 cookie 回调仍可能
/// 晚到, 回调持有 ref, 最后一个 ref 释放时才 unref WebKitWebContext.
struct WebViewSession {
  int refs = 1;
  gboolean disposed = FALSE;
  gboolean login_mode = FALSE;
  gboolean responded = FALSE;
  gboolean poll_inflight = FALSE;
  gboolean tried_alternate = FALSE;
  guint pending_queries = 0;
  guint pending_adds = 0;
  guint poll_id = 0;
  GtkWindow* window = nullptr;
  WebKitWebView* webview = nullptr;
  WebKitWebContext* context = nullptr;
  WebKitCookieManager* cookie_manager = nullptr;
  FlMethodCall* call = nullptr;
  gchar* load_url = nullptr;
  gchar* inject_cookie = nullptr;
  GString* collected = nullptr;
};

WebViewSession* g_active_session = nullptr;

WebViewSession* session_ref(WebViewSession* session) {
  session->refs++;
  return session;
}

void session_unref(WebViewSession* session) {
  session->refs--;
  if (session->refs > 0) return;
  if (session->poll_id != 0) {
    g_source_remove(session->poll_id);
    session->poll_id = 0;
  }
  if (session->call != nullptr) g_clear_object(&session->call);
  if (session->context != nullptr) g_clear_object(&session->context);
  if (session->collected != nullptr) g_string_free(session->collected, TRUE);
  g_free(session->load_url);
  g_free(session->inject_cookie);
  delete session;
}

void respond_login(WebViewSession* session, const gchar* cookie) {
  if (session->responded || session->call == nullptr) return;
  session->responded = TRUE;
  FlValue* value =
      cookie != nullptr && cookie[0] != '\0' ? fl_value_new_string(cookie)
                                             : nullptr;
  fl_method_call_respond_success(session->call, value, nullptr);
  if (value != nullptr) fl_value_unref(value);
  g_clear_object(&session->call);
}

gboolean cookie_has_music_u(const gchar* cookie) {
  if (cookie == nullptr) return FALSE;
  const gchar* p = cookie;
  while ((p = strstr(p, "MUSIC_U=")) != nullptr) {
    const gchar* v = p + strlen("MUSIC_U=");
    if (*v != '\0' && *v != ';') return TRUE;
    p = v;
  }
  return FALSE;
}

void on_window_destroy(GtkWidget* /*widget*/, gpointer user_data) {
  WebViewSession* session = static_cast<WebViewSession*>(user_data);
  session->disposed = TRUE;
  g_signal_handlers_disconnect_by_data(session->webview, session);
  session->window = nullptr;
  session->webview = nullptr;
  if (session->poll_id != 0) {
    g_source_remove(session->poll_id);
    session->poll_id = 0;
  }
  if (g_active_session == session) g_active_session = nullptr;
  if (session->login_mode) respond_login(session, nullptr);
  if (session->call != nullptr) g_clear_object(&session->call);
  // context 的 unref 留给 session_unref: 晚到的异步 cookie 回调还要用它.
  session_unref(session);
}

// 页面里的 App 深链(intent:// / orpheus:// 等)WebKitGTK 无法展示, 不拦截会
// 整页变成 “The URL can’t be shown”; 与 Android WebPageActivity 一致: 吞掉该
// 导航, 保留当前页继续响应其余 JS 交互。
// 登录页另有兜底: 仅初次导航握手中断时换一次官方入口。不忽略证书错误、
// 不重放登录表单。
gboolean on_load_failed(WebKitWebView* view, WebKitLoadEvent event,
                        const gchar* uri, GError* error, gpointer data) {
  auto* session = static_cast<WebViewSession*>(data);
  WebKitApi& api = webkit_api();
  if (api.policy_error_quark != nullptr && error != nullptr &&
      error->domain == api.policy_error_quark() &&
      error->code == WEBKIT_POLICY_ERROR_CANNOT_SHOW_URI) {
    return TRUE;
  }
  if (!session->login_mode || session->tried_alternate ||
      event != WEBKIT_LOAD_STARTED || g_strcmp0(uri, kLoginUrl) != 0 ||
      !(g_error_matches(error, G_TLS_ERROR, G_TLS_ERROR_NOT_TLS) ||
        g_error_matches(error, G_TLS_ERROR, G_TLS_ERROR_HANDSHAKE) ||
        g_error_matches(error, G_TLS_ERROR, G_TLS_ERROR_EOF))) {
    return FALSE;
  }
  session->tried_alternate = TRUE;
  api.web_view_load_uri(view, kAlternateLoginUrl);
  return TRUE;
}

void load_page(WebViewSession* session) {
  if (session->disposed || session->webview == nullptr) return;
  WebKitApi& api = webkit_api();
  api.web_view_load_uri(session->webview, session->load_url);
}

void on_get_cookies(GObject* source, GAsyncResult* result,
                    gpointer user_data) {
  WebViewSession* session = static_cast<WebViewSession*>(user_data);
  WebKitApi& api = webkit_api();
  GError* error = nullptr;
  // 不通过 WEBKIT_COOKIE_MANAGER 宏强转: 宏里会引用 webkit_cookie_manager_get_type,
  // 而我们是运行期 dlopen, 不链接 libwebkit2gtk.
  GList* cookies = api.cookie_manager_get_cookies_finish(
      reinterpret_cast<WebKitCookieManager*>(source), result, &error);
  if (error != nullptr) {
    g_message("webview: 读取 cookie 失败: %s", error->message);
    g_clear_error(&error);
  }
  if (!session->disposed && session->collected != nullptr) {
    for (GList* item = cookies; item != nullptr; item = item->next) {
      SoupCookie* cookie = static_cast<SoupCookie*>(item->data);
      const gchar* name = api.cookie_get_name(cookie);
      const gchar* value = api.cookie_get_value(cookie);
      if (name != nullptr && value != nullptr && name[0] != '\0' &&
          value[0] != '\0') {
        if (session->collected->len > 0) {
          g_string_append(session->collected, "; ");
        }
        g_string_append_printf(session->collected, "%s=%s", name, value);
      }
      api.cookie_free(cookie);
    }
  } else if (cookies != nullptr) {
    for (GList* item = cookies; item != nullptr; item = item->next) {
      api.cookie_free(static_cast<SoupCookie*>(item->data));
    }
  }
  if (cookies != nullptr) g_list_free(cookies);
  if (session->pending_queries > 0) session->pending_queries--;
  if (!session->disposed && session->pending_queries == 0) {
    session->poll_inflight = FALSE;
    if (session->login_mode && session->collected != nullptr &&
        cookie_has_music_u(session->collected->str)) {
      gchar* cookie = g_strdup(session->collected->str);
      respond_login(session, cookie);
      g_free(cookie);
      if (session->poll_id != 0) {
        g_source_remove(session->poll_id);
        session->poll_id = 0;
      }
      if (session->window != nullptr) {
        gtk_widget_destroy(GTK_WIDGET(session->window));
      }
    }
  }
  session_unref(session);
}

void poll_cookies(WebViewSession* session) {
  if (session->disposed || session->poll_inflight ||
      session->cookie_manager == nullptr) {
    return;
  }
  session->poll_inflight = TRUE;
  session->pending_queries = 0;
  if (session->collected != nullptr) g_string_truncate(session->collected, 0);
  WebKitApi& api = webkit_api();
  // MUSIC_U 可能落在 .music.163.com 或 .163.com, 两个域都取并合并去重.
  const char* uris[] = {"https://music.163.com", "https://163.com"};
  for (const char* uri : uris) {
    session->pending_queries++;
    api.cookie_manager_get_cookies(session->cookie_manager, uri, nullptr,
                                   on_get_cookies, session_ref(session));
  }
}

gboolean login_poll_cb(gpointer data) {
  WebViewSession* session = static_cast<WebViewSession*>(data);
  if (session->disposed) {
    session->poll_id = 0;
    return G_SOURCE_REMOVE;
  }
  poll_cookies(session);
  if (session->window == nullptr) {
    session->poll_id = 0;
    return G_SOURCE_REMOVE;
  }
  return G_SOURCE_CONTINUE;
}

struct AddCookieCtx {
  WebViewSession* session;
  SoupCookie* cookie;
};

void on_cookie_added(GObject* source, GAsyncResult* result,
                     gpointer user_data) {
  AddCookieCtx* ctx = static_cast<AddCookieCtx*>(user_data);
  WebViewSession* session = ctx->session;
  WebKitApi& api = webkit_api();
  GError* error = nullptr;
  api.cookie_manager_add_cookie_finish(
      reinterpret_cast<WebKitCookieManager*>(source), result, &error);
  if (error != nullptr) {
    g_message("webview: 注入 cookie 失败: %s", error->message);
    g_clear_error(&error);
  }
  if (ctx->cookie != nullptr) api.cookie_free(ctx->cookie);
  g_free(ctx);
  if (session->pending_adds > 0) session->pending_adds--;
  if (!session->disposed && session->pending_adds == 0) {
    load_page(session);
  }
  session_unref(session);
}

/// 把 Rust 会话 cookie 字符串("k=v; k2=v2")逐条写入 ephemeral WebView 的 cookie 仓库.
/// 先清空(ephemeral 上下文本身为空) 再逐条 add; 全部完成后才 loadUri.
void inject_cookies_and_load(WebViewSession* session) {
  WebKitApi& api = webkit_api();
  const gchar* raw = session->inject_cookie;
  if (raw == nullptr || raw[0] == '\0') {
    load_page(session);
    return;
  }
  gchar** pairs = g_strsplit(raw, ";", -1);
  for (gchar** item = pairs; item != nullptr && *item != nullptr; ++item) {
    gchar* pair = g_strstrip(*item);
    if (pair[0] == '\0') continue;
    gchar* eq = strchr(pair, '=');
    if (eq == nullptr) continue;
    *eq = '\0';
    gchar* name = g_strstrip(pair);
    gchar* value = g_strstrip(eq + 1);
    if (name[0] == '\0' || value[0] == '\0') continue;
    SoupCookie* cookie = api.cookie_new(
        name, value, ".music.163.com", "/",
        static_cast<int>(SOUP_COOKIE_MAX_AGE_ONE_YEAR));
    if (cookie == nullptr) continue;
    api.cookie_set_secure(cookie, TRUE);
    api.cookie_set_http_only(cookie, FALSE);
    AddCookieCtx* ctx = g_new0(AddCookieCtx, 1);
    ctx->session = session_ref(session);
    ctx->cookie = cookie;
    session->pending_adds++;
    api.cookie_manager_add_cookie(session->cookie_manager, cookie, nullptr,
                                  on_cookie_added, ctx);
  }
  g_strfreev(pairs);
  if (session->pending_adds == 0) load_page(session);
}

// GTK 默认尺寸指内容区, 不包括标题栏与窗口装饰。用父窗所在显示器的
// 逻辑工作区而非物理像素; 留出 80px 给标题栏、阴影与窗口管理器边距。
void size_web_window(GtkWindow* window, GtkWindow* parent) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* anchor = parent ? gtk_widget_get_window(GTK_WIDGET(parent)) : nullptr;
  GdkMonitor* monitor = anchor ? gdk_display_get_monitor_at_window(display, anchor)
                               : gdk_display_get_primary_monitor(display);
  if (!monitor) monitor = gdk_display_get_monitor(display, 0);
  GdkRectangle area = {0, 0, 800, 600};
  if (monitor) gdk_monitor_get_workarea(monitor, &area);
  const int height = CLAMP(area.height - 80, 1, 780);
  const int width = MIN(MAX(area.width - 48, 1), CLAMP(height * 9 / 16, 280, 440));
  gtk_window_set_resizable(window, TRUE);
  gtk_window_set_default_size(window, width, height);
  gtk_window_set_position(window, GTK_WIN_POS_CENTER_ON_PARENT);
}

// zoom-level 是 WebKitWebView 的读写属性, 经 GObject 使用以保留可选 dlopen。
void zoom_web_page(GtkButton* button, gpointer data) {
  auto* view = GTK_WIDGET(data);
  int step = GPOINTER_TO_INT(g_object_get_data(G_OBJECT(button), "zoom-step"));
  double level = 1.0;
  g_object_get(view, "zoom-level", &level, nullptr);
  level = step == 0 ? 1.0 : CLAMP(level + step * 0.1, 0.5, 2.0);
  g_object_set(view, "zoom-level", level, nullptr);
}

void set_web_titlebar(GtkWindow* window, GtkWidget* view) {
  // 用可拖动的紧凑标题栏替代主题默认的高 GtkHeaderBar。不显示标题文字,
  // 只保留缩放、还原与关闭按钮。
  //
  // 必须给自定义 titlebar 显式不透明背景: 普通 GtkBox 不画主题背景, 放在
  // gtk_window_set_titlebar 里会变成全透明, 透明区域会透出父窗/下层页面随内容
  // 重绘反复叠影, 视觉上就是标题栏与 GTK 窗口边框互相打架。@theme_* 保证
  // 跟随明暗主题。
  GtkWidget* bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 2);
  gtk_style_context_add_class(gtk_widget_get_style_context(bar), "titlebar");
  GtkCssProvider* css = gtk_css_provider_new();
  gtk_css_provider_load_from_data(css,
      ".titlebar { background-color: @theme_bg_color; color: @theme_fg_color; "
      "min-height: 26px; padding: 1px 4px; margin: 0; } "
      ".titlebar button { min-height: 24px; min-width: 24px; padding: 1px 4px; "
      "margin: 0; }",
      -1, nullptr);
  gtk_style_context_add_provider(gtk_widget_get_style_context(bar),
                                 GTK_STYLE_PROVIDER(css),
                                 GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
  g_object_unref(css);
  // 空占位把按钮组推到右侧(与原先有标题时同一布局), 不再渲染任何标题文字。
  GtkWidget* spacer = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0);
  gtk_box_pack_start(GTK_BOX(bar), spacer, TRUE, TRUE, 0);
  const char* labels[] = {"−", "100%", "+"};
  for (int i = 0; i < 3; ++i) {
    GtkWidget* button = gtk_button_new_with_label(labels[i]);
    g_object_set_data(G_OBJECT(button), "zoom-step", GINT_TO_POINTER(i - 1));
    g_signal_connect_object(button, "clicked", G_CALLBACK(zoom_web_page), view,
                            static_cast<GConnectFlags>(0));
    gtk_box_pack_start(GTK_BOX(bar), button, FALSE, FALSE, 0);
  }
  GtkWidget* close = gtk_button_new_from_icon_name("window-close-symbolic",
                                                  GTK_ICON_SIZE_MENU);
  g_signal_connect_object(close, "clicked", G_CALLBACK(gtk_window_close), window,
                          G_CONNECT_SWAPPED);
  gtk_box_pack_end(GTK_BOX(bar), close, FALSE, FALSE, 0);
  gtk_window_set_titlebar(window, bar);
  gtk_widget_show_all(bar);
}

WebViewSession* open_webview_window(GtkWindow* parent, const gchar* title,
                                    gboolean login_mode, const gchar* url,
                                    const gchar* cookie, FlMethodCall* call) {
  WebKitApi& api = webkit_api();
  if (!api.ready()) return nullptr;
  if (g_active_session != nullptr) return nullptr;
  WebKitWebContext* context = api.context_new_ephemeral();
  if (context == nullptr) return nullptr;
  GtkWidget* web_view_widget = api.web_view_new_with_context(context);
  if (web_view_widget == nullptr) {
    g_object_unref(context);
    return nullptr;
  }
  WebKitWebView* webview = reinterpret_cast<WebKitWebView*>(web_view_widget);
  WebKitSettings* settings = api.web_view_get_settings(webview);
  if (settings != nullptr) {
    api.settings_set_enable_javascript(settings, TRUE);
    api.settings_set_auto_load_images(settings, TRUE);
    api.settings_set_enable_html5_local_storage(settings, TRUE);
    api.settings_set_user_agent(
        settings, login_mode ? kMobileUserAgent : kReportDesktopUserAgent);
  }
  if (!login_mode) {
    WebKitUserContentManager* manager =
        api.web_view_get_user_content_manager(webview);
    WebKitUserScript* bridge = api.user_script_new(
        kReportDesktopBridgeScript, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
        WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, nullptr, nullptr);
    if (manager != nullptr && bridge != nullptr) {
      api.user_content_manager_add_script(manager, bridge);
    }
    if (bridge != nullptr) api.user_script_unref(bridge);
  }
  GtkWidget* window_widget = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWindow* window = GTK_WINDOW(window_widget);
  gtk_window_set_title(window, title != nullptr ? title : "");
  if (parent != nullptr) {
    gtk_window_set_transient_for(window, parent);
    gtk_window_set_destroy_with_parent(window, TRUE);
  }
  gtk_window_set_modal(window, TRUE);
  size_web_window(window, parent);
  set_web_titlebar(window, web_view_widget);
  gtk_container_add(GTK_CONTAINER(window), web_view_widget);
  gtk_widget_show(web_view_widget);

  // 窗口持有初始的 1 个引用, destroy 时才释放。g_new0 会跳过 C++ 默认
  // 成员初始化, 导致首轮异步 cookie 回调就把仍在窗口上挂着的 session 释放。
  auto* session = new WebViewSession();
  session->login_mode = login_mode;
  session->window = window;
  session->webview = webview;
  session->context = context;  // 接管上面的 ref
  session->cookie_manager = api.context_get_cookie_manager(context);
  session->call = call != nullptr ? FL_METHOD_CALL(g_object_ref(call)) : nullptr;
  session->load_url = g_strdup(login_mode ? kLoginUrl : url);
  session->inject_cookie = g_strdup(cookie);
  session->collected = g_string_new(nullptr);
  g_signal_connect(window_widget, "destroy", G_CALLBACK(on_window_destroy),
                   session);
  // window.close() 与标题栏关闭都只销毁子窗, 统一走上面的 destroy 回调。
  g_signal_connect_object(web_view_widget, "close", G_CALLBACK(gtk_widget_destroy),
                          window_widget, G_CONNECT_SWAPPED);
  g_signal_connect(web_view_widget, "load-failed", G_CALLBACK(on_load_failed),
                   session);
  g_active_session = session;
  gtk_widget_show(window_widget);
  gtk_window_present(window);
  if (login_mode) {
    load_page(session);
    session->poll_id =
        g_timeout_add(kLoginPollIntervalMs, login_poll_cb, session);
  } else {
    inject_cookies_and_load(session);
  }
  return session;
}

#endif  // NCM_HAVE_WEBKIT2GTK

}  // namespace

gboolean webview_host_available() {
#ifdef NCM_HAVE_WEBKIT2GTK
  return webkit_api().ready() ? TRUE : FALSE;
#else
  return FALSE;
#endif
}

gboolean webview_host_open_login(GtkWindow* parent, const gchar* title,
                                 FlMethodCall* method_call) {
#ifdef NCM_HAVE_WEBKIT2GTK
  if (g_active_session != nullptr) return FALSE;
  return open_webview_window(parent, title, TRUE, nullptr, nullptr,
                             method_call) != nullptr
             ? TRUE
             : FALSE;
#else
  (void)parent;
  (void)title;
  (void)method_call;
  return FALSE;
#endif
}

gboolean webview_host_open_page(GtkWindow* parent, const gchar* url,
                                const gchar* cookie) {
#ifdef NCM_HAVE_WEBKIT2GTK
  if (url == nullptr || url[0] == '\0') return FALSE;
  if (g_active_session != nullptr) return FALSE;
  return open_webview_window(parent, "", FALSE, url, cookie, nullptr) !=
                 nullptr
             ? TRUE
             : FALSE;
#else
  (void)parent;
  (void)url;
  (void)cookie;
  return FALSE;
#endif
}
