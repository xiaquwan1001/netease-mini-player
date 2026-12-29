// 批次 C: 信息架构重排(设置瘦身 / 账号入口 3→1 / 推荐页 8→5 /
// 专辑 Dialog→全页 / 日推·最近听过 sheet→全页)的可达性回归。
// 每项被搬动/合并的功能至少一条「仍然可达」断言。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/album_preview.dart';
import 'package:minincm/src/discover.dart';
import 'package:minincm/src/mine_view.dart';
import 'package:minincm/src/profile_header.dart';
import 'package:minincm/src/recommend_view.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';
import 'package:minincm/src/settings_account_page.dart';
import 'package:minincm/src/settings_view.dart';

import 'support/fakes.dart';
import 'support/playback_spy.dart';

/// 只覆盖测试里会碰到的 FFI 方法(歌单广场一进去就拉分类), 其余 noSuchMethod。
class _FakeRustApi implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<List<rust.PlaylistCategory>>
  crateApiDiscoverPlaylistCategories() async => const [];

  @override
  Future<List<rust.Playlist>> crateApiDiscoverPlaylistsByCategory({
    required String cat,
    required int limit,
    required int offset,
  }) async => const [];

  @override
  Future<List<rust.Playlist>> crateApiDiscoverHighQualityPlaylists({
    required String cat,
    required int limit,
  }) async => const [];
}

rust.InitInfo info({bool loggedIn = true}) => rust.InitInfo(
  dataDir: '/tmp/minincm',
  deviceId: 'dev-1',
  loggedIn: loggedIn,
  vip: false,
  providers: const [],
);

rust.AccountDto account(int id, String nickname, {bool active = false}) =>
    rust.AccountDto(
      userId: BigInt.from(id),
      nickname: nickname,
      active: active,
      vip: false,
    );

// 共享工厂 + 本文件特有默认值(albumId=9), 命名参数覆盖而不是再抄一份字面量。
rust.SongDto song(int id, String name) =>
    fakeSong(id: id, name: name, albumId: 9);

Widget host(Widget child) => MaterialApp(
  home: Scaffold(body: Builder(builder: (_) => child)),
);

Widget pushHost(String label, VoidCallback onTap) => MaterialApp(
  home: Scaffold(
    body: Builder(
      builder: (ctx) => TextButton(onPressed: onTap, child: Text(label)),
    ),
  ),
);

void big(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1200, 3200);
  addTearDown(tester.view.reset);
}

