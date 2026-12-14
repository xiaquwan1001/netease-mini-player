// 夹具四象限: 3 个骨架页 × (insets 0|37) × (字号 1.0|1.625)。
//
// 为什么需要 —— 回归考古 A 类(.pi/plans/golden-line-20261213/REGRESSION-ARCHAEOLOGY.md):
//   §3 艺人页 tab 头空白 = 状态栏 inset 被吃两次(pinned SliverAppBar 一次, 内层
//   `ListView` 由 `ScrollView.buildSlivers` 又补一次), 而当时的夹具 `padding = 0`,
//   把触发条件抹掉了。§6 同构: golden 夹具字体只挂 theme, 字号恒 1.0。
//   本文件的判据不是「不崩」, 而是**正向几何**(dp, dpr = 1.0):
//     1) 头部工具栏顶到屏幕顶 == insets.top(±1) —— 状态栏 inset 只被算一次;
//     2) 头部固定区下沿 → 首个内容元素上沿的间距**不随 inset 变化**(±1) ——
//        内容层不能把状态栏再吃一遍(就是 §3 那条空白的判据);
//     3) 1.625 组: 首个主要文本的高度必须 > 1.0 组 —— 字号真的沿 MediaQuery 生效。
//   每组另断 `takeException()` 为 null(overflow/断言都不能被夹具吞掉)。
//
// 阴性对照(实测, 非推测) —— 哪条在旧状态下红:
//   · 旧码 = fa2e18d(v0.49.4)之前: profile_scaffold 的 TabBarView body 里没有
//     `MediaQuery.removePadding(removeTop: true)`。把那一行临时删掉再跑本文件
//     (跑完还原, 产品代码零改动), 结果:
//       - 红 2/12 = 「艺人页: insets=37 字号=1.0」与「艺人页: insets=37 字号=1.625」,
//         红在第 2 条判据: contentGap 12 → 49 / 7 → 44, **正好 +37**(状态栏没被
//         removePadding 去掉, 被算了两次);
//       - 其余 10 组(含全部 insets=0 组, 以及歌单/专辑两页)保持绿 —— 那时状态栏
//         只被算一次, 断言本来就该绿。
//   · 字号判据的阴性对照: 把 pumpScaffold 的 `TextScaler.linear(textScaler)` 换成
//     `TextScaler.noScaling` 再跑, 红 6/12 = 三个页面的「字号=1.625」组, 红在
//     mainTextHeight 与 1.0 组相等(艺人 24 / 歌单 32 / 专辑 28) —— 说明第 3 条判据
//     真的盯着字号链路, 不是自证。
//   · 「inset 只算一次」这条对 0 组同样有牙齿: 若页面把 inset 忽略(头部贴 0)或算两次
//     (74), `headerTop == insets.top` 立刻红 —— 不必等第二次回归。
//   注: 上面两次阴性对照都是临时改动 → 跑 → 还原, 交付时 ui/lib 零改动(gate.sh 会核)。
//
// 三页的取值口径(都是页面自己已有的注入点/命令式入口, 零网络):
//   · 艺人页 ArtistDetailPage: loader 全注入(与 artist_page_tabs_test 同一套假数据);
//   · 专辑页 AlbumPreviewPage: 公开类 + load/setSubscribed 注入;
//   · 歌单详情: 页面私有且直连 FFI(_PlaylistDetailPage), 只能走 showPlaylistDetail
//     + RustLib.initMock 垫最小数据面(与 golden_pages_test 的 _GoldenRustApi 同法)。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart';
import 'package:minincm/src/artist_page.dart';
import 'package:minincm/src/detail/playlist_detail_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart' show RustLib, RustLibApi;
import 'package:minincm/src/song_tile.dart' show SongRow;

import 'support/fakes.dart';
import 'support/pump_scaffold.dart';

// ---------------------------------------------------------------- 假数据

/// 共享工厂 + 艺人页口径: id 从 1000 起, 名字带序号。
rust.SongDto _song(int i, {String name = '歌曲'}) => fakeSong(
  id: 1000 + i,
  name: '$name$i',
  artist: '周杰伦',
  artistId: 6452,
  album: '叶惠美',
  albumId: 9,
  durationMs: 200000,
);

