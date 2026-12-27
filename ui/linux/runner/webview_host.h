#ifndef RUNNER_WEBVIEW_HOST_H_
#define RUNNER_WEBVIEW_HOST_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// 内嵌 WebView 宿主(Linux WebKitGTK 4.1), 登录页与年度报告 H5 共用。
//
// 构建期可选探测(pkg-config webkit2gtk-4.1), 运行期 dlopen libwebkit2gtk-4.1.so.0
// + libsoup-3.0.so.0: 缺少任一库仍然能构建/启动, 只是这里返回不可用, UI 降级为
// 扫码 / 导入 Cookie 并明示文案。
gboolean webview_host_available();

// 打开官方移动端授权页(移动 UA), 轮询 music.163.com 域 MUSIC_U cookie,
// 拿到后经 method_call 回传 cookie 字符串; 用户关闭窗口回传 null。
// 返回 FALSE 表示本机无可用 WebView(调用方应回错误/降级文案), method_call 未被消费。
gboolean webview_host_open_login(GtkWindow* parent, const gchar* title,
                                 FlMethodCall* method_call);

// 只读活动页宿主(年度报告等): 打开前把 cookie 注入 ephemeral WebView 的 cookie 仓库。
// 返回 FALSE 表示本机无可用 WebView 或已有模态窗在打开(调用方降级到系统浏览器)。
gboolean webview_host_open_page(GtkWindow* parent, const gchar* title,
                                const gchar* url, const gchar* cookie);

#endif  // RUNNER_WEBVIEW_HOST_H_
