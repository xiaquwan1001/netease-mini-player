// 「全部艺人」面板: 搜索框 + 内存过滤 + 已关注行的 artistId→userId 解析。
//
// 用户口径(2026-12-10): 面板里艺人一多只能滚, 得能按名字搜; 搜到就能直接选中;
// 搜不到要有明确空态而不是一片空白。
//
// 另一半是「已关注 · 本页暂无动态」那块的**选中即空白**: 那些行只有 artistId,
// 而动态流 `/api/event/get/{uid}` 要的是艺人**账号** uid(实测 artistId 5781 →
// count=0, 其 uid 97137413 → 17 条)。所以选中后必须先解析绑定账号; 没有绑定账号
// 的艺人不发注定空的请求, 提示 + 进艺人页。
//
// 用例编号与 BRIEF-B 一一对应(B1~B9), B10 在 sheet_content_height_test.dart。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/artist_nav.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

/// 手机竖屏基准视口(与 sheet_content_height_test 同口径)。
const Size _phone = Size(362, 797);

/// 键盘占位高(B8): 797 − 300 = 497 是可视区底边。
const double _keyboardHeight = 300;

rust.FeedEventDto _event(
  int id, {
  required int userId,
  required String userName,
  String text = '正文',
}) => rust.FeedEventDto(
  id: BigInt.from(id),
  threadId: 'A_EV_2_${id}_$userId',
  userId: BigInt.from(userId),
  kind: 'text',
  userName: userName,
  text: text,
  images: const [],
  title: '',
  timeMs: BigInt.from(1700000000000 - id * 1000),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

/// 已关注列表: 20 位。第 1 位是英文名(大小写用例), 第 2 位含"艺人乙"(中文子串用例),
/// 其余按序号命名 —— 面板高度会超过 0.75 屏高上限, 所以只有前几行会被构建。
List<rust.Artist> _subscribed() => [
  rust.Artist(id: BigInt.from(900), name: 'ABC'),
  rust.Artist(id: BigInt.from(901), name: '艺人乙'),
  for (var i = 2; i <= 19; i++)
    rust.Artist(id: BigInt.from(900 + i), name: '已关注$i'),
];

/// 正文跟实际请求的 uid 走, 以便同时核对请求序列和最终可见的动态。
ArtistFeedLoader _recordPages(List<BigInt> uids) =>
    ({required uid, required limit, required lastTime}) async {
      uids.add(uid);
      return rust.FeedPageDto(
        events: [
          _event(9, userId: uid.toInt(), userName: '作者$uid', text: '新正文$uid'),
        ],
        lastTime: 0,
        more: false,
      );
    };

/// 打开真实面板并分别记录绑定查询(artistId)和动态请求(uid)。
Future<({List<BigInt> resolved, List<BigInt> uids})> _openWithBinding(
  WidgetTester tester, {
  int userId = 10,
  String userName = '用户B',
  List<rust.Artist>? subscribed,
  Future<BigInt?> Function()? lookup,
  TransitionBuilder? builder,
}) async {
  final resolved = <BigInt>[];
  final uids = <BigInt>[];
  await _pumpAtPhone(
    tester,
    _feed(
      events: [_event(1, userId: userId, userName: userName)],
      subscribed: subscribed ?? _subscribed(),
      builder: builder,
      loadArtistUserId: (id) async {
        resolved.add(id);
        return lookup == null ? BigInt.from(9999) : await lookup();
      },
      loadArtistEvents: _recordPages(uids),
    ),
  );
  await _openSheet(tester);
  return (resolved: resolved, uids: uids);
}

Widget _feed({
  required List<rust.FeedEventDto> events,
  List<rust.Artist> subscribed = const [],
  ArtistFeedLoader? loadArtistEvents,
  Future<BigInt?> Function(BigInt artistId)? loadArtistUserId,
  TransitionBuilder? builder,
}) => MaterialApp(
  builder: builder,
  home: Scaffold(
    body: FeedView(
      loggedIn: true,
      onLogin: () {},
      onOpenUrl: (_) async {},
      loadFeed: () async => events,
      loadSubscribedArtists: () async => subscribed,
      loadArtistEvents: loadArtistEvents,
      loadArtistUserId: loadArtistUserId,
    ),
  ),
);

Future<void> _pumpAtPhone(WidgetTester tester, Widget view) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(view);
  await tester.pumpAndSettle();
}

