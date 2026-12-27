#include "my_application.h"

#include <dlfcn.h>

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"
#include "webview_host.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // ---- 关闭行为(退出 / 隐藏到托盘), 见下面 "Linux 关闭行为" 一节 ----
  GtkWindow* window;                 // 主窗口(隐藏/恢复都靠它; 退出时置 nullptr)
  FlMethodChannel* desktop_channel;  // ncm/desktop_shell: 与 Dart 交换关闭行为/托盘可用性
  FlMethodChannel* auth_channel;     // ncm/auth: 桌面内嵌官方登录页(WebKitGTK)
  FlMethodChannel* open_channel;     // ncm/open: 桌面内嵌 H5 活动页(年度报告等)
  struct _AppIndicator* indicator;   // 托盘图标(dlopen 出来的 AppIndicator, 可能为 nullptr)
  GtkWidget* tray_menu;              // 托盘菜单(自持一份引用, dispose 时销毁)
  gboolean close_to_tray;            // 当前设置: TRUE = 点关闭隐藏到托盘
  gboolean quitting;                 // 正在真退出(此时不再拦截关闭事件)
  // ---- 托盘菜单里的播放控制(N3): 文案/可用性全由 Dart 推送的状态决定 ----
  GtkWidget* tray_play_item;         // 「播放 / 暂停」
  GtkWidget* tray_prev_item;         // 「上一首」
  GtkWidget* tray_next_item;         // 「下一首」
  GtkWidget* tray_like_item;         // 「喜欢 / 取消喜欢」
  gboolean tray_has_track;           // FALSE = 没有当前曲目(四个按钮置灰, 点了也没意义)
  gboolean tray_playing;             // 当前是否正在播放(决定「播放」还是「暂停」)
  gboolean tray_liked;               // 当前曲目是否已喜欢(决定「喜欢」还是「取消喜欢」)
  // ---- 窗口几何(最小尺寸 + 尺寸记忆), 见下面 "Linux 窗口几何" 一节 ----
  guint window_state_save_id;        // 去抖落盘的 timeout source(0 = 没有待执行的)
  // 启动时是否要最大化: 必须等窗口真出现(首帧)再调, 见 first_frame_cb 的注释
  gboolean start_maximized;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// ---------------------------------------------------------------------------
// Linux 关闭行为: 「直接退出」vs「隐藏到系统托盘」(lane/tray-close)
//
// 为什么用 GTK/AppIndicator **原生**实现, 而不是 Flutter 插件(tray_manager /
// system_tray):
//   1. 关闭请求的分流点其实在**Dart**(Flutter 的 FlView 在 realize 时抢连了窗口的
//      "delete-event" 并调 fl_engine_request_app_exit, 见 desktop_shell.dart 的
//      DesktopCloseObserver), 原生只需要"建托盘 + 隐藏/最小化窗口"。
//      tray_manager 那类插件也只管画图标, 但会多一份 pub 依赖与一套插件通道。
//   2. 插件的 Linux 后端最终也是 libayatana-appindicator3, 打包代价完全相同
//      (deb 多一个 Recommends), 换不来任何东西。
//   3. 原生实现能**运行期 dlopen**(见下): 没有该库的机器照常启动, 只是托盘降级;
//      插件是构建期硬链接, 缺库直接 "error while loading shared libraries"。
//
// 降级口径(必须优雅, 不能崩、不能让窗口凭空消失): 没有 StatusNotifierWatcher
// (裸窗口管理器 / GNOME 没装 AppIndicator 扩展 / 无 session bus)或没有
// libayatana-appindicator3 时, 点关闭退化为「最小化到任务栏」(hideToTray 返回
// false, Dart 弹一次提示), 设置页也会显示"当前桌面没有托盘"。
// ---------------------------------------------------------------------------

namespace {

/// 托盘宿主在会话总线上的 well-known name(StatusNotifier 规范, KDE/GNOME 扩展都用它)。
constexpr const char* kTrayWatcherBusName = "org.kde.StatusNotifierWatcher";

/// 与 Dart 约定的通道名(见 ui/lib/src/desktop_shell.dart)。
constexpr const char* kDesktopChannelName = "ncm/desktop_shell";

// 托盘菜单动作名(原生 → Dart, 走上面这条通道的 "trayAction" 方法)。
// **与 Dart 侧 desktop_shell.dart 的 TrayActionNames 是同一份表**, 改一边必须同步另一边:
//   togglePlay = 播放/暂停(合并成一个动作, 真正的切换由 Dart 的播放控制器决定)
//   previous   = 上一首(队列)
//   next       = 下一首(队列)
//   toggleLike = 喜欢 / 取消喜欢(当前曲目)
// 原生只发意图, 不做任何播放决定: 队列、喜欢列表、登录态都只有 Dart 那份。
constexpr const char* kTrayActionTogglePlay = "togglePlay";
constexpr const char* kTrayActionPrevious = "previous";
constexpr const char* kTrayActionNext = "next";
constexpr const char* kTrayActionToggleLike = "toggleLike";

// libayatana-appindicator3 的最小 ABI 子集: 不引头文件 ⇒ 构建期零依赖,
// 运行期 dlopen 探测 ⇒ 缺库只降级不崩。枚举值取自 app-indicator.h, 0.4 起未变:
//   APP_INDICATOR_CATEGORY_APPLICATION_STATUS = 0
//   APP_INDICATOR_STATUS_PASSIVE = 0 / ACTIVE = 1
constexpr int kIndicatorCategoryApplicationStatus = 0;
constexpr int kIndicatorStatusPassive = 0;
constexpr int kIndicatorStatusActive = 1;

using AppIndicatorRef = struct _AppIndicator;
using AppIndicatorNewFn = AppIndicatorRef* (*)(const gchar*, const gchar*, int);
using AppIndicatorStatusFn = void (*)(AppIndicatorRef*, int);
using AppIndicatorIconFn = void (*)(AppIndicatorRef*, const gchar*, const gchar*);
using AppIndicatorWidgetFn = void (*)(AppIndicatorRef*, GtkWidget*);
using AppIndicatorStringFn = void (*)(AppIndicatorRef*, const gchar*);

struct AppIndicatorApi {
  AppIndicatorNewFn create = nullptr;
  AppIndicatorStatusFn set_status = nullptr;
  AppIndicatorIconFn set_icon_full = nullptr;
  AppIndicatorWidgetFn set_menu = nullptr;
  AppIndicatorWidgetFn set_secondary_activate_target = nullptr;
  AppIndicatorStringFn set_title = nullptr;

