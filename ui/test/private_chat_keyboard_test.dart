// 私信面板的键盘几何(审查 P1-4, 2026-11-28)。
//
// 口径(`messages/private_chat.dart` 的 showPrivateChat):
//   · 面板整体 `Padding(bottom: viewInsets.bottom)` 抬到键盘之上;
//   · 高度 = min(0.7×屏高, 屏高 − 键盘 − 24), 下限 200 与评论弹层同一口径;
//   · 键盘收起后回到 0.7 屏, 不留底部空白。
// 盯的是"输入框/发送键别沉到键盘底下" —— 改造前面板定高 0.7 屏且完全不看键盘。
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/messages/private_chat.dart' show showPrivateChat;
import 'package:minincm/src/rust/api_all.dart' as rust;

const double _screenWidth = 400;
const double _screenHeight = 800;
const double _keyboard = 300;

/// 键盘上沿: 输入框与发送键的底边都必须不超过它。
double get _keyboardTop => _screenHeight - _keyboard;

/// 面板根节点(showPrivateChat 里那层带 key 的 Padding)。
final Finder _panel = find.byKey(const ValueKey('private-chat-sheet'));

rust.PrivateSession _session() => rust.PrivateSession(
  userId: BigInt.from(1822714196),
  nickname: '某位听众',
  avatarUrl: null,
  lastMessage: '在吗',
  lastTimeMs: BigInt.from(1700000000000),
  unread: 0,
);

rust.PrivateMessage _message(int id, String content, {bool mine = false}) =>
    rust.PrivateMessage(
      id: BigInt.from(id),
      fromMe: mine,
      nickname: mine ? '我' : '对方',
      avatarUrl: null,
      content: content,
      timeMs: BigInt.from(1700000000000 + id),
    );

Future<void> _open(WidgetTester tester, {double keyboard = 0}) async {
  tester.view.physicalSize = const Size(_screenWidth, _screenHeight);
  tester.view.devicePixelRatio = 1.0;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showPrivateChat(
                context,
                session: _session(),
                load: (userId, limit, beforeMs) async => [
                  _message(1, '在吗'),
                  _message(2, '在的', mine: true),
                ],
                send: (userId, content) async => true,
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
}

/// 面板**请求**的高度(源码口径): max(200, min(0.7×屏, 屏−键盘−24))。
/// 下限 200 与评论弹层同一口径(键盘比面板还高时不给负高度)。
double _requestedHeight(double kb) =>
    math.max(200.0, math.min(_screenHeight * 0.7, _screenHeight - kb - 24));

/// 真正落位的高度: 请求值再被“拖拽条(48) + 键盘”之上的可用空间夹一次 ——
/// SizedBox 在 loose 高度下不会顶穿父约束, 这才是面板坐在键盘上的算法。
double _renderedHeight(double kb) =>
    math.min(_requestedHeight(kb), _screenHeight - 48 - kb);

void main() {
  testWidgets('无键盘: 面板高 0.7 屏且贴屏底(基线零变化)', (tester) async {
    await _open(tester);

    final panel = tester.getRect(_panel);
    expect(
      panel.height,
      closeTo(_screenHeight * 0.7, 0.5),
      reason: '0.7×800=560',
    );
    expect(panel.bottom, closeTo(_screenHeight, 0.5), reason: '不留底部空白');
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘 300: 输入框与发送键都在键盘之上', (tester) async {
    await _open(tester, keyboard: _keyboard);

    final field = tester.getRect(find.byType(TextField));
    final send = tester.getRect(find.byTooltip('发送'));
    expect(field.bottom, lessThanOrEqualTo(_keyboardTop), reason: '输入框不能被键盘压住');
    expect(send.bottom, lessThanOrEqualTo(_keyboardTop), reason: '发送键要还能点');
    expect(field.top, greaterThanOrEqualTo(0));
    expect(send.top, greaterThanOrEqualTo(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘 300: 面板坐在键盘上, 高 = min(0.7屏, 屏−键盘−24) 再夹掉拖拽条', (tester) async {
    await _open(tester, keyboard: _keyboard);

    // 带 key 的 Padding 含底部键盘留白 ⇒ 底边贴屏底, 顶边落在拖拽条下沿
    final padded = tester.getRect(_panel);
    expect(padded.bottom, closeTo(_screenHeight, 0.5));
    // Padding 之内那层定高容器(SheetMessenger 的 Scaffold)才是面板真正的高度
    final body = find.descendant(of: _panel, matching: find.byType(Scaffold));
    final height = tester.getSize(body).height;
    expect(
      height,
      closeTo(_renderedHeight(_keyboard), 0.5),
      reason:
          '请求 min(0.7×800=560, 800−300−24=476)=476, 可用 800−48−300=452 ⇒ 452',
    );
    expect(padded.top, closeTo(48.0, 0.5), reason: '顶边正好接在拖拽条下面');
    expect(padded.height, closeTo(height + _keyboard, 0.5));
  });

  testWidgets('键盘收起: padding 归零, 高度回到 0.7 屏', (tester) async {
    await _open(tester, keyboard: _keyboard);
    final withKeyboard = tester.getRect(find.byType(TextField));

    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();

    final panel = tester.getRect(_panel);
    expect(panel.height, closeTo(_screenHeight * 0.7, 0.5), reason: '回到 0.7 屏');
    expect(panel.bottom, closeTo(_screenHeight, 0.5), reason: '不留白');
    final after = tester.getRect(find.byType(TextField));
    expect(after.bottom, greaterThan(withKeyboard.bottom), reason: '输入框落回面板底部');
  });

  testWidgets('键盘比面板还高(600): 夹到可用空间, 不出现负高度/溢出', (tester) async {
    await _open(tester, keyboard: 600);

    final body = find.descendant(of: _panel, matching: find.byType(Scaffold));
    // 请求值仍是下限 200(源码口径), 但可用空间只剩 800−48−600=152 ⇒ 按可用空间落位
    expect(_requestedHeight(600), 200, reason: '请求值取的是下限, 不是负数');
    expect(tester.getSize(body).height, closeTo(_renderedHeight(600), 0.5));
    expect(tester.takeException(), isNull);
  });
}