/// 同 [_pumpAtPhone], 但把系统字号改成 [scale](面板几何要随字号重算)。
///
/// 必须在 `MaterialApp.builder` 里改: 包在外层会被 MaterialApp 自己从 View 建的
/// MediaQuery 盖掉(踩过 —— 外层 wrapper 下 pump 出来的仍是 1.0 字号)。
Future<void> _pumpAtPhoneScaled(
  WidgetTester tester,
  Widget Function(Widget Function(BuildContext, Widget?)) feed, {
  required double scale,
}) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    feed(
      (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 面板是私有 widget, 用 runtimeType 名匹配(同 feed_artist_filter_test 的做法)。
final Finder _panel = find.byWidgetPredicate(
  (w) => '${w.runtimeType}' == '_AllArtistsSheet',
);

/// 只匹配**面板内**的文本: 关注流的卡片还在路由栈下面(模态面板不摘树),
/// 同一个昵称在卡片头里也有一份, 不限定范围会误判。
Finder _inSheet(Finder matching) =>
    find.descendant(of: _panel, matching: matching);

/// 面板里的**一行**(整行 ListTile): 输入框里的关键词也会被 `find.text` 命中,
/// 所以判断"这个艺人在不在列表里"必须锚在 ListTile 上。
Finder _row(String name) => _inSheet(find.widgetWithText(ListTile, name));

Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('进入全部'));
  await tester.pumpAndSettle();
}

double _panelHeight(WidgetTester tester) => tester.getSize(_panel).height;

