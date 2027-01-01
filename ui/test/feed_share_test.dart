import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/comment_thread.dart';
import 'package:minincm/src/feed_share.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/file_platform.dart';
import 'package:minincm/src/platform_capabilities.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_share.dart';
import 'package:minincm/src/theme.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/fakes.dart';

/// 动态/评论分享面板回归: 预览卡片、水印开关、长按转发、评论长按分享.

rust.FeedEventDto event({
  int id = 1,
  int userId = 10,
  String userName = '艺人甲',
  String text = '今天发了一首新歌',
  String title = '',
  bool liked = false,
  int likedCount = 0,
  int commentCount = 0,
  int shareCount = 0,
}) => rust.FeedEventDto(
  id: BigInt.from(id),
  threadId: 'A_EV_2_${id}_$userId',
  userId: BigInt.from(userId),
  kind: 'text',
  userName: userName,
  text: text,
  title: title,
  images: const [],
  timeMs: BigInt.from(1700000000000),
  liked: liked,
  likedCount: BigInt.from(likedCount),
  shareCount: BigInt.from(shareCount),
  commentCount: BigInt.from(commentCount),
);

rust.Comment comment({
  int id = 1,
  String userName = '用户甲',
  String content = '这条动态真好听',
}) => rust.Comment(
  id: BigInt.from(id),
  userId: BigInt.from(100 + id),
  userName: userName,
  avatarUrl: null,
  content: content,
  timeMs: BigInt.from(1700000000000),
  likedCount: BigInt.zero,
  liked: false,
  replyCount: BigInt.zero,
  ipLocation: '',
  hot: false,
  parentId: BigInt.zero,
);

/// 转发 FFI 替身: 记录调用(不触网)
class _ForwardHooks {
  final calls = <Map<String, Object>>[];