void narrow(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  // 高度沿用本文件 big() 的高画布惯例, 让所有区块都参与布局; 宽度压到 300dp。
  tester.view.physicalSize = const Size(300, 3200);
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _FakeRustApi());
  });

  // ---------------- 1) 设置瘦身 ----------------

  testWidgets('设置首页: 只剩主题入口(账号/播放/外观/系统/插件/数据/关于), 具体开关在二级页', (tester) async {
    big(tester);
    var accounts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsView(info: info(), onOpenAccounts: () => accounts++),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 2026-11 用户要求: 账号管理统一在设置里(「我的」页不再有账号控件)
    expect(find.text('账号与同步'), findsOneWidget);
    await tester.tap(find.text('账号与同步'));
    expect(accounts, 1);

    // 2026-11 用户反馈「设置页面内容很乱」: 首页只剩 7 个主题入口
    for (final entry in const [
      '播放与音质',
      '外观与布局',
      '通知与系统',
      '插件与音源',
      '数据与诊断',
      '关于',
    ]) {
      expect(find.text(entry), findsOneWidget, reason: '首页缺主题入口: $entry');
    }

    // 具体设置项不再平铺在首页(否则就是旧的"一页到底")
    expect(find.text('界面'), findsNothing);
    expect(find.text('通用'), findsNothing);
    expect(find.text('切到搜索时清空上次结果'), findsNothing);
    expect(find.text('取链音质'), findsNothing);
    expect(find.text('检查更新'), findsNothing);
    expect(find.text('每日推荐缓存'), findsNothing);

    // 仍不作为一级项出现(审查 P1-7.9 / P1-7.11)
    expect(find.text('账号'), findsNothing);
    expect(find.text('会员'), findsNothing);
    expect(find.text('诊断'), findsNothing);
    expect(find.text('Rust 通道自检'), findsNothing);
    expect(find.text('清空搜索历史'), findsNothing);
  });

  testWidgets('设置 → 数据与诊断: 二级页可达(自检/设备ID/数据目录/日推缓存)', (tester) async {
    big(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SettingsView(info: info())),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('数据与诊断'));
    await tester.pumpAndSettle();

    expect(find.text('Rust 通道自检'), findsOneWidget);
    expect(find.text('设备 ID'), findsOneWidget);
    expect(find.text('dev-1'), findsOneWidget);
    expect(find.text('数据目录'), findsOneWidget);
    expect(find.text('/tmp/minincm'), findsOneWidget);
    // 日推缓存也从设置首页并到了这里(2026-11 IA 重组)
    expect(find.text('每日推荐缓存'), findsOneWidget);
  });

  testWidgets('设置首页: 300dp + 1.25 不溢出', (tester) async {
    narrow(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(body: SettingsView(info: info())),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('外观与布局'), findsOneWidget);
    expect(find.text('数据与诊断'), findsOneWidget);
    expect(
      find.text('账号与同步'),
      findsNothing,
      reason: '未传 onOpenAccounts 时不显示该入口',
    );
  });

  testWidgets('专辑详情全页: 300dp + 1.25 不溢出', (tester) async {
    narrow(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.25)),
          child: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showAlbumPreview(
                  ctx,
                  albumId: BigInt.from(9),

                  loadAlbum: (_) async => rust.AlbumDetailDto(
                    id: BigInt.from(9),
                    name: '叶惠美',
                    coverUrl: null,
                    artist: '周杰伦',
                    description: '经典',
                    songs: [song(1, '以父之名'), song(2, '晴天')],
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('晴天'), findsOneWidget);
  });

  // ---------------- 2) 账号入口 3→1 + 会员搬到「我的」 ----------------

  testWidgets('我的页: 资料头是账号入口, 黑胶会员入口也可达', (tester) async {
    big(tester);
    var accounts = 0;
    var vip = 0;
    await tester.pumpWidget(
      host(
        MineView(
          loggedIn: true,
          onLogin: () {},
          onOpenAccounts: () => accounts++,
          onOpenVip: () => vip++,

          onOpenPlaylist: (_) {},
          onOpenPodcast: (_) {},
          onOpenAlbum: (_) {},
          onOpenRecent: () {},
          onOpenFollows: () async {},
          onOpenFolloweds: () async {},
          onOpenLiked: () {},
          loadLiked: () async => const [],
          loadPlaylists: () async => const [],
          loadPodcasts: () async => const [],
          loadAlbums: () async => const [],
          loadRecent: () async => const [],
          loadRanking: (_) async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 资料头整块点击 → 账号页(右上角药丸已删除, 避免与设置里的入口重复)
    expect(find.text('账号管理'), findsNothing);
    await tester.tap(find.byType(ProfileHeader));
    await tester.pumpAndSettle();
    expect(accounts, 1);

    // 会员是账号资产, 从设置搬到「我的」(审查 P1-7.9)
    await tester.tap(find.text('黑胶会员'));
    expect(vip, 1);
  });

  testWidgets('账号管理页: 账号簿/切换/忘记/添加/退出登录 全部可达(无会员重复栏)', (tester) async {
    big(tester);
    var logins = 0;
    var logouts = 0;
    rust.AccountDto? switched;
    rust.AccountDto? removed;
    await tester.pumpWidget(
      pushHost('open', () {
        showAccountPage(
          tester.element(find.text('open')),
          info: info(),
          usesLoginSheet: false,
          onLogin: () => logins++,
          onLogout: () async {
            logouts++;
            return true;
          },
          loadAccounts: () async => [
            account(1, '小明', active: true),
            account(2, '小红'),
          ],
          onSwitchAccount: (a) async {
            switched = a;
            return true;
          },
          onRemoveAccount: (a) async => removed = a,
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('账号管理'), findsOneWidget);
    // 会员/签到已经在「我的」页直接展示, 二级页不再重复一份
    expect(find.text('会员'), findsNothing);
    expect(find.text('黑胶会员'), findsNothing);

    // 账号簿: 切换
    await tester.tap(find.text('小红'));
    await tester.pumpAndSettle();
    expect(switched?.nickname, '小红');

    // 账号簿: 忘记
    await tester.tap(find.byTooltip('忘记这个账号').first);
    await tester.pumpAndSettle();
    expect(removed?.nickname, '小明');

    // 添加账号
    await tester.tap(find.text('添加账号'));
    expect(logins, 1);

    // 退出登录在账号页底部(原先在设置里, 审查 P1-7.10)
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(logouts, 1);
  });

  // ---------------- 3) 推荐页 8→5 ----------------

  Widget recommend({
    void Function()? onOpenNewRelease,
    void Function()? onOpenDaily,
  }) => host(
    RecommendView(
      loggedIn: true,
      loadDailySongs: () async => [song(1, '每日一歌')],
      loadDailyPlaylists: () async => const [],
      loadPodcasts: () async => const [],
      loadFm: () async => const [],
      loadStyles: () async => const [rust.StyleTag(id: '1009', name: '粤语流行')],
      loadNewSongs: () async => [song(30, '新歌速递一')],
      loadNewAlbums: () async => [
        rust.AlbumItem(
          id: BigInt.from(40),
          name: '新碟A',
          coverUrl: null,
          artist: '艺人',
          trackCount: BigInt.from(8),
        ),
      ],
      onOpenAlbum: (_) {},
      onOpenNewRelease: onOpenNewRelease,

      onOpenPlaylist: (_) {},
      onOpenPodcast: (_) {},
      onHeartMode: () {},
      onOpenDaily: onOpenDaily ?? () {},
    ),
  );

  testWidgets('推荐页: 平级区块 5 个(每日推荐/风格推荐/推荐歌单/新歌新碟/推荐播客)', (tester) async {
    big(tester);
    await tester.pumpWidget(recommend());
    await tester.pumpAndSettle();

    // 合并后的 5 个区块标题(快捷区是三张卡, 没有标题)
    expect(find.text('每日推荐'), findsOneWidget); // 只剩区块标题
    // 排行榜区块已按用户要求移到搜索页; 顶栏第一格 2026-11-20 起固定为
    // 「歌单广场」卡(原「自定义选择」已删除) ⇒ 页面里没有榜单区块。
    expect(find.text('排行榜'), findsNothing);
    expect(find.text('风格推荐'), findsOneWidget);
    expect(find.text('推荐歌单'), findsOneWidget);
    expect(find.text('新歌新碟'), findsOneWidget);
    expect(find.text('推荐播客'), findsOneWidget);

    // 被合并掉的两个区块标题不再单独作为区块存在
    expect(find.text('每日推荐歌曲'), findsNothing);
    // 歌单广场只剩顶栏快捷卡一处(游离按钮已提到 header; 「推荐歌单」的「全部」
    // 是同一个落地页, 但不是文字入口)
    expect(find.text('歌单广场'), findsOneWidget);

    // 新歌/新碟 降为同一区块内的两个小标题, 内容仍可达
    expect(find.text('新歌速递'), findsOneWidget);
    expect(find.text('新歌速递一'), findsOneWidget);
    expect(find.text('新碟上架'), findsOneWidget);
    expect(find.text('新碟A'), findsOneWidget);
  });

  testWidgets('推荐页: 排行榜搬走后风格推荐仍是独立区块, 且顺序稳定', (tester) async {
    big(tester);
    await tester.pumpWidget(recommend());
    await tester.pumpAndSettle();

    expect(find.text('风格推荐'), findsOneWidget);
    expect(find.text('粤语流行'), findsOneWidget);
    // 区块顺序: 每日推荐 → 风格推荐 → 推荐歌单
    final dailyDy = tester.getTopLeft(find.text('每日一歌')).dy;
    final styleDy = tester.getTopLeft(find.text('粤语流行')).dy;
    final playlistTitleDy = tester.getTopLeft(find.text('推荐歌单')).dy;
    expect(styleDy, greaterThan(dailyDy));
    expect(styleDy, lessThan(playlistTitleDy));
  });

  testWidgets('推荐页: 新歌新碟 合并后唯一的「全部」仍进分类页', (tester) async {
    big(tester);
    var more = 0;
    await tester.pumpWidget(recommend(onOpenNewRelease: () => more++));
    await tester.pumpAndSettle();

    // 4 个「全部」: 每日推荐 / 推荐歌单 / 新歌新碟 / 推荐播客(排行榜已搬走)
    expect(find.text('全部'), findsNWidgets(4));
    await tester.tap(find.text('全部').at(2));
    await tester.pumpAndSettle();
    expect(more, 1);
  });

  testWidgets('推荐页: 推荐歌单 标题右侧「全部」进歌单广场(原游离按钮的功能)', (tester) async {
    big(tester);
    await tester.pumpWidget(recommend());
    await tester.pumpAndSettle();

    await tester.tap(find.text('全部').at(1));
    await tester.pumpAndSettle();
    expect(find.text('歌单广场'), findsOneWidget);
  });

  // ---------------- 4) 专辑详情 Dialog → 全页 ----------------

  testWidgets('专辑详情是全页 Scaffold(可返回), 点曲目仍回调整张专辑', (tester) async {
    big(tester);
    List<rust.SongDto>? played;
    int? playedIndex;
    installPlaybackSpy((songs, index) {
      played = songs;
      playedIndex = index;
    });
    addTearDown(resetPlaybackSpy);
    await tester.pumpWidget(
      pushHost('open', () {
        showAlbumPreview(
          tester.element(find.text('open')),
          albumId: BigInt.from(9),

          loadAlbum: (_) async => rust.AlbumDetailDto(
            id: BigInt.from(9),
            name: '叶惠美',
            coverUrl: null,
            artist: '周杰伦',
            description: '经典',
            songs: [song(1, '以父之名'), song(2, '晴天')],
          ),
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 全页: 有 AppBar, 不再是 Dialog
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);

    // 返回键可回到上一页
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('以父之名'), findsNothing);

    // 再进一次, 点曲目 → 回调整张专辑, 且**留在专辑页**(2026-11 行为变更)
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('晴天'));
    await tester.pumpAndSettle();
    expect(played?.length, 2);
    expect(playedIndex, 1);
    // 之前点曲目会 Navigator.pop 掉整页; 现在只换队列, 与歌单详情页一致
    expect(find.text('open'), findsNothing);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });

  // ---------------- 5) 日推 / 最近听过 sheet → 全页 ----------------

  testWidgets('每日推荐是全页(不是 sheet); 历史日推用返回键退回日期列表', (tester) async {
    big(tester);
    await tester.pumpWidget(
      pushHost('open', () {
        showDiscoverPage(
          tester.element(find.text('open')),

          onOpenPlaylist: (_) {},
          loadSongs: () async => [song(1, '晴天')],
          loadPlaylists: () async => const [],
          loadHistoryDates: () async => ['2024-06-20', '2024-06-19'],
          loadHistorySongs: (date) async => [song(7, '$date 的歌')],
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 全页: 没有 BottomSheet, 有 AppBar
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.text('每日推荐'), findsOneWidget);

    // 点日推里的歌: 只开始播放, 页面留在日推(修复"点一首就被弹回首页")
    await tester.tap(find.text('晴天'));
    await tester.pumpAndSettle();
    expect(find.text('open'), findsNothing);
    expect(find.text('每日推荐'), findsOneWidget);

    await tester.tap(find.text('历史日推'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2024-06-20'));
    await tester.pumpAndSettle();
    expect(find.text('2024-06-20 的日推'), findsOneWidget);

    // 审查 P1-7.14: 系统返回/AppBar 返回先退回日期列表, 不关整页
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('2024-06-20 的日推'), findsNothing);
    expect(find.text('2024-06-19'), findsOneWidget);
    expect(find.text('每日推荐'), findsOneWidget);
  });

  testWidgets('最近听过是全页(4 个 tab), 不再是 72% 高的 sheet', (tester) async {
    big(tester);
    await tester.pumpWidget(
      pushHost('open', () {
        showRecentPage(
          tester.element(find.text('open')),

          loadRecent: () async => [song(3, '最近一首')],
          loadAlbums: () async => const [],
          loadPlaylists: () async => const [],
          loadPodcasts: () async => const [],
        );
      }),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('最近听过'), findsOneWidget);
    expect(find.text('单曲'), findsOneWidget);
    expect(find.text('专辑'), findsOneWidget);
    expect(find.text('歌单'), findsOneWidget);
    expect(find.text('播客'), findsOneWidget);
    expect(find.text('最近一首'), findsOneWidget);
  });
}