void main() {
  testWidgets('B1 面板顶部有搜索框(hint = 搜索艺人), 且不 autofocus', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await _openSheet(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('搜索艺人'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).autofocus,
      isFalse,
      reason: '面板一开就弹键盘会盖住列表(既有面板用例也靠 pumpAndSettle 后读文本)',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('B2 中文子串过滤: 只剩匹配行, 点清除按钮恢复全量', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await _openSheet(tester);
    expect(_row('已关注2'), findsOneWidget);
    expect(_row('本页作者'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '艺人乙');
    await tester.pumpAndSettle();
    expect(_row('艺人乙'), findsOneWidget);
    expect(_row('已关注2'), findsNothing);
    expect(_row('ABC'), findsNothing);
    expect(_row('本页作者'), findsNothing);

    // 清除按钮(suffixIcon) → 两份列表都回到全量
    await tester.tap(_inSheet(find.byIcon(Icons.clear)));
    await tester.pumpAndSettle();
    expect(_row('已关注2'), findsOneWidget);
    expect(_row('本页作者'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B3 英文忽略大小写: ABC 命中 abc', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pumpAndSettle();
    expect(_row('ABC'), findsOneWidget);
    expect(_row('艺人乙'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B4 无命中: 出现「没有匹配的艺人」, 不再渲染任何艺人行', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), '这个名字不存在');
    await tester.pumpAndSettle();
    expect(_inSheet(find.text('没有匹配的艺人')), findsOneWidget);
    // 面板里只剩「全部动态」那一行(艺人行、区块标题全部消失)
    expect(_inSheet(find.byType(ListTile)), findsOneWidget);
    expect(_inSheet(find.text('本页动态 · 按互动频率排序')), findsNothing);
    expect(_inSheet(find.text('已关注 · 本页暂无动态')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B5 过滤后选中本页作者: 用该 userId 起艺人模式', (tester) async {
    final uids = <BigInt>[];
    await _pumpAtPhone(
      tester,
      _feed(
        events: [
          _event(1, userId: 10, userName: '艺人甲'),
          _event(2, userId: 20, userName: '艺人乙'),
        ],
        loadArtistEvents:
            ({
              required BigInt uid,
              required int limit,
              required int lastTime,
            }) async {
              uids.add(uid);
              return rust.FeedPageDto(
                events: [
                  _event(
                    9,
                    userId: uid.toInt(),
                    userName: '艺人乙',
                    text: '艺人乙的动态',
                  ),
                ],
                lastTime: 0,
                more: false,
              );
            },
      ),
    );
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), '艺人乙');
    await tester.pumpAndSettle();
    expect(_row('艺人甲'), findsNothing);

    await tester.tap(_row('艺人乙'));
    await tester.pumpAndSettle();
    expect(uids, [BigInt.from(20)], reason: '过滤后的选中仍要带上该行的 userId');
    expect(find.text('艺人乙的动态'), findsOneWidget, reason: '切到该艺人自己的动态流');
    expect(tester.takeException(), isNull);
  });

  testWidgets('B6 已关注行有绑定账号: 请求的是绑定 uid, 不是 artistId', (tester) async {
    final resolved = <BigInt>[];
    final uids = <BigInt>[];
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: [rust.Artist(id: BigInt.from(900), name: '已关注艺人')],
        loadArtistUserId: (artistId) async {
          resolved.add(artistId);
          return BigInt.from(9999);
        },
        loadArtistEvents:
            ({
              required BigInt uid,
              required int limit,
              required int lastTime,
            }) async {
              uids.add(uid);
              return rust.FeedPageDto(
                events: [
                  _event(
                    9,
                    userId: uid.toInt(),
                    userName: '已关注艺人',
                    text: '绑定账号的动态',
                  ),
                ],
                lastTime: 0,
                more: false,
              );
            },
      ),
    );
    await _openSheet(tester);

    await tester.tap(_row('已关注艺人'));
    await tester.pumpAndSettle();
    expect(resolved, [BigInt.from(900)], reason: '按 artistId 解析绑定账号');
    expect(uids, [BigInt.from(9999)], reason: '动态请求用绑定 uid, 不能用 artistId');
    expect(find.text('绑定账号的动态'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('B7 已关注行无绑定账号: 提示 + 进艺人页, 不发动态请求', (tester) async {
    final opened = <BigInt>[];
    final uids = <BigInt>[];
    ArtistNav.opener = (context, artistId, {name}) async {
      opened.add(artistId);
    };
    addTearDown(() => ArtistNav.opener = null);

    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: [rust.Artist(id: BigInt.from(900), name: '已关注艺人')],
        loadArtistUserId: (_) async => null,
        loadArtistEvents:
            ({
              required BigInt uid,
              required int limit,
              required int lastTime,
            }) async {
              uids.add(uid);
              return const rust.FeedPageDto(
                events: [],
                lastTime: 0,
                more: false,
              );
            },
      ),
    );
    await _openSheet(tester);

    await tester.tap(_row('已关注艺人'));
    await tester.pumpAndSettle();
    expect(find.text('这位艺人没有绑定的动态账号'), findsOneWidget);
    expect(opened, [BigInt.from(900)], reason: '没有绑定账号就去艺人页(那里有作品/专辑)');
    expect(uids, isEmpty, reason: '不许发注定为空的动态请求');
    // 没有进入艺人过滤态: 关注流本身还在
    expect(find.text('正文'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  // ABC 的 artistId=900, 绑定账号=9999。两套 id 同号不能删, 不同号也可能同人。
  for (final uid in [900, 9999]) {
    testWidgets('本页账号 $uid: 搜索只保留一行 ABC, 点选请求绑定账号', (tester) async {
      final (:resolved, :uids) = await _openWithBinding(
        tester,
        userId: uid,
        userName: uid == 900 ? '无关作者' : 'ABC',
      );
      await tester.enterText(find.byType(TextField), 'abc');
      await tester.pumpAndSettle();
      expect(_row('ABC'), findsOneWidget);
      expect(_inSheet(find.text('共 1 位')), findsOneWidget);
      expect(
        _inSheet(find.text('暂无动态')),
        uid == 900 ? findsOneWidget : findsNothing,
      );
      expect(resolved, uid == 900 ? isEmpty : [BigInt.from(900)]);
      expect(uids, isEmpty);

      await tester.tap(_row('ABC'));
      await tester.pumpAndSettle();
      expect(resolved, [BigInt.from(900)], reason: '不扫整张关注表, 不重复解析');
      expect(uids, [BigInt.from(9999)]);
      expect(find.text('新正文9999'), findsOneWidget);
    });
  }

  testWidgets('五组同名候选: 初始和宽搜均合并为五行, 精确搜索点选用绑定 uid', (tester) async {
    final resolved = <BigInt>[];
    final uids = <BigInt>[];
    final ids = [for (var i = 0; i < 5; i++) BigInt.from(900 + i)];
    await _pumpAtPhone(
      tester,
      _feed(
        events: [
          for (var i = 0; i < ids.length; i++)
            _event(i + 1, userId: 3000 + i, userName: '歌手$i'),
        ],
        subscribed: [
          for (var i = 0; i < ids.length; i++)
            rust.Artist(id: ids[i], name: '歌手$i'),
        ],
        loadArtistUserId: (id) async {
          resolved.add(id);
          return id + BigInt.from(2100);
        },
        loadArtistEvents: _recordPages(uids),
      ),
    );
    final bar = find.byWidgetPredicate(
      (w) => w is ListView && w.scrollDirection == Axis.horizontal,
    );
    await tester.dragUntilVisible(
      find.text('进入全部'),
      bar,
      const Offset(-330, 0),
    );
    await tester.pumpAndSettle();
    await _openSheet(tester);
    expect(
      _inSheet(find.text('共 5 位')),
      findsOneWidget,
      reason: '不必等到输入关键词才补查',
    );

    await tester.enterText(_inSheet(find.byType(TextField)), '歌手');
    await tester.pumpAndSettle();
    expect(_inSheet(find.text('共 5 位')), findsOneWidget);
    expect(_inSheet(find.text('共 6 位')), findsNothing);
    expect(resolved, ids);
    // 滚到底部, 防止第二行仅因 ListView 尚未构建而漏检。
    await tester.drag(_inSheet(find.byType(ListView)), const Offset(0, -520));
    await tester.pumpAndSettle();
    expect(_row('歌手4'), findsOneWidget);

    await tester.enterText(_inSheet(find.byType(TextField)), '歌手4');
    await tester.pumpAndSettle();
    expect(_inSheet(find.text('共 1 位')), findsOneWidget);
    expect(_row('歌手4'), findsOneWidget);
    expect(uids, isEmpty);
    await tester.tap(_row('歌手4'));
    await tester.pumpAndSettle();
    expect(resolved, ids, reason: '精确搜索和点选均不重复查询绑定');
    expect(uids, [BigInt.from(3004)]);
    expect(find.text('新正文3004'), findsOneWidget);
  });

  testWidgets('同名核验最多四个在途, 空位只补当前搜索的未查候选', (tester) async {
    final ids = [for (var i = 0; i < 6; i++) BigInt.from(900 + i)];
    final gates = <Completer<BigInt?>>[];
    final (:resolved, :uids) = await _openWithBinding(
      tester,
      userName: '歌手甲',
      subscribed: [
        for (final id in ids) rust.Artist(id: id, name: '歌手甲'),
        rust.Artist(id: BigInt.from(999), name: '歌手乙'),
      ],
      lookup: () {
        final gate = Completer<BigInt?>();
        gates.add(gate);
        return gate.future;
      },
    );
    expect(resolved, ids.take(4));
    final field = _inSheet(find.byType(TextField));
    await tester.enterText(field, '歌手乙');
    await tester.pumpAndSettle();
    gates.first.completeError(StateError('旧核验失败'));
    await tester.pumpAndSettle();
    expect(resolved, ids.take(4), reason: '不再补查已被过滤的歌手甲');

    await tester.enterText(field, '歌手');
    await tester.pumpAndSettle();
    expect(resolved, ids.take(5), reason: '旧请求仍占三席, 失败的也不自动重试');
    gates[1].complete(null);
    await tester.pumpAndSettle();
    expect(resolved, ids);
    for (final gate in gates.skip(2)) {
      gate.complete(null);
    }
    await tester.pumpAndSettle();
    expect(resolved, ids, reason: '宽搜不核验异名的歌手乙');
    expect(_inSheet(find.text('共 8 位')), findsOneWidget, reason: '无绑定不合并');
    expect(uids, isEmpty);
  });

  testWidgets('关闭面板的退场动画中: 在途核验结束不再补查', (tester) async {
    final gate = Completer<BigInt?>();
    final ids = [for (var i = 0; i < 5; i++) BigInt.from(900 + i)];
    final (:resolved, :uids) = await _openWithBinding(
      tester,
      userName: 'ABC',
      subscribed: [for (final id in ids) rust.Artist(id: id, name: 'ABC')],
      lookup: () => gate.future,
    );
    expect(resolved, ids.take(4));
    await tester.tap(_row('全部动态'));
    gate.complete(null);
    await tester.pumpAndSettle();
    expect(_panel, findsNothing);
    expect(resolved, ids.take(4));
    expect(uids, isEmpty);
  });

  testWidgets('同号又同名但绑定不同: 保留两行, 选关注行复用在途核验', (tester) async {
    final gate = Completer<BigInt?>();
    final (:resolved, :uids) = await _openWithBinding(
      tester,
      userId: 900,
      userName: 'ABC',
      subscribed: [_subscribed().first, ..._subscribed()],
      lookup: () => gate.future,
    );
    await tester.enterText(find.byType(TextField), 'ABC');
    await tester.pumpAndSettle();
    expect(_row('ABC'), findsNWidgets(2));
    expect(_inSheet(find.text('共 2 位')), findsOneWidget);
    expect(resolved, [BigInt.from(900)]);
    await tester.tap(_row('暂无动态'));
    await tester.pumpAndSettle();
    expect(uids, isEmpty);
    gate.complete(BigInt.from(9999));
    await tester.pumpAndSettle();
    expect(resolved, [BigInt.from(900)]);
    expect(uids, [BigInt.from(9999)]);
    await _openSheet(tester);
    expect(_row('ABC'), findsNWidgets(2));
    expect(
      find.descendant(
        of: _row('暂无动态').first,
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
  });

  testWidgets('搜到相异昵称和艺名: 按绑定合并, 单搜艺名仍可选', (tester) async {
    final (:resolved, :uids) = await _openWithBinding(
      tester,
      userId: 9999,
      userName: 'AB工作室',
    );
    expect(resolved, isEmpty);
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.pumpAndSettle();
    expect(_row('AB工作室'), findsOneWidget);
    expect(_row('ABC'), findsNothing);
    await tester.enterText(find.byType(TextField), 'abc');
    await tester.pumpAndSettle();
    await tester.tap(_row('ABC'));
    await tester.pumpAndSettle();
    expect(resolved, [BigInt.from(900)]);
    expect(uids, [BigInt.from(9999)]);
  });

  testWidgets('同名核验失败不删行、不提示; 点已关注重试后用绑定 uid', (tester) async {
    var attempts = 0;
    final (:resolved, :uids) = await _openWithBinding(
      tester,
      userName: 'ABC',
      subscribed: [_subscribed().first],
      lookup: () async {
        if (++attempts == 1) throw StateError('核验失败');
        return BigInt.from(9999);
      },
    );
    expect(_row('ABC'), findsNWidgets(2));
    expect(resolved, [BigInt.from(900)]);
    expect(uids, isEmpty);
    expect(find.byType(SnackBar), findsNothing);
    await tester.tap(_row('暂无动态'));
    await tester.pumpAndSettle();
    expect(resolved, [BigInt.from(900), BigInt.from(900)]);
    expect(uids, [BigInt.from(9999)]);
  });

  for (final outcome in ['有绑定', '无绑定', '失败']) {
    testWidgets('已改选横条作者: 旧绑定查询$outcome时不请求、不跳转、不提示', (tester) async {
      final opened = <BigInt>[];
      ArtistNav.opener = (context, artistId, {name}) async =>
          opened.add(artistId);
      addTearDown(() => ArtistNav.opener = null);
      final gate = Completer<BigInt?>();
      final (:resolved, :uids) = await _openWithBinding(
        tester,
        lookup: () => gate.future,
      );
      expect(resolved, isEmpty);
      await tester.tap(_row('ABC'));
      await tester.pumpAndSettle();
      expect(resolved, [BigInt.from(900)]);
      await tester.tap(find.text('用户B').first);
      await tester.pumpAndSettle();
      expect(uids, [BigInt.from(10)]);
      expect(find.text('新正文10'), findsOneWidget);

      if (outcome == '失败') {
        gate.completeError(StateError('旧查询失败'));
      } else {
        gate.complete(outcome == '有绑定' ? BigInt.from(9999) : null);
      }
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(uids, [BigInt.from(10)]);
      expect(find.text('新正文10'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  }

  for (final action in ['重选全部', '切走关注页', '切走再回到关注页']) {
    testWidgets('绑定解析中$action: 旧查询不能启动动态请求', (tester) async {
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      final gate = Completer<BigInt?>();
      final (:resolved, :uids) = await _openWithBinding(
        tester,
        lookup: () => gate.future,
        builder: (_, child) => ValueListenableBuilder(
          valueListenable: active,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
          child: child,
        ),
      );
      await tester.tap(_row('ABC'));
      await tester.pumpAndSettle();
      expect(resolved, [BigInt.from(900)]);
      if (action == '重选全部') {
        await tester.tap(find.text('全部'));
      } else {
        active.value = false;
        if (action == '切走再回到关注页') {
          await tester.pumpAndSettle();
          active.value = true;
        }
      }
      await tester.pumpAndSettle();
      gate.complete(BigInt.from(9999));
      await tester.pumpAndSettle();
      expect(uids, isEmpty);
      expect(find.text('正文'), findsOneWidget);
    });
  }

  testWidgets('B8 键盘弹出: 面板整体抬到键盘之上, 搜索框不被压住', (tester) async {
    tester.view.physicalSize = _phone;
    tester.view.devicePixelRatio = 1.0;
    tester.view.viewInsets = const FakeViewPadding(bottom: _keyboardHeight);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await tester.pumpAndSettle();
    await _openSheet(tester);

    const keyboardTop = 797.0 - _keyboardHeight;
    expect(
      tester.getRect(find.byType(TextField)).bottom,
      lessThanOrEqualTo(keyboardTop),
      reason: 'isScrollControlled 的面板框架不做键盘避让, 必须自己抬',
    );
    // 面板根节点(Padding)本身覆盖到屏底, 真正要抬起来的是它的内容:
    // 列表视口的底边就是面板内容的底边。
    expect(
      tester.getRect(_inSheet(find.byType(ListView))).bottom,
      lessThanOrEqualTo(keyboardTop),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('B9 面板高度跟着过滤结果收身(不低于下限)', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: _subscribed(),
      ),
    );
    await _openSheet(tester);
    final before = _panelHeight(tester);
    expect(before, closeTo(797 * 0.75, 0.5), reason: '20 位已关注: 内容超过比例上限');

    await tester.enterText(find.byType(TextField), 'ABC');
    await tester.pumpAndSettle();
    final after = _panelHeight(tester);
    expect(after, lessThan(before), reason: '只剩 1 行时不许仍占满屏高(2026-12-02 的留白投诉)');
    expect(after, greaterThanOrEqualTo(200), reason: '面板高度下限');
    // 最后一行(此时唯一的艺人行)仍在面板内
    expect(
      tester.getRect(_row('ABC')).bottom,
      lessThanOrEqualTo(tester.getRect(_panel).bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('B10 「全部动态」行删掉同义副标题: 行矮 16dp, 面板高度不再空一行', (tester) async {
    await _pumpAtPhone(
      tester,
      _feed(
        events: [_event(1, userId: 10, userName: '本页作者')],
        subscribed: [rust.Artist(id: BigInt.from(900), name: '已关注艺人')],
      ),
    );
    await _openSheet(tester);

    // 反馈原话「不知所以」: 「不按艺人筛选」与标题「全部动态」同义重复, 已整行删除
    expect(_inSheet(find.text('不按艺人筛选')), findsNothing);
    expect(find.text('不按艺人筛选'), findsNothing, reason: '死键也应从 strings_en 删掉');
    expect(tester.widget<ListTile>(_row('全部动态')).subtitle, isNull);

    // 裸单行 ListTile(头像 40 + 一行标题)在 1.0 字号下实测 56 —— 面板高度就是按它算的
    expect(tester.getSize(_row('全部动态')).height, closeTo(56, 0.01));
    // 53 标题区 + 52 搜索字段行 + 16 列表底部 padding + 56 全部动态行 + 1 分割线
    // + (32 + 72) 本页艺人区块 + (24 + 20 + 72) 已关注区块 = 398
    expect(
      _panelHeight(tester),
      closeTo(398, 0.5),
      reason: '行高改成 56 后内容高必须跟着改, 否则面板底部多一条 16dp 死白',
    );
    expect(tester.takeException(), isNull);
  });

  // 2026-12-11 存量 backlog: 面板高度按 `rowExtent(56/72)` 算时, 40dp 头像也被乘了
  // 字号 —— 2.0 字号下双行行高算 144 而实测 104, 每行在面板底部多留 40dp 死白
  // (实测底部空隙 71.8, 而列表自己的 padding 只有 16)。行高改成
  // `avatarTileRowExtentFor`(只放大文字段)后, 底部空隙应回到列表 padding 的 16。
  for (final scale in const [1.625, 2.0]) {
    testWidgets('B11 $scale 字号: 面板底部不留一行死白(头像不随字号放大)', (tester) async {
      await _pumpAtPhoneScaled(
        tester,
        (builder) => _feed(
          events: [_event(1, userId: 10, userName: '本页作者')],
          subscribed: [rust.Artist(id: BigInt.from(900), name: '已关注艺人')],
          builder: builder,
        ),
        scale: scale,
      );
      await _openSheet(tester);

      final list = tester.getRect(_inSheet(find.byType(ListView)));
      final last = tester.getRect(_row('已关注艺人'));
      // 最后一行要完整可见(行高算少了会把它裁掉), 底部只剩 ListView 自己的 16dp padding
      expect(
        list.bottom - last.bottom,
        closeTo(16, 2),
        reason: '$scale 字号下面板底部只剩列表 padding, 不再按整行 × 字号多算死白',
      );
      expect(
        last.bottom,
        lessThanOrEqualTo(list.bottom),
        reason: '行高算少了会把最后一行挤出面板(不会报 overflow, 只是看不见)',
      );
      // 行高只放大文字段: 单行头像行(「全部动态」)在 1.625 仍 56, 2.0 才到 64
      expect(
        tester.getSize(_row('全部动态')).height,
        closeTo(scale < 2.0 ? 56 : 64, 0.01),
        reason: '40dp 头像不是文字, 不能被乘两倍',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