rust.ArtistDetailDto _artistDetail() => rust.ArtistDetailDto(
  id: BigInt.from(6452),
  name: '周杰伦',
  avatarUrl: null,
  coverUrl: null,
  alias: const <String>[],
  briefDesc: '简介',
  albumCount: BigInt.from(1),
  musicCount: BigInt.from(3),
  fansCount: BigInt.zero,
  followed: false,
  // 动态/相似艺人都给空: 不注入时会打真实 rust API
  userId: null,
  eventCount: BigInt.zero,
  songs: <rust.SongDto>[_song(0), _song(1), _song(2)],
  albums: const <rust.AlbumBrief>[],
);

rust.AlbumDetailDto _albumDetail() => rust.AlbumDetailDto(
  id: BigInt.from(9),
  name: '叶惠美',
  coverUrl: null,
  artist: '周杰伦',
  description: '经典专辑',
  songs: <rust.SongDto>[
    _song(1, name: '以父之名'),
    _song(2, name: '晴天'),
  ],
);

/// 歌单详情只有命令式入口且数据直连 FFI, 垫最小数据面(与 playlist_detail_test 同形)。
class _FakePlaylistApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('四象限未覆盖 ${invocation.memberName}');

  @override
  Future<BigInt> crateApiSocialMyUid() async => BigInt.from(1822714196);

  @override
  Future<rust.PlaylistDetail> crateApiDetailPlaylistDetail({
    required BigInt playlistId,
  }) async => rust.PlaylistDetail(
    id: BigInt.from(24381616),
    name: '华语流行精选',
    coverUrl: null,
    description: '每日更新的华语流行精选。',
    creatorName: '云音乐编辑部',
    creatorId: BigInt.from(999999999),
    trackCount: BigInt.from(12),
    playCount: BigInt.from(128000),
    subscribed: true,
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
    final ordered = <rust.SongDto>[
      for (var i = 1; i <= 12; i++) fakeSong(id: 500 + i, name: '华语热歌$i'),
    ];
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
    resourceId: BigInt.from(24381616),
    commentCount: BigInt.zero,
    commentCountDesc: '0',
    shareCount: BigInt.zero,
    likedCount: BigInt.zero,
    liked: false,
    musicianSaidCount: BigInt.zero,
    commentUpgraded: false,
  );
}

/// 首帧后 push 歌单详情 —— 与真实入口一致(页面画在 Navigator 里, 拿得到返回键)。
class _PlaylistRouteHost extends StatefulWidget {
  const _PlaylistRouteHost();

  @override
  State<_PlaylistRouteHost> createState() => _PlaylistRouteHostState();
}

class _PlaylistRouteHostState extends State<_PlaylistRouteHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        showPlaylistDetail(
          context,
          playlistId: BigInt.from(24381616),
          name: '华语流行精选',
          loggedIn: true,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: SizedBox.shrink());
}

// ---------------------------------------------------------------- 实测几何

/// 一页在某组 (insets, textScaler) 下的实测值。全部单位 = dp(dpr 固定 1.0)。
class _Snapshot {
  const _Snapshot({
    required this.exception,
    required this.headerTop,
    required this.contentGap,
    required this.mainTextHeight,
  });

  /// `takeException()` 的结果(overflow / 断言)。
  final Object? exception;

  /// 头部第一个可见元素(工具栏那一行)到屏幕顶的距离。
  final double headerTop;

  /// 头部固定区下沿 → 首个内容元素上沿。
  final double contentGap;

  /// 首个主要文本(页面标题/名称)的高度。
  final double mainTextHeight;
}

