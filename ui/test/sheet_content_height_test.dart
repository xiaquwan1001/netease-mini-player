// 面板高度「内容驱动」的**渲染**回归(2026-12-02 自适应留白 · 第二批三处面板):
//   · 楼层面板      `lib/src/comment/replies_sheet.dart`(旧 0.6 屏高)
//   · 相似歌曲面板  `lib/src/similar_sheet.dart`(旧 0.8 屏高)
//   · 全部艺人面板  `lib/src/feed/artist_filter_bar.dart`(旧 0.75 屏高)
//
// 判据(与 sheet_height_test.dart 的播放队列同一口径):
//   · 短内容 ⇒ 面板高 = 固定区 + 行数 × 行高, 明显低于旧比例高;
//   · 长内容 ⇒ 面板高 == 比例 × 屏高(与改前逐 dp 相同), 只有短内容收身;
//   · 行高基准都来自 layout.dart 的口径: 列表行 56(SongRow 的 rowHeightBox)、
//     裸双行 ListTile 72、dense 双行 ListTile 64。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/comment_thread.dart';
import 'package:minincm/src/feed_view.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/similar_sheet.dart';

import 'support/fakes.dart';
import 'support/playback_spy.dart';

/// 手机竖屏基准视口(ELS-AN00 真机, 与 sheet_height_test 同口径)。
const Size _phone = Size(362, 797);

Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

/// 面板是私有 widget, 用 runtimeType 名匹配(见 feed_artist_filter_test 的同款做法)。
double _panelHeight(WidgetTester tester, String typeName) => tester
    .getSize(find.byWidgetPredicate((w) => '${w.runtimeType}' == typeName))
    .height;

Rect _panelRect(WidgetTester tester, String typeName) => tester.getRect(
  find.byWidgetPredicate((w) => '${w.runtimeType}' == typeName),
);

Future<void> _pumpAtPhone(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(child);
}

// ── 楼层面板 ────────────────────────────────────────────────────────────────

rust.Comment _comment(int id, String content, {int replyCount = 0}) =>
    rust.Comment(
      id: BigInt.from(id),
      userId: BigInt.from(100 + id),
      userName: '用户$id',
      repliedTo: null,
      avatarUrl: null,
      content: content,
      timeMs: BigInt.from(1700000000000),
      likedCount: BigInt.zero,
      liked: false,
      replyCount: BigInt.from(replyCount),
      ipLocation: '',
      hot: false,
      parentId: BigInt.zero,
    );

rust.CommentPage _page(List<rust.Comment> items) => rust.CommentPage(
  threadId: 'R_SO_4_1',
  comments: items,
  total: BigInt.from(items.length),
  hasMore: false,
);

