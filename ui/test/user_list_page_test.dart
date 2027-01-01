import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/user_list_page.dart';

rust.UserItem user(int id, String name, {bool followed = false}) =>
    rust.UserItem(
      id: BigInt.from(id),
      name: name,
      avatarUrl: null,
      signature: '签名$id',
      followed: followed,
    );

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 长文本走跑马灯(无限循环动画)时 pumpAndSettle 永不收敛, 固定推进若干帧
/// 让 FutureBuilder/布局稳定即可(与 queue_sheet_test 同款处理).
Future<void> pumpFrames(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('写入契约: 粉丝关注 false 回滚，同一用户跨页签防重，其他行仍能提交', (tester) async {
    final pending = Completer<bool>();
    final calls = <(BigInt, bool)>[];
    await tester.pumpWidget(
      host(
        UserListView(
          uid: BigInt.from(88),
          startOnFans: true,
          loadFollows: (_, _, _) async => [user(1, '甲'), user(2, '乙')],
          loadFolloweds: (_, _, _) async => [user(1, '甲')],
          setFollow: (id, target) async {
            calls.add((id, target));
            return id == BigInt.one ? pending.future : true;
          },
        ),
      ),
    );
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, '关注'));
    await pumpFrames(tester);
    expect(find.text('已关注'), findsOneWidget);
    await tester.tap(find.text('关注'));
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, '已关注'));
    await tester.tap(find.widgetWithText(OutlinedButton, '关注').last);
    pending.complete(false);
    await pumpFrames(tester);
    expect(calls, [(BigInt.one, true), (BigInt.two, true)]);
    expect(find.widgetWithText(OutlinedButton, '已关注'), findsOneWidget);
    expect(find.textContaining('操作未生效'), findsOneWidget);
    await tester.tap(find.text('粉丝'));
    await pumpFrames(tester);
    expect(find.widgetWithText(OutlinedButton, '关注'), findsOneWidget);
  });

  testWidgets('关注列表可切到粉丝, 关注按钮回调', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      host(
        UserListView(
          uid: BigInt.zero,
          loadFollows: (uid, limit, offset) async => [
            user(1, '关注A', followed: true),
          ],
          loadFolloweds: (uid, limit, offset) async => [user(2, '粉丝B')],
          setFollow: (uid, follow) async {
            calls.add('$uid:$follow');
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('关注A'), findsOneWidget);
    expect(find.text('已关注'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '已关注'));
    await tester.pumpAndSettle();
    expect(calls, ['1:false']);
    expect(find.widgetWithText(OutlinedButton, '关注'), findsOneWidget);

    // 切粉丝
    await tester.tap(find.text('粉丝'));
    await tester.pumpAndSettle();
    expect(find.text('粉丝B'), findsOneWidget);
    expect(find.text('关注A'), findsNothing);

    // 粉丝默认为未关注 → 点一下变已关注
    await tester.tap(find.widgetWithText(OutlinedButton, '关注'));
    await tester.pumpAndSettle();
    expect(calls.last, '2:true');
    expect(find.text('已关注'), findsOneWidget);
  });

  testWidgets('关注和粉丝列表翻页收起分段, 反向唤回仍可切换和关注', (tester) async {
    final followed = <BigInt>[];
    await tester.pumpWidget(
      host(
        UserListView(
          uid: BigInt.zero,
          loadFollows: (_, _, _) async => [
            for (var i = 1; i <= 20; i++) user(i, '关注$i', followed: true),
          ],
          loadFolloweds: (_, _, _) async => [
            for (var i = 1; i <= 20; i++) user(100 + i, '粉丝$i'),
          ],
          setFollow: (uid, follow) async {
            if (follow) followed.add(uid);
            return true;
          },
        ),
      ),
    );
    await pumpFrames(tester);
    final list = find.byType(ListView);
    final before = tester.getRect(list);
    final controls = find.byType(SegmentedButton<bool>);
    expect(tester.getCenter(controls).dx, before.center.dx);

    for (final first in ['关注1', '粉丝1']) {
      expect(find.text(first).hitTestable(), findsOneWidget);
      await tester.drag(list, const Offset(0, -240));
      await pumpFrames(tester);
      expect(controls, findsNothing);
      expect(tester.getRect(list), tester.getRect(find.byType(UserListView)));

      await tester.drag(list, const Offset(0, 80));
      await pumpFrames(tester);
      expect(tester.getRect(list), before);
      expect(find.text(first).hitTestable(), findsNothing);
      if (first == '关注1') {
        await tester.tap(find.text('粉丝'));
        await pumpFrames(tester);
      }
    }

    await tester.tap(
      find.widgetWithText(OutlinedButton, '关注').hitTestable().first,
    );
    await pumpFrames(tester);
    expect(followed.single, greaterThan(BigInt.from(100)));
    expect(find.text('已关注').hitTestable(), findsOneWidget);
  });

  testWidgets('空列表占位', (tester) async {
    await tester.pumpWidget(
      host(
        UserListView(
          uid: BigInt.zero,
          loadFollows: (uid, limit, offset) async => const [],
          loadFolloweds: (uid, limit, offset) async => const [],
          setFollow: (uid, follow) async => true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('还没有关注任何人'), findsOneWidget);
    expect(find.textContaining('感兴趣的人'), findsOneWidget);
  });

  testWidgets('首屏失败显示 friendlyError + 重试后成功', (tester) async {
    var attempts = 0;
    await tester.pumpWidget(
      host(
        UserListView(
          uid: BigInt.zero,
          loadFollows: (uid, limit, offset) async {
            attempts++;
            // retryNetwork 会自动重试网络错误 3 次, 第 4 次才放行
            if (attempts <= 3) throw Exception('[network] connection reset');
            return [user(1, '重试后的用户')];
          },
          loadFolloweds: (uid, limit, offset) async => const [],
          setFollow: (uid, follow) async => true,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.textContaining('网络不稳定'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试后的用户'), findsOneWidget);
    expect(attempts, 4);
  });

  testWidgets('300dp + 1.25 字号不溢出(有数据/空态)', (tester) async {
    tester.view.physicalSize = const Size(300, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final mq = (
      data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: mq.data,
          child: Scaffold(
            body: UserListView(
              uid: BigInt.zero,
              loadFollows: (uid, limit, offset) async => [
                user(1, '很长很长的昵称用户测试中文溢出场景'),
              ],
              loadFolloweds: (uid, limit, offset) async => const [],
              setFollow: (uid, follow) async => true,
            ),
          ),
        ),
      ),
    );
    // 长昵称标题走跑马灯(无限动画), pumpAndSettle 永不收敛 → 固定帧推进
    await pumpFrames(tester);
    expect(tester.takeException(), isNull);

    // 空态(粉丝 tab)
    await tester.tap(find.text('粉丝'));
    await pumpFrames(tester);
    expect(find.text('还没有粉丝'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
