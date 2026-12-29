// 轻音 MiniNCM 的入口。
//
// 本文件在拆壳 S8 之后只做两件事: 起 Rust 桥 + 挂 [MiniNcmApp], 以及作为
// **公开符号的门面**。9 个测试文件直接 `import 'package:minincm/main.dart'`,
// 拆文件时用 export 把原来的符号集原样暴露出来, 测试零改动 —— 见
// docs/archive/plans-2026-11/arch-audit-frontend-2026-11-15.md §1.2 S8。
//
// 页面主体在 src/home/home_page.dart; 应用外壳/播放条槽位在 src/app_shell.dart;
// 纯逻辑分别在各 src/*.dart。新增符号请直接 import 对应文件, 不要往这里堆。
import 'dart:io' show Platform;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;
import 'package:material_ui/material_ui.dart';

import 'src/app_settings.dart';
import 'src/app_shell.dart';
import 'src/daily_refresh.dart' show DailyRefresh;
import 'src/image_cache_budget.dart' show applyImageCacheBudget;
import 'src/playback.dart' show Playback, resolveFirstFrameSettingsDir;
import 'src/rust/frb_generated.dart';

// 应用外壳 + 常驻播放条槽位(PlayerBarHost 由 MaterialApp.builder 渲染在
// Navigator 之外, 二级页压上来播放条仍在)。
export 'src/app_shell.dart'
    show
        MiniNcmApp,
        NcmRouteObserver,
        PlayerBarHost,
        modalRouteOpen,
        playerBarActions,
        playerBarData,
        playerBarSlot;
// 返回键策略(歌词 → 非首 tab → 歌单浏览态 → 交还系统)。
export 'src/back_policy.dart'
    show HomeBackAction, HomeBackGuard, resolveHomeBackAction;
// 首页(五 tab 壳 + 歌词页 + 歌单浏览态)。
export 'src/home/home_page.dart' show HomePage;
// 逐字歌词来源解析与择优(打分规则唯一实现在 Rust, 见文件头注释)。
export 'src/lyric_source.dart'
    show
        LyricSourceLoaders,
        ResolvedLyric,
        WordLyricScore,
        chooseWordSource,
        lyricSourceLabel,
        resolveLyricSource,
        scoreWordLyric,
        yrcWordGoodEnough;
// 通知栏: 播放顺序轮转 + 自定义按钮图标。
export 'src/notification_mode.dart'
    show nextNotificationMode, notificationModeIcon;

Future<void> main() async {
  // 必须在用任何 MethodChannel 之前: `MainActivity` 的 `ncm/player` 通道要 binding 已初始化
  // (2026-11-28 实测: 缺这一行 ⇒ Android 上 `playback.dataDir()` 抛
  // "Binding has not yet been initialized." ⇒ 首帧前读设置整个跳过)。
  WidgetsFlutterBinding.ensureInitialized();
  // 解码图缓存收紧到 48MiB/400 条(默认 100MiB/1000, 与 16MB 字节池叠出 116MB 峰值;
  // 缓存审计 C3)。只调上限, 不 clear。必须在首帧/任何用图之前。
  applyImageCacheBudget();
  // iOS/macOS link ncm_ffi as a force-loaded static archive from the
  // rust_builder pod.  There is no dylib for FRB's default loader to open on
  // those targets, so resolve the symbols from the already-linked process.
  final externalLibrary = (Platform.isIOS || Platform.isMacOS)
      ? ExternalLibrary.process(iKnowHowToUseIt: true)
      : null;
  await RustLib.init(externalLibrary: externalLibrary);
  // 首帧之前先读设置(缓存审计 P2「启动首帧主题闪」): 以前 `AppSettings.load` 在首页
  // initState 的 bootstrap 里, 于是**第一帧必定用默认主题/档位**渲染, 落盘设置一到位再翻一次
  // —— 深色/OLED/自定义主题的用户每次启动都会看到一下浅色。
  //
  // 这里只取**目录路径**(Android = 平台通道私有目录; Apple = Application Support
  // 原生目录桥; 桌面 = Rust 的默认目录计算), 不碰 `rust.init()`(那是 keystore
  // 恢复 + `Core::open`, 挪到首帧前会拖慢冷启动)。
  // 与 bootstrap 共用 `resolveFirstFrameSettingsDir`: Apple 目录桥不可用时直接抛错,
  // 不回落桌面默认目录/当前目录(交给 bootstrap 再按同一路径重试并报错)。
  // bootstrap 之后仍会按 `init()` 返回的 `info.dataDir` 再 `load` 一次: 文件很小,
  // 那次是"以生效中的目录为准"的自校验(两个目录不一致时不会留下错的那份设置)。
  try {
    final dir = await resolveFirstFrameSettingsDir(Playback());
    await AppSettings.instance.load(dir);
    debugPrint(
      '[NCM-BOOT] 首帧前已读设置(loaded=${AppSettings.instance.loaded}, '
      'themeMode=${AppSettings.instance.themeMode.name}, dir=$dir)',
    );
  } catch (e) {
    // 读设置失败不该拦住启动: bootstrap 会按 init 的真实目录再试一次
    debugPrint('[NCM-BOOT] 首帧前读设置失败(交给 bootstrap 重试): $e');
  }
  // 日推列表的跨天刷新信号(见 src/daily_refresh.dart): 桌面端常年不关时,
  // 过了零点推荐页仍是昨天那份清单, 服务端的"不感兴趣"也只认当天日推。
  DailyRefresh.start();
  runApp(const MiniNcmApp());
}
