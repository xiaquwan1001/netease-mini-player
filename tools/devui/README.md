# devui

设备入口共用 [lease.sh](lease.sh)。选机与持锁请看 `dev-lease run --help`，设备清单用 `dev-lease devices`。

| 入口 | 用途 |
|---|---|
| [uix](uix)、[uitap](uitap)、[uilong](uilong) | 通过 atouch 查询 UI、点击、长按 |
| [shot](shot)、[shotmap](shotmap)、[cropmap](cropmap) | 截图、离线查看布局、区域颜色 |
| [notif-slots](notif-slots) | 验证本应用已发布的媒体通知；离线自测用 `--selftest`，读取已有文件用 `--dump FILE` |
| [androidtest](androidtest) | 运行 instrumented 测试，透传 Gradle 参数 |
| [安装脚本](../install-android.sh) | 安装 APK 并检查首屏日志 |

安装脚本默认使用本地 arm64 release 包。调试时传入构建所得的 `app-arm64-v8a-debug.apk` 或 CI 的 `MiniNCM-debug-arm64.apk` 路径，脚本会启动对应的 `.dev` 包。

离线检查：安装 `dev-lease` 后，在仓根运行 `python3 -m unittest tools/devui/test_devices.py`。测试使用临时设备清单和替身命令，不访问设备。

通知测试需先有播放或暂停中的媒体会话，并已获得通知权限。分辨率回归使用 widget 测试，不改真机显示设置。
