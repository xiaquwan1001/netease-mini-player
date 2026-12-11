# 多端测试指南(Android 真机 · Linux · Windows)

> **2026-11-19 合并**: 本文件由 `docs/testing-dual-platform.md`(旧标题写「dual」= 两端, 实为三端)与
> `docs/smoke-desktop.md`(桌面发布前 31 条冒烟清单)合并而来, **原文零删改**: 上篇=日常自测流程,
> 下篇=桌面发布前冒烟清单。旧的两条路径已删除, 代码注释/脚本里的旧路径按本文件解析。
>
> 分工: **日常回归**用上篇(Android 真机 + Linux, 语义树驱动, 可 agent 自测); **发版前**再走上篇 §1–§4
> 起底 + 下篇 31 条人工清单(每条都写了通过判据, 不写"检查一下")。

---

## 上篇: 日常自测流程(Android 真机 / Linux, 语义驱动)

> **2026-11-10 补 Windows**: 第三端 Windows 桌面版已合入, 但**本机是 Linux, 无法本地构建/运行 Windows 版** ——
> Windows 侧的验证口径只有两条: ①`.github/workflows/windows.yml` 在 `windows-latest` 上编出 zip 并成功(实测 ~17 MB);
> ②用户在有 Windows 的机器上解压运行冒烟。本文件其余流程仍以 Android 真机 + Linux 为主。

> 最近验证: **2026-12-09**(上篇旧的验证项表已迁出, 见 `docs/archive/testing-2026-11-08-snapshot.md`)。
> 日常功能回归在 Android **真机 P40 Pro**(`MDX5T20730009849`, Android 12 / SDK 31)上做;
> Linux 验证 UI 布局 + 真实网络/播放链路。
>
> **2026-12-09 模拟器退役**: 本机 AVD(`median-ui`/`a34`/`a35`/`pihub-a35`)、system-images 与 emulator 包
> 已全部删除, `~/bin/avd` 现在只打印退役提示并 `exit 3`。**不要再建 AVD 或起 `emulator -avd`**;
> 命令一律 `adb -s MDX5T20730009849`, 本机默认 adb server(5037)即可看到它。
> 覆盖度缺口: 真机是 **SDK 31**, targetSdk 35+ 的行为(edge-to-edge 强制、BAL 通知点击限制、
> 新版权限弹窗)在这里**测不出来** —— 这类用例标 SKIP/待定并在报告写明「需 Android 15+ 真机」。

## 1. 环境

| 端 | 环境 |
|---|---|
| Android | **真机 P40 Pro** `MDX5T20730009849`(ELS-AN00 / Android 12 / SDK 31), 命令一律 `adb -s MDX5T20730009849`。**模拟器已退役(2026-12-09)**, 不再有 AVD; `uiautomator`/语义树仍可用(见 §1.1) |
| Linux | 虚拟屏 = `~/bin/vscreen` 的 **`ncm-ui`** profile(headless sway + Xwayland, 1280x720)+ `GDK_BACKEND=x11`,`flutter build linux --debug`。**不要**再自己起 `Xvfb :99`(2026-12-02 迁移) |
| **Linux arm64 真机** | 平板 `elden`(TB322FC / Debian trixie / phosh): `ssh elden`, Flutter 3.47.9 在 `~/flutter`、Rust 在 `~/.cargo`、桌面构建依赖(clang/cmake/ninja/gtk3/alsa/dbus)已装。源码同步 `rsync -az --exclude build/ --exclude .tar* ~/netease-mini-player/ elden:~/ncm-src/` 后在平板 `cd ~/ncm-src/ui && flutter build linux --release`(arm64 只能原生编)。见 §1.1 |

### 1.1 Linux arm64 真机(平板 elden)

