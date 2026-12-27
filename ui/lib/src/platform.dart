import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;
import 'web_cookie.dart' show WebCookieProjector;
import 'i18n/i18n.dart';

/// 网易云 CDN 要求的 Referer。缺了它直链会 403, 图片与音频一样。
///
/// 同一个值目前有**四处**, 没有编译期共享的办法(Dart 常量 / Kotlin 字面量 / Rust 常量),
/// 改一处就要手工核对另外三处:
/// - Dart 侧(本常量): 桌面 curl 下载(`desktopCurlDownloadArgs`);
/// - Dart 侧(字面量副本): `cover_art.dart` 的 `_UaNetworkImage._download`;
/// - Android: `MainActivity.kt` 的 `ncm/open.download` 请求头与
///   `PlaybackService.kt` 里 `DefaultHttpDataSource` 的默认请求头(都是这个值);
/// - Rust: `core/crates/ncm-service/src/cache.rs` 的 `DOWNLOAD_REFERER`。
const String kMusic163Referer = 'https://music.163.com/';

/// 官方年度听歌报告活动页(2025 版)。
///
/// 这不是公开 API: 页面是官方 H5 活动页, 登录态靠 `MUSIC_U` cookie 调
/// `/api/activity/summary/annual/*` 私有接口; 每年活动页路径会变, 届时改这里。
///
/// 直接进 `/report` 路由而不是活动首页: 首页的「点击开启」按钮按 UA 是否含
/// `NeteaseMusic/` 判断"在官方 App 内", 第三方 WebView(Android WebView /
/// WebKitGTK / WebView2)会被它当成浏览器, 只跳 `orpheus://` 引导下载官方 App
/// (实测 1B301/1B103)。`/report` 页本身只依赖 `MUSIC_U` cookie 拉数据,
/// 已由 `WebCookieProjector` / 桌面原生宿主投影了当前会话。
const String kAnnualReportUrl =
    'https://music.163.com/st/annual-reports2025/report?annualResult=true';

/// 平台能力桥: 打开外部链接 / 下载到系统下载目录.
/// Android 走 `ncm/open` 通道(DownloadManager 免存储权限);
/// Linux 用系统 xdg-open / curl 落到 ~/Downloads;
/// Windows 用 `rundll32 url.dll,FileProtocolHandler` 打开链接、curl 落到 %USERPROFILE%\Downloads.
class PlatformBridge {
  static const MethodChannel _channel = MethodChannel('ncm/open');

  static bool get _windows => !kIsWeb && Platform.isWindows;

  /// 当前系统的下载目录(桌面端用; Android 走 DownloadManager 不经过这里)
  static String _downloadDir() {
    final env = Platform.environment;
    if (_windows) {
      final profile = env['USERPROFILE'] ?? env['USERPROFILE'.toLowerCase()];
      if (profile != null && profile.isNotEmpty) return '$profile\\Downloads';
    }
    final home = env['HOME'] ?? '.';
    return '$home/Downloads';
  }

  /// 用系统浏览器/播放器打开链接(动态里的视频等)
  static Future<void> openUrl(String url) async {
    if (url.isEmpty) return;
    if (isAndroidPlatform) {
      await _channel.invokeMethod<void>('openUrl', {'url': url});
      return;
    }
    if (kIsWeb) return;
    if (_windows) {
      // rundll32 是 Windows 上最稳的"用默认程序打开 URL"方式(不需要 start cmd)
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
      return;
    }
    await Process.run('xdg-open', [url]);
  }

  /// 在应用内 WebView 打开网页(Android / 桌面), 打开前把 Rust 当前会话 cookie
  /// 投影进 WebView 的 cookie 仓库, 页面能直接识别当前账号。
  ///
  /// 目前用于官方年度听歌报告 H5: Android 与登录页共享 CookieManager 里的
  /// `MUSIC_U`; 桌面端由原生 runner(WebKitGTK / WebView2)承接, 注入
  /// `rust.sessionWebCookie()` 返回的当前会话 cookie(含设备指纹)。
  /// 桌面缺 WebView 依赖时原生返回 false, 这里降级为系统浏览器打开同一 URL。
  static Future<void> openWebPage({
    required String url,
    required String title,
  }) async {
    if (url.isEmpty) return;
    if (isAndroidPlatform) {
      // 打开活动页前先投影当前会话(强制, 因为登录页取消会清掉 WebView 登录键但不改
      // Rust 的 auth_epoch); 页面看到的账号 == Rust 当前会话.
      await WebCookieProjector.sync(force: true);
      await _channel.invokeMethod<void>('openWebPage', {
        'url': url,
        'title': title,
      });
      return;
    }
    if (kIsWeb) {
      await openUrl(url);
      return;
    }
    String? cookie;
    try {
      cookie = await rust.sessionWebCookie();
    } catch (_) {
      // 未初始化/取不到会话: 仍尝试打开页面(WebView 里是未登录态)
      cookie = null;
    }
    try {
      final opened = await _channel.invokeMethod<bool>('openWebPage', {
        'url': url,
        'title': title,
        'cookie': cookie,
      });
      if (opened == true) return;
    } on MissingPluginException {
      // 旧版 runner 没有桌面 WebView 通道: 走系统浏览器
    } on PlatformException {
      // 原生打开失败: 走系统浏览器, 不让用户卡住
    }
    await openUrl(url);
  }

  /// 下载文件. 返回保存位置(Android 返回下载任务 id 的说明文案在调用方拼).
  static Future<String?> download({
    required String url,
    required String filename,
    String? userAgent,
  }) async {
    if (url.isEmpty) return null;
    final safe = filename.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
    if (isAndroidPlatform) {
      return _channel.invokeMethod<String>('download', {
        'url': url,
        'filename': safe,
        'ua': userAgent,
      });
    }
    if (kIsWeb) return null;
    final dir = Directory(_downloadDir());
    await dir.create(recursive: true);
    final path = '${dir.path}/$safe';
    final result = await Process.run(
      'curl',
      desktopCurlDownloadArgs(url: url, path: path, userAgent: userAgent),
    );
    if (result.exitCode != 0) {
      throw Exception(trArgs('下载失败: {0}', <Object?>[result.stderr]));
    }
    return path;
  }
}

/// 桌面 curl 下载的参数(纯函数, 单测锁请求头口径).
///
/// 请求头必须与安卓 / Rust 侧一致(D12):
/// - `Referer: https://music.163.com/` —— CDN 不带它直接 403, 而以前桌面这条路
///   只有 `-L --fail`, 于是"Rust 边下边播能成、点下载 403";
/// - UA 有则带上(`-A`): 网易 CDN 对 `Dart/3.x` 这类默认 UA 也回 403。
@visibleForTesting
List<String> desktopCurlDownloadArgs({
  required String url,
  required String path,
  String? userAgent,
}) => [
  '-L',
  '--fail',
  '--silent',
  '--show-error',
  '-H',
  'Referer: $kMusic163Referer',
  '-o',
  path,
  if (userAgent != null && userAgent.isNotEmpty) ...['-A', userAgent],
  url,
];