  bool ready() const {
    return create != nullptr && set_status != nullptr &&
           set_icon_full != nullptr && set_menu != nullptr;
  }
};

/// 懒加载: 第一次用到关闭行为时才 dlopen(找不到库也只是返回空 api)。
AppIndicatorApi& appindicator_api() {
  static AppIndicatorApi api = [] {
    AppIndicatorApi loaded;
    // 优先 Ayatana(appindicator 分支后的事实标准), 再退回老的 libappindicator3。
    void* handle =
        dlopen("libayatana-appindicator3.so.1", RTLD_LAZY | RTLD_LOCAL);
    if (handle == nullptr) {
      handle = dlopen("libappindicator3.so.1", RTLD_LAZY | RTLD_LOCAL);
    }
    if (handle == nullptr) return loaded;
    loaded.create = reinterpret_cast<AppIndicatorNewFn>(
        dlsym(handle, "app_indicator_new"));
    loaded.set_status = reinterpret_cast<AppIndicatorStatusFn>(
        dlsym(handle, "app_indicator_set_status"));
    loaded.set_icon_full = reinterpret_cast<AppIndicatorIconFn>(
        dlsym(handle, "app_indicator_set_icon_full"));
    loaded.set_menu = reinterpret_cast<AppIndicatorWidgetFn>(
        dlsym(handle, "app_indicator_set_menu"));
    loaded.set_secondary_activate_target = reinterpret_cast<AppIndicatorWidgetFn>(
        dlsym(handle, "app_indicator_set_secondary_activate_target"));
    loaded.set_title = reinterpret_cast<AppIndicatorStringFn>(
        dlsym(handle, "app_indicator_set_title"));
    if (!loaded.ready()) {
      dlclose(handle);
      return AppIndicatorApi();
    }
    return loaded;
  }();
  return api;
}

/// 托盘宿主是否存在: 会话总线上 org.kde.StatusNotifierWatcher 有 owner 才算。
/// 没有它时托盘图标不会出现在任何地方 —— 这种时候如果照常隐藏窗口, 用户就
/// "点关闭后再也找不到应用"(任务栏也没了), 所以必须降级。
gboolean tray_watcher_available() {
  GError* error = nullptr;
  GDBusConnection* bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) {
    g_message("close-to-tray: 连不上会话总线(%s), 托盘不可用",
              error != nullptr ? error->message : "unknown");
    g_clear_error(&error);
    return FALSE;
  }
  gboolean owned = FALSE;
  GVariant* reply = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "NameHasOwner",
      g_variant_new("(s)", kTrayWatcherBusName), G_VARIANT_TYPE("(b)"),
      G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, &error);
  if (reply != nullptr) {
    g_variant_get(reply, "(b)", &owned);
    g_variant_unref(reply);
  } else {
    g_message("close-to-tray: 查询 %s 失败(%s), 托盘不可用",
              kTrayWatcherBusName,
              error != nullptr ? error->message : "unknown");
    g_clear_error(&error);
  }
  g_object_unref(bus);
  return owned;
}

/// 小屏/移动形态阈值(逻辑像素宽): phosh 平板的合成器宽度是 634/1013 这种量级。
const int kMobileMaxWidthPx = 1024;

// ---------------------------------------------------------------------------
// Linux 窗口几何: 最小尺寸 + 尺寸记忆(平台审计 P2#2 / P2#3)
//
// 最小尺寸: 实测 400x600 完全可用, 200x300 会把播放条第 6 个按钮与进度条右半裁掉、
// 列表可视高度归零 ⇒ 桌面下限取 420x480。**与 ui/windows/runner/win32_window.cpp 的
// kMinClientWidth / kMinClientHeight 是同一对数**(P-18 两平台同步口径, 改一处要同步另一处)。
//
// 尺寸记忆: 用 GKeyFile 存 `$XDG_CONFIG_HOME/minincm/window.ini`(默认 ~/.config/minincm),
// 键 width / height / maximized。为什么放原生而不是 Dart: 窗口几何只在 GTK 手上,
// Dart 的 MediaQuery 尺寸晚于窗口创建, 写回去会先闪一帧默认尺寸; 也不进 dataDir
// (`NCM_DATA_DIR` 是 Rust 内核的运行时数据, 窗口尺寸是"这台机器的界面偏好")。
// ---------------------------------------------------------------------------
constexpr int kDefaultWindowWidth = 1280;
constexpr int kDefaultWindowHeight = 720;
constexpr int kMinWindowWidth = 420;
constexpr int kMinWindowHeight = 480;
constexpr guint kWindowStateSaveDebounceSeconds = 2;
constexpr const char* kWindowStateGroup = "window";

