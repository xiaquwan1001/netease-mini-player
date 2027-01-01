import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/feed/feed_view_body.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

/// 关注页选中艺人后的"贪婪加载历史"回归(用户反馈 2026-11-19, 发条月亮):
///
/// 关注流只有最近一页, 某个艺人往往只出现 1 条; 选中艺人后必须把数据源切到
/// 该艺人自己的 userEventsPage(uid, limit, lastTime), 按服务端 `more`/`lastTime`
/// 一直往前翻, 下拉刷新重取最新一页并与历史按 id 合并(不能把历史刷没)。
///
/// 分页判据**只认服务端 `more`**: 上游会把自己过滤掉的条目也算进 limit 窗口,
/// 页内条数常为 `limit-1`(实测 `ncm user-events 97137413 100 -1 -> 17`,
/// `3375937 limit=30 -> 29 条 more=true`), 所以"本页够不够 30 条"说明不了
/// 还有没有更早。旧判据 `events.length >= 30` 的回归由下面 A1 钉住。

/// 时间从新到旧: id 越大越早(与真实接口一致)
rust.FeedEventDto event(
  int id, {
  int userId = 10,
  String name = '艺人甲',
  String? text,
}) => rust.FeedEventDto(
  id: BigInt.from(id),
  threadId: 'A_EV_2_${id}_1',
  userId: BigInt.from(userId),
  kind: 'text',
  userName: name,
  avatarUrl: null,
  text: text ?? '动态 $id',
  song: null,
  coverUrl: null,
  images: const [],
  videoUrl: null,
  title: '',
  timeMs: BigInt.from(timeMsOf(id)),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

/// 第 [id] 条动态的 time_ms(也是它所在页的游标候选)
int timeMsOf(int id) => 1700000000000 - id * 1000;

/// 服务端一页: [more] 是权威终止信号, [lastTime] 是下一页游标(0 = 不能翻)
rust.FeedPageDto page(
  List<rust.FeedEventDto> events, {
  required int lastTime,
  bool more = false,
}) => rust.FeedPageDto(events: events, lastTime: lastTime, more: more);

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 点横条上的 chip(私有组件, 用 runtimeType 名匹配; 见 feed_author_strip_test)
Future<void> tapChip(WidgetTester tester, String label) async {
  final chip = find.byWidgetPredicate(
    (w) => '${w.runtimeType}' == '_AuthorChip',
  );
  final target = find.descendant(of: chip, matching: find.text(label));
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// 反复上滑直到 [stop] 为 true 或达到上限(不用 pumpAndSettle:
/// footer 的加载圈是持续动画, settle 会超时)
Future<void> dragToBottom(
  WidgetTester tester, {
  required bool Function() stop,
  int rounds = 40,
}) async {
  final list = find.byType(ListView).last;
  for (var i = 0; i < rounds && !stop(); i++) {
    await tester.drag(list, const Offset(0, -400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 关注流 + 只注入艺人流的最小宿主
Widget feedWith({
  required Future<List<rust.FeedEventDto>> Function() loadFeed,
  required Future<rust.FeedPageDto> Function({
    required BigInt uid,
    required int limit,
    required int lastTime,
  })
  loadArtistEvents,
}) => FeedView(
  loggedIn: true,
  onLogin: () {},
  onOpenUrl: (_) async {},
  loadFeed: loadFeed,
  loadSubscribedArtists: () async => const [],
  loadArtistEvents: loadArtistEvents,
);

void main() {
  testWidgets('艺人条横滑保留位置, 纵向翻页收起、反向唤回, 选艺人从顶部开始', (tester) async {
    tester.view.physicalSize = const Size(400, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [
            for (var i = 1; i <= 18; i++) event(i, userId: i, name: '艺人$i'),
          ],
          loadArtistEvents:
              ({required uid, required limit, required lastTime}) async =>
                  page([
                    for (var i = 101; i <= 118; i++)
                      event(i, userId: uid.toInt(), name: '艺人$uid'),
                  ], lastTime: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final bar = find.byWidgetPredicate(
      (w) => w is ListView && w.scrollDirection == Axis.horizontal,
    );
    final list = find.byWidgetPredicate(
      (w) => w is ListView && w.scrollDirection == Axis.vertical,
    );
    final chip = find.descendant(of: bar, matching: find.text('艺人4'));
    final before = tester.getRect(list);
    final start = tester.getCenter(chip).dx;
    await tester.drag(bar, const Offset(-120, 0));
    await tester.pumpAndSettle();
    final shifted = tester.getCenter(chip).dx;
    expect(shifted, lessThan(start));
    expect(tester.getRect(list), before);

    await tester.drag(list, const Offset(0, -280));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(tester.getRect(list), tester.getRect(find.byType(FeedView)));

    await tester.drag(list, const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(tester.getRect(list), before);
    expect(tester.getCenter(chip).dx, shifted);
    expect(find.text('动态 1').hitTestable(), findsNothing);

    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.text('动态 101').hitTestable(), findsOneWidget);
    expect(tester.getCenter(chip).dx, shifted);
  });

  testWidgets('选中艺人后切到 ta 自己的动态流(uid 正确, 不再只靠关注页过滤)', (tester) async {
    final calls = <({BigInt uid, int lastTime})>[];
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [
            event(1, userId: 10, name: '艺人甲'),
            event(2, userId: 20, name: '艺人乙'),
          ],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add((uid: uid, lastTime: lastTime));
                return page([
                  event(101, userId: 20, name: '艺人乙', text: '艺人乙的历史1'),
                  event(102, userId: 20, name: '艺人乙', text: '艺人乙的历史2'),
                ], lastTime: timeMsOf(102));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty);

    await tapChip(tester, '艺人乙');
    expect(calls.length, 1);
    expect(calls.first.uid, BigInt.from(20));
    expect(calls.first.lastTime, -1, reason: '首屏 = 最新一页');

    // 数据源换了: 看到的是该艺人的历史动态, 关注页的其它条目不在
    expect(find.text('艺人乙的历史1'), findsOneWidget);
    expect(find.text('艺人乙的历史2'), findsOneWidget);
    expect(find.text('动态 1'), findsNothing);
  });

  testWidgets('滚到底用该艺人最后一条 time_ms 拉更早一页并合并去重', (tester) async {
    final calls = <int>[];
    // 首屏 30 条(满页)才会继续翻; 第二页与首屏最后一条重复, 新增 31..34
    final first = [
      for (var i = 1; i <= 30; i++) event(i, userId: 20, name: '艺人乙'),
    ];
    final older = [
      event(30, userId: 20, name: '艺人乙'),
      for (var i = 31; i <= 34; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [
            event(0, userId: 20, name: '艺人乙'),
            event(1, userId: 10, name: '艺人甲'),
          ],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime == -1) {
                  return page(first, lastTime: timeMsOf(30), more: true);
                }
                return page(older, lastTime: timeMsOf(34));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(calls, [-1]);

    await dragToBottom(tester, stop: () => calls.length > 1);
    expect(calls.length, 2);
    expect(
      calls[1],
      1700000000000 - 30 * 1000,
      reason: '游标 = 首屏服务端 lastTime(= 已加载列表最后一条 id 30 的 time_ms)',
    );

    await tester.pumpAndSettle();
    await dragToBottom(
      tester,
      stop: () => find.text('动态 34').evaluate().isNotEmpty,
    );
    expect(find.text('动态 34'), findsOneWidget);
    // 重复 id 30 只保留一条(合并去重)
    expect(find.text('动态 30'), findsOneWidget);
    // 服务端 more=false ⇒ 不再继续请求
    expect(calls.length, 2);
  });

  testWidgets('下拉刷新重取最新一页: 新条目插前, 已加载历史不丢', (tester) async {
    final calls = <int>[];
    var round = 0;
    final first = [
      for (var i = 1; i <= 30; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [
            event(0, userId: 20, name: '艺人乙'),
            event(1, userId: 10, name: '艺人甲'),
          ],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime != -1) {
                  // 历史页: 31..34
                  return page([
                    for (var i = 31; i <= 34; i++)
                      event(i, userId: 20, name: '艺人乙'),
                  ], lastTime: timeMsOf(34));
                }
                round++;
                if (round == 1) {
                  return page(first, lastTime: timeMsOf(30), more: true);
                }
                // 刷新后的最新页: 新动态 id 0 + 首屏第一条(id 1)的新副本
                return page(
                  [
                    event(0, userId: 20, name: '艺人乙', text: '刷新出来的新动态'),
                    event(1, userId: 20, name: '艺人乙'),
                  ],
                  lastTime: timeMsOf(1),
                  more: true,
                );
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    // 先滚到底把历史翻出来(懒构建: 新追加的条目要滚到才会建出来)
    await dragToBottom(tester, stop: () => calls.length > 1);
    await dragToBottom(
      tester,
      stop: () => find.text('动态 34').evaluate().isNotEmpty,
    );
    expect(find.text('动态 34'), findsOneWidget);

    // 回顶部并下拉刷新
    final list = find.byType(ListView).last;
    await tester.drag(list, const Offset(0, 4000));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.fling(list, const Offset(0, 400), 1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(calls.where((t) => t == -1).length, 2, reason: '刷新重取最新一页');
    expect(find.text('刷新出来的新动态'), findsOneWidget);
    // 历史仍在
    await dragToBottom(
      tester,
      stop: () => find.text('动态 34').evaluate().isNotEmpty,
    );
    expect(find.text('动态 34'), findsOneWidget);
  });

  testWidgets('切回「全部」恢复关注流; 换艺人重置游标(重新从 -1 取)', (tester) async {
    final calls = <({BigInt uid, int lastTime})>[];
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [
            event(1, userId: 10, name: '艺人甲'),
            event(2, userId: 20, name: '艺人乙'),
          ],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add((uid: uid, lastTime: lastTime));
                return page([
                  event(101, userId: 20, name: '艺人乙', text: '艺人乙的历史'),
                ], lastTime: timeMsOf(101));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(find.text('艺人乙的历史'), findsOneWidget);

    // 切回「全部」: 关注流重新可见
    await tapChip(tester, '全部');
    expect(find.text('动态 1'), findsOneWidget);
    expect(find.text('艺人乙的历史'), findsNothing);

    // 再选中同一个艺人: 游标重置, 重新用 -1 取最新一页
    await tapChip(tester, '艺人乙');
    expect(calls.length, 2);
    expect(calls.last.lastTime, -1);
  });

  testWidgets('艺人流为空时显示空态而不是错误', (tester) async {
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(1, userId: 20, name: '艺人乙')],
          loadArtistEvents: ({
            required BigInt uid,
            required int limit,
            required int lastTime,
          }) async => page(const [], lastTime: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tapChip(tester, '艺人乙');
    expect(find.text('ta 最近没有动态'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('艺人流空态刷新首次拿到内容: 使用新页的 more 和游标续查', (tester) async {
    final cursors = <int>[];
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(1)],
          loadArtistEvents:
              ({required uid, required limit, required lastTime}) async {
                cursors.add(lastTime);
                return switch (cursors.length) {
                  1 => page(const [], lastTime: 0),
                  2 => page([event(2)], lastTime: 789, more: true),
                  _ => page([event(3)], lastTime: 0),
                };
              },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tapChip(tester, '艺人甲');
    expect(find.text('ta 最近没有动态'), findsOneWidget);
    await tester.fling(find.byType(ListView).last, const Offset(0, 400), 1200);
    await tester.pumpAndSettle();
    expect(find.text('动态 2'), findsOneWidget);
    expect(cursors, [-1, -1, 789]);
    expect(find.text('动态 3'), findsOneWidget);
  });

  testWidgets('艺人流刷新中改选全部: 迟到的失败不提示', (tester) async {
    final gate = Completer<rust.FeedPageDto>();
    var calls = 0;
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(1)],
          loadArtistEvents:
              ({required uid, required limit, required lastTime}) async =>
                  ++calls == 1 ? page([event(2)], lastTime: 0) : gate.future,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tapChip(tester, '艺人甲');
    await tester.fling(find.byType(ListView).last, const Offset(0, 400), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 2);
    await tapChip(tester, '全部');
    gate.completeError(StateError('旧艺人失败'));
    await tester.pumpAndSettle();
    expect(find.text('动态 1'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('艺人流游标不前进: 即便带回新帖也不反复请求同一页', (tester) async {
    final cursors = <int>[];
    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(1)],
          loadArtistEvents:
              ({required uid, required limit, required lastTime}) async {
                cursors.add(lastTime);
                return page(
                  [event(lastTime == -1 ? 2 : 3)],
                  lastTime: 789,
                  more: true,
                );
              },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tapChip(tester, '艺人甲');
    expect(find.text('动态 3'), findsOneWidget);
    expect(cursors, [-1, 789]);
  });

  // ── A1..A4: 判据只认服务端 more ─────────────────────────────────────────

  testWidgets('A1 首屏 17 条 + 服务端 more=true ⇒ 必须继续翻(不再按满页猜)', (tester) async {
    final calls = <int>[];
    // 实测口径: limit=30 拿回 17 条, 上游 more 仍为 true
    final first = [
      for (var i = 1; i <= 17; i++) event(i, userId: 20, name: '艺人乙'),
    ];
    final older = [
      for (var i = 18; i <= 25; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(0, userId: 20, name: '艺人乙')],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime == -1) {
                  return page(first, lastTime: timeMsOf(17), more: true);
                }
                return page(older, lastTime: timeMsOf(25));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(calls, [-1]);

    // 17 条 < 30, 但服务端说还有 ⇒ footer 必须渲染并发出第二次请求
    await dragToBottom(tester, stop: () => calls.length > 1);
    expect(calls.length, 2, reason: '非满页 + more=true ⇒ 仍然要翻');
    expect(calls[1], timeMsOf(17), reason: '翻页用首屏服务端 lastTime');

    await dragToBottom(
      tester,
      stop: () => find.text('动态 20').evaluate().isNotEmpty,
    );
    expect(find.text('动态 20'), findsOneWidget, reason: '能滚到更早的那一页');
    expect(calls.length, 2, reason: '第二页 more=false ⇒ 到此为止');
  });

  testWidgets('A2 首屏 17 条 + 服务端 more=false ⇒ 永不发第二次请求', (tester) async {
    final calls = <int>[];
    final first = [
      for (var i = 1; i <= 17; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(0, userId: 20, name: '艺人乙')],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                return page(first, lastTime: timeMsOf(17));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(calls, [-1]);
    expect(find.text('加载更早的动态'), findsNothing, reason: 'more=false 时不建 footer');

    await dragToBottom(tester, stop: () => false, rounds: 20);
    await tester.pumpAndSettle();
    expect(calls, [-1], reason: '到底了就不再请求');
  });

  testWidgets('A3 第二页全是重复 id ⇒ 停(more 还是 true 也不许死循环)', (tester) async {
    final calls = <int>[];
    final first = [
      for (var i = 1; i <= 17; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(0, userId: 20, name: '艺人乙')],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime == -1) {
                  return page(first, lastTime: timeMsOf(17), more: true);
                }
                // 游标没前进 + 全是已加载条目 ⇒ 没有新增
                return page(first, lastTime: timeMsOf(17), more: true);
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    await dragToBottom(tester, stop: () => calls.length > 2, rounds: 15);
    await tester.pumpAndSettle();
    expect(calls.length, 2, reason: '没有新增 ⇒ 第三次请求不许发生');
    expect(
      find.text('加载更早的动态'),
      findsNothing,
      reason: '_artistHasMore 变 false',
    );
    expect(find.text('动态 17'), findsOneWidget, reason: '已有条目仍在');
  });

  testWidgets('A4 下拉刷新不覆盖「最老已加载」游标', (tester) async {
    // 刷新拿到的最新页 lastTime 是**最靠后**的游标: 若它盖掉 [_artistCursor],
    // 翻页会回头重取最新页那一段(全是重复 ⇒ added=false ⇒ 提前封底)。
    // 这里刻意给一个"最靠后" 的刷新页游标 timeMsOf(1), 让 bug 版本的下一
    // 个请求变成那个值、并且拿回一堆重复条目。
    final calls = <int>[];
    var latestRound = 0;
    final first = [
      for (var i = 1; i <= 17; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(0, userId: 20, name: '艺人乙')],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime == -1) {
                  latestRound++;
                  if (latestRound == 1) {
                    // 首屏: 17 条, 还有更早
                    return page(first, lastTime: timeMsOf(17), more: true);
                  }
                  // 刷新拿到的最新页: 新条目 + 首屏第一条的新副本
                  return page(
                    [
                      event(0, userId: 20, name: '艺人乙', text: '刷新出来的新动态'),
                      event(1, userId: 20, name: '艺人乙'),
                    ],
                    lastTime: timeMsOf(1),
                    more: true,
                  );
                }
                if (lastTime == timeMsOf(17)) {
                  return page([
                    for (var i = 18; i <= 25; i++)
                      event(i, userId: 20, name: '艺人乙'),
                  ], lastTime: timeMsOf(25));
                }
                // 走到了这里 = 用刷新页的游标回头重取(仅 bug 版本会)
                return page(first, lastTime: timeMsOf(17), more: true);
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(calls, [-1]);

    // 刚选中艺人, 列表还在顶部: 直接下拉刷新(重取最新页)
    final list = find.byType(ListView).last;
    await tester.fling(list, const Offset(0, 400), 1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(latestRound, 2, reason: '刷新重取最新一页');
    expect(find.text('刷新出来的新动态'), findsOneWidget);

    // 再滚到底: 必须从首屏留下的 lastTime 往前, 而不是刷新页的 timeMsOf(1)
    await dragToBottom(tester, stop: () => calls.length > 2);
    await tester.pumpAndSettle();
    expect(calls.contains(timeMsOf(1)), isFalse, reason: '刷新页游标不许落到翻页游标上');
    expect(calls.last, timeMsOf(17), reason: '仍从最老已加载的那段往前');
    await dragToBottom(
      tester,
      stop: () => find.text('动态 20').evaluate().isNotEmpty,
    );
    expect(find.text('动态 20'), findsOneWidget, reason: '更早的历史照常追加');
  });

  // A5 是翻页判据唯一的直网: 第二页**非满页 + more=true** ⇒ 必须继续翻。
  // 旧写法 `added && page.events.length >= _pageSize` 在这里会封底(5 < 30),
  // 也正是「有历史可翻」的账号复现不到的原因。
  testWidgets('A5 第二页 5 条 + more=true ⇒ 必须发第三次请求(条数不是判据)', (tester) async {
    final calls = <int>[];
    final first = [
      for (var i = 1; i <= 30; i++) event(i, userId: 20, name: '艺人乙'),
    ];
    final second = [
      for (var i = 31; i <= 35; i++) event(i, userId: 20, name: '艺人乙'),
    ];
    final third = [
      for (var i = 36; i <= 40; i++) event(i, userId: 20, name: '艺人乙'),
    ];

    await tester.pumpWidget(
      host(
        feedWith(
          loadFeed: () async => [event(0, userId: 20, name: '艺人乙')],
          loadArtistEvents:
              ({
                required BigInt uid,
                required int limit,
                required int lastTime,
              }) async {
                calls.add(lastTime);
                if (lastTime == -1) {
                  return page(first, lastTime: timeMsOf(30), more: true);
                }
                if (lastTime == timeMsOf(30)) {
                  // 上游窗口里被自己过滤掉的条目占了名额: 只回 5 条, 但还有更早
                  return page(second, lastTime: timeMsOf(35), more: true);
                }
                return page(third, lastTime: timeMsOf(40));
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tapChip(tester, '艺人乙');
    expect(calls, [-1]);

    // 首屏 30 条(more=true) ⇒ 翻第二页; 第二页只有 5 条但 more 仍是 true
    await dragToBottom(tester, stop: () => calls.length > 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(calls.length, 3, reason: '非满页 + more=true ⇒ 仍然要翻第三页');
    expect(calls[2], timeMsOf(35), reason: '第三次请求用第二页的服务端 lastTime');

    // 第三页 more=false ⇒ 到底了, footer 不再出现
    await dragToBottom(tester, stop: () => false, rounds: 20);
    await tester.pumpAndSettle();
    expect(calls.length, 3, reason: '第三页 more=false ⇒ 到此为止');
    expect(find.text('加载更早的动态'), findsNothing, reason: 'footer 消失');
    expect(find.text('动态 40'), findsOneWidget, reason: '第三页的条目已追加');
  });
}