为什么值得单列: **arm64 的 Flutter 桌面引擎和 x64 不是一份二进制** —— 官方 linux-arm64
引擎不链 `libfontconfig.so.1`, 所以设备上「中文全空 / 部分拉丁变豆腐块」是引擎属性而不是
我们的 bug(同机 Bettbox 同症状, 上游 flutter/flutter#90951)。本项目随包一份
WenQuanYi Micro Hei, 只在 `Platform.isLinux && Abi.current() == Abi.linuxArm64` 当主字体
(`ui/lib/src/platform_font.dart`), 所以**这条腿必须真机跑**, 虚拟屏/x64 覆盖不到。

```bash
# 1) 平板侧: 构建(第一次 ~1.5 min, 8 核)
rsync -az --exclude build/ --exclude .dart_tool/ --exclude core/target/ --exclude .git/ \
  ~/netease-mini-player/ elden:~/ncm-src/
ssh elden 'export PATH=$HOME/flutter/bin:$HOME/.cargo/bin:$PATH; cd ~/ncm-src/ui && flutter build linux --release'

# 2) 平板网络只有 USTC 镜像可用时: 让平板借用 PC 的代理(仅绑 USB 直连地址, 不暴露给局域网)
socat TCP-LISTEN:7890,bind=192.168.7.9,fork TCP:127.0.0.1:7890 &   # 平板/局域网: 监听 192.168.7.9:7890 → PC 本机 7890
ssh elden 'export https_proxy=http://192.168.7.9:7890 http_proxy=$https_proxy; ...'

# 3) 起 App: 只带 RUNTIME/WAYLAND —— **不要**给 http(s)_proxy!
#    2026-11-23 实测: 代理只用于 flutter pub / git 下载; 网易云请求走代理会借到 PC 的
#    校园 NAT 出口, 那个 IP 被风控(搜索/短信回 -462「请完成验证操作」), 而平板自己的
#    手机流量直连是干净的。判据: 同一条 search 请求, 直连出结果 / 走 PC 代理回 -462。
ssh elden 'export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-0; \
  cd ~/ncm-src/ui/build/linux/arm64/release/bundle && setsid ./minincm >/tmp/ncm.log 2>&1 </dev/null &'
grim -o DSI-1 /tmp/shot.png              # 桌面: phoc 是 wlroots, grim 直接可用
```

- **窗口形态**: 主显示器逻辑宽度 ≤ 1024 时自动「移动形态」(无 GtkHeaderBar + 无窗口装饰 +
  最大化), 于是 phosh 不再画那条常驻应用名横栏、系统状态栏仍保留; 桌面仍 1280x720 带标题栏。
  需要强制时设 `MININCM_WINDOW=fullscreen|windowed`; 运行中可用 **F11** 切全屏。
- **输入注入**: phoc 是 wlroots, `wtype`/`wlrctl` 可用; 但合成器真实指针不受 `wlrctl pointer`
  影响时, 用 `sudo python3 /tmp/ts.py <x> <y>`(uinput 绝对触摸屏, 逻辑坐标 = 物理/3,
  竖屏 634.67×1014)最稳 —— 与 Android 那段 `tools/devui` 同一套思路。
- **屏保/锁屏**: 长期自动化前 `gsettings set org.gnome.desktop.screensaver lock-enabled false`
  + `sudo loginctl unlock-sessions`, 否则 `grim` 只拍到锁屏。
- **音量**: 平板喇叭不小, 起播前 `wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.08`。
- **验证清单**(与 x64 冒烟等价 + 两条 arm64 特有): 中文/英文都出字形(不能有空白或 □□)、
  封面图加载、能播(播放条时间前进 + `wpctl status` 里 `alsa_playback.minincm` 为 `[active]`)、
  暂停/恢复、CPU 空闲时 ≈0%。
- **装包验证**: `packaging/linux/build-deb.sh` 会校验 bundle 架构与 `ARCH` 一致
  (曾经能把 x86 内容打成 `Architecture: arm64` 的包, 装到设备上才报 Invalid ELF image)。

连接/装包(真机 **P40 Pro**, USB 直连):

```bash
source tools/env.sh
DEV=MDX5T20730009849          # 固定序列号, 不要用 `adb devices | head -1`(别的项目也有真机)
adb -s "$DEV" devices -l      # 在位判定: 输出里有这一行且第二列是 device
echo "DEV=$DEV"
```

> **`adb devices` 看不到机子**: 先 `lsusb -t` 看接口是不是被别的 adb server 占了
> (`Driver=usbfs` 且本机 5037 server 列不出来 ⇒ 换 `ANDROID_ADB_SERVER_PORT=5038 adb devices -l` 试;
> 见 `.pi/memory/notes-wip.md` 2026-12-07 条)。仍有问题再 `adb kill-server && adb start-server`。

装包:

```bash
adb -s "$DEV" shell pm grant com.minincm.minincm android.permission.POST_NOTIFICATIONS
# 装官方包用 Release 资产(arm64): app-arm64-v8a-release.apk(~35 MB)
# 装本地 debug 包(111 MB, arm64 单 ABI 拆分产物)时才需要 --no-streaming, 否则报
# INSTALL_PARSE_FAILED_NO_CERTIFICATES (SHA-256 digest did not verify)
adb -s "$DEV" install --no-streaming -r -t ui/build/app/outputs/flutter-apk/app-debug.apk
adb -s "$DEV" shell monkey -p com.minincm.minincm -c android.intent.category.LAUNCHER 1
```

> 真机上装**官方 Release 包**多半是覆盖安装(签名不同会报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`,
> 需要用户先卸载, 数据会丢 —— 属设备侧操作, 由用户决定)。

### 1.1 真机(或连接态设备)上怎么"看"和"点"(agent 自测用)

Flutter 的语义树能被 uiautomator 读到,前提是打开无障碍开关:

```bash
export DEV=MDX5T20730009849    # 所有 devui 脚本都认 $DEV; 显式写序列号, 别按 emulator- 过滤
adb -s "$DEV" shell settings put secure accessibility_enabled 1  # Flutter 才上报语义树

# 2026-12-09 收敛：动词实现在全局 `~/bin/dev`，下面这些 devui 脚本只是薄封装（换实现不必改调用方）。
dev dump | dev find 分享 | dev tap "分享这首歌" | dev long "The club"
dev shot /tmp/a.png | dev map /tmp/a.png 44 40
dev --help                      # state/wait/dump/find/tap/long/swipe/key/text/install/launch/stop/logcat/map

tools/devui/uix                 # = dev find（末行给首条 tap 坐标；设备不在位 exit 3，无命中 exit 1）
tools/devui/uix 分享            # 只列含关键词的节点
tools/devui/uitap "分享这首歌"   # = dev tap（按 text/content-desc/resource-id 匹配）
tools/devui/uilong "The club"    # = dev long（默认 900ms）
tools/devui/shot /tmp/a.png      # = dev shot
tools/devui/shotmap /tmp/a.png 44 40        # = ~/bin/shotmap（灰度 ASCII 缩略图）
tools/devui/cropmap /tmp/a.png x y w h 8 8  # = ~/bin/cropmap（区域 RGB 均值表）
```

脚本都在 `tools/devui/`(见该目录 README)，实现同全局 `dev`（跨项目唯一一份）; **`uiautomator dump` 报 `could not get idle state` 的唯一原因是 App 一直在出帧**:
播放中每 500ms 一次 `setState`、输入框光标闪烁都算。对策: 先点播放条的播放/暂停键暂停
(`_pollPlayer` 值不变时已不再 setState),让输入框失焦后立刻能 dump;
**不要**用 `input keyevent 4` 退出 App —— 那样 dump 拿到的是 launcher。

Linux(注意先清代理,见第 5 节):

```bash
unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
# 虚拟屏: 唯一入口 vscreen(profile ncm-ui = headless sway + Xwayland)。--env-out 把
# DISPLAY 落盘, 因为 `vscreen exec` 的 export 只进它自己的 subshell。
~/bin/vscreen start ncm-ui --res 1280x720
~/bin/vscreen exec ncm-ui --env-out /tmp/vs.sh -- true
. /tmp/vs.sh
GDK_BACKEND=x11 NCM_DATA_DIR=/tmp/ncm-a36 \
  ui/build/linux/x64/debug/bundle/minincm
# 截图: 应用是 X11 客户端(xdotool/xwininfo 可用), 所以仍可对它的窗口抓帧;
# 整屏抓帧在 sway 下要 grim(wlroots screenshot) —— 本机没装, 需要整屏时先装 grim。
xdotool search --name '轻音 MiniNCM' | head -1     # 取窗口 id
ffmpeg -y -f x11grab -video_size 1280x720 -i "$DISPLAY.0" -frames:v 1 /tmp/linux.png
# 用完收屏
~/bin/vscreen stop ncm-ui
```

## 2. 用设备登录态验证 Linux(不碰真实数据目录)

debug 包的凭据可以从手机拉出来,放到独立目录给 Linux/CLI 用:

```bash
# run-as 只对 debuggable 包有效: 官方 Release APK 上会直接报错, 需本地 debug 包才能拉凭据
adb -s MDX5T20730009849 shell run-as com.minincm.minincm cat files/ncm/identity.json > /tmp/identity.json
mkdir -p /tmp/ncm-a36 && cp /tmp/identity.json /tmp/ncm-a36/identity.json
NCM_DATA_DIR=/tmp/ncm-a36 ./core/target/debug/ncm whoami
```

- `identity.json` 含 `MUSIC_U`,**只放临时目录,不要提交/外传**。
- Linux 的 `Playback.dataDir()` 返回 null,Rust 会回落到 `NCM_DATA_DIR`,所以这样能
  在桌面端用同一账号测试,而不覆盖 `~/.local/share/ncm`。

## 3. 踩坑速查

- **HTTPS_PROXY 会毒化 Rust 请求**:宿主代理进程没起时,reqwest 报
  `error sending request for url (...)`,GUI 上表现为热词/推荐一直转圈。
  跑 Linux 前后都要 `unset` 大小写全部代理变量;CLI 可加
  `curl --noproxy '*' ` 对照。
- **虚拟屏尺寸**:`ffmpeg -video_size` 必须和 profile 启动分辨率一致(`ncm-ui` = 1280x720),否则报
  `Capture area ... outside the screen size`。
- **截图坐标换算**:`tools/devui/shot` 的图与 `uix` 报的 bounds 同一坐标系(设备像素);
  自己缩放过的截图才需要换算(例:显示 900x2000、实际 1080x2400 ⇒ 点击坐标 ×1.2)。
- **真机 logcat 判据**:`adb -s $DEV logcat -d | grep -iE "flutter|ncm|fatal|exception" | tail -100`。
- 常量内存/磁盘紧张时不跑 `--no-streaming` 以外的安装参数;不要在真机上 `pm clear`(会清掉登录态与本地缓存)。
- **虚拟屏 + Impeller 下 modal bottom sheet 可能停在屏幕外**(合成器没有 DRI3),弹层类交互要上真机验证。
- **窗口几何回归必须走 `geom-ci`(无 WM 裸 X)** 而不是 `ncm-ui`(sway): sway 作为真 WM 会接管
  ConfigureRequest, 那时量到的就不是客户端的 PMinSize 行为了(见 tools/verify-window-geometry.sh 头注释)。
- **杀进程不要用 `pkill -f bundle/minincm`**(会匹配到发起命令的 shell);用具体 PID 或
  `pkill -x minincm`。

## 4. 收尾

测试结束后:

```bash
adb -s MDX5T20730009849 shell am force-stop com.minincm.minincm   # 真机只关 App, 不卸载/不清数据
kill <linux-app-pid>
```

并确认工作区没有把 `/tmp/ncm-a36`、截图、日志等测试产物写进仓库。
(路径里的 `ncm-a36` 是历史命名, 与已退役的 AVD 无关, 不必改。)

---

## 下篇: 桌面端(Linux/Windows)发布前冒烟清单(31 条)

> 用法: 先跑 `bash tools/smoke-desktop.sh --env` 做机器侧预检, 再按本清单逐条人工验证,
> 装完跑 `bash tools/smoke-desktop.sh --run BUNDLE=<bundle路径>` 采启动耗时,
> 最后 `--report` 把两段输出拼成 markdown 贴进 issue/PR。
> 目标: 全部走完 ≤ 10 分钟。每条写明**通过判据**(看什么、命令是什么), 不写"检查一下"。

标记约定: ✅ 通过 / ❌ 不通过(写现象) / N/A(该环境不适用) / S(脚本已自动覆盖)。

## 1. 安装

1. **deb 安装**: `sudo apt install ./minincm_<ver>_amd64.deb` → 无报错。
   判据: 终端 exit code 0, 且 `dpkg -l minincm` 显示 installed, `which minincm` 输出 /usr/bin/minincm。
2. **AppImage 直接运行**: `chmod +x MiniNCM-<ver>-x86_64.AppImage && ./MiniNCM-<ver>-x86_64.AppImage` → 主窗口出现。
   判据: 命令 15 秒内出窗口; 终端无 `dlopen(): error loading libfuse.so.2`。
3. **AppImage 首启 FUSE 行为**(无 FUSE 系统): 若报 libfuse 缺失, 应能用 `--appimage-extract` 兜底:
   `./MiniNCM-*.AppImage --appimage-extract` 后运行 `squashfs-root/AppRun`。
   判据: 两条路径至少一条可用, 且报错文案可读。
4. **tar.gz 解压运行**: `tar xf minincm-<ver>-linux-x64.tar.gz -C ~/apps-test && ~/apps-test/minincm/minincm`。
   判据: 解压后目录内有 `minincm` 可执行 + `lib/` + `data/`, 直接运行出窗口、
   无 `error while loading shared libraries`。
5. **S**: bundle 架构与 GLib 符号基线 — 脚本 `--env` 已检查(readelf Machine + 不得引用
   `g_once_init_*_pointer`, 否则 Ubuntu 22.04 起不来, 思路同 packaging/linux/build-deb.sh)。
   判据: --env 输出 `ARCH ... OK` 且 `GLIB-SYMBOL ... OK`。

## 2. 启动与外观

6. **S**: 启动耗时 — `--run BUNDLE=<bundle>` 输出启动毫秒数。
   判据: release 包冷启动 < 3s; **debug 包首帧慢是 debug JIT 成本, 不作数**(见 `.pi/memory/notes-build.md`「启动卡 3s」条, 原记录已归档在 `docs/archive/PROGRESS-2026-11-03-11-12.md`)。
7. **主题色 5 色 × 浅/深**: 设置 → 界面 → 主题色, 依次点 红/绿/蓝/橘/粉, 每次各看浅色/深色一眼。
   判据: 每个组合下播放条/选中高亮的主色肉眼可辨互不相同, 深色模式无白底闪烁。
8. **界面字号 4 档**: 设置 → 界面 → 字号, 最小/偏小/标准/最大逐档切换。
   判据: 切档即时生效(无需重启), 最大档下设置页无文字溢出/截断。
9. **OLED 纯黑**: 设置 → 界面 → OLED 纯黑 开启 + 深色模式。
   判据: 列表/设置页背景为纯黑(与非 OLED 的深色灰底对比肉眼可见更黑), 文字仍可读。
10. **窗口缩放**: 最大化→还原→拖窄到最窄。
    判据: 播放条缩到迷你条不溢出, 还原后布局复原。

## 3. 登录

11. **桌面扫码登录**: 未登录点「登录」→ 弹出 QR 窗口 → 手机 App 扫码确认。
    判据: 确认后 QR 窗口自动关闭, 主界面昵称/头像变为登录账号, 无需重启应用。
12. **未登录态不串号**: 退出登录(或用全新 DATA 目录)后冷启动。
    判据: 我的页不显示**上个账号**的昵称/VIP 徽标, 显示「未登录」入口。
13. **登录身份持久化**: 登录后关闭应用再启动。
    判据: 重开即已登录, 无需重扫。

## 4. 播放

14. **搜索→播放**: 搜索任意热门歌 → 点结果播放。
    判据: 播放条出现歌名/封面, 3 秒内有声, 终端无持续报错刷屏。
15. **暂停/上下曲**: 点暂停、播放、上一曲、下一曲。
    判据: 每次点击 1 秒内状态切换, 图标与声音一致。
16. **拖动进度条**: 播放中把进度拖到 50%。
    判据: 拖后从目标位置继续, 时间显示与拖动位置一致(±1s)。
17. **歌词切换**: 打开歌词页, 等两句歌词, 点某句跳转。
    判据: 当前句高亮随播放滚动; 点击后从该句重新播放。
18. **音量与响度均衡**: 拖音量 0↔100; 设置里开关响度均衡后放同一首歌。
    判据: 音量 0 无声、100 明显更大; 响度均衡开/关时响度差异可感知且不爆音。
19. **媒体键**: 桌面无 MPRIS/媒体键通道, 恒为 **N/A**(不做)。
20. **重开后播放位置**: 播放中途退出应用再启动, 打开播放页/最近播放。
    判据: 能看到退出前曲目, 点继续能播放该曲(允许从头)。

## 5. 我的 / 设置 / 账号

21. **会员行**: 登录后看「我的」页会员/等级行。
    判据: VIP 账号显示会员标识与到期信息; 非会员账号显示非会员文案, 两者不混淆。
22. **诊断页**: 设置 → 诊断。
    判据: 能看到设备 ID 与数据目录路径, 页面内容可复制。
23. **检查更新**: 设置 → 检查更新。
    判据: 已是最新版时提示「已是最新」; 网络失败时文案可读、不崩溃。

## 6. 退出与重开

24. **S**: DATA 目录存在与权限 — 脚本 `--env` 检查 `~/.local/share/ncm` 存在且当前用户可写。
    判据: --env 输出 `DATA-DIR ... OK`。
25. **身份持久化(device_id 不变)**: 记下诊断页设备 ID → 退出 → 重开 → 再看。
    判据: 两次 ID 完全相同; DATA 目录内身份/cookie 文件重开后未被清空。
26. **设置恢复**: 退出前把主题色改蓝、字号最大、OLED 开 → 退出 → 重开。
    判据: 三项设置与退出前一致, 不回落默认。

## 7. 已知不可用 / 受限项(只确认文案或标注, 不排障)

27. **vivo 锁屏歌词**: N/A — vivo 锁屏歌词是 Android 特性, 桌面端无锁屏歌词通道。
28. **MV 播放**: 桌面走系统播放器打开直链(无内嵌 VideoView)。
    判据: 系统默认播放器弹出并播放; 无默认播放器时有可读提示而非静默失败。
29. **arm64 AppImage**: 未在 aarch64 真机验证过。冒烟只确认 x86_64 产物;
    arm64 产物保留「未验证」标注, 不阻塞发布。
30. **Linux 通知栏**: 桌面无系统通知栏, 播放通知/媒体卡片 N/A(见第 19 条)。
31. **release workflow 接入**: 冒烟脚本本次**不**接入 release 流程(不动 .github/**);
    建议: 后续在发布后用 workflow 手动触发一条人工冒烟 checklist issue(仅建议, 未实现)。

---

## 统计

- 共 **31** 条: **脚本自动 3** 条(#5 #6 #24), **人工 28** 条(其中 N/A/受限标注 5 条: #27 #29 #30 及环境相关 #19 #23)。
