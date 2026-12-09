// P1b 播客详情分页: `ascending` 随排序切换, offset 连续(服务端翻页, 不本地翻转)。
//
// 口径见 BRIEF-P1b §B: 首次 `podcastProgramsOrdered(limit:100, offset:0,
// ascending: _order == ListOrder.desc)`; 触底 offset 递增追加; 切序 = reset 重取。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/podcast_detail_page.dart';
import 'package:minincm/src/detail/podcast_program_row.dart'
    show PodcastProgramRow;
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/fakes.dart';

final rust.PodcastRadio _radio = rust.PodcastRadio(
  id: BigInt.from(42666),
  name: '硬地电台',
  coverUrl: null,
  description: '独立音乐人的访谈与现场, 每周一期。',
  djName: '主播小林',
  djId: BigInt.zero,
  // 130 期 = 2 页(100 + 30)
  programCount: BigInt.from(130),
  playCount: BigInt.from(523000),
  subCount: BigInt.zero,
);

const int _pageSize = 100;
const int _totalPrograms = 130;

/// 记录页面发出的有序分页请求
class _Calls {
  final List<({int offset, int limit, bool ascending})> list = [];
}

late _Calls _calls;

class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('播客分页测试未覆盖 ${invocation.memberName}');

  @override
  Future<List<rust.PodcastProgramDto>> crateApiPodcastPodcastProgramsOrdered({
    required BigInt radioId,
    required int limit,
    required int offset,
    required bool ascending,
  }) async {
    _calls.list.add((offset: offset, limit: limit, ascending: ascending));
    // 入参顺序 = 服务端默认顺序(最新在前); ascending = true ⇒ 最早在前(反过来)
    final all = <rust.PodcastProgramDto>[
      for (var i = 1; i <= _totalPrograms; i++)
        rust.PodcastProgramDto(
          id: BigInt.from(900 + i),
          name: '第 $i 期 · 独立音乐现场',
          coverUrl: null,
          durationMs: BigInt.from(1800000),
          djName: '主播小林',
          radioId: radioId,
          radioName: '硬地电台',
          description: '本期聊独立音乐。',
          song: fakeSong(id: 700 + i, name: '第 $i 期 · 独立音乐现场'),
        ),
    ];
    final ordered = ascending ? all.reversed.toList() : all;
    final end = (offset + limit).clamp(0, ordered.length);
    return offset >= ordered.length
        ? const <rust.PodcastProgramDto>[]
        : ordered.sublist(offset, end);
  }

  @override
  Future<rust.CommentPage> crateApiDetailComments({
    required String kind,
    required BigInt resourceId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: 'A_DJ_0_42666',
    comments: <rust.Comment>[],
    total: BigInt.zero,
    hasMore: false,
  );

  @override
  Future<rust.CommentStats> crateApiDetailCommentStats({
    required String threadId,
  }) async => rust.CommentStats(
    threadId: threadId,
    resourceId: _radio.id,
    commentCount: BigInt.zero,
    commentCountDesc: '0',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

class _RouteHost extends StatefulWidget {
  const _RouteHost();

  @override
  State<_RouteHost> createState() => _RouteHostState();
}

class _RouteHostState extends State<_RouteHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(showPodcastDetail(context, radio: _radio));
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

Future<void> _pumpPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) =>
          ContentWidthLimit(child: child ?? const SizedBox.shrink()),
      home: const _RouteHost(),
    ),
  );
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

ScrollController _scrollOf(WidgetTester tester) =>
    tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;

Future<void> _scrollToBottom(WidgetTester tester) async {
  final scroll = _scrollOf(tester);
  scroll.jumpTo(scroll.position.maxScrollExtent);
  await _pumpFrames(tester);
}

List<String> _builtNames(WidgetTester tester) => [
  for (final row in tester.widgetList<PodcastProgramRow>(
    find.byType(PodcastProgramRow),
  ))
    row.program.name,
];

void main() {
  setUpAll(() => RustLib.initMock(api: _FakeRustApi()));

  setUp(() => _calls = _Calls());

  testWidgets('首屏: ascending = false(服务端默认顺序), 触底 offset 连续', (tester) async {
    await _pumpPage(tester);

    expect(_calls.list.length, 1);
    expect(_calls.list.single.offset, 0);
    expect(_calls.list.single.limit, _pageSize);
    expect(_calls.list.single.ascending, isFalse, reason: '正序 = 服务端默认顺序(最新在前)');
    expect(_builtNames(tester).first, '第 1 期 · 独立音乐现场');

    await _scrollToBottom(tester);
    expect(
      [for (final c in _calls.list) c.offset],
      <int>[0, _pageSize],
      reason: '第 2 页 offset = 请求的 limit',
    );
    expect(_calls.list.last.ascending, isFalse);
  });

  testWidgets('切倒序: 重新取第 0 页且 ascending = true', (tester) async {
    await _pumpPage(tester);
    _scrollOf(tester).jumpTo(0);
    await _pumpFrames(tester);

    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await tester.pumpAndSettle();

    final last = _calls.list.last;
    expect(last.offset, 0, reason: '换序 = 从第 0 页重取');
    expect(last.ascending, isTrue, reason: '倒序走服务端 asc, 不是本地翻转一页');
    // 展示顺序真的换了: 首行 = 服务端默认顺序的最后一期
    expect(_builtNames(tester).first, '第 $_totalPrograms 期 · 独立音乐现场');
  });

  testWidgets('倒序后翻页: offset 仍连续, ascending 仍为 true', (tester) async {
    await _pumpPage(tester);
    _scrollOf(tester).jumpTo(0);
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('order-toggle')));
    await tester.pumpAndSettle();

    await _scrollToBottom(tester);
    expect(
      [for (final c in _calls.list) c.offset],
      <int>[0, 0, _pageSize],
      reason: '倒序下第 2 页 offset 仍 = 请求的 limit',
    );
    expect(_calls.list.last.ascending, isTrue);
  });
}