/// 窗口形态: 手机/平板一律全屏, 否则保持 1280x720 的桌面窗口。
///
/// 为什么需要: phosh(平板/手机)会给**非全屏**的 GTK 窗口留一条标题栏, 上面写着
/// 应用名(用户看到的就是常驻的「轻音 MiniNCM」横栏)。全屏后 phosh 不再画那条,
/// 与我们自己的 UI 也不重复占地。
///
/// 覆盖方式(排障用): 环境变量 `MININCM_WINDOW=fullscreen|windowed`,
/// 不设时按主显示器逻辑宽度自动判定(<= [kMobileMaxWidthPx] ⇒ 全屏)。
gboolean is_mobile_display(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  if (display == nullptr) return FALSE;
  GdkMonitor* monitor = gdk_display_get_primary_monitor(display);
  if (monitor == nullptr) {
    monitor = gdk_display_get_monitor(display, 0);
  }
  if (monitor == nullptr) return FALSE;
  GdkRectangle geometry = {0, 0, 0, 0};
  gdk_monitor_get_geometry(monitor, &geometry);
  // 逻辑像素(合成器已按 scale 折算), 1280x720 的桌面窗口在 1920 宽显示器上仍走窗口模式
  return geometry.width > 0 && geometry.width <= kMobileMaxWidthPx;
}

/// 是否以全屏启动(见 [is_mobile_display] 与 `MININCM_WINDOW` 的说明)。
gboolean should_start_fullscreen(GtkWindow* window) {
  const gchar* mode = g_getenv("MININCM_WINDOW");
  if (mode != nullptr) {
    if (g_strcmp0(mode, "fullscreen") == 0) return TRUE;
    if (g_strcmp0(mode, "windowed") == 0) return FALSE;
  }
  return is_mobile_display(window);
}

/// F11 / 「切换全屏」动作: 桌面端顺手可用, 移动端可用来退出全屏(交给系统手势也行)。
void toggle_fullscreen_cb(GSimpleAction* /*action*/, GVariant* /*param*/,
                          gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->window == nullptr) return;
  // GTK3 没有 gtk_window_is_fullscreen(): 用一个属性标记自己跟踪(phosh/GNOME 的
  // 系统手势也可能改状态, 那种情况第一次 F11 会先"再全屏一次", 无害)
  gboolean fullscreen = GPOINTER_TO_INT(
      g_object_get_data(G_OBJECT(self->window), "minincm-fullscreen"));
  if (fullscreen) {
    gtk_window_unfullscreen(self->window);
  } else {
    gtk_window_fullscreen(self->window);
  }
  g_object_set_data(G_OBJECT(self->window), "minincm-fullscreen",
                    GINT_TO_POINTER(!fullscreen));
}

/// 上次启动时记下的窗口几何(读不到/非法时就是默认值)。
struct SavedWindowState {
  int width = kDefaultWindowWidth;
  int height = kDefaultWindowHeight;
  gboolean maximized = FALSE;
};

/// 窗口几何落盘路径: `$XDG_CONFIG_HOME/minincm/window.ini`。
char* window_state_path() {
  return g_build_filename(g_get_user_config_dir(), "minincm", "window.ini",
                          nullptr);
}

/// 读上次的窗口几何。文件/键缺失或值非法(小于最小尺寸)一律回落默认 1280x720。
SavedWindowState load_window_state() {
  SavedWindowState state;
  g_autofree char* path = window_state_path();
  g_autoptr(GKeyFile) key_file = g_key_file_new();
  if (!g_key_file_load_from_file(key_file, path, G_KEY_FILE_NONE, nullptr)) {
    g_message("window-state: 没有 %s, 用默认尺寸 %dx%d", path, state.width,
              state.height);
    return state;
  }
  g_autoptr(GError) error = nullptr;
  const gint width =
      g_key_file_get_integer(key_file, kWindowStateGroup, "width", &error);
  g_clear_error(&error);
  const gint height =
      g_key_file_get_integer(key_file, kWindowStateGroup, "height", &error);
  g_clear_error(&error);
  const gboolean maximized = g_key_file_get_boolean(
      key_file, kWindowStateGroup, "maximized", &error);
  g_clear_error(&error);
  if (width >= kMinWindowWidth && height >= kMinWindowHeight) {
    state.width = width;
    state.height = height;
  } else {
    g_message("window-state: %s 里的尺寸 %dx%d 非法/缺失, 用默认 %dx%d", path,
              width, height, state.width, state.height);
  }
  state.maximized = maximized;
  return state;
}

/// 写窗口几何(目录按需创建; 失败只留日志, 不影响启动/退出)。
void store_window_state(const SavedWindowState& state) {
  g_autofree char* path = window_state_path();
  g_autofree char* dir = g_path_get_dirname(path);
  if (g_mkdir_with_parents(dir, 0700) != 0) {
    g_message("window-state: 建不了目录 %s, 跳过保存", dir);
    return;
  }
  g_autoptr(GKeyFile) key_file = g_key_file_new();
  g_key_file_set_integer(key_file, kWindowStateGroup, "width", state.width);
  g_key_file_set_integer(key_file, kWindowStateGroup, "height", state.height);
  g_key_file_set_boolean(key_file, kWindowStateGroup, "maximized",
                         state.maximized);
  g_autoptr(GError) error = nullptr;
  if (!g_key_file_save_to_file(key_file, path, &error)) {
    g_message("window-state: 写 %s 失败(%s)", path, error->message);
    return;
  }
  g_message("window-state: 已保存 %dx%d maximized=%s", state.width,
            state.height, state.maximized ? "是" : "否");
}

