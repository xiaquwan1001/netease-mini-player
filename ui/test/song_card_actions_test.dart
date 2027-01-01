// 非 SongRow 手写歌曲入口的接线回归: 动态内嵌单曲卡(列表/详情)与播放队列行。
//
// 口径与 SongRow 一致: 长按(安卓带一声 selectionClick)与鼠标右键都打开统一的
// 歌曲动作面板(下一首播放/收藏到歌单/...), 不再只有"点了就播"。
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/feed_detail_page.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/feed_media.dart';
import 'package:minincm/src/play_queue_sheet.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/search_suggest.dart';
import 'package:minincm/src/song_actions.dart';

import 'support/fakes.dart';

class _FakeHost {
  late final SongActionHost host = SongActionHost(
    loggedIn: true,
    isLiked: (_) => false,
    toggleLike: (_) async {},
    playNext: (_) async {},
    addToPlaylist: (_) async {},
    share: (_) async {},
    comments: (_) async {},
    openArtist: (_) async {},
    openAlbum: (_) async {},
    download: (_) async {},
  );
}

rust.FeedEventDto _event({rust.SongDto? song}) => rust.FeedEventDto(
  id: BigInt.from(1),
  threadId: '',
  userId: BigInt.from(2),
  kind: song == null ? 'text' : 'song',
  userName: '小红',
  avatarUrl: null,
  text: '正文',
  song: song,
  coverUrl: null,
  images: const <String>[],
  videoUrl: null,
  title: '',
  timeMs: BigInt.from(1700000000000),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AppActions(
        host: _FakeHost().host,
        child: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  final song = fakeSong(id: 42, name: '测试歌曲', durationMs: 200000);

  testWidgets('动态内嵌单曲卡: 长按打开歌曲操作面板', (tester) async {
    await _pump(tester, FeedSongMiniCard(song: song));
    await tester.longPress(find.byType(FeedSongMiniCard));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('动态内嵌单曲卡: 鼠标右键打开同一面板', (tester) async {
    await _pump(tester, FeedSongMiniCard(song: song));
    await tester.tap(find.byType(FeedSongMiniCard), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('动态列表卡片里的单曲卡: 长按走歌曲菜单而不是外层分享', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            AppActions(host: _FakeHost().host, child: child!),
        home: Scaffold(
          body: FeedView(
            loggedIn: true,
            onLogin: () {},
            onOpenUrl: (_) async {},
            loadFeed: () async => [_event(song: song)],
            loadSubscribedArtists: () async => const [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byType(FeedSongMiniCard));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('转发动态'), findsNothing);
  });

  testWidgets('动态详情页单曲卡: 长按打开歌曲操作面板', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        // 与生产一致: AppActions 挂在 MaterialApp.builder 上, pushed route 也在子树。
        builder: (context, child) =>
            AppActions(host: _FakeHost().host, child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showFeedDetail(
                context,
                event: _event(song: song),
                onOpenUrl: (_) async {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('测试歌曲'));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });

  testWidgets('搜索联想单曲候选: 长按/右键走歌曲菜单回调, 非单曲不触发', (tester) async {
    final opened = <String>[];
    rust.SuggestItem item(String kind, String title, int id) =>
        rust.SuggestItem(
          kind: kind,
          id: BigInt.from(id),
          title: title,
          subtitle: '',
          coverUrl: null,
        );
    await _pump(
      tester,
      SuggestionPanel(
        items: [item('song', '晴天', 1)],
        onSelected: (_) {},
        onSongMenu: (_, s) async => opened.add(s.title),
      ),
    );

    await tester.longPress(find.text('晴天'));
    await tester.pump();
    expect(opened, ['晴天']);
    await tester.tap(find.text('晴天'), buttons: kSecondaryButton);
    await tester.pump();
    expect(opened, ['晴天', '晴天']);

    await _pump(
      tester,
      SuggestionPanel(
        items: [item('artist', '周杰伦', 2)],
        onSelected: (_) {},
        onSongMenu: (_, s) async => opened.add(s.title),
      ),
    );
    await tester.longPress(find.text('周杰伦'));
    await tester.tap(find.text('周杰伦'), buttons: kSecondaryButton);
    await tester.pump();
    expect(opened, ['晴天', '晴天']);
  });

  testWidgets('播放队列行: 长按与右键都打开歌曲操作面板', (tester) async {
    await _pump(
      tester,
      PlayQueueSheet(
        items: [song],
        index: 0,
        onSelect: (_) {},
        onRemove: (_, _) {},
      ),
    );

    await tester.longPress(find.text('测试歌曲'));
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.text('测试歌曲'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('下一首播放'), findsOneWidget);
  });
}
