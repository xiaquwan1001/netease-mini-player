// 真实 GTK/WebKit 异步 cookie 回调, 仅替换网络导航。运行: bash tools/test-linux-webview.sh
#include <initializer_list>
#include "../runner/webview_host.cc"

namespace {
int navigations = 0;
void record_navigation(WebKitWebView*, const gchar* uri) {
  ++navigations;
  g_assert_cmpstr(uri, ==, navigations == 1 ? kLoginUrl : kAlternateLoginUrl);
}

void wait_for_cookies(WebViewSession* session) {
  const gint64 deadline = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
  while (session->pending_queries || session->pending_adds) {
    g_assert_cmpint(g_get_monotonic_time(), <, deadline);
    g_main_context_iteration(nullptr, FALSE);
    g_usleep(1000);
  }
}
}  // namespace

int main(int argc, char** argv) {
  gtk_init(&argc, &argv);
  g_assert_true(webview_host_available());
  webkit_api().web_view_load_uri = record_navigation;
  GtkWindow* parent = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  gtk_widget_show(GTK_WIDGET(parent));

  g_assert_true(webview_host_open_login(parent, "test", nullptr));
  auto* login = g_active_session;
  g_assert_cmpint(login->refs, ==, 1);
  gchar* ua = nullptr;
  g_object_get(webkit_api().web_view_get_settings(login->webview),
               "user-agent", &ua, nullptr);
  g_assert_nonnull(strstr(ua, "Android"));
  g_free(ua);
  g_assert_cmpstr(kLoginUrl, ==, "https://music.163.com/m/login");
  // Xvfb 1024x600: 旧版固定 780px 高使页面底部的授权框落在屏幕外。
  g_assert_true(gtk_window_get_resizable(login->window));
  int width, height;
  gtk_window_get_size(login->window, &width, &height);
  GtkWidget* bar = gtk_window_get_titlebar(login->window);
  int bar_height = gtk_widget_get_allocated_height(bar);
  g_assert_cmpint(bar_height, <=, 40);
  g_assert_cmpint(height + bar_height, <=, 600);
  g_assert_cmpint(width, <, height);
  // 自定义标题栏必须画不透明主题背景, 否则会透出下层窗口造成鬼影/闪烁。
  cairo_surface_t* surface =
      cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 10, 10);
  cairo_t* cr = cairo_create(surface);
  gtk_render_background(gtk_widget_get_style_context(bar), cr, 0, 0, 10, 10);
  cairo_surface_flush(surface);
  const guint32 pixel =
      *reinterpret_cast<guint32*>(cairo_image_surface_get_data(surface));
  g_assert_cmpint(pixel >> 24, ==, 0xff);
  cairo_destroy(cr);
  cairo_surface_destroy(surface);
  GList* controls = gtk_container_get_children(GTK_CONTAINER(bar));
  double zoom;
  for (int i : {1, 3, 3, 2}) {
    gtk_button_clicked(GTK_BUTTON(g_list_nth_data(controls, i)));
    g_object_get(login->webview, "zoom-level", &zoom, nullptr);
    if (i == 1) g_assert_cmpfloat(zoom, <, 1.0);
  }
  g_assert_cmpfloat(zoom, ==, 1.0);
  // 证书异常不重试; 初始页握手中断仅可切换一次 HTTPS 官方域名。
  GError* error = g_error_new_literal(G_TLS_ERROR, G_TLS_ERROR_BAD_CERTIFICATE, "test");
  auto failed = [&]() {
    return on_load_failed(login->webview, WEBKIT_LOAD_STARTED, kLoginUrl,
                          error, login);
  };
  g_assert_false(failed());
  error->code = G_TLS_ERROR_NOT_TLS;
  g_assert_true(failed());
  g_assert_false(failed());
  g_assert_cmpint(navigations, ==, 2);
  g_error_free(error);

  // 首轮轮询结束后仍应由窗口持有, 标题栏关闭只走子窗的 destroy。
  poll_cookies(login);
  wait_for_cookies(login);
  g_assert_cmpint(login->refs, ==, 1);
  gtk_button_clicked(GTK_BUTTON(g_list_last(controls)->data));
  g_list_free(controls);
  while (g_active_session) g_main_context_iteration(nullptr, TRUE);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(parent)));

  // JS 关闭时仍有查询在飞。额外持有一份引用以检查晚到回调完成后的计数。
  navigations = 0;
  g_assert_true(webview_host_open_login(parent, "test", nullptr));
  login = session_ref(g_active_session);
  poll_cookies(login);
  g_signal_emit_by_name(login->webview, "close");
  g_assert_null(g_active_session);
  wait_for_cookies(login);
  g_assert_cmpint(login->refs, ==, 1);
  session_unref(login);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(parent)));

  // 活动页写入 cookie 中途关闭父窗, 不能在已销毁的子窗上继续导航。
  g_assert_true(webview_host_open_page(parent, "about:blank", "a=1; b=2"));
  auto* page = session_ref(g_active_session);
  ua = nullptr;
  g_object_get(webkit_api().web_view_get_settings(page->webview),
               "user-agent", &ua, nullptr);
  g_assert_nonnull(strstr(ua, "NeteaseMusicDesktop"));
  g_free(ua);
  g_assert_nonnull(
      webkit_api().web_view_get_user_content_manager(page->webview));
  // App 深链(intent:// / orpheus://)导航失败必须吞掉, 不能让 WebKit 展示错误页。
  GError* unsupported = g_error_new_literal(
      webkit_api().policy_error_quark(), WEBKIT_POLICY_ERROR_CANNOT_SHOW_URI,
      "test");
  g_assert_true(on_load_failed(page->webview, WEBKIT_LOAD_STARTED,
                               "intent://openurl", unsupported, page));
  g_error_free(unsupported);
  // 活动页不做登录页的备用域名回退。
  error = g_error_new_literal(G_TLS_ERROR, G_TLS_ERROR_NOT_TLS, "test");
  g_assert_false(on_load_failed(page->webview, WEBKIT_LOAD_STARTED, kLoginUrl,
                                error, page));
  g_error_free(error);
  gtk_widget_destroy(GTK_WIDGET(parent));
  g_assert_null(g_active_session);
  wait_for_cookies(page);
  g_assert_cmpint(navigations, ==, 1);
  g_assert_cmpint(page->refs, ==, 1);
  session_unref(page);
  return 0;
}