/// 把当前几何落盘。最大化时**不存**当前几何(存下来的是占满屏幕的尺寸, 下次当成
/// 普通窗口还原就变成整屏), 沿用上次的普通尺寸 + maximized 标记。
void save_window_state(MyApplication* self) {
  if (self->window == nullptr) return;
  SavedWindowState state;
  state.maximized = gtk_window_is_maximized(self->window);
  if (state.maximized) {
    const SavedWindowState previous = load_window_state();
    state.width = previous.width;
    state.height = previous.height;
  } else {
    gtk_window_get_size(self->window, &state.width, &state.height);
    if (state.width < kMinWindowWidth || state.height < kMinWindowHeight) {
      // 几何还没算出来(或平台给了怪值)时不覆盖上次存的好值。
      g_message("window-state: 当前几何 %dx%d 不合理, 跳过保存", state.width,
                state.height);
      return;
    }
  }
  store_window_state(state);
}

gboolean window_state_save_timeout_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->window_state_save_id = 0;
  save_window_state(self);
  return G_SOURCE_REMOVE;
}

/// size-allocate ⇒ 重置去抖定时器(拖边框时每帧都会来, 停手 2s 后才落一次盘)。
void window_size_allocate_cb(GtkWidget* /*widget*/, GtkAllocation* /*allocation*/,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->window_state_save_id != 0) {
    g_source_remove(self->window_state_save_id);
  }
  self->window_state_save_id = g_timeout_add_seconds(
      kWindowStateSaveDebounceSeconds, window_state_save_timeout_cb, self);
}

/// 窗口被销毁(任何路径)时清掉 self->window: dispose 里要存几何, 不能拿着悬空指针去问尺寸。
void window_destroyed_cb(GtkWidget* /*widget*/, gpointer user_data) {
  MY_APPLICATION(user_data)->window = nullptr;
}

/// 恢复主窗口(托盘菜单 / 第二次启动激活都会走这里)。
void present_window(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
}

/// 真退出: 销毁主窗口(GtkApplication 于是退出) + 显式 quit 兜底。
///
/// 这是"真退出才停播放"的落点: 进程结束后 Rust 的音频线程(symphonia/CORE
/// 解码 + CPAL/ALSA 输出)随之销毁; 而"隐藏到托盘"完全不碰进程、Dart isolate
/// 与音频线程, 所以播放继续。
void desktop_quit(MyApplication* self) {
  self->quitting = TRUE;
  // 关闭前再存一次: 去抖定时器(2s)可能还没到点, 用户改完尺寸立刻关就会丢。
  save_window_state(self);
  if (self->window != nullptr) {
    GtkWindow* window = self->window;
    self->window = nullptr;
    gtk_widget_destroy(GTK_WIDGET(window));
  }
  g_application_quit(G_APPLICATION(self));
}

/// 托盘菜单「显示主界面」。
void tray_show_window_cb(GtkMenuItem* /*item*/, gpointer user_data) {
  present_window(MY_APPLICATION(user_data));
}

/// 托盘菜单「退出」= 真的终止进程(不是再隐藏一次)。
void tray_quit_cb(GtkMenuItem* /*item*/, gpointer user_data) {
  desktop_quit(MY_APPLICATION(user_data));
}

/// 原生 → Dart: 托盘菜单被点了(Dart 侧解析动作名后调**已有**的播放控制入口)。
///
/// 没有通道(理论上不会: 通道在 activate 里先建)就静默丢弃 —— 托盘不能因为一次
/// 跨端调用失败就崩。Dart 侧回调未注册时自己是 no-op(无页面/未登录)。
void send_tray_action(MyApplication* self, const char* action) {
  if (self->desktop_channel == nullptr) return;
  FlValue* args = fl_value_new_string(action);
  fl_method_channel_invoke_method(self->desktop_channel, "trayAction", args,
                                  nullptr, nullptr, nullptr);
  fl_value_unref(args);
}

/// 一个托盘播放控制项的绑定: 哪个 app + 哪个动作名(字符串常量, 不拥有)。
struct TrayActionBinding {
  MyApplication* self;
  const char* action;
};

void tray_action_binding_free(gpointer data, GClosure* /*closure*/) {
  g_free(data);
}

void tray_action_cb(GtkMenuItem* /*item*/, gpointer user_data) {
  TrayActionBinding* binding = static_cast<TrayActionBinding*>(user_data);
  send_tray_action(binding->self, binding->action);
}

/// 往菜单里追加一项播放控制(点击 ⇒ 发动作给 Dart)。
GtkWidget* append_tray_action_item(MyApplication* self,
                                   GtkWidget* menu,
                                   const char* label,
                                   const char* action) {
  GtkWidget* item = gtk_menu_item_new_with_label(label);
  TrayActionBinding* binding = g_new0(TrayActionBinding, 1);
  binding->self = self;
  binding->action = action;
  g_signal_connect_data(item, "activate", G_CALLBACK(tray_action_cb), binding,
                        tray_action_binding_free,
                        static_cast<GConnectFlags>(0));
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
  return item;
}

/// 按 Dart 推送的状态刷新四个菜单项(文案 + 置灰)。
///
/// AppIndicator 通过 dbusmenu 把 GTK 菜单导出给宿主, 改完 label 必须再 show 一次
/// 才会重绘(本地 GTK 菜单不需要, 但托盘菜单都走这条路)。
/// 状态**先于**托盘创建到达也没问题: 状态存在 self 上, ensure_tray 末尾会再调一次本函数。
void apply_tray_menu_state(MyApplication* self) {
  const gboolean has_track = self->tray_has_track;
  if (self->tray_play_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->tray_play_item),
                            self->tray_playing ? "暂停" : "播放");
    gtk_widget_set_sensitive(self->tray_play_item, has_track);
    gtk_widget_show(self->tray_play_item);
  }
  if (self->tray_prev_item != nullptr) {
    gtk_widget_set_sensitive(self->tray_prev_item, has_track);
    gtk_widget_show(self->tray_prev_item);
  }
  if (self->tray_next_item != nullptr) {
    gtk_widget_set_sensitive(self->tray_next_item, has_track);
    gtk_widget_show(self->tray_next_item);
  }
  if (self->tray_like_item != nullptr) {
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->tray_like_item),
                            self->tray_liked ? "取消喜欢" : "喜欢");
    gtk_widget_set_sensitive(self->tray_like_item, has_track);
    gtk_widget_show(self->tray_like_item);
  }
}

