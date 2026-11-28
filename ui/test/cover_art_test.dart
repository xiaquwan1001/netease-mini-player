import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/cover_art.dart';

void main() {
  group('httpsImageUrl', () {
    test('明文 http 升级为 https', () {
      expect(
        httpsImageUrl('http://p3.music.126.net/a/b.jpg'),
        'https://p3.music.126.net/a/b.jpg',
      );
    });

    test('https 与非 http 原样返回', () {
      const https = 'https://p3.music.126.net/a/b.jpg';
      expect(httpsImageUrl(https), https);
      expect(httpsImageUrl('file:///tmp/a.jpg'), 'file:///tmp/a.jpg');
    });

    test('空值返回空串', () {
      expect(httpsImageUrl(null), '');
      expect(httpsImageUrl(''), '');
    });

    test('不可解析的串原样返回', () {
      expect(httpsImageUrl('not a url'), 'not a url');
      expect(httpsImageUrl('http://'), 'http://');
    });
  });

  group('负缓存只认 HTTP 状态码错误(C10, 2026-11-28 缓存审计)', () {
    setUp(debugResetImageFailureMemory);
    tearDown(() => debugImageHttpClient = null);

    testWidgets('transient_error_does_not_poison_candidate: '
        '第一次 SocketException 第二次成功 ⇒ 重试后能出图', (tester) async {
      final client = _ScriptedHttpClient(transientFailures: 1);
      debugImageHttpClient = client;

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NetImage(url: 'https://p3.music.126.net/flaky.jpg'),
          ),
        ),
      );
      // 第一次请求(瞬时网络异常)落定: 显示占位符
      await tester.pumpAndSettle();
      expect(client.calls, 1);
      expect(_hasDecodedImage(tester), isFalse);
      expect(find.byIcon(Icons.music_note), findsOneWidget);

      // 不拉黑 ⇒ 短延迟后自动重试同一个候选, 第二次成功
      await tester.pump(
        kTransientImageRetryDelay + const Duration(milliseconds: 50),
      );
      await tester.pumpAndSettle();
      expect(client.calls, 2);
      // 真实引擎解码在 FakeAsync 之外完成: runAsync 给它一点真实时间, 再收帧断言出图
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(_hasDecodedImage(tester), isTrue, reason: '瞬时异常后重试应能出图');
      expect(find.byIcon(Icons.music_note), findsNothing);
    });

    testWidgets('http_status_error_still_poisons: 一直 403 ⇒ 候选拉黑, 不无限重试', (
      tester,
    ) async {
      final client = _ScriptedHttpClient(statusCode: HttpStatus.forbidden);
      debugImageHttpClient = client;

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NetImage(url: 'https://p3.music.126.net/forbidden.jpg'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 降级链逐个试完, 全部 403 拉黑
      final tried = client.calls;
      expect(tried, greaterThan(0));
      expect(find.byIcon(Icons.music_note), findsOneWidget);

      // 拉黑之后不再发请求(HTTP 状态码错误是"CDN 明确拒绝", 重试没有意义)
      await tester.pump(kTransientImageRetryDelay * 3);
      await tester.pumpAndSettle();
      expect(client.calls, tried);
    });
  });
}

bool _hasDecodedImage(WidgetTester tester) => tester
    .widgetList<RawImage>(find.byType(RawImage))
    .any((w) => w.image != null);

/// 脚本化假 HttpClient: 前 [transientFailures] 次抛 [SocketException](瞬时网络
/// 异常), 之后回 [statusCode] + 一张 1x1 PNG。只实现 cover_art 用到的成员,
/// 其余走 noSuchMethod(口径同 vip_page_test 的桩)。
class _ScriptedHttpClient implements HttpClient {
  _ScriptedHttpClient({
    this.transientFailures = 0,
    this.statusCode = HttpStatus.ok,
  });

  final int transientFailures;
  final int statusCode;
  int calls = 0;

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout = Duration.zero;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _ScriptedRequest(this);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _ScriptedRequest implements HttpClientRequest {
  _ScriptedRequest(this.client);

  final _ScriptedHttpClient client;

  @override
  final HttpHeaders headers = _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async {
    client.calls += 1;
    if (client.calls <= client.transientFailures) {
      throw const SocketException('瞬时网络错误(DNS 抖动)');
    }
    return _ScriptedResponse(client.statusCode);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeHeaders implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 1x1 透明 PNG(真实可解码, 让"能出图"走完整条解码链)
final List<int> _tinyPng = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

class _ScriptedResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _ScriptedResponse(this.statusCode);

  @override
  final int statusCode;

  @override
  int get contentLength => _tinyPng.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  HttpHeaders get headers => _FakeHeaders();

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(_tinyPng).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
