import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_sheet.dart';
import 'package:minincm/src/feed_share.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_share.dart';
import 'package:minincm/src/toast.dart';

import 'support/fakes.dart';

rust.FeedEventDto _event() => rust.FeedEventDto(
  id: BigInt.one,
  threadId: 'A_EV_2_1_10',
  userId: BigInt.from(10),
  kind: 'text',
  userName: '艺人甲',
  text: '今天发了一首新歌',
  title: '',
  images: const [],
  timeMs: BigInt.from(1700000000000),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

void _mockClipboard(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
}

Future<void> _openSheet(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  FakeViewPadding padding = FakeViewPadding.zero,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('SheetToastHost: 提示画在面板内且完整落在面板矩形里', (tester) async {
    await _openSheet(
      tester,
      (context) => showAppSheet<void>(
        context,
        builder: (sheetContext) => SheetToastHost(
          child: SizedBox(
            height: 240,
            child: Center(
              child: Builder(
                builder: (inner) => TextButton(
                  onPressed: () =>
                      SheetToastHost.maybeControllerOf(inner)!
                          .show('已保存到 /tmp/a.png'),
                  child: const Text('toast-me'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final sheetHeightBefore = tester.getSize(find.byType(BottomSheet)).height;
    await tester.tap(find.text('toast-me'));
    await tester.pump();

    final sheet = tester.getRect(find.byType(BottomSheet));
    final toast = tester.getRect(find.byKey(const ValueKey('sheet-toast')));
    expect(find.text('已保存到 /tmp/a.png'), findsOneWidget);
    expect(toast.top, greaterThanOrEqualTo(sheet.top));
    expect(toast.bottom, lessThanOrEqualTo(sheet.bottom));
    expect(toast.left, greaterThanOrEqualTo(sheet.left));
    expect(toast.right, lessThanOrEqualTo(sheet.right));
    expect(
      tester.getSize(find.byType(BottomSheet)).height,
      closeTo(sheetHeightBefore, 0.5),
      reason: '悬浮提示不改面板高度',
    );
    // 不再走根 ScaffoldMessenger 的 SnackBar(那条会画在面板底下被裁)
    expect(find.byType(SnackBar), findsNothing);

    // 3 秒后自动消失(与根 toast 同一时长口径)
    await tester.pump(kToastDuration);
    await tester.pump();
    expect(find.byKey(const ValueKey('sheet-toast')), findsNothing);
  });

  testWidgets('SheetToastHost: 提示层不拦截面板按钮点击', (tester) async {
    final controller = SheetToastController();
    var taps = 0;
    await _openSheet(
      tester,
      (context) => showAppSheet<void>(
        context,
        builder: (sheetContext) => SheetToastHost(
          controller: controller,
          child: SizedBox(
            height: 240,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: TextButton(
                onPressed: () => taps++,
                child: const Text('under-toast'),
              ),
            ),
          ),
        ),
      ),
    );

    controller.show('已保存到 /tmp/a.png');
    await tester.pump();
    final toastRect = tester.getRect(find.byKey(const ValueKey('sheet-toast')));
    final buttonRect = tester.getRect(find.text('under-toast'));
    expect(toastRect.overlaps(buttonRect), isTrue);

    await tester.tapAt(toastRect.center);
    expect(taps, 1, reason: '提示纯展示, 不能挡住底部按钮');
  });

  testWidgets('歌曲分享面板: 复制链接提示在面板内可见', (tester) async {
    _mockClipboard(tester);
    await _openSheet(
      tester,
      (context) => showSongShareSheet(
        context,
        song: fakeSong(id: 186016, name: '晴天', artist: '周杰伦'),
      ),
    );

    await tester.tap(find.text('复制链接'));
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('已复制分享链接'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('动态分享面板: 复制链接提示在面板内可见', (tester) async {
    _mockClipboard(tester);
    await _openSheet(
      tester,
      (context) => showFeedShareSheet(context, event: _event()),
    );

    await tester.tap(find.text('复制链接'));
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('链接已复制'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('动态分享面板: 底部安全区不遮挡提示', (tester) async {
    _mockClipboard(tester);
    await _openSheet(
      tester,
      (context) => showFeedShareSheet(context, event: _event()),
      padding: const FakeViewPadding(bottom: 32),
    );

    await tester.tap(find.text('复制链接'));
    await tester.pump();

    final sheet = tester.getRect(find.byType(BottomSheet));
    final toast = tester.getRect(find.byKey(const ValueKey('sheet-toast')));
    expect(
      toast.bottom,
      lessThanOrEqualTo(sheet.bottom - 32),
      reason: '提示要落在 SafeArea 之内, 不能被手势条/导航栏压住',
    );
  });
}
