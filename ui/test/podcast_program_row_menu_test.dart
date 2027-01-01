// PodcastProgramRow 的行内动作(长按/右键/行尾「...」)。
//
// 口径见 lib/src/detail/podcast_program_row.dart: 节目播放的就是它对应的曲目
// (program.song), 所以长按/右键唤出的是这首歌的统一动作面板; 没有音频本体的
// 节目(song == null)不响应。
//
// 2026-12-09(审计 c-ia P5): 行尾原本常驻 info + "..." 两枚图标, 现在只留 "...";
// 单集详情(打开 ProgramDetailSheet)进该菜单的**首项**, 之后才是「歌曲操作」。
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail/podcast_program_row.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/song_actions.dart';

import 'support/fakes.dart';

class _FakeHost {
  int playNextCalls = 0;

  late final SongActionHost host = SongActionHost(
    loggedIn: true,
    isLiked: (_) => false,
    toggleLike: (_) async {},
    playNext: (_) async => playNextCalls++,
    addToPlaylist: (_) async {},
    share: (_) async {},
    comments: (_) async {},
    openArtist: (_) async {},
    openAlbum: (_) async {},
    download: (_) async {},
  );
}

rust.PodcastProgramDto _program({rust.SongDto? song}) => rust.PodcastProgramDto(
  id: BigInt.from(901),
  name: '第 1 期 · 独立音乐现场',
  coverUrl: null,
  durationMs: BigInt.from(1800000),
  djName: '主播小林',
  radioId: BigInt.from(42666),
  radioName: '硬地电台',
  description: '本期聊独立音乐。',
  song: song,
);

Future<void> _pumpRow(
  WidgetTester tester,
  rust.PodcastProgramDto program, {
  VoidCallback? onInfo,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AppActions(
        host: _FakeHost().host,
        child: Scaffold(
          body: PodcastProgramRow(
            program: program,
            onTap: () {},
            onInfo: onInfo,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('长按节目行打开该集歌曲的菜单', (tester) async {
    await _pumpRow(tester, _program(song: fakeSong(id: 701, name: '第一期')));
    await tester.longPress(find.byType(PodcastProgramRow));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('鼠标右键打开同一菜单', (tester) async {
    await _pumpRow(tester, _program(song: fakeSong(id: 701, name: '第一期')));
    await tester.tap(find.byType(PodcastProgramRow), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('没有音频本体的节目(song == null)长按不弹菜单', (tester) async {
    await _pumpRow(tester, _program());
    await tester.longPress(find.byType(PodcastProgramRow));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
  });
  // 审计 c-ia P5: 行尾只留 "..."(info 不再常驻), 单集详情变成该菜单的首项。
  testWidgets('行尾只有一个 "..." 按钮, 不再常驻 info 图标', (tester) async {
    await _pumpRow(
      tester,
      _program(song: fakeSong(id: 701, name: '第一期')),
      onInfo: () {},
    );

    expect(find.byIcon(Icons.info_outline), findsNothing, reason: 'info 不常驻行尾');
    // 行尾只有一团命中区(PopupMenuButton 内部就是一个 IconButton)
    expect(find.byType(IconButton), findsOneWidget, reason: '行尾只留 "..."');
    expect(find.byTooltip('更多操作'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert), findsOneWidget);
  });

  testWidgets('"..." 菜单首项是 节目详情, 点它回调 onInfo', (tester) async {
    var infoOpened = 0;
    await _pumpRow(
      tester,
      _program(song: fakeSong(id: 701, name: '第一期')),
      onInfo: () => infoOpened++,
    );

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    // 首项 = 节目详情(顺序也是断言的一部分: 单集详情要最先看到)
    expect(find.text('节目详情'), findsOneWidget);
    expect(find.text('歌曲操作'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('节目详情')).dy,
      lessThan(tester.getTopLeft(find.text('歌曲操作')).dy),
      reason: '节目详情在歌曲操作之上(菜单首项)',
    );

    await tester.tap(find.text('节目详情'));
    await tester.pumpAndSettle();
    expect(infoOpened, 1);
    expect(find.text('下一首播放'), findsNothing, reason: '第一项不是歌曲菜单');
  });

  testWidgets('"..." 第二项进歌曲菜单(来源 radio, 与长按同一面板)', (tester) async {
    await _pumpRow(
      tester,
      _program(song: fakeSong(id: 701, name: '第一期')),
      onInfo: () {},
    );

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('歌曲操作'));
    await tester.pumpAndSettle();

    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('没有音频本体的节目: 菜单里只有 节目详情', (tester) async {
    await _pumpRow(tester, _program(), onInfo: () {});
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    expect(find.text('节目详情'), findsOneWidget);
    expect(find.text('歌曲操作'), findsNothing);
  });
}
