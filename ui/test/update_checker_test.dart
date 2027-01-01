// 自动更新检查测试: compareVersions / 资产选择 / 错误路径 / 节流与跳过 / 关于项 UI。
// 网络全部走假 fetcher / 假 HttpClient, 绝不真联网(也不依赖网络插件)。
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_meta.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/settings_audio_page.dart';
import 'package:minincm/src/settings_view.dart';
import 'package:minincm/src/update_checker.dart';

/// 构造 latest release 的 GitHub JSON(与真实 API 同构的最小子集)。
/// 默认 tag 故意取得比任何真实版本都高(v9.9.9): 这些用例断言的是"有更新",
/// 若跟着发版改成当前版本号, 每次 bump 版本后这条断言就会变成 "同一版本不算更新" 而挂。
String releaseJson({
  String tag = 'v9.9.9',
  String? name = 'MiniNCM 9.9.9',
  String? body = '修复若干问题',
  List<Map<String, String>> assets = const [
    {
      'name': 'MiniNCM-0.3.0-android-arm64.apk',
      'browser_download_url': 'https://example.com/apk',
    },
    {
      'name': 'MiniNCM-0.3.0-linux-x64.tar.gz',
      'browser_download_url': 'https://example.com/tgz',
    },
  ],
  String htmlUrl =
      'https://github.com/xiaquwan1001/netease-mini-player/releases/tag/v9.9.9',
}) {
  return jsonEncode({
    'tag_name': tag,
    'name': name,
    'body': body,
    'html_url': htmlUrl,
    'assets': assets,
  });
}

UpdateFetcher fetcherOf(String body, {int statusCode = 200}) =>
    (_) async => (statusCode: statusCode, body: body);

/// 记录 openUrl 调用的假 host。
List<String> stubOpenUrl() {
  final calls = <String>[];
  UpdateCheckHost.openUrl = (url) async => calls.add(url);
  return calls;
}