  Future<bool> forward({
    required BigInt eventId,
    required BigInt userId,
    required String msg,
  }) async {
    calls.add({'eventId': eventId, 'userId': userId, 'msg': msg});
    return true;
  }
}

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 带主题(樱粉)的宿主: 强调色跟主题的用例靠它把 `colorScheme.primary` 变成非红色
Widget themedHost(ThemeData theme, Widget child) => MaterialApp(
  theme: theme,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

/// 卡片里带头 `Border.left` 的装饰(出处块左边框)的边框颜色。
Color? cardAccentBorder(WidgetTester tester) {
  final borders = tester
      .widgetList<Container>(find.byType(Container))
      .map((c) => c.decoration)
      .whereType<BoxDecoration>()
      .map((d) => d.border)
      .whereType<Border>()
      .where((b) => b.left.style != BorderStyle.none)
      .toList();
  return borders.isEmpty ? null : borders.first.left.color;
}

/// 记录 Clipboard.setData 的文本(平台通道走 mock, 不碰真 IO)
String? trackClipboard(WidgetTester tester) {
  String? copied;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  // 返回 getter 语义: 用闭包包装, 每次读到最新的值
  _clipboardGetter = () => copied;
  return copied;
}

String? Function() _clipboardGetter = () => null;

void main() {
  test('二维码内容指向官方动态页', () {
    expect(
      feedShareUrl(BigInt.from(42)),
      'https://music.163.com/#/event?id=42',
    );
  });

  test('复制评论文本: 作者 + 正文 + 原动态标题', () {
    expect(commentShareText(author: '用户甲', content: '真好听'), '用户甲：真好听');
    expect(
      commentShareText(author: '用户甲', content: '真好听', sourceTitle: '新歌上线'),
      '用户甲：真好听\n—— 来自动态《新歌上线》',
    );
  });

  test('分享文件名: 非法字符替换为下划线', () {
    expect(sharePngFilename('动态/艺人:甲'), '动态_艺人_甲.png');
    expect(sharePngFilename('  '), 'share.png');
  });

  testWidgets('分享面板: 预览卡片 + 水印默认关 + 开关画进卡片', (tester) async {
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showFeedShareSheet(context, event: event()),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('分享动态'), findsOneWidget);
    expect(find.byType(FeedShareCard), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.text('艺人甲'), findsOneWidget);
    expect(find.text('今天发了一首新歌'), findsOneWidget);
    // 水印默认关
    expect(find.text(kShareWatermarkText), findsNothing);

    await tester.tap(find.text('添加应用水印'));
    await tester.pumpAndSettle();
    // 水印必须画在卡片(截图边界)内部, 才能进导出的 PNG
    expect(
      find.descendant(
        of: find.byType(FeedShareCard),
        matching: find.text(kShareWatermarkText),
      ),
      findsOneWidget,
    );

    // 关掉二维码: 卡片里不再有 QR
    await tester.tap(find.text('包含二维码'));
    await tester.pumpAndSettle();
    expect(find.byType(QrImageView), findsNothing);
    // 水印仍在
    expect(find.text(kShareWatermarkText), findsOneWidget);
  });

  Future<void> openSheet(
    WidgetTester tester,
    String name,
    FilePlatform files,
  ) async {
    trackClipboard(tester);
    await tester.pumpWidget(
      host(switch (name) {
        '动态' => FeedShareSheet(event: event(), saveFiles: files),
        '转发' => FeedForwardSheet(event: event(), saveFiles: files),
        '评论' => CommentShareSheet(comment: comment(), saveFiles: files),
        _ => Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showSongShareSheet(context, song: fakeSong(), saveFiles: files),
            child: const Text('open'),
          ),
        ),
      }),
    );
    if (name == '歌曲') await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  // 引擎在 FakeAsync 之外截图、编码，等到面板解除忙碌或弹出确认框。
  Future<void> tapCardAction(WidgetTester tester, IconData icon) async {
    final button = find.ancestor(
      of: find.byIcon(icon),
      matching: find.bySubtype<ButtonStyleButton>(),
    );
    await tester.tap(button);
    await tester.pump();
    for (var i = 0; i < 100; i++) {
      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await tester.pumpAndSettle();
        return;
      }
      if (tester.widget<ButtonStyleButton>(button).onPressed != null) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('面板按钮未恢复');
  }

  void expectSilent() {
    expect(find.byKey(const ValueKey('sheet-toast')), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
  }

  const channel = MethodChannel('ncm/files');
  for (final (name, platform, error, message) in [
    ('动态', TargetPlatform.iOS, 'permission_denied', '访问被拒绝，请检查权限或重新授权'),
    ('转发', TargetPlatform.macOS, 'missing', '系统暂不支持此操作'),
    ('评论', TargetPlatform.iOS, 'host_error', '系统未能完成此操作'),
    ('歌曲', TargetPlatform.macOS, null, '已保存到 gallery'),
  ]) {
    for (final share in [false, true]) {
      final action = share ? '分享' : '保存';
      final method = share ? 'share' : 'saveImage';
      final icon = share ? Icons.share : Icons.download_outlined;
      testWidgets('$name面板: 取消$action不弹提示，手动重试才再次请求宿主', (tester) async {
        final calls = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        final previousDir = AppSettings.instance.imageSaveDir;
        AppSettings.instance.imageSaveDir = '/chosen';
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          AppSettings.instance.imageSaveDir = previousDir;
        });
        var retry = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'probe') {
            calls.add('probe:${call.arguments['capability']}');
            if (retry && error == 'missing') throw MissingPluginException();
            return {
              'protocolVersion': PlatformCapabilities.protocolVersion,
              'supported': true,
            };
          }
          calls.add(call.method);
          expect(call.arguments['directory'], share ? isNull : '/chosen');
          if (!retry) throw PlatformException(code: 'cancelled');
          if (error != null) throw PlatformException(code: error);
          return share ? true : 'gallery';
        });
        await openSheet(tester, name, FilePlatform(platform: platform));
        await tapCardAction(tester, icon);
        expect(calls, ['probe:$method', method]);
        expectSilent();

        retry = true;
        await tapCardAction(tester, icon);
        expect(calls, [
          'probe:$method',
          method,
          'probe:$method',
          if (error != 'missing') method,
          if (share && error == 'missing') 'probe:copyImage',
        ]);
        final expected = switch ((share, error)) {
          (true, null) => '已打开系统分享',
          (true, 'missing') => '系统分享不可用，请尝试先保存图片',
          _ => message,
        };
        expect(find.textContaining(expected), findsOneWidget);
        expect(_clipboardGetter(), isNull);
        expect(AppSettings.instance.imageSaveDir, '/chosen');
      });
    }
  }

  for (final hasPanel in [false, true]) {
    final unavailable = hasPanel ? '分享时无服务' : '无分享面板';
    testWidgets('$unavailable: 拒绝替代不复制，确认只写一次，写入失败不报成功', (tester) async {
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var denied = true;
      Uint8List? shared;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'probe') {
          final capability = call.arguments['capability'];
          calls.add('probe:$capability');
          return {
            'protocolVersion': PlatformCapabilities.protocolVersion,
            'supported': hasPanel || capability == 'copyImage',
          };
        }
        calls.add(call.method);
        final bytes = call.arguments['bytes'] as Uint8List;
        expect(bytes, isNotEmpty);
        if (call.method == 'share') {
          shared = bytes;
          throw PlatformException(code: 'unsupported');
        }
        if (hasPanel) expect(bytes, shared);
        if (denied) throw PlatformException(code: 'permission_denied');
        return true;
      });
      final files = FilePlatform(platform: TargetPlatform.macOS);
      await openSheet(tester, '动态', files);
      final offer = ['probe:share', if (hasPanel) 'share', 'probe:copyImage'];
      for (final choice in [null, '取消', '复制', '复制']) {
        calls.clear();
        await tapCardAction(tester, Icons.share);
        expect(find.text('要改为将图片复制到剪贴板吗？'), findsOneWidget);
        expect(calls, offer);
        if (choice == null) {
          await tester.tapAt(const Offset(2, 2));
        } else {
          await tester.tap(find.text(choice));
        }
        await tester.pumpAndSettle();
        if (choice == '复制') {
          expect(calls, [...offer, 'probe:copyImage', 'copyImage']);
          expect(
            find.text('图片已复制到剪贴板'),
            denied ? findsNothing : findsOneWidget,
          );
          if (denied) expect(find.text('访问被拒绝，请检查权限或重新授权'), findsOneWidget);
          denied = false;
        } else {
          expect(calls, offer);
          expectSilent();
        }
        expect(_clipboardGetter(), isNull);
      }
    });
  }

  testWidgets('分享面板: 复制链接写入剪贴板', (tester) async {
    trackClipboard(tester);
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  showFeedShareSheet(context, event: event(id: 42)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(_clipboardGetter(), 'https://music.163.com/#/event?id=42');
  });

  testWidgets('分享面板: 选「转发动态」进入转发面板', (tester) async {
    final hooks = _ForwardHooks();
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showFeedShareSheet(
                context,
                event: event(),
                forwardEvent: hooks.forward,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('转发动态'));
    await tester.pumpAndSettle();
    expect(find.byType(FeedForwardSheet), findsOneWidget);
    expect(find.text('说点什么(可留空)'), findsOneWidget);
  });

  testWidgets('长按动态打开统一分享面板, 转发动态入口走 forwardEvent', (tester) async {
    // 需求 8: 长按与分享按钮走同一个面板, 转发是面板里的一项动作
    final hooks = _ForwardHooks();
    await tester.pumpWidget(
      host(
        FeedView(
          loggedIn: true,
          onLogin: () {},

          onOpenUrl: (_) async {},
          loadFeed: () async => [event(id: 7, userId: 70)],
          loadSubscribedArtists: () async => const [],
          forwardEvent: hooks.forward,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('今天发了一首新歌'));
    await tester.pumpAndSettle();
    expect(find.byType(FeedShareSheet), findsOneWidget);
    expect(find.text('分享动态'), findsOneWidget);
    expect(find.text('转发动态'), findsOneWidget);

    // 面板里选「转发动态」→ 转发语面板
    await tester.tap(find.text('转发动态'));
    await tester.pumpAndSettle();
    expect(find.byType(FeedForwardSheet), findsOneWidget);
    expect(find.text('说点什么(可留空)'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '好听');
    await tester.tap(find.widgetWithText(FilledButton, '转发'));
    await tester.pumpAndSettle();

    expect(hooks.calls.length, 1);
    expect(hooks.calls.first['msg'], '好听');
    expect(hooks.calls.first['eventId'], BigInt.from(7));
    expect(hooks.calls.first['userId'], BigInt.from(70));
  });

  testWidgets('长按评论打开评论分享面板, 复制评论带原动态出处', (tester) async {
    trackClipboard(tester);
    await tester.pumpWidget(
      host(
        CommentThread(
          kind: 'song',
          resourceId: BigInt.one,
          shareSourceTitle: '新歌上线',
          loadPage: (limit, offset) async => rust.CommentPage(
            threadId: 'R_SO_4_1',
            comments: [comment()],
            total: BigInt.one,
            hasMore: false,
          ),
          like: (_, _) async => true,
          loadReplies: (_, _) async => rust.CommentPage(
            threadId: 'R_SO_4_1',
            comments: const [],
            total: BigInt.zero,
            hasMore: false,
          ),
          reply: (_, _) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('这条动态真好听'));
    await tester.pumpAndSettle();

    expect(find.byType(CommentShareSheet), findsOneWidget);
    expect(find.text('分享评论'), findsOneWidget);
    expect(find.byType(CommentShareCard), findsOneWidget);
    expect(find.text('来自动态《新歌上线》'), findsOneWidget);

    await tester.tap(find.text('复制评论'));
    await tester.pumpAndSettle();
    expect(_clipboardGetter(), '用户甲：这条动态真好听\n—— 来自动态《新歌上线》');
  });

  testWidgets('300dp + 1.25 字号: 分享面板与水印不溢出', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(300, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
        child: host(
          Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showFeedShareSheet(context, event: event()),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(FeedShareCard), findsOneWidget);

    // 水印打开后再看一遍(多一行文字也不能溢出)
    await tester.tap(find.text('添加应用水印'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(kShareWatermarkText), findsOneWidget);
  });

  testWidgets('300dp + 1.25 字号: 评论分享卡片不溢出', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(300, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
        child: host(
          Center(
            child: CommentShareCard(
              comment: comment(content: '这条动态真好听, 循环了一整天'),
              sourceTitle: '新歌上线后的第一条动态',
              width: 276,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('来自动态《新歌上线后的第一条动态》'), findsOneWidget);
  });
  // 需求 10: 评论分享卡片补上语境 —— 出处类型词(歌曲/歌单/专辑/播客)与
  // 点赞数、回复数, 不再只有"用户 + 评论内容"。
  testWidgets('评论分享卡片: 出处类型 + 点赞/回复数量', (tester) async {
    final c = rust.Comment(
      id: BigInt.from(7),
      userId: BigInt.from(100),
      userName: '用户甲',
      avatarUrl: null,
      content: '这条动态真好听',
      timeMs: BigInt.from(1700000000000),
      likedCount: BigInt.from(23),
      liked: false,
      replyCount: BigInt.from(4),
      ipLocation: '',
      hot: false,
      parentId: BigInt.zero,
    );
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 360,
          child: CommentShareCard(
            comment: c,
            sourceTitle: '夜空中最亮的星',
            sourceKindLabel: '歌曲',
          ),
        ),
      ),
    );

    // 出处语境: 来自<宿主类型>《标题》
    expect(find.text('来自歌曲《夜空中最亮的星》'), findsOneWidget);
    // 点赞数与回复数都画在卡片上
    expect(find.text('23'), findsOneWidget);
    expect(find.text('4'), findsOneWidget);
  });

  test('复制评论文本: 出处类型词可定制', () {
    expect(
      commentShareText(
        author: '用户甲',
        content: '真好听',
        sourceTitle: '夜空中最亮的星',
        sourceKindLabel: '歌曲',
      ),
      '用户甲：真好听\n—— 来自歌曲《夜空中最亮的星》',
    );
  });

  testWidgets('动态卡片强调色跟主题: 水印取 colorScheme.primary', (tester) async {
    final theme = buildLightTheme(accent: AccentPalette.pink);
    final primary = theme.colorScheme.primary;
    // 前提: 樱粉的 primary 不是旧硬编码品牌红, 否则看不出差别
    expect(primary, isNot(const Color(0xFFEC4141)));
    await tester.pumpWidget(
      themedHost(theme, FeedShareCard(event: event(), watermark: true)),
    );
    final watermark = tester.widget<Text>(find.text(kShareWatermarkText));
    expect(watermark.style?.color, primary.withValues(alpha: 0.85));
  });

  testWidgets('评论卡片强调色跟主题: 出处块左边框 / 已赞图标', (tester) async {
    final theme = buildLightTheme(accent: AccentPalette.pink);
    final primary = theme.colorScheme.primary;
    final liked = rust.Comment(
      id: BigInt.from(7),
      userId: BigInt.from(100),
      userName: '用户甲',
      avatarUrl: null,
      content: '这条动态真好听',
      timeMs: BigInt.from(1700000000000),
      likedCount: BigInt.from(23),
      liked: true,
      replyCount: BigInt.from(4),
      ipLocation: '',
      hot: false,
      parentId: BigInt.zero,
    );
    await tester.pumpWidget(
      themedHost(
        theme,
        CommentShareCard(
          comment: liked,
          sourceTitle: '夜空中最亮的星',
          sourceKindLabel: '歌曲',
          watermark: true,
        ),
      ),
    );
    expect(cardAccentBorder(tester), primary);
    expect(tester.widget<Icon>(find.byIcon(Icons.favorite)).color, primary);
    expect(
      tester.widget<Text>(find.text(kShareWatermarkText)).style?.color,
      primary.withValues(alpha: 0.85),
    );
  });
}
