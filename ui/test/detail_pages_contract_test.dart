// 详情页族(专辑 / 歌单 / 播客)横向一致性契约(2026-12 多次"改一处漏一处"回归)。
//
// 反复出现的症状:
//   · 2026-12-13 专辑页头部/主行动区不随滚动滚走(歌单/播客滚走) —— 接线不统一;
//   · 2026-12-02 主行动区三键折成两行、窄屏/大字号溢出;
//   · 2026-12-09 AppBar 动作收敛前 300dp 被挤到只剩 4dp。
//
// 现有各页测试分别锁了单页行为, 这里用**同一张参数化表**对三页跑同一组判据:
// 新增详情页或改动 PlaylistActionRow / 页面 sliver 结构时, 任何一个掉队都直接红。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart' show showAlbumPreview;
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/detail/playlist_detail_parts.dart'
    show PlaylistActionRow;
import 'package:minincm/src/detail/podcast_detail_page.dart';
import 'package:minincm/src/layout.dart' show ContentWidthLimit;
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;

import 'support/clipboard.dart';
import 'support/fakes.dart';

const int _count = 30;
final BigInt _playlistId = BigInt.from(24381616);
final BigInt _radioId = BigInt.from(42666);
final BigInt _albumId = BigInt.from(9);

rust.PodcastRadio get _radio => fakeRadio(
  id: 42666,
  name: '硬地电台',
  description: '独立音乐人的访谈与现场。',
  djName: '主播小林',
  programCount: _count,
);

List<rust.PodcastProgramDto> _programs() => [
  for (var i = 1; i <= _count; i++)
    rust.PodcastProgramDto(
      id: BigInt.from(900 + i),
      name: '第 $i 期 · 独立音乐现场',
      coverUrl: null,
      durationMs: BigInt.from(1800000),
      djName: '主播小林',
      radioId: _radioId,
      radioName: '硬地电台',
      description: '本期聊独立音乐。',
      song: fakeSong(id: 700 + i, name: '第 $i 期 · 独立音乐现场'),
    ),
];

