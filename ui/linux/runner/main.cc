#include "my_application.h"

int main(int argc, char** argv) {
  // WebKitGTK 4.1 的 DMA-BUF 渲染器在 NVIDIA/Wayland 与部分移动 GPU 上会让
  // 整个 GTK 窗口(包括 CSD 标题栏)持续闪烁、拖影, 改走 SHM 共享内存送帧。
  // 必须在 WebKitGTK 被 dlopen / WebKitWebProcess 启动前设置(子进程继承环境);
  // 用户显式覆盖时不抢。
  g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