/// 艺人页: 头部 = pinned SliverAppBar 里的工具栏; 内容 = 「全部歌曲」tab 里
/// 「共 N 首」与第一条曲目行之间的间距。
///
/// 为什么量这一条: §3 的空白就出在这里 —— 该 tab 的列表体(`PagedListView`)自己
/// 不传 padding, 由 `ScrollView.buildSlivers` 按 `MediaQuery.padding.top` 补一次,
/// 而 pinned SliverAppBar 已经吃过一次。首个 tab(推荐单曲)的 ListView 传了显式
/// padding, 反而不触发, 所以必须先切到「全部歌曲」。
Future<_Snapshot> _measureArtist(
  WidgetTester tester, {
  required EdgeInsets insets,
  required double textScaler,
}) async {
  await pumpScaffold(
    tester,
    ArtistDetailPage(
      // 每次 pump 换 key: 同一 tester 复用 State 会让 MV 探测等易变状态残留
      key: ValueKey<String>('artist-quadrant-${insets.top}-$textScaler'),
      artistId: BigInt.from(6452),
      name: '周杰伦',
      loadArtist: (_) async => _artistDetail(),
      loadSongsPage: (_, _) async => rust.ArtistSongPageDto(
        songs: <rust.SongDto>[_song(0), _song(1), _song(2)],
        hasMore: false,
      ),
      loadMvsPage: (_, _) async =>
          const rust.ArtistMvPageDto(mvs: [], hasMore: false),
      loadDynamics: (_) async => const <rust.FeedEventDto>[],
    ),
    insets: insets,
    textScaler: textScaler,
  );
  await tester.tap(find.text('全部歌曲'));
  await pumpFrames(tester);
  final exception = tester.takeException();
  final toolbar = tester.getRect(find.byType(NavigationToolbar).first);
  final counter = tester.getRect(find.text('共 3 首'));
  final firstRow = tester.getRect(find.byType(SongRow).first);
  return _Snapshot(
    exception: exception,
    headerTop: toolbar.top,
    contentGap: firstRow.top - counter.bottom,
    mainTextHeight: tester.getSize(find.text('周杰伦').first).height,
  );
}

/// 歌单详情: 头部 = AppBar 里的工具栏; 内容 = 头部卡片的歌单名(第一个内容元素)。
Future<_Snapshot> _measurePlaylist(
  WidgetTester tester, {
  required EdgeInsets insets,
  required double textScaler,
}) async {
  await pumpScaffold(
    tester,
    const _PlaylistRouteHost(),
    insets: insets,
    textScaler: textScaler,
  );
  // 路由转场 300ms + 详情/曲目两次假 future 落位
  await pumpFrames(tester);
  final exception = tester.takeException();
  final appBar = tester.getRect(find.byType(AppBar).first);
  final toolbar = tester.getRect(find.byType(NavigationToolbar).first);
  final title = tester.getRect(find.text('华语流行精选').first);
  return _Snapshot(
    exception: exception,
    headerTop: toolbar.top,
    contentGap: title.top - appBar.bottom,
    mainTextHeight: title.height,
  );
}

/// 专辑页: 头部 = AppBar 里的工具栏; 内容 = 头部卡片之下的第一条曲目行。
Future<_Snapshot> _measureAlbum(
  WidgetTester tester, {
  required EdgeInsets insets,
  required double textScaler,
}) async {
  await pumpScaffold(
    tester,
    AlbumPreviewPage(
      key: ValueKey<String>('album-quadrant-${insets.top}-$textScaler'),
      albumId: BigInt.from(9),
      albumName: '叶惠美',
      coverUrl: null,
      load: (_) async => _albumDetail(),
      initiallySubscribed: false,
      setSubscribed: (_, _) async => true,
    ),
    insets: insets,
    textScaler: textScaler,
  );
  final exception = tester.takeException();
  final appBar = tester.getRect(find.byType(AppBar).first);
  final toolbar = tester.getRect(find.byType(NavigationToolbar).first);
  return _Snapshot(
    exception: exception,
    headerTop: toolbar.top,
    contentGap: tester.getRect(find.byType(SongRow).first).top - appBar.bottom,
    // AppBar 标题是页面里第一个主要文本(头部卡片里的专辑名不可靠: 长名会省略号)
    mainTextHeight: tester.getSize(find.text('叶惠美').first).height,
  );
}

class _Page {
  const _Page(this.name, this.measure);

  final String name;
  final Future<_Snapshot> Function(
    WidgetTester tester, {
    required EdgeInsets insets,
    required double textScaler,
  })
  measure;
}

const _Page _artistPage = _Page('艺人页', _measureArtist);
const _Page _playlistPage = _Page('歌单详情', _measurePlaylist);
const _Page _albumPage = _Page('专辑页', _measureAlbum);

/// 状态栏口径取 37: `artist_page_tabs_test` 与真机(Pixel 系列 411dp 宽 / 37dp 状态栏)
/// 都用这个值, 与 bottom inset 无关。
///
/// 四组 = insets {0, 37} × 字号 {1.0, 1.625}; 1.625 对齐 narrow_width_audit_test 的
/// 「最严字号」(vivo 真机 1.25 与系统最大字号的交集口径)。
const EdgeInsets _noInset = EdgeInsets.zero;
const EdgeInsets _statusBarOnly = EdgeInsets.only(top: 37);
const double _normalScale = 1.0;
const double _largeScale = 1.625;

