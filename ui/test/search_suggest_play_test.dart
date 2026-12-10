// 联想点「单曲」立刻起播(2026-12-10): 面板内按 kind 分派 + playSuggestSong 编排。
//
// 覆盖 BRIEF-C 的 C1~C6:
//   C1 单曲命中 onPlaySong(且不再 onSelected)、行上有 play_arrow
//   C2 非单曲行为不变(onSelected)
//   C3 不传 onPlaySong 时向后兼容(仍走 onSelected)
//   C4 起播成功: load 收到 item.id、enqueue 与 play 收到同一首、enqueue 先于 play
//   C5 取不到 / 无版权 / 异常 三种失败各自不越权(不抛、不乱入队)
//   C6 非单曲守卫: 三个依赖都不被调用
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/search_suggest.dart';

import 'support/fakes.dart';

rust.SuggestItem item(String kind, String title, {int id = 1}) =>
    rust.SuggestItem(
      kind: kind,
      id: BigInt.from(id),
      title: title,
      subtitle: 'sub',
      coverUrl: null,
    );

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  testWidgets('C1 单曲候选走 onPlaySong, 行上有播放图标', (tester) async {
    final played = <rust.SuggestItem>[];
    final selected = <rust.SuggestItem>[];
    await tester.pumpWidget(
      host(
        SuggestionPanel(
          items: [item('song', '晴天'), item('artist', '周杰伦')],
          onSelected: selected.add,
          onPlaySong: (v) async => played.add(v),
        ),
      ),
    );
    // 默认打开第一条所在分类(单曲)
    expect(find.text('晴天'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, '晴天'),
        matching: find.byIcon(Icons.play_arrow),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('晴天'));
    await tester.pump();

    expect(played.map((v) => v.title).toList(), ['晴天']);
    expect(selected, isEmpty);
  });

  testWidgets('C2 非单曲候选行为不变(仍走 onSelected)', (tester) async {
    final played = <rust.SuggestItem>[];
    final selected = <rust.SuggestItem>[];
    await tester.pumpWidget(
      host(
        SuggestionPanel(
          items: [item('song', '晴天'), item('artist', '周杰伦')],
          onSelected: selected.add,
          onPlaySong: (v) async => played.add(v),
        ),
      ),
    );
    await tester.tap(find.text('艺人 1'));
    await tester.pumpAndSettle();
    expect(find.text('周杰伦'), findsOneWidget);

    await tester.tap(find.text('周杰伦'));
    await tester.pump();

    expect(selected.map((v) => v.title).toList(), ['周杰伦']);
    expect(played, isEmpty);
  });

  testWidgets('C3 不传 onPlaySong: 单曲仍走 onSelected(旧调用点不炸)', (tester) async {
    final selected = <rust.SuggestItem>[];
    await tester.pumpWidget(
      host(
        SuggestionPanel(items: [item('song', '晴天')], onSelected: selected.add),
      ),
    );

    await tester.tap(find.text('晴天'));
    await tester.pump();

    expect(selected.map((v) => v.title).toList(), ['晴天']);
    // 没有起播能力就不该暗示"点了就播"
    expect(find.byIcon(Icons.play_arrow), findsNothing);
  });

  group('playSuggestSong 编排', () {
    test('C4 命中可播: load 收到 item.id, enqueue 先于 play 且是同一首', () async {
      final target = fakeSong(id: 42, name: '晴天');
      final suggestItem = item('song', '晴天', id: 42);
      final events = <String>[];
      BigInt? loadedId;
      rust.SongDto? enqueued;
      rust.SongDto? played;

      final r = await playSuggestSong(
        suggestItem,
        load: (id) async {
          loadedId = id;
          events.add('load');
          return target;
        },
        enqueue: (s) {
          enqueued = s;
          events.add('enqueue');
        },
        play: (s) async {
          played = s;
          events.add('play');
        },
      );

      expect(r.result, SuggestPlayResult.played);
      expect(r.song, same(target));
      expect(loadedId, suggestItem.id);
      expect(enqueued, same(target));
      expect(played, same(target));
      expect(events, ['load', 'enqueue', 'play'], reason: '入队必须先于起播');
    });

    test('C5a 取不到详情: notFound, 不入队不起播', () async {
      var enqueueCalls = 0;
      var playCalls = 0;
      final r = await playSuggestSong(
        item('song', '晴天'),
        load: (_) async => null,
        enqueue: (_) => enqueueCalls++,
        play: (_) async => playCalls++,
      );

      expect(r.result, SuggestPlayResult.notFound);
      expect(r.song, isNull);
      expect(enqueueCalls, 0);
      expect(playCalls, 0);
    });

    test('C5b 无版权: unplayable, 不入队不起播但回带曲目(供提示用)', () async {
      final song = fakeSong(id: 9, name: '晴天', playable: false);
      var enqueueCalls = 0;
      var playCalls = 0;
      final r = await playSuggestSong(
        item('song', '晴天', id: 9),
        load: (_) async => song,
        enqueue: (_) => enqueueCalls++,
        play: (_) async => playCalls++,
      );

      expect(r.result, SuggestPlayResult.unplayable);
      expect(r.song, same(song));
      expect(enqueueCalls, 0);
      expect(playCalls, 0);
    });

    test('C5c load 抛异常: failed, 不向上抛', () async {
      var enqueueCalls = 0;
      final r = await playSuggestSong(
        item('song', '晴天'),
        load: (_) async => throw StateError('boom'),
        enqueue: (_) => enqueueCalls++,
        play: (_) async {},
      );

      expect(r.result, SuggestPlayResult.failed);
      expect(r.song, isNull);
      expect(enqueueCalls, 0);
    });

    test('C5d play 抛异常: failed, 不向上抛', () async {
      final song = fakeSong(id: 7);
      final r = await playSuggestSong(
        item('song', '晴天', id: 7),
        load: (_) async => song,
        enqueue: (_) {},
        play: (_) async => throw StateError('no device'),
      );

      expect(r.result, SuggestPlayResult.failed);
      expect(r.song, same(song));
    });

    test('C6 非单曲候选: failed, 三个依赖都不被调用', () async {
      var calls = 0;
      final r = await playSuggestSong(
        item('artist', '周杰伦'),
        load: (_) async {
          calls++;
          return fakeSong();
        },
        enqueue: (_) => calls++,
        play: (_) async => calls++,
      );

      expect(r.result, SuggestPlayResult.failed);
      expect(r.song, isNull);
      expect(calls, 0);
    });
  });
}