/// 确保托盘图标存在(幂等)。返回 FALSE = 这台机器上没有可用托盘宿主。
gboolean ensure_tray(MyApplication* self) {
  if (self->indicator != nullptr) return TRUE;
  AppIndicatorApi& api = appindicator_api();
  if (!api.ready()) {
    g_message("close-to-tray: 没有 libayatana-appindicator3, 托盘不可用");
    return FALSE;
  }
  if (!tray_watcher_available()) {
    g_message("close-to-tray: 没有 StatusNotifierWatcher 宿主, 托盘不可用");
    return FALSE;
  }
  // 图标: deb 装到 hicolor 主题里叫 minincm; 源码运行/AppImage 未集成时退回主题
  // 自带的音乐图标(否则托盘是个空白方块)。
  const char* icon_name = "minincm";
  GtkIconTheme* icon_theme = gtk_icon_theme_get_default();
  if (icon_theme == nullptr ||
      !gtk_icon_theme_has_icon(icon_theme, icon_name)) {
    icon_name = "audio-x-generic";
  }
  AppIndicatorRef* indicator = api.create(
      APPLICATION_ID, icon_name, kIndicatorCategoryApplicationStatus);
  if (indicator == nullptr) {
    g_message("close-to-tray: app_indicator_new 失败, 托盘不可用");
    return FALSE;
  }
  GtkWidget* menu = gtk_menu_new();
  GtkWidget* show_item = gtk_menu_item_new_with_label("显示主界面");
  g_signal_connect(show_item, "activate", G_CALLBACK(tray_show_window_cb),
                   self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), show_item);
  // 顺序(用户口径): 显示主界面 · ─ · 播放/暂停 · 上一首 · 下一首 · 喜欢/取消喜欢 · ─ · 退出
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  self->tray_play_item = append_tray_action_item(self, menu, "播放",
                                                 kTrayActionTogglePlay);
  self->tray_prev_item =
      append_tray_action_item(self, menu, "上一首", kTrayActionPrevious);
  self->tray_next_item =
      append_tray_action_item(self, menu, "下一首", kTrayActionNext);
  self->tray_like_item =
      append_tray_action_item(self, menu, "喜欢", kTrayActionToggleLike);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  GtkWidget* quit_item = gtk_menu_item_new_with_label("退出");
  g_signal_connect(quit_item, "activate", G_CALLBACK(tray_quit_cb), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), quit_item);
  gtk_widget_show_all(menu);
  // Dart 可能在托盘建好之前就推过状态(启动即推), 这里按已存的状态刷新一次。
  apply_tray_menu_state(self);

  api.set_menu(indicator, menu);
  if (api.set_secondary_activate_target != nullptr) {
    // 次要激活键(中键)直接恢复窗口。主键行为由宿主决定(SNI 只定义了菜单):
    // KDE/GNOME 扩展左键都打开菜单, 菜单第一项就是「显示主界面」。
    api.set_secondary_activate_target(indicator, show_item);
  }
  if (api.set_title != nullptr) api.set_title(indicator, "轻音 MiniNCM");
  api.set_icon_full(indicator, icon_name, "轻音 MiniNCM");
  api.set_status(indicator, kIndicatorStatusActive);

  self->indicator = indicator;
  self->tray_menu = menu;
  g_message("close-to-tray: 托盘已就绪(图标 %s)", icon_name);
  return TRUE;
}

/// 处理"用户点了关闭按钮"的**落地动作**(分流点在 Dart: Flutter 的 FlView 自己连了
/// toplevel 的 delete-event 并返回 TRUE 调 fl_engine_request_app_exit, 信号到不了这里;
/// Dart 侧在 didRequestAppExit 里决定 hide 还是 exit, 见 desktop_shell.dart)。
///
/// 本函数只做原生能做的那一件事: 有托盘就隐藏主窗口(进程/播放继续), 没托盘就
/// 最小化到任务栏(窗口不消失、也不会假装有托盘)。返回值 = 是否真的隐藏到了托盘。
gboolean hide_or_minimize(MyApplication* self) {
  if (self->window == nullptr) return FALSE;
  if (ensure_tray(self)) {
    gtk_widget_hide(GTK_WIDGET(self->window));
    g_message("close-to-tray: 主窗口已隐藏到托盘, 播放继续");
    return TRUE;
  }
  // 降级分支: 没有托盘宿主 ⇒ 最小化到任务栏(任务栏里还能点回来)
  gtk_window_iconify(self->window);
  g_message("close-to-tray: 无托盘宿主, 降级为最小化到任务栏");
  return FALSE;
}

