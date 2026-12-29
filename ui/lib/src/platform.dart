import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'file_platform.dart';
import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;
import 'web_cookie.dart' show WebCookieProjector, accountCapabilities;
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

/// 网易云官方动态 38208030419 (uid=1) 公布的活动入口。年份指已核实的最新一期,
/// 不是系统年份: 2026 年切换到 /ur/year2026, 由用户在首页确认隐私指引后开启。
/// 不复用旧活动的 /report?annualResult=true, 也不要在元旦猜测下一期路径。
const int kAnnualReportYear = 2026;
const String kAnnualReportUrl =
    'https://sg.music.163.com/ur/year$kAnnualReportYear?full_screen=true&nm_style=sbt';

/// 平台能力桥: 打开外部链接 / 下载到系统下载目录.
/// Android 走 `ncm/open` 通道(DownloadManager 免存储权限);
/// Linux 用系统 xdg-open / curl 落到 ~/Downloads;
/// Windows 用 `rundll32 url.dll,FileProtocolHandler` 打开链接、curl 落到 %USERPROFILE%\Downloads.
class PlatformBridge {
  static const MethodChannel _channel = MethodChannel('ncm/open');

  static bool get _windows => !kIsWeb && Platform.isWindows;

  /// 当前系统的下载目录(仅 Linux / Windows)
  static String _downloadDir(bool windows) {
    final env = Platform.environment;
    if (windows) {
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
    PlatformCapabilities? capabilities,
  }) async {
    if (url.isEmpty) return;
    final caps = capabilities ?? accountCapabilities;
    if (caps.isApple) {
      // 只允许已核对的官方入口，禁止自带查询参数、凭据或外部浏览器回退。
      if (url != kAnnualReportUrl) {
        throw PlatformException(code: 'web_page_denied');
      }
      final result = await WebCookieProjector.openAuthenticatedPage(
        caps,
        () async =>
            await _channel.invokeMethod<Object?>('openWebPage', {'url': url}) ==
            true,
      );
      switch (result) {
        case PlatformOk() || PlatformCancelled():
          return;
        case PlatformUnsupported():
          throw PlatformException(code: 'web_page_unavailable');
        case PlatformFailed(:final kind):
          throw PlatformException(code: kind.name);
      }
    }
    if (isAndroidPlatform) {
      // 打开活动页前先投影当前会话(强制, 因为登录页取消会清掉 WebView 登录键但不改
      // Rust 的 auth_epoch); 页面看到的账号 == Rust 当前会话.
      if (!await WebCookieProjector.sync(requireLogin: true)) {
        throw PlatformException(code: 'web_session_unavailable');
      }
      // 把同一份会话 cookie 随 Intent 传给 WebPageActivity: WebView 创建后
      // cookie store 才初始化, 原生页需清旧罐并重新注入一次(见 WebPageActivity)。
      final epoch = await rust.authEpoch();
      final cookie = await rust.sessionWebCookie();
      if (cookie == null || cookie.isEmpty || await rust.authEpoch() != epoch) {
        throw PlatformException(code: 'web_session_unavailable');
      }
      await _channel.invokeMethod<void>('openWebPage', {
        'url': url,
        'cookie': cookie,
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

  /// Android 只拿到了队列 id；其余平台由保存操作完成后再展示位置。
  static String downloadMessage(String? saved, {FilePlatform? files}) {
    if (saved == null) return tr('下载失败');
    return (files?.isAndroid ?? isAndroidPlatform)
        ? tr('已开始下载(Android 在通知栏/Download 目录)')
        : trArgs('已保存到 {0}', <Object?>[saved]);
  }

  /// 下载文件. 返回保存位置(Android 返回下载任务 id).
  static Future<String?> download({
    required String url,
    required String filename,
    String? userAgent,
    FilePlatform? files,
  }) async {
    if (url.isEmpty) return null;
    final host = files ?? FilePlatform.current;
    if (host.isApple) {
      final result = await host.download(
        url: url,
        filename: filename,
        referer: kMusic163Referer,
        userAgent: userAgent,
      );
      return result.requireValue();
    }
    final safe = filename.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
    if (files?.isAndroid ?? isAndroidPlatform) {
      return _channel.invokeMethod<String>('download', {
        'url': url,
        'filename': safe,
        'ua': userAgent,
      });
    }
    if (kIsWeb || !host.canRunCommands) return null;
    final dir = Directory(_downloadDir(host.isWindows));
    await dir.create(recursive: true);
    final path = '${dir.path}/$safe';
    final result = await host.runProcess(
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