/// 假 HttpClient(只实现 checkForUpdate 用到的成员, 其余走 noSuchMethod)。
class FakeHttpClient implements HttpClient {
  FakeHttpClient(this.body, {this.status = 200, this.location});
  final String body;
  final int status;
  final String? location;
  final requests = <(String, Uri)>[];
  bool? followRedirects;
  bool stallConnection = false;
  Uri? lastUri;
  String? lastAccept;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    lastUri = url;
    requests.add((method, url));
    if (stallConnection) return Completer<HttpClientRequest>().future;
    return FakeHttpRequest((accept) => lastAccept = accept, (follow) {
      if (method == 'HEAD') {
        followRedirects = follow;
        return FakeHttpClientResponse('', 302, location: location);
      }
      return FakeHttpClientResponse(body, status);
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeHttpRequest implements HttpClientRequest {
  FakeHttpRequest(this.onHeader, this.respond);
  final void Function(String accept) onHeader;
  final HttpClientResponse Function(bool follow) respond;

  @override
  bool followRedirects = true;

  @override
  HttpHeaders get headers => FakeHttpHeaders(onHeader);

  @override
  Future<HttpClientResponse> close() async => respond(followRedirects);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeHttpHeaders implements HttpHeaders {
  FakeHttpHeaders(this.onSet, {this.location});
  final void Function(String accept) onSet;
  final String? location;

  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? location : null;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    if (name.toLowerCase() == 'accept') onSet(value.toString());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

class FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  FakeHttpClientResponse(this.body, this.statusCode, {this.location});
  final String body;
  final String? location;

  @override
  final int statusCode;

  @override
  bool get isRedirect => statusCode == 302;

  @override
  HttpHeaders get headers => FakeHttpHeaders((_) {}, location: location);

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> data)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(utf8.encode(body)).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  setUp(() {
    UpdateCheckHost.pendingUpdate.value = null;
  });

  group('compareVersions', () {
    test('0.2.1 < 0.2.10(逐段数字, 不是字符串比较)', () {
      expect(compareVersions('0.2.1', '0.2.10'), -1);
      expect(compareVersions('0.2.10', '0.2.1'), 1);
    });

    test('v 前缀等价处理: v0.3.0 > 0.2.9', () {
      expect(compareVersions('v0.3.0', '0.2.9'), 1);
      expect(compareVersions('V0.3.0', '0.2.9'), 1);
    });

    test('build 段 +N: 0.2.1+4 < 0.2.1+5', () {
      expect(compareVersions('0.2.1+4', '0.2.1+5'), -1);
      expect(compareVersions('0.2.1+5', '0.2.1+4'), 1);
    });

    test('semver 预发布: 1.0.0-rc1 < 1.0.0', () {
      expect(compareVersions('1.0.0-rc1', '1.0.0'), -1);
      expect(compareVersions('1.0.0', '1.0.0-rc1'), 1);
      // 预发布内部: 数字标识 < 字母标识
      expect(compareVersions('1.0.0-1', '1.0.0-alpha'), -1);
    });

    test('相等(含 v 前缀与相同 build)', () {
      expect(compareVersions('0.2.1', '0.2.1'), 0);
      expect(compareVersions('v0.2.1', '0.2.1'), 0);
      expect(compareVersions('0.2.1+7', '0.2.1+7'), 0);
    });

    test('非法输入: 不抛异常, 返回 0', () {
      expect(compareVersions('abc', '0.2.1'), 0);
      expect(compareVersions('0.2.1', 'not.a.version!'), 0);
      expect(compareVersions('', ''), 0);
    });
  });

  group('parseReleaseResponse / 资产选择', () {
    test('android 资产: 选中 -android-*.apk', () {
      final info = parseReleaseResponse(
        releaseJson(),
        currentVersion: '0.2.1',
        platform: TargetPlatform.android,
      );
      expect(info, isNotNull);
      expect(info!.isNewer, isTrue);
      expect(info.downloadUrl, 'https://example.com/apk');
    });

    test('linux x64 资产: 选中 -linux-x64.tar.gz', () {
      final info = parseReleaseResponse(
        releaseJson(),
        currentVersion: '0.2.1',
        platform: TargetPlatform.linux,
        abi: Abi.linuxX64,
        preferDeb: false,
      );
      expect(info!.downloadUrl, 'https://example.com/tgz');
    });

    // 与正式发布的相对顺序一致：arm64 tar 在 x64 之前，deb 在两个 tar 之后。
    const linuxAssets = [
      {
        'name': 'MiniNCM-0.3.0-linux-arm64.tar.gz',
        'browser_download_url': 'https://example.com/tgz-arm64',
      },
      {
        'name': 'MiniNCM-0.3.0-linux-x64.tar.gz',
        'browser_download_url': 'https://example.com/tgz',
      },
      {
        'name': 'minincm_0.3.0_amd64.deb',
        'browser_download_url': 'https://example.com/deb-amd64',
      },
      {
        'name': 'minincm_0.3.0_arm64.deb',
        'browser_download_url': 'https://example.com/deb-arm64',
      },
    ];

    test('Linux 双架构按 ABI 选 tar，x64 即使偏好 deb 也不拿 arm64 包', () {
      final body = releaseJson(assets: linuxAssets);
      for (final (abi, preferDeb, file) in [
        (Abi.linuxX64, false, 'tgz'),
        (Abi.linuxX64, true, 'tgz'),
        (Abi.linuxArm64, false, 'tgz-arm64'),
      ]) {
        final info = parseReleaseResponse(
          body,
          currentVersion: '0.2.1',
          platform: TargetPlatform.linux,
          abi: abi,
          preferDeb: preferDeb,
        );
        expect(info!.downloadUrl, 'https://example.com/$file');
      }
    });

    test('linux arm64 + Debian 系: 优先 minincm_<ver>_arm64.deb', () {
      final info = parseReleaseResponse(
        releaseJson(assets: linuxAssets),
        currentVersion: '0.2.1',
        platform: TargetPlatform.linux,
        abi: Abi.linuxArm64,
        preferDeb: true,
      );
      expect(info!.downloadUrl, 'https://example.com/deb-arm64');
    });

    test('arm64 没有 deb 时仍回退同架构 tar，不取排在前面的 x64 包', () {
      final info = parseReleaseResponse(
        releaseJson(assets: [linuxAssets[1], linuxAssets[0]]),
        currentVersion: '0.2.1',
        platform: TargetPlatform.linux,
        abi: Abi.linuxArm64,
        preferDeb: true,
      );
      expect(info!.downloadUrl, 'https://example.com/tgz-arm64');
    });

    test('无匹配资产时 downloadUrl 回退 html_url', () {
      final info = parseReleaseResponse(
        releaseJson(
          assets: const [
            {
              'name': 'MiniNCM-0.3.0-win-x64.zip',
              'browser_download_url': 'https://example.com/zip',
            },
          ],
        ),
        currentVersion: '0.2.1',
        platform: TargetPlatform.android,
      );
      expect(
        info!.downloadUrl,
        'https://github.com/xiaquwan1001/netease-mini-player'
        '/releases/tag/v9.9.9',
      );
    });

    test('iOS / macOS 无匹配资产时不推荐 Linux 包或混合发布页', () async {
      final body = releaseJson(
        assets: const [
          {
            'name': 'minincm_9.9.9_arm64.deb',
            'browser_download_url': 'https://example.com/deb',
          },
          {
            'name': 'MiniNCM-9.9.9-linux-arm64.tar.gz',
            'browser_download_url': 'https://example.com/linux',
          },
          {
            'name': 'MiniNCM-9.9.9-ios-arm64.ipa',
            'browser_download_url': 'https://example.com/ipa',
          },
          {
            'name': 'MiniNCM-9.9.9-macos-x64.dmg',
            'browser_download_url': 'https://example.com/intel',
          },
        ],
      );
      for (final platform in [
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.fuchsia,
      ]) {
        final info = await checkForUpdate(
          currentVersion: '0.2.1',
          fetch: fetcherOf(body),
          platform: platform,
          preferDeb: true,
        );
        expect(info!.downloadUrl, isNull);
        expect(info.isNewer, isFalse, reason: '不触发红点或更新弹窗');
      }
    });

    test('macOS / Windows 只选自己的发布包，iOS 不从 GitHub 安装', () {
      final body = releaseJson(
        assets: const [
          {
            'name': 'MiniNCM-9.9.9-linux-x64.tar.gz',
            'browser_download_url': 'https://example.com/linux',
          },
          {
            'name': 'MiniNCM-9.9.9-windows-x64.zip',
            'browser_download_url': 'https://example.com/windows',
          },
          {
            'name': 'MiniNCM-9.9.9-macos-arm64.zip',
            'browser_download_url': 'https://example.com/mac',
          },
        ],
      );
      UpdateInfo info(TargetPlatform platform) => parseReleaseResponse(
        body,
        currentVersion: '0.2.1',
        platform: platform,
      )!;
      expect(
        info(TargetPlatform.windows).downloadUrl,
        'https://example.com/windows',
      );
      expect(info(TargetPlatform.macOS).downloadUrl, 'https://example.com/mac');
      expect(info(TargetPlatform.macOS).isNewer, isTrue);
      expect(info(TargetPlatform.iOS).downloadUrl, isNull);
    });

    test('旧版本/同版本 isNewer 为 false', () {
      expect(
        parseReleaseResponse(
          releaseJson(tag: 'v0.2.1'),
          currentVersion: '0.2.1',
        )!.isNewer,
        isFalse,
      );
      expect(
        parseReleaseResponse(
          releaseJson(tag: 'v0.2.0'),
          currentVersion: '0.2.1',
        )!.isNewer,
        isFalse,
      );
    });
  });

  group('checkForUpdate 错误路径(全部不抛异常返回 null)', () {
    test('404 => null', () async {
      final info = await checkForUpdate(
        currentVersion: kAppVersion,
        fetch: fetcherOf('Not Found', statusCode: 404),
      );
      expect(info, isNull);
    });

    test('超时(TimeoutException) => null', () async {
      Future<({int statusCode, String body})> slow(Uri _) async {
        throw TimeoutException('timed out');
      }

      final info = await checkForUpdate(
        currentVersion: kAppVersion,
        fetch: slow,
      );
      expect(info, isNull);
    });

    test('坏 JSON => null', () async {
      final info = await checkForUpdate(
        currentVersion: kAppVersion,
        fetch: fetcherOf('{not json at all'),
      );
      expect(info, isNull);
    });

    test('无网络(SocketException) => null', () async {
      Future<({int statusCode, String body})> fail(Uri _) async {
        throw const SocketException('Network is unreachable');
      }

      final info = await checkForUpdate(
        currentVersion: kAppVersion,
        fetch: fail,
      );
      expect(info, isNull);
    });

    test('tag_name 缺失(结构畸形) => null', () async {
      final info = await checkForUpdate(
        currentVersion: kAppVersion,
        fetch: fetcherOf(jsonEncode({'name': 'no tag'})),
      );
      expect(info, isNull);
    });
  });

  group('假 HttpClient 路径', () {
    test('注入假 HttpClient 解析 200 响应并携带协议头', () async {
      final client = FakeHttpClient(releaseJson());
      final info = await checkForUpdate(
        currentVersion: '0.2.1',
        client: client,
        apiBase: 'https://api.fake.local/latest',
        platform: TargetPlatform.android,
      );
      expect(info!.isNewer, isTrue);
      expect(client.lastUri.toString(), 'https://api.fake.local/latest');
      expect(client.lastAccept, 'application/vnd.github+json');
      expect(client.requests, hasLength(1));
    });

    const page = '$kGithubUrl/releases/tag/v9.9.9';
    for (final status in [403, 429]) {
      test('共享代理出口 API 限流 $status: 同一客户端只探测官方发布页跳转', () async {
        final client = FakeHttpClient(
          'rate limited',
          status: status,
          location: page,
        );
        final info = await checkForUpdate(
          currentVersion: '0.57.1',
          platform: TargetPlatform.android,
          client: client,
        );
        expect(client.requests, [
          ('GET', Uri.parse(kLatestReleaseApi)),
          ('HEAD', Uri.parse('$kGithubUrl/releases/latest')),
        ]);
        expect(client.followRedirects, isFalse);
        expect(info!.latest, 'v9.9.9');
        expect(info.isNewer, isTrue);
        expect(info.downloadUrl, page);
      });
    }

    test('发布页兜底仍按版本比较, 缺少确认的 Apple 资产时不提供下载', () async {
      for (final platform in [
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.iOS,
      ]) {
        final client = FakeHttpClient(
          '',
          status: 403,
          location: Uri.parse(page).path,
        );
        final info = await checkForUpdate(
          currentVersion: platform == TargetPlatform.linux ? '9.9.9' : '0.1.0',
          platform: platform,
          client: client,
        );
        expect(info!.isNewer, isFalse);
        expect(
          info.downloadUrl,
          platform == TargetPlatform.linux ? page : null,
        );
      }
    });

    test('缺失跳转、登录拦截、异源、其他仓库或非版本 tag 均不能当更新', () async {
      for (final location in [
        null,
        'https://github.com/login',
        'https://example.org/$kRepoSlug/releases/tag/v9.9.9',
        'https://github.com/other/repo/releases/tag/v9.9.9',
        '$kGithubUrl/releases/tag/not-a-version',
        '$kGithubUrl/releases/tag/v9x9x9',
        '$page/other',
        '$page?redirect=elsewhere',
      ]) {
        final client = FakeHttpClient('', status: 403, location: location);
        expect(
          await checkForUpdate(currentVersion: '0.1.0', client: client),
          isNull,
        );
      }
    });

    testWidgets('建连或代理协商一直无响应时, 整次检查仍按时结束', (tester) async {
      final client = FakeHttpClient('')..stallConnection = true;
      final check = checkForUpdate(currentVersion: '0.1.0', client: client);
      await tester.pump(kUpdateCheckTimeout);
      expect(await check, isNull);
    });

    test('非限流错误不误触发兜底', () async {
      final client = FakeHttpClient('', status: 404, location: page);
      expect(
        await checkForUpdate(currentVersion: '0.1.0', client: client),
        isNull,
      );
      expect(client.requests, hasLength(1));
    });
  });

  group('启动静默检查: 节流与跳过(注入时钟)', () {
    test('24h 节流: 首次检查并记录, 24h 内不再请求', () async {
      var calls = 0;
      UpdateCheckHost.check = (v) async {
        calls++;
        return parseReleaseResponse(
          releaseJson(),
          currentVersion: v,
          platform: TargetPlatform.linux,
          abi: Abi.linuxX64,
        );
      };
      final settings = AppSettings.instance;
      settings.updateCheckInterval = UpdateCheckInterval.daily;
      settings.lastUpdateCheckMs = null;
      settings.skippedUpdateVersion = null;
      var now = 1000000;
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(calls, 1);
      expect(settings.lastUpdateCheckMs, 1000000);
      expect(UpdateCheckHost.pendingUpdate.value, isNotNull);
      // 启动检查要自动弹窗(设置页手动检查不写 pendingPrompt)
      expect(UpdateCheckHost.pendingPrompt.value, isNotNull);

      UpdateCheckHost.pendingUpdate.value = null;
      UpdateCheckHost.pendingPrompt.value = null;
      now += const Duration(hours: 23).inMilliseconds;
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(calls, 1, reason: '24h 内不重复请求');

      now += const Duration(hours: 2).inMilliseconds;
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(calls, 2, reason: '超过 24h 后重新检查');
    });

    test('开关关闭时不检查; 跳过的版本不再点亮红点', () async {
      var calls = 0;
      UpdateCheckHost.check = (v) async {
        calls++;
        return parseReleaseResponse(
          releaseJson(),
          currentVersion: v,
          platform: TargetPlatform.linux,
          abi: Abi.linuxX64,
        );
      };
      final settings = AppSettings.instance;
      settings.lastUpdateCheckMs = null;
      settings.updateCheckInterval = UpdateCheckInterval.off;
      var now = 2000000;
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(calls, 0, reason: '关闭开关就不后台检查');

      settings.updateCheckInterval = UpdateCheckInterval.daily;
      settings.skippedUpdateVersion = 'v9.9.9';
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(calls, 1);
      expect(
        UpdateCheckHost.pendingUpdate.value,
        isNull,
        reason: '用户点「稍后」跳过的版本不再提示',
      );

      // 换一个新版本则照常点亮(重置节流时间)
      settings.skippedUpdateVersion = null;
      settings.lastUpdateCheckMs = null;
      UpdateCheckHost.pendingUpdate.value = null;
      await runStartupUpdateCheck(
        settings,
        startupDelay: Duration.zero,
        now: () => now,
      );
      expect(UpdateCheckHost.pendingUpdate.value, isNotNull);
    });

    test('周期: off 永不检查, 每周/每月按各自周期', () {
      final s = AppSettings.instance;
      int ms(int days) => Duration(days: days).inMilliseconds;
      s.lastUpdateCheckMs = 0;
      s.updateCheckInterval = UpdateCheckInterval.off;
      expect(shouldStartupCheck(settings: s, nowMs: ms(365)), isFalse);
      s.updateCheckInterval = UpdateCheckInterval.weekly;
      expect(shouldStartupCheck(settings: s, nowMs: ms(7) - 1), isFalse);
      expect(shouldStartupCheck(settings: s, nowMs: ms(7)), isTrue);
      s.updateCheckInterval = UpdateCheckInterval.monthly;
      expect(shouldStartupCheck(settings: s, nowMs: ms(29)), isFalse);
      expect(shouldStartupCheck(settings: s, nowMs: ms(30)), isTrue);
      s.updateCheckInterval = UpdateCheckInterval.daily;
      s.lastUpdateCheckMs = null;
    });

    test('shouldStartupCheck 纯函数边界: 恰好 24h', () {
      final s = AppSettings.instance
        ..updateCheckInterval = UpdateCheckInterval.daily;
      s.lastUpdateCheckMs = 0;
      expect(
        shouldStartupCheck(
          settings: s,
          nowMs: const Duration(hours: 24).inMilliseconds,
        ),
        isTrue,
      );
      expect(
        shouldStartupCheck(
          settings: s,
          nowMs: const Duration(hours: 24).inMilliseconds - 1,
        ),
        isFalse,
      );
    });
  });

  group('设置页「检查更新」项 UI(假 host, 不联网)', () {
    /// 2026-11 设置页 IA 重组: 这些项目已按主题搬进二级页, 默认落「关于」
    /// (检查更新 / 版本与许可), 需要别的页时用 [page] 指过去。
    Future<void> pumpSettings(
      WidgetTester tester, {
      Size size = const Size(1000, 2800),
      TextScaler? scaler,
      Widget Function()? page,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: scaler ?? TextScaler.noScaling),
            child: Scaffold(body: page?.call() ?? const AboutSettingsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('300dp + 1.25 字号: 关于项不溢出', (tester) async {
      stubOpenUrl();
      UpdateCheckHost.check = (v) async => null;
      UpdateCheckHost.pendingUpdate.value = UpdateInfo(
        latest: 'v0.3.0',
        current: kAppVersion,
        isNewer: true,
        downloadUrl: 'https://example.com/tgz',
      );
      await pumpSettings(
        tester,
        size: const Size(300, 2800),
        scaler: const TextScaler.linear(1.25),
      );
      // 加设置行不该让这条红: 「检查更新」在页面靠下, 300dp + 1.25 字号下它离
      // 视口下边缘只剩一行 —— 上面再加一行设置(如「定时关闭」), ListView 就不再
      // 构建它, 断言会莫名其妙地红。所以先滚到它, 不依赖设置页的总高度余量。
      await tester.scrollUntilVisible(
        find.text('检查更新'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('发现新版本 v0.3.0'), findsOneWidget);
    });

    testWidgets('有新版本: 点击弹窗含版本号与下载按钮, 点下载走 openUrl', (tester) async {
      final opened = stubOpenUrl();
      UpdateCheckHost.check = (v) async => UpdateInfo(
        latest: 'v0.3.0',
        current: v,
        isNewer: true,
        notes: '新版本说明',
        downloadUrl: 'https://example.com/tgz',
      );
      await pumpSettings(tester);
      expect(find.text('检查更新'), findsOneWidget);
      // 初始无红点(先点亮 pendingUpdate 才有角标)
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      // tile 副标题(红点亮起)与弹窗标题各一处
      expect(find.text('发现新版本 v0.3.0'), findsNWidgets(2));
      expect(find.text('新版本说明'), findsOneWidget);
      expect(find.text('前往下载'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);
      await tester.tap(find.text('前往下载'));
      await tester.pumpAndSettle();
      expect(opened, ['https://example.com/tgz']);
      // 弹窗后红点保持(直到用户装上新版本)
      expect(UpdateCheckHost.pendingUpdate.value, isNotNull);
    });

    testWidgets('无新版本: toast「已是最新版本」, 不弹窗', (tester) async {
      stubOpenUrl();
      UpdateCheckHost.check = (v) async =>
          UpdateInfo(latest: v, current: v, isNewer: false);
      await pumpSettings(tester);
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('已是最新版本 v$kAppVersion'), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('启动检查点亮红点: 关于项显示角标与新版本文案', (tester) async {
      stubOpenUrl();
      UpdateCheckHost.check = (v) async => null;
      UpdateCheckHost.pendingUpdate.value = UpdateInfo(
        latest: 'v0.3.0',
        current: kAppVersion,
        isNewer: true,
        downloadUrl: 'https://example.com/tgz',
      );
      await pumpSettings(tester);
      expect(find.text('发现新版本 v0.3.0'), findsOneWidget, reason: '红点项副标题展示新版本号');
    });

    testWidgets('检查失败: 错误 toast, 不弹窗', (tester) async {
      stubOpenUrl();
      UpdateCheckHost.check = (v) async => null;
      await pumpSettings(tester);
      await tester.tap(find.text('检查更新'));
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('检查更新失败, 请检查网络后重试'), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('点「稍后」记录跳过版本', (tester) async {
      stubOpenUrl();
      final settings = AppSettings.instance..skippedUpdateVersion = null;
      UpdateCheckHost.check = (v) async => UpdateInfo(
        latest: 'v0.4.0',
        current: v,
        isNewer: true,
        notes: 'n',
        downloadUrl: 'https://example.com/tgz',
      );
      await pumpSettings(tester);
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(settings.skippedUpdateVersion, 'v0.4.0');
    });

    testWidgets('歌单内搜索后点歌: 默认完整列表, 可改为只添加当前歌', (tester) async {
      stubOpenUrl();
      final settings = AppSettings.instance
        ..librarySearchPlayAction = LibrarySearchPlayAction.fullList;
      await pumpSettings(tester, page: () => const AudioSettingsPage());
      final tile = find.widgetWithText(ListTile, '歌单内搜索后点歌');
      expect(tile, findsOneWidget);
      expect(find.textContaining('切到完整列表'), findsOneWidget);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('只添加当前歌'));
      await tester.pumpAndSettle();
      expect(
        settings.librarySearchPlayAction,
        LibrarySearchPlayAction.appendCurrent,
      );
      settings.librarySearchPlayAction = LibrarySearchPlayAction.fullList;
    });

    testWidgets('自动检查更新: 默认每天, 可通过列表改为每周/不自动', (tester) async {
      stubOpenUrl();
      final settings = AppSettings.instance
        ..updateCheckInterval = UpdateCheckInterval.daily;
      await pumpSettings(tester, page: () => const SystemSettingsPage());
      final tile = find.widgetWithText(ListTile, '自动检查更新');
      expect(tile, findsOneWidget);
      expect(find.textContaining('每天'), findsOneWidget);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text('每周'), findsOneWidget);
      await tester.tap(find.text('每周'));
      await tester.pumpAndSettle();
      expect(settings.updateCheckInterval, UpdateCheckInterval.weekly);

      await tester.tap(find.widgetWithText(ListTile, '自动检查更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不自动检查'));
      await tester.pumpAndSettle();
      expect(settings.updateCheckInterval, UpdateCheckInterval.off);
      settings.updateCheckInterval = UpdateCheckInterval.daily;
    });
  });
}