/// 托盘/关闭能力的状态快照(Dart 侧设置页与启动日志都用它)。
FlValue* tray_status_value(MyApplication* self) {
  AppIndicatorApi& api = appindicator_api();
  const gboolean appindicator = api.ready();
  const gboolean watcher = appindicator && tray_watcher_available();
  const char* reason = "ok";
  if (!appindicator) {
    reason = "no-libappindicator";
  } else if (!watcher) {
    reason = "no-status-notifier-host";
  }
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "trayAvailable",
                           fl_value_new_bool(self->indicator != nullptr ||
                                             watcher));
  fl_value_set_string_take(map, "libAppIndicator",
                           fl_value_new_bool(appindicator));
  fl_value_set_string_take(map, "closeToTray",
                           fl_value_new_bool(self->close_to_tray));
  fl_value_set_string_take(map, "reason", fl_value_new_string(reason));
  return map;
}

// 与 Dart 约定的通道名(见 ui/lib/src/auth.dart / platform.dart)。
constexpr const char* kAuthChannelName = "ncm/auth";
constexpr const char* kOpenChannelName = "ncm/open";

/// 从通道参数 map 里读一个字符串(缺字段/类型不对一律 nullptr).
const gchar* map_string_arg(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* value = fl_value_lookup_string(args, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  const gchar* text = fl_value_get_string(value);
  return text != nullptr && text[0] != '\0' ? text : nullptr;
}

/// ncm/auth: 内嵌官方登录页(webViewAvailable / loginWeb).
///
/// 缺 WebKitGTK 时 webViewAvailable 返回 false, UI 显示降级文案; loginWeb 若被直接
/// 调用则回 webview_unavailable, 不静默失败。
void auth_channel_on_method_call(FlMethodChannel* /*channel*/,
                                 FlMethodCall* method_call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "webViewAvailable") == 0) {
    FlValue* value = fl_value_new_bool(webview_host_available());
    fl_method_call_respond_success(method_call, value, nullptr);
    fl_value_unref(value);
    return;
  }
  if (g_strcmp0(method, "loginWeb") == 0) {
    if (!webview_host_available()) {
      fl_method_call_respond_error(method_call, "webview_unavailable",
                                   "系统缺少 WebKitGTK WebView 组件", nullptr,
                                   nullptr);
      return;
    }
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* title = map_string_arg(args, "title");
    if (!webview_host_open_login(self->window,
                                 title != nullptr ? title : "MiniNCM",
                                 method_call)) {
      fl_method_call_respond_error(method_call, "login_busy",
                                   "登录页已经打开了", nullptr, nullptr);
    }
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

/// ncm/open: 桌面内嵌只读 H5 宿主(openWebPage: 注入 Rust 当前会话 cookie 后加载).
///
/// 返回值语义: true = 已用内嵌 WebView 打开; false = 本机缺 WebView/正忙, Dart 据此
/// 降级到系统浏览器。参数缺 url 时也回 false(不崩)。
void open_channel_on_method_call(FlMethodChannel* /*channel*/,
                                 FlMethodCall* method_call, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "openWebPage") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* url = map_string_arg(args, "url");
    const gchar* title = map_string_arg(args, "title");
    const gchar* cookie = map_string_arg(args, "cookie");
    gboolean opened = FALSE;
    if (url != nullptr && webview_host_available()) {
      opened = webview_host_open_page(
          self->window, title != nullptr ? title : "MiniNCM", url, cookie);
    }
    FlValue* value = fl_value_new_bool(opened);
    fl_method_call_respond_success(method_call, value, nullptr);
    fl_value_unref(value);
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

/// ncm/desktop_shell 的方法实现(Dart → 原生)。
void desktop_channel_on_method_call(FlMethodChannel* /*channel*/,
                                    FlMethodCall* method_call,
                                    gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  if (g_strcmp0(method, "getStatus") == 0) {
    FlValue* status = tray_status_value(self);
    fl_method_call_respond_success(method_call, status, nullptr);
    fl_value_unref(status);
    return;
  }
  if (g_strcmp0(method, "setCloseBehavior") == 0) {
    FlValue* args = fl_method_call_get_args(method_call);
    const gchar* behavior = (args != nullptr &&
                             fl_value_get_type(args) == FL_VALUE_TYPE_STRING)
                                ? fl_value_get_string(args)
                                : "quit";
    self->close_to_tray = g_strcmp0(behavior, "tray") == 0;
    g_message("close-to-tray: 关闭行为 = %s",
              self->close_to_tray ? "隐藏到托盘" : "直接退出");
    if (self->close_to_tray) {
      // 提前建好托盘: 首次点关闭时才是"即时隐藏", 不用等首次探测。
      ensure_tray(self);
    }
    FlValue* active = fl_value_new_bool(self->indicator != nullptr);
    fl_method_call_respond_success(method_call, active, nullptr);
    fl_value_unref(active);
    return;
  }
  if (g_strcmp0(method, "setTrayPlaybackState") == 0) {
    // Dart → 原生: 托盘菜单按钮态({playing, liked, hasTrack})。
    // 缺字段/类型不对一律按 false(置灰), 不抛也不崩 —— 与 TrayStatus.fromChannel 同口径。
    FlValue* args = fl_method_call_get_args(method_call);
    auto read_flag = [args](const char* key) -> gboolean {
      if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
        return FALSE;
      }
      FlValue* value = fl_value_lookup_string(args, key);
      if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_BOOL) {
        return FALSE;
      }
      return fl_value_get_bool(value);
    };
    const gboolean playing = read_flag("playing");
    const gboolean liked = read_flag("liked");
    const gboolean has_track = read_flag("hasTrack");
    const gboolean changed = playing != self->tray_playing ||
                             liked != self->tray_liked ||
                             has_track != self->tray_has_track;
    self->tray_playing = playing;
    self->tray_liked = liked;
    self->tray_has_track = has_track;
    if (self->indicator != nullptr) apply_tray_menu_state(self);
    // 只在真的变化时留痕(Dart 侧已按值去重, 这里再挡一层日志刷屏):
    // 排查"托盘按钮文案不跟着变"时, 先看这条就知道是 Dart 没推还是原生没刷。
    if (changed) {
      g_message("close-to-tray: 托盘播放态 = %s / %s / 有曲目:%s",
                playing ? "播放中" : "已暂停", liked ? "已喜欢" : "未喜欢",
                has_track ? "是" : "否");
    }
    FlValue* live = fl_value_new_bool(self->indicator != nullptr);
    fl_method_call_respond_success(method_call, live, nullptr);
    fl_value_unref(live);
    return;
  }
  if (g_strcmp0(method, "hideToTray") == 0) {
    FlValue* hidden = fl_value_new_bool(hide_or_minimize(self));
    fl_method_call_respond_success(method_call, hidden, nullptr);
    fl_value_unref(hidden);
    return;
  }
  if (g_strcmp0(method, "showWindow") == 0) {
    present_window(self);
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }
  if (g_strcmp0(method, "quit") == 0) {
    // 先回包再退出, 否则 Dart 侧拿到的是"通道已关闭"异常。
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    desktop_quit(self);
    return;
  }
  fl_method_call_respond_not_implemented(method_call, nullptr);
}

}  // namespace

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  GtkWindow* window = GTK_WINDOW(gtk_widget_get_toplevel(GTK_WIDGET(view)));
  gtk_widget_show(GTK_WIDGET(window));
  // 最大化/全屏**必须等窗口已映射之后再调**: 在 phosh/phoc 上对未映射的窗口
  // 调 gtk_window_maximize() 会让它再也不出首帧(实测 2026-12-02 平板 arm64:
  //  ① 进程活着、日志有「首帧构建」, 但窗口永不出现(点图标没反应);
  //  ② 同一个包装 MININCM_WINDOW=windowed 起就正常 ⇒ 差异只在这次 maximize;
  //  ③ 主线桌面(GNOME/KDE)对预先最大化是宽容的, 所以之前没暴露)。
  if (self->start_maximized) {
    self->start_maximized = FALSE;
    gtk_window_maximize(window);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // 启动就探测一次托盘能力并写日志: 无头冒烟据此断言"探测跑了 + 缺宿主也不崩",
  // 真实桌面出问题时也能从日志判断托盘为何没出现(没有宿主 vs 没有库)。
  {
    AppIndicatorApi& api = appindicator_api();
    g_message("close-to-tray: 启动探测 libayatana-appindicator3=%s, "
              "StatusNotifierWatcher=%s",
              api.ready() ? "有" : "无",
              (api.ready() && tray_watcher_available()) ? "有" : "无");
  }

  // 严格单实例(P-18 后半): 第二个进程的 activate 会被 GApplication 转发到主实例
  // (my_application_new 里不再用 G_APPLICATION_NON_UNIQUE), 这里只把已有窗口提到前台,
  // 不再开第二个窗口 —— 否则同一份 dataDir 会被两个窗口并发写(设置/播放现场/TTML 缓存)。
  // 迁移窗口期例外: 旧版本(com.minincm.minincm)与新版本 id 不同, 两者互不可见, 可同时运行。
  GList* existing = gtk_application_get_windows(GTK_APPLICATION(application));
  if (existing != nullptr) {
    // 隐藏到托盘后再启动一个实例: 这里要连隐藏的窗口一起提回前台。
    gtk_widget_show(GTK_WIDGET(existing->data));
    gtk_window_present(GTK_WINDOW(existing->data));
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  // 手机/平板不给 GtkHeaderBar: 那条栏在 phosh 上会常驻占一行(用户反馈 2026-11-23),
  // 而我们的 UI 顶部已有自己的标题与返回键。窗口交给合成器最大化, 全屏留给 F11/环境变量。
  const gboolean compact = should_start_fullscreen(window) ||
                           is_mobile_display(window);
  if (compact) {
    use_header_bar = FALSE;
    gtk_window_set_decorated(window, FALSE);
  }
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    // 窗口标题两平台统一(轻音 MiniNCM): 与 ui/windows/runner/main.cpp 的
    // window.Create 标题保持一致, 改一处要同步另一处(P-18).
    gtk_header_bar_set_title(header_bar, "轻音 MiniNCM");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "轻音 MiniNCM");
  }

  // 窗口最小尺寸(P2#2): 实测 400x600 完全可用, 200x300 会把播放条第 6 个按钮和
  // 进度条右半裁掉、列表高度归零 ⇒ 桌面下限 420x480。Windows 侧 `WM_GETMINMAXINFO`
  // 用同一对数, 见 ui/windows/runner/win32_window.cpp(P-18 两平台同步, 改一处要同步另一处)。
  // 移动形态(phosh 平板/手机)不设下限: 那些合成器的逻辑宽度可能比 420 还小, 全屏才是正解。
  if (!compact) {
    GdkGeometry geometry = {};
    geometry.min_width = kMinWindowWidth;
    geometry.min_height = kMinWindowHeight;
    gtk_window_set_geometry_hints(window, nullptr, &geometry, GDK_HINT_MIN_SIZE);
  }

  // 默认窗口尺寸两平台统一 1280x720(P2#3: 有上次记下的几何就先用它):
  // 与 ui/windows/runner/main.cpp 的 Win32Window::Size 保持一致, 改一处要同步另一处(P-18).
  const SavedWindowState saved_state = load_window_state();
  if (compact) {
    gtk_window_set_default_size(window, kDefaultWindowWidth,
                                kDefaultWindowHeight);
  } else {
    gtk_window_set_default_size(window, saved_state.width, saved_state.height);
  }
  // 尺寸变化 ⇒ 去抖落盘(见 window_size_allocate_cb)。
  g_signal_connect(window, "size-allocate", G_CALLBACK(window_size_allocate_cb),
                   self);
  g_signal_connect(window, "destroy", G_CALLBACK(window_destroyed_cb), self);

  // 手机/平板(phosh 等)一律全屏: 否则合成器会留一条写应用名的标题栏,
  // 与我们的 UI 重复占地方(用户反馈 2026-11-23「轻音 MiniNCM 始终占据一个横栏」)。
  // 注意: 这里只记下意图, 真正的 gtk_window_maximize() 放到 first_frame_cb ——
  // 窗口还没映射就最大化, 在 phosh/phoc 上会导致它永远不出首帧(窗口不出现)。
  self->start_maximized = should_start_fullscreen(window) ||
                          (!compact && saved_state.maximized);
  // F11 切换全屏(桌面顺手用; 移动端也可用来退回窗口模式)
  {
    GSimpleAction* fullscreen_action =
        g_simple_action_new("toggle-fullscreen", nullptr);
    g_signal_connect(fullscreen_action, "activate",
                     G_CALLBACK(toggle_fullscreen_cb), self);
    g_action_map_add_action(G_ACTION_MAP(application),
                            G_ACTION(fullscreen_action));
    const gchar* accels[] = {"F11", nullptr};
    gtk_application_set_accels_for_action(GTK_APPLICATION(application),
                                          "app.toggle-fullscreen", accels);
    g_object_unref(fullscreen_action);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // ---- 关闭行为 / 托盘: 主窗口登记 + Dart 通道 ----
  //
  // 注意不要在这里连 GtkWindow 的 "delete-event": Flutter 的 FlView 在 realize 时
  // 已经连了同一个信号, 且它的回调返回 TRUE(调 fl_engine_request_app_exit) —— 信号
  // 到不了后连的处理器(实测: 我们的回调一次都不会被调, 进程被 Dart 侧正常退出)。
  // 所以"点关闭"的分流点在 Dart(didRequestAppExit), 这里只提供隐藏/最小化与托盘。
  self->window = window;
  {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    FlBinaryMessenger* messenger =
        fl_engine_get_binary_messenger(fl_view_get_engine(view));
    self->desktop_channel = fl_method_channel_new(
        messenger, kDesktopChannelName, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(
        self->desktop_channel, desktop_channel_on_method_call, self, nullptr);
  }
  {
    // 桌面内嵌 WebView: 登录页(ncm/auth)与年度报告 H5(ncm/open)共用 WebKitGTK 宿主.
    g_message("webview: 启动探测 WebKitGTK=%s",
              webview_host_available() ? "有" : "无(缺依赖时登录降级为扫码/导入 Cookie)");
    FlBinaryMessenger* messenger =
        fl_engine_get_binary_messenger(fl_view_get_engine(view));
    {
      g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
      self->auth_channel = fl_method_channel_new(messenger, kAuthChannelName,
                                                 FL_METHOD_CODEC(codec));
      fl_method_channel_set_method_call_handler(
          self->auth_channel, auth_channel_on_method_call, self, nullptr);
    }
    {
      g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
      self->open_channel = fl_method_channel_new(messenger, kOpenChannelName,
                                                 FL_METHOD_CODEC(codec));
      fl_method_channel_set_method_call_handler(
          self->open_channel, open_channel_on_method_call, self, nullptr);
    }
  }

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  if (self->desktop_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->desktop_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&self->desktop_channel);
  }
  if (self->auth_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->auth_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&self->auth_channel);
  }
  if (self->open_channel != nullptr) {
    fl_method_channel_set_method_call_handler(self->open_channel, nullptr,
                                              nullptr, nullptr);
    g_clear_object(&self->open_channel);
  }
  if (self->indicator != nullptr) {
    AppIndicatorApi& api = appindicator_api();
    if (api.set_status != nullptr) {
      api.set_status(self->indicator, kIndicatorStatusPassive);
    }
    g_object_unref(self->indicator);
    self->indicator = nullptr;
  }
  if (self->tray_menu != nullptr) {
    gtk_widget_destroy(self->tray_menu);
    self->tray_menu = nullptr;
  }
  // 兜底再存一次几何(走 g_application_quit 的退出路径不进 desktop_quit),
  // 然后取消还没到点的去抖定时器, 免得它在 self 释放后触发。
  save_window_state(self);
  if (self->window_state_save_id != 0) {
    g_source_remove(self->window_state_save_id);
    self->window_state_save_id = 0;
  }
  // 菜单销毁时子项一起没了(绑定结构由 g_signal_connect_data 的 destroy notify 释放)
  self->tray_play_item = nullptr;
  self->tray_prev_item = nullptr;
  self->tray_next_item = nullptr;
  self->tray_like_item = nullptr;
  self->window = nullptr;
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  // 注意: g_set_prgname 同时决定 WM_CLASS(res_name 与 res_class), 所以
  // packaging/linux 里 .desktop 的 StartupWMClass 必须与 APPLICATION_ID 完全一致,
  // 否则任务栏会出现两个图标/图标不归组。
  g_set_prgname(APPLICATION_ID);

  // flags = 0(P-18 后半: 严格单实例)。原来是 G_APPLICATION_NON_UNIQUE(每次启动都是
  // 独立实例, 两个窗口会同时写同一份 dataDir)。用显式强转而不是
  // G_APPLICATION_DEFAULT_FLAGS: 后者 Since 2.74, 而 CMakeLists 把 GLib 基线钉在 2.72。
  // 代价: 需要 session bus(桌面环境都有); 无 bus 时 g_application_register 失败并退 1。
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     static_cast<GApplicationFlags>(0), nullptr));
}
