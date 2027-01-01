// S1 队列面板「倒序」= **真实重排**(PLAN §2.1-10 / audit/a-order.md §6-R6):
// `setAll(reversed, startAt: 新下标)`, 当前播放曲目不变, 不重播/不停播。
//
// 为什么不能做视图翻转: 面板把行下标直接当 `PlayQueue` 下标用(拖拽/左滑删/高亮),
// 视图翻转会让这些操作全部错位。所以这里断言的是"队列本身换了顺序"。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/home/queue_sheet_controller.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

import 'support/fakes.dart';

class _Harness extends StatefulWidget {
  const _Harness({required this.names, this.startAt = 0});

  final List<String> names;
  final int startAt;

  @override
  State<_Harness> createState() => HarnessState();
}

class HarnessState extends State<_Harness> {
  late final PlayQueue<rust.SongDto> queue = PlayQueue<rust.SongDto>()
    ..setAll([
      for (var i = 0; i < widget.names.length; i++)
        fakeSong(id: i + 1, name: widget.names[i]),
    ], startAt: widget.startAt);

  late final QueueSheetController controller = QueueSheetController(
    contextOf: () => context,
    isMounted: () => mounted,
    queue: queue,
    toast: (_) {},
    playSong: (song, {bool explicit = false}) async {
      played.add(song.name);
    },
    stopPlayback: () async => stopped.add('stop'),
    clearSavedState: () async {},
    setUserStopped: (_) {},
    leaveHeartMode: () {},
    syncActionState: () async {},
  );

  final List<String> played = [];
  final List<String> stopped = [];
  int rebuilds = 0;

  @override
  void initState() {
    super.initState();
    controller.addListener(() => rebuilds += 1);
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: const SizedBox.shrink());
}

Future<HarnessState> _pump(
  WidgetTester tester, {
  required List<String> names,
  int startAt = 0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: _Harness(names: names, startAt: startAt),
    ),
  );
  return tester.state<HarnessState>(find.byType(_Harness));
}

void main() {
  testWidgets('倒序: 条目顺序反转, 当前曲目仍是同一首且下标重映射', (tester) async {
    final h = await _pump(
      tester,
      names: ['第一首', '第二首', '第三首', '第四首'],
      startAt: 1,
    );
    final current = h.queue.current;
    expect(current!.name, '第二首');

    h.controller.reverse();
    await tester.pump();

    expect(
      [for (final s in h.queue.items) s.name],
      ['第四首', '第三首', '第二首', '第一首'],
    );
    expect(h.queue.current, same(current), reason: '当前曲目必须是同一首(不是重播另一首)');
    expect(h.queue.index, 2, reason: 'n-1-old = 4-1-1');
    expect(h.played, isEmpty, reason: '倒序不许触发换歌/重播');
    expect(h.stopped, isEmpty, reason: '倒序不许停播');
    expect(h.rebuilds, 1, reason: '通知一次, 面板跟着重排');
  });

  testWidgets('倒序: 再倒一次回到原顺序, 当前曲目仍然不变', (tester) async {
    final h = await _pump(tester, names: ['第一首', '第二首', '第三首'], startAt: 2);
    final current = h.queue.current;

    h.controller.reverse();
    await tester.pump();
    h.controller.reverse();
    await tester.pump();

    expect([for (final s in h.queue.items) s.name], ['第一首', '第二首', '第三首']);
    expect(h.queue.current, same(current));
    expect(h.queue.index, 2);
  });

  testWidgets('队列不足 2 首: 倒序是 no-op', (tester) async {
    for (final names in const [
      <String>[],
      <String>['唯一一首'],
    ]) {
      final h = await _pump(tester, names: names, startAt: 0);
      final before = h.queue.items;
      final indexBefore = h.queue.index;

      h.controller.reverse();
      await tester.pump();

      expect(h.queue.items, before, reason: '空/单首队列不许动');
      expect(h.queue.index, indexBefore);
      expect(h.rebuilds, 0, reason: 'no-op 不该发通知');
      expect(h.played, isEmpty);
      expect(h.stopped, isEmpty);

      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