void main() {
  setUpAll(() => RustLib.initMock(api: _FakePlaylistApi()));

  // 3 个骨架页 × 4 组组合, 每组一个独立用例(失败时一眼看出是哪组/哪页)。
  testWidgets(
    '艺人页: insets=0 字号=1.0',
    (t) => _quadrant(t, _artistPage, _noInset, _normalScale),
  );
  testWidgets(
    '艺人页: insets=0 字号=1.625',
    (t) => _quadrant(t, _artistPage, _noInset, _largeScale),
  );
  testWidgets(
    '艺人页: insets=37 字号=1.0',
    (t) => _quadrant(t, _artistPage, _statusBarOnly, _normalScale),
  );
  testWidgets(
    '艺人页: insets=37 字号=1.625',
    (t) => _quadrant(t, _artistPage, _statusBarOnly, _largeScale),
  );
  testWidgets(
    '歌单详情: insets=0 字号=1.0',
    (t) => _quadrant(t, _playlistPage, _noInset, _normalScale),
  );
  testWidgets(
    '歌单详情: insets=0 字号=1.625',
    (t) => _quadrant(t, _playlistPage, _noInset, _largeScale),
  );
  testWidgets(
    '歌单详情: insets=37 字号=1.0',
    (t) => _quadrant(t, _playlistPage, _statusBarOnly, _normalScale),
  );
  testWidgets(
    '歌单详情: insets=37 字号=1.625',
    (t) => _quadrant(t, _playlistPage, _statusBarOnly, _largeScale),
  );
  testWidgets(
    '专辑页: insets=0 字号=1.0',
    (t) => _quadrant(t, _albumPage, _noInset, _normalScale),
  );
  testWidgets(
    '专辑页: insets=0 字号=1.625',
    (t) => _quadrant(t, _albumPage, _noInset, _largeScale),
  );
  testWidgets(
    '专辑页: insets=37 字号=1.0',
    (t) => _quadrant(t, _albumPage, _statusBarOnly, _normalScale),
  );
  testWidgets(
    '专辑页: insets=37 字号=1.625',
    (t) => _quadrant(t, _albumPage, _statusBarOnly, _largeScale),
  );
}

/// 一组 (page, insets, textScaler) 的完整判据: inset 只算一次 + 内容不重复吃 inset
/// + 1.625 字号真的生效。
Future<void> _quadrant(
  WidgetTester tester,
  _Page page,
  EdgeInsets insets,
  double textScaler,
) async {
  // 对照组 = 同一字号、inset 归零(间距这类几何随字号变, 所以按字号配对);
  // 字号对照组 = 同一 inset、字号 1.0。同一页面在同一 tester 上各渲染一遍。
  final control = await page.measure(
    tester,
    insets: EdgeInsets.zero,
    textScaler: textScaler,
  );
  final subject = await page.measure(
    tester,
    insets: insets,
    textScaler: textScaler,
  );

  expect(subject.exception, isNull, reason: '${page.name} 渲染抛异常(溢出/断言)');
  expect(control.exception, isNull, reason: '${page.name} 对照组渲染抛异常');
  expect(
    subject.headerTop,
    closeTo(insets.top, 1),
    reason:
        '头部第一个可见元素到屏幕顶应正好是 insets.top —— '
        '0 = 状态栏被忽略, 2×37 = 被算两次(§11 底栏/艺人页同族回归)',
  );
  expect(
    subject.headerTop - control.headerTop,
    closeTo(insets.top, 1),
    reason: 'inset 只允许把头部整体推移一次',
  );
  expect(
    subject.contentGap,
    closeTo(control.contentGap, 1),
    reason:
        '头部固定区与首个内容元素的间距不得随 inset 变化 —— '
        '变化量就是「多出来的那条状态栏高的空白」(§3 艺人页 tab 头)',
  );
  if (textScaler != 1.0) {
    final unitScale = await page.measure(
      tester,
      insets: insets,
      textScaler: 1.0,
    );
    expect(
      subject.mainTextHeight,
      greaterThan(unitScale.mainTextHeight),
      reason: '1.625 字号必须沿 MediaQuery 作用到首个主要文本(§6: 只挂 theme 不够)',
    );
  }
}