/// 打开楼层面板: 「回复」动作会带着 [focusComposer] 打开 [_RepliesSheet]。
Future<void> _openRepliesSheet(
  WidgetTester tester,
  List<rust.Comment> replies,
) async {
  await _pumpAtPhone(
    tester,
    host(
      CommentThread(
        kind: 'song',
        resourceId: BigInt.one,
        loadPage: (limit, offset) async =>
            _page([_comment(1, '父评论', replyCount: replies.length)]),
        like: (_, _) async => true,
        loadReplies: (_, _) async => _page(replies),
        reply: (_, _) async => true,
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('回复'));
  await tester.pumpAndSettle();
}

// ── 相似歌曲面板 ────────────────────────────────────────────────────────────

rust.Playlist _playlist(int id, String name) => rust.Playlist(
  id: BigInt.from(id),
  name: name,
  coverUrl: null,
  trackCount: BigInt.from(20),
  special: false,
  subscribed: false,
);

Future<void> _openSimilarSheet(
  WidgetTester tester, {
  required int songs,
  required int playlists,
}) async {
  await _pumpAtPhone(
    tester,
    host(
      Builder(
        builder: (ctx) => TextButton(
          onPressed: () => showSimilarSongs(
            ctx,
            song: fakeSong(id: 1, name: '种子歌'),
            onOpenPlaylist: (_) {},
            loadSongs: (_, _) async => [
              for (var i = 2; i <= songs + 1; i++)
                fakeSong(id: i, name: '相似$i'),
            ],
            loadPlaylists: (_, _) async => [
              for (var i = 1; i <= playlists; i++) _playlist(i, '相似歌单$i'),
            ],
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

// ── 全部艺人面板 ────────────────────────────────────────────────────────────

rust.FeedEventDto _event(int id, {required int userId}) => rust.FeedEventDto(
  id: BigInt.from(id),
  threadId: 'A_EV_2_${id}_$userId',
  userId: BigInt.from(userId),
  kind: 'text',
  userName: '艺人$userId',
  avatarUrl: null,
  text: '动态 $id',
  song: null,
  coverUrl: null,
  images: const [],
  videoUrl: null,
  title: '',
  timeMs: BigInt.from(1700000000000 - id * 1000),
  liked: false,
  likedCount: BigInt.zero,
  shareCount: BigInt.zero,
  commentCount: BigInt.zero,
);

/// 打开「全部艺人」面板: [authors] 位本页艺人的动态 + 已关注里的 [others] 位。
Future<void> _openAllArtistsSheet(
  WidgetTester tester, {
  required int authors,
  required int others,
}) async {
  await _pumpAtPhone(
    tester,
    host(
      FeedView(
        loggedIn: true,
        onLogin: () {},
        onOpenUrl: (_) async {},
        loadFeed: () async => [
          for (var i = 1; i <= authors; i++) _event(i, userId: 100 + i),
        ],
        loadSubscribedArtists: () async => [
          for (var i = 1; i <= others; i++)
            rust.Artist(id: BigInt.from(900 + i), name: '已关注$i'),
        ],
      ),
    ),
  );
  await tester.pumpAndSettle();
  // 艺人多时 chip 会带计数(`进入全部(8)`), 且它在横向横条末尾 —— 横条是懒构建的
  // ListView, 屏幕外根本没建, 所以先按前缀找, 找不到就把横条拖到末尾。
  final entry = find.textContaining('进入全部');
  if (entry.evaluate().isEmpty) {
    final strip = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
        )
        .first;
    await tester.dragUntilVisible(entry, strip, const Offset(-160, 0));
    await tester.pumpAndSettle();
  }
  await tester.tap(entry.first);
  await tester.pumpAndSettle();
}

void main() {
  group('楼层面板: 内容驱动, 比例上限仍是 0.6 屏高', () {
    testWidgets('2 条回复 = 53 + 16 + 2×64 + 60 = 257(旧 0.6 屏高 = 478.2)', (
      tester,
    ) async {
      await _openRepliesSheet(tester, [
        _comment(2, '第一条回复'),
        _comment(3, '第二条回复'),
      ]);

      expect(
        _panelHeight(tester, '_RepliesSheet'),
        closeTo(257, 0.5),
        reason: '标题 53 + 列表 padding 16 + 2 × 64 + 输入框 60',
      );
      expect(
        _panelHeight(tester, '_RepliesSheet'),
        lessThanOrEqualTo(_phone.height * 0.6 - 200),
        reason: '短楼层必须明显比旧的 0.6 屏高(478.2)矮',
      );

      // 输入框仍贴在面板底部, 两条回复都在输入框上方(没有被滚进输入框里)
      final panel = _panelRect(tester, '_RepliesSheet');
      final composerTop = tester.getRect(find.byType(TextField)).top;
      expect(
        tester.getRect(find.byType(TextField)).bottom,
        lessThanOrEqualTo(panel.bottom + 0.5),
      );
      expect(tester.getRect(find.text('第二条回复')).bottom, lessThan(composerTop));
      expect(tester.takeException(), isNull);
    });

    testWidgets('20 条回复: 内容超过比例上限 ⇒ 仍等于 0.6 屏高 = 478.2', (tester) async {
      await _openRepliesSheet(tester, [
        for (var i = 2; i <= 21; i++) _comment(i, '回复$i'),
      ]);

      expect(_panelHeight(tester, '_RepliesSheet'), closeTo(478.2, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('没有回复: 由 240 的下限兜住(空态不被压成一条缝)', (tester) async {
      await _openRepliesSheet(tester, const []);

      expect(_panelHeight(tester, '_RepliesSheet'), closeTo(240, 0.5));
      expect(find.text('还没有回复'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('相似歌曲面板: 内容驱动, 比例上限仍是 0.8 屏高', () {
    setUp(() => installPlaybackSpy((_, _) {}));
    tearDown(resetPlaybackSpy);

    testWidgets('4 首 + 无相似歌单 = 53 + 16 + 4×56 = 293(旧 0.8 屏高 = 637.6)', (
      tester,
    ) async {
      await _openSimilarSheet(tester, songs: 4, playlists: 0);

      expect(_panelHeight(tester, '_SimilarSheet'), closeTo(293, 0.5));
      expect(
        _panelHeight(tester, '_SimilarSheet'),
        lessThanOrEqualTo(_phone.height * 0.8 - 300),
        reason: '短结果的 5~10 条场景必须明显比旧的 0.8 屏高(637.6)矮',
      );
      // 最后一条相似歌曲仍在面板内(内容高算得够)
      expect(
        tester.getRect(find.text('相似5')).bottom,
        lessThanOrEqualTo(_panelRect(tester, '_SimilarSheet').bottom),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('30 首: 内容超过比例上限 ⇒ 仍等于 0.8 屏高 = 637.6', (tester) async {
      await _openSimilarSheet(tester, songs: 30, playlists: 0);

      expect(_panelHeight(tester, '_SimilarSheet'), closeTo(637.6, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('2 首 + 1 个相似歌单 = 53 + 16 + 2×56 + 24 + 26 + 139 = 370', (
      tester,
    ) async {
      await _openSimilarSheet(tester, songs: 2, playlists: 1);

      // 歌单条高 = coverCardStripHeight(cover: 100, lines: [(11, 2)]) = 100 + 4 + 2 + 11×1.5×2 = 139
      expect(_panelHeight(tester, '_SimilarSheet'), closeTo(370, 0.5));
      expect(find.text('相似歌单1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('全部艺人面板: 内容驱动, 比例上限仍是 0.75 屏高', () {
    // 搜索字段行 = `rowExtent(40) + 12` = 52(1.0 字号, 本次实测), 比原来的 434 多这一行:
    // 53 = 标题区, 16 = 列表底部 padding, 52 = 搜索字段行,
    // 56+1 = 「全部动态」行(单行 ListTile, 2026-12-11 删了副标题)+ 分割线,
    // 32+2×72 = 本页艺人区块, 24+20+72 = 已关注区块。
    testWidgets(
      '2 位本页 + 1 位已关注 = 53+52(搜索字段行)+16+56+1 + 32+2×72 + 24+20+72 = 470',
      (tester) async {
        await _openAllArtistsSheet(tester, authors: 2, others: 1);

        expect(
          _panelHeight(tester, '_AllArtistsSheet'),
          closeTo(470, 0.5),
          reason: '固定区 + 搜索字段行 + 全部动态行(单行) + 本页艺人区块 + 已关注区块',
        );
        expect(
          _panelHeight(tester, '_AllArtistsSheet'),
          lessThanOrEqualTo(_phone.height * 0.75 - 100),
          reason: '艺人少时必须明显比旧的 0.75 屏高(597.75)矮',
        );
        // 已关注那一位(列表最后一行)仍在面板内
        expect(
          tester.getRect(find.text('已关注1')).bottom,
          lessThanOrEqualTo(_panelRect(tester, '_AllArtistsSheet').bottom),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('8 位本页 + 1 位已关注: 内容超过比例上限 ⇒ 仍等于 0.75 屏高 = 597.75', (
      tester,
    ) async {
      await _openAllArtistsSheet(tester, authors: 8, others: 1);

      expect(_panelHeight(tester, '_AllArtistsSheet'), closeTo(597.75, 0.5));
      expect(tester.takeException(), isNull);
    });
  });
}
