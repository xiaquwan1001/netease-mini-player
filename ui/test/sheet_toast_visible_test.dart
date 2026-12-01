// 面板内提示可见性(审查 P1-2, 2026-11-28)。
//
// 结论口径(设计定的形态, 别改回"入口默认包"):
//   · `showAppSheet` **不**默认包 Scaffold —— `Scaffold` 取 `constraints.biggest`,
//     而 BottomSheet 给子节点的是"宽固定 + 高 loose", 默认包会把可变高面板撑到
//     maxHeight(实测 248dp 的小面板变 800dp 整屏卡片), 也会让"先在面板里抓住
//     messenger → pop 面板 → 再提示"的既有链路(`song_actions.dart` /
//     `feed_share.dart` / `song_share.dart`)把提示一起 dispose 掉;
//   · 需要面板内即时提示的面板自己包 `SheetMessenger`, **且必须放在定高容器里**
//     (私信面板与队列面板都是这个形态)。
// 所以本文件盯两头: 提示真的画在面板里; 默认入口的面板几何零变化。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_sheet.dart' show SheetMessenger, showAppSheet;
import 'package:minincm/src/messages/private_chat.dart' show showPrivateChat;
import 'package:minincm/src/rust/api_all.dart' as rust;

const double _screenWidth = 400;
const double _screenHeight = 800;

rust.PrivateSession _session() => rust.PrivateSession(
  userId: BigInt.from(1822714196),
  nickname: '某位听众',
  avatarUrl: null,
  lastMessage: '在吗',
  lastTimeMs: BigInt.from(1700000000000),
  unread: 0,
);

rust.PrivateMessage _message(int id, String content) => rust.PrivateMessage(
  id: BigInt.from(id),
  fromMe: false,
  nickname: '对方',
  avatarUrl: null,
  content: content,
  timeMs: BigInt.from(1700000000000 + id),
);

void _useView(WidgetTester tester) {
  tester.view.physicalSize = const Size(_screenWidth, _screenHeight);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

/// 打开一张"点 open 就弹面板"的宿主, 返回后面板已落位。
Future<void> _open(
  WidgetTester tester,
  Widget Function(BuildContext) builder,
) async {
  _useView(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () =>
                  unawaited(showAppSheet<void>(context, builder: builder)),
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
  testWidgets('私信面板(定高 + SheetMessenger): 提示被面板包含、可点', (tester) async {
    _useView(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showPrivateChat(
                  context,
                  session: _session(),
                  load: (userId, limit, beforeMs) async => [_message(1, '在吗')],
                  send: (userId, content) async => throw StateError('网络断了'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '在吗');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final bar = find.byType(SnackBar);
    expect(bar, findsOneWidget, reason: '发送失败的提示要看得见');
    final panelKey = find.byKey(const ValueKey('private-chat-sheet'));
    expect(
      find.descendant(of: panelKey, matching: bar),
      findsOneWidget,
      reason: '提示属于面板自己, 不是被遮罩盖住的底下那个页面',
    );

    final panel = tester.getRect(
      find.descendant(of: panelKey, matching: find.byType(Scaffold)),
    );
    final rect = tester.getRect(bar);
    expect(rect.top, greaterThanOrEqualTo(panel.top));
    expect(rect.bottom, lessThanOrEqualTo(panel.bottom));
    expect(rect.left, greaterThanOrEqualTo(panel.left));
    expect(rect.right, lessThanOrEqualTo(panel.right));
    // 面板还开着(提示不是靠关面板换来的), 提示条上的内容可以被命中
    expect(find.byTooltip('发送'), findsOneWidget);
  });

  testWidgets('默认 showAppSheet 不包 Scaffold: 定高 200 的面板仍是 248 高', (
    tester,
  ) async {
    await _open(
      tester,
      (_) => const SizedBox(height: 200, child: Text('body')),
    );

    // 200 内容 + 48 拖拽条; 入口一旦改成默认包 Scaffold, 这里会变成整屏(回归哨兵)
    expect(tester.getSize(find.byType(BottomSheet)).height, 248);
  });

  testWidgets('默认 showAppSheet: 可变高面板按内容收缩, 不被撑高', (tester) async {
    await _open(
      tester,
      (_) => const Column(
        mainAxisSize: MainAxisSize.min,
        children: [Text('a'), Text('b')],
      ),
    );

    expect(
      tester.getSize(find.byType(BottomSheet)).height,
      lessThan(200),
      reason: '两行文字的面板按内容收缩(Scaffold 默认包会顶到 maxHeight)',
    );
  });

  testWidgets('SheetMessenger 在定高容器内: 面板尺寸不变、提示在面板内且不吃点击', (tester) async {
    var taps = 0;
    await _open(
      tester,
      (_) => SizedBox(
        height: 200,
        child: SheetMessenger(
          // 定高容器(SizedBox)之内才是安全形态, 见 SheetMessenger 的注记
          child: Builder(
            builder: (inner) => Center(
              child: TextButton(
                onPressed: () {
                  taps++;
                  ScaffoldMessenger.of(inner).showSnackBar(
                    SnackBar(
                      duration: const Duration(seconds: 3),
                      action: SnackBarAction(label: '撤销', onPressed: () {}),
                      content: const Text('面板内提示'),
                    ),
                  );
                },
                child: const Text('tap-me'),
              ),
            ),
          ),
        ),
      ),
    );

    final before = tester.getSize(find.byType(BottomSheet)).height;
    await tester.tap(find.text('tap-me'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(taps, 1, reason: '宿主是内容的父层, 不吃面板自己的点击');
    final panel = tester.getRect(find.byType(SheetMessenger));
    final bar = tester.getRect(find.byType(SnackBar));
    expect(bar.top, greaterThanOrEqualTo(panel.top));
    expect(bar.bottom, lessThanOrEqualTo(panel.bottom));
    expect(
      tester.getSize(find.byType(BottomSheet)).height,
      closeTo(before, 0.5),
      reason: '提示是悬浮条, 不改面板高度',
    );
    // 提示条盖在面板内: 「撤销」的底边也在面板之内(说明它没有被面板外裁掉)
    expect(
      tester.getRect(find.text('撤销')).bottom,
      lessThanOrEqualTo(panel.bottom),
    );
  });
}