class _DetailApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('详情页族契约测试未覆盖 ${invocation.memberName}');

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.from(42);

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: _playlistId,
    name: '华语流行精选',
    coverUrl: null,
    description: '每日更新的华语流行精选。',
    creatorName: '云音乐编辑部',
    creatorId: BigInt.from(999999999),
    trackCount: BigInt.from(_count),
    playCount: BigInt.from(128000),
    subscribed: false,
    subscribedCount: BigInt.from(52000),
    shareCount: BigInt.from(340),
    commentCount: BigInt.from(88),
    tags: const <String>['华语', '流行'],
  );

  @override
  Future<rust.PlaylistSongPageDto> crateApiLibraryPlaylistSongsPage({
    required BigInt playlistId,
    required int offset,
    required int limit,
    required bool descending,
  }) async {
    final all = <rust.SongDto>[
      for (var i = 1; i <= _count; i++)
        fakeSong(id: 500 + i, name: '华语热歌$i', artist: '周杰伦'),
    ];
    final ordered = descending ? all.reversed.toList() : all;
    final end = (offset + limit).clamp(0, ordered.length);
    return rust.PlaylistSongPageDto(
      songs: offset >= ordered.length
          ? const <rust.SongDto>[]
          : ordered.sublist(offset, end),
      offset: offset,
      total: ordered.length,
      hasMore: end < ordered.length,
      missing: 0,
    );
  }

  @override
  Future<bool> crateApiDetailSetPlaylistSubscribed({
    required BigInt playlistId,
    required bool subscribed,
  }) async => true;

  @override
  Future<List<rust.PodcastProgramDto>> crateApiPodcastPodcastProgramsOrdered({
    required BigInt radioId,
    required int limit,
    required int offset,
    required bool ascending,
  }) async {
    final all = _programs();
    final ordered = ascending ? all.reversed.toList() : all;
    final end = (offset + limit).clamp(0, ordered.length);
    return offset >= ordered.length
        ? const <rust.PodcastProgramDto>[]
        : ordered.sublist(offset, end);
  }

  @override
  Future<rust.PodcastProgramDto> crateApiPodcastPodcastProgram({
    required BigInt programId,
  }) async => _programs().firstWhere(
    (p) => p.id == programId,
    orElse: () => _programs().first,
  );

  @override
  Future<rust.CommentPage> crateApiDetailComments({
    required String kind,
    required BigInt resourceId,
    required int limit,
    required int offset,
  }) async => rust.CommentPage(
    threadId: 'A_PL_0_24381616',
    comments: const <rust.Comment>[],
    total: BigInt.zero,
    hasMore: false,
  );

  @override
  Future<rust.CommentStats> crateApiDetailCommentStats({
    required String threadId,
  }) async => rust.CommentStats(
    threadId: threadId,
    resourceId: _playlistId,
    commentCount: BigInt.from(88),
    commentCountDesc: '88',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

class _PageSpec {
  const _PageSpec({
    required this.name,
    required this.title,
    required this.copyLabel,
    required this.open,
    required this.appBarIconButtons,
    required this.hasCommentAction,
  });

  final String name;
  final String title;
  final String copyLabel;
  final void Function(BuildContext context) open;
  final int appBarIconButtons;
  final bool hasCommentAction;
}

final List<_PageSpec> _pages = <_PageSpec>[
  _PageSpec(
    name: '专辑详情',
    title: '叶惠美',
    copyLabel: '复制专辑名',
    open: (context) => unawaited(
      showAlbumPreview(
        context,
        albumId: _albumId,
        albumName: '加载前的专辑名',
        loadAlbum: (_) async => rust.AlbumDetailDto(
          id: _albumId,
          name: '叶惠美',
          coverUrl: null,
          artist: '周杰伦',
          description: '经典专辑',
          songs: [
            for (var i = 1; i <= _count; i++)
              fakeSong(id: i, name: '曲目$i', artist: '周杰伦', album: '叶惠美'),
          ],
        ),
        setSubscribed: (_, _) async => true,
      ),
    ),
    // AppBar = 返回键 + 更多▾
    appBarIconButtons: 2,
    hasCommentAction: false,
  ),
  _PageSpec(
    name: '歌单详情',
    title: '华语流行精选',
    copyLabel: '复制歌单名',
    open: (context) => unawaited(
      showPlaylistDetail(
        context,
        playlistId: _playlistId,
        name: '加载前的歌单名',
        loggedIn: true,
      ),
    ),
    // AppBar = 返回键 + 评论 + 更多▾
    appBarIconButtons: 3,
    hasCommentAction: true,
  ),
  _PageSpec(
    name: '播客详情',
    title: '硬地电台',
    copyLabel: '复制播客名',
    open: (context) => unawaited(
      showPodcastDetail(
        context,
        radio: fakeRadio(id: 42666, name: '加载前的播客名'),
        loadRadioDetail: (_) async => _radio,
      ),
    ),
    // AppBar = 返回键 + 评论 + 更多▾
    appBarIconButtons: 3,
    hasCommentAction: true,
  ),
];

Future<void> _pumpPage(
  WidgetTester tester,
  _PageSpec spec,
  Size size, {
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) =>
          ContentWidthLimit(child: child ?? const SizedBox.shrink()),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => spec.open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  // 路由转场 300ms + 页面两三次假 future 落位
  for (var i = 0; i < 24; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(() => RustLib.initMock(api: _DetailApi()));

  for (final spec in _pages) {
    testWidgets('${spec.name}: 长按标题和更多菜单都复制加载后的名称', (tester) async {
      final writes = trackClipboard(tester);
      await _pumpPage(tester, spec, const Size(360, 800));
      await tester.longPress(find.text(spec.title));
      await tester.pumpAndSettle();
      expect(writes, [spec.title]);
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('分享'), findsOneWidget);
      await tester.tap(find.text(spec.copyLabel));
      await tester.pumpAndSettle();
      expect(writes, [spec.title, spec.title]);
      expect(find.text('复制链接'), findsNothing);
    });
  }

  // 反复出现的窄屏/大字号回归: 300dp @1.25/@1.625 下主行动区必须仍是
  // 「播放/随机/收藏」三短文案同一行、不出屏, AppBar 动作数有上界。
  testWidgets('三页族: 300dp @1.25/@1.625 主行动区短文案三键一行、AppBar 动作有界', (
    tester,
  ) async {
    for (final spec in _pages) {
      for (final scale in const [1.25, 1.625]) {
        final tag = '${spec.name} 300dp s=$scale';
        await _pumpPage(tester, spec, const Size(300, 640), textScale: scale);

        expect(tester.takeException(), isNull, reason: tag);
        expect(find.byType(PlaylistActionRow), findsOneWidget, reason: tag);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(IconButton),
          ),
          findsNWidgets(spec.appBarIconButtons),
          reason: '$tag AppBar 动作数被固定(返回键 + 评论/更多)',
        );
        if (spec.hasCommentAction) {
          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byIcon(Icons.mode_comment_outlined),
            ),
            findsOneWidget,
            reason: '$tag AppBar 仍有评论入口',
          );
        }

        // 短文案模式(窄屏或字号放大): 三键同一行、不出屏, 完整文案留在 tooltip
        for (final short in const ['播放', '随机', '收藏']) {
          expect(find.text(short), findsOneWidget, reason: '$tag 缺短文案「$short」');
          expect(
            tester.getRect(find.text(short)).right,
            lessThanOrEqualTo(300),
            reason: '$tag 「$short」不出屏',
          );
        }
        final centers = [
          for (final short in const ['播放', '随机', '收藏'])
            tester.getCenter(find.text(short)).dy,
        ];
        expect(centers.toSet().length, 1, reason: '$tag 三键同一行: $centers');
        for (final full in const ['播放全部', '随机播放']) {
          expect(find.text(full), findsNothing, reason: '$tag 短文案模式下不显示长文案');
          expect(
            find.byTooltip(full),
            findsOneWidget,
            reason: '$tag 长文案留在 tooltip',
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }
  });

  // 2026-12-13 用户反馈: 播客/歌单头部随滚动滚走而专辑没有(接线不统一回归)。
  // 契约: 三页都是单一滚动区, 头部与主行动区一起随滚动离开视口, 滚回恢复;
  // 固定不动的是 AppBar(只留少量动作)。
  testWidgets('三页族: 单一滚动区, 下滑头部与主行动区一起滚走、AppBar 常驻, 滚回恢复', (tester) async {
    for (final spec in _pages) {
      final tag = spec.name;
      await _pumpPage(tester, spec, const Size(360, 800));

      expect(
        find.byType(CustomScrollView),
        findsOneWidget,
        reason: '$tag 单一整页滚动区',
      );
      expect(find.byType(PlaylistActionRow), findsOneWidget, reason: tag);
      final actionTop0 = tester.getTopLeft(find.byType(PlaylistActionRow)).dy;
      expect(actionTop0, greaterThanOrEqualTo(0), reason: '$tag 主行动区首屏可见');

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(
        find.byType(PlaylistActionRow),
        findsNothing,
        reason: '$tag 下滑后主行动区必须滚出视口(不能常驻固定高)',
      );
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byTooltip('更多'),
        ),
        findsOneWidget,
        reason: '$tag 下滑后 AppBar 更多▾ 仍在',
      );
      if (spec.hasCommentAction) {
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byIcon(Icons.mode_comment_outlined),
          ),
          findsOneWidget,
          reason: '$tag 下滑后 AppBar 评论入口仍在',
        );
      }

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 700));
      await tester.pumpAndSettle();
      expect(
        find.byType(PlaylistActionRow),
        findsOneWidget,
        reason: '$tag 滚回顶部恢复',
      );
      expect(
        tester.getTopLeft(find.byType(PlaylistActionRow)).dy,
        moreOrLessEquals(actionTop0, epsilon: 1),
        reason: '$tag 滚回后主行动区回原位',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
