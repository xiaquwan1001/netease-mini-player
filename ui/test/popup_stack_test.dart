// 浮层栈同型回归(2026-12-02 审计 `.pi/plans/audit-popup-stack-20261202.md` §2):
//
//  1. **P2-1 点「当前 tab」不收浮层**: 底部导航/左侧 Rail 住在 Navigator **之外**
//     (壳层的 `PlayerBarHost`), 浮层开着仍可点; 而 `_onTabSelected` 里
//     「收浮层」那句在 `_tab == index` 早退**之后** ⇒ 点当前 tab 什么都不发生,
//     用户读成"点导航没反应"。口径: 点 tab = 回到该 tab 的干净视图, 同 tab 只收浮层
//     (tab 内状态 —— 搜索输入/焦点/结果 —— 一个都不重建)。
//  2. **P2-2 浮层开着时叠第二层**: 播放条在根 Overlay(Navigator 之外), 队列键 /
//     右键歌曲操作在浮层开着时仍可点, 直接开就叠成两层(关掉上层"露出旧面板")。
//     口径: 同一时刻最多一层浮层。
//  3. **P3-6 更新提示不看浮层**: 后台检查完成时正停在面板里 ⇒ 对话框叠在面板上,
//     而这条提示是用户没主动要的。口径: 有浮层在场就推迟, 收掉后再弹(不丢重试)。
//
// 手法与 `tab_switch_popups_test.dart` / `desktop_nav_persist_test.dart` 一致:
// pump 真的 HomePage + 真的 `NcmRouteObserver`(openPopups/dismissAllPopups 的登记表),
// 断言读登记表而不是文案; HomePage 的 bootstrap 会起轮询 Timer, 所以只 pump 固定帧数。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/main.dart';
import 'package:minincm/src/app_sheet.dart' show showAppSheet;
import 'package:minincm/src/app_shell.dart'
    show
        NcmRouteObserver,
        PlayerBarHost,
        dismissAllPopups,
        modalRouteOpen,
        openPopups,
        pageDepth,
        playerBarActions,
        playerBarSlot;
import 'package:minincm/src/home/home_page.dart'
    show dismissPopupsBeforePlayerBarPopup;
import 'package:minincm/src/song_actions.dart'
    show SongActionHost, showSongActionsSheet;
import 'package:minincm/src/update_checker.dart'
    show UpdateCheckHost, UpdateInfo;

import 'support/fakes.dart';
import 'support/nav_chrome.dart';

/// 根壳(与生产 MiniNcmApp 同一条装配): 观察者 + Navigator 之外的播放条/导航栏。
Future<void> pumpHomeShell(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  // 浮层登记表/页面层数是进程级静态量: 上一个用例的树被直接换掉时 didPop 不会来,
  // 不清零就会带着别人的浮层往下跑。
  pageDepth.value = 0;
  modalRouteOpen.value = false;
  addTearDown(() {
    playerBarSlot.value = null;
    playerBarActions.value = null;
    pageDepth.value = 0;
    modalRouteOpen.value = false;
    UpdateCheckHost.pendingPrompt.value = null;
  });
  await tester.pumpWidget(
    MaterialApp(
      navigatorObservers: [NcmRouteObserver()],
      builder: (context, child) =>
          PlayerBarHost(content: child ?? const SizedBox.shrink()),
      home: const HomePage(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

/// 收尾: 先真的收掉浮层(直接换掉树时 route 的 didPop 不会来, 登记表会残留一条死 route,
/// 而 `modalRouteOpen` 只要登记表非空就一直为 true), 再换掉树停轮询 Timer。
Future<void> teardownShell(WidgetTester tester) async {
  if (dismissAllPopups() > 0) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

/// 当前真的还挂在栈上的浮层(排除已随宿主销毁的旧 route)。
List<Route<dynamic>> livePopups() =>
    openPopups.where((r) => r.isActive).cast<Route<dynamic>>().toList();

SongActionHost _actionHost() => SongActionHost(
  loggedIn: false,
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

/// 压出真的「歌曲操作」面板(与列表行右键/播放条右键同一个 `showSongActionsSheet`)。
Future<void> openSongActionsSheet(WidgetTester tester) async {
  unawaited(
    showSongActionsSheet(
      tester.element(find.byType(HomePage)),
      fakeSong(id: 3, name: '晴天'),
      _actionHost(),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.text('歌曲操作'), findsOneWidget);
  expect(livePopups(), hasLength(1));
}

void main() {
  testWidgets('P2-1 浮层在场时点当前 tab: 收掉浮层, tab 内状态不重建', (tester) async {
    await pumpHomeShell(tester);
    // 先落到「搜索」tab(首帧不在这个 tab), 并在搜索框上拿焦点作为"tab 内状态"的抓手:
    // 换 tab 那条路会 `_searchFocus.unfocus()`, 同 tab 的早退不会 ——
    // 焦点还在 = tab 内状态确实没被"切 tab"动过。
    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(navSelectedIndex(tester), 0);

    final depthBefore = pageDepth.value;
    final field = find.byType(TextField).first;
    final focus = tester.widget<TextField>(field).focusNode!;
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    await openSongActionsSheet(tester);

    await tester.tap(
      find.descendant(of: navChromeFinder, matching: find.text('搜索')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(livePopups(), isEmpty, reason: '点当前 tab 也要收浮层(P2-1)');
    expect(find.text('歌曲操作'), findsNothing);
    expect(navSelectedIndex(tester), 0, reason: '点的就是当前 tab, 不许换 tab');
    expect(pageDepth.value, depthBefore, reason: '浮层不算一层, 不许误退页面');
    expect(focus.hasFocus, isTrue, reason: '同 tab 只收浮层: 搜索输入/焦点不重建');
    await teardownShell(tester);
  });

  testWidgets('P2-2 浮层在场时点播放条队列键: 先收再开, 不叠第二层', (tester) async {
    await pumpHomeShell(tester);
    final actions = playerBarActions.value!;
    await openSongActionsSheet(tester);

    // 真的播放条回调(不是这里重写一份逻辑): 队列为空 ⇒ `open()` 只给提示、不压面板,
    // 但入场那一步的"先收掉旧浮层"必须已经发生。
    actions.onOpenQueue();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('歌曲操作'), findsNothing, reason: '旧面板要被收掉(P2-2)');
    expect(livePopups(), isEmpty, reason: '同一时刻最多一层: 旧面板收了, 队列也压不出第二条');
    expect(
      find.text('播放队列是空的'),
      findsOneWidget,
      reason: '队列键确实走到了 controller.open',
    );
    await teardownShell(tester);
  });

  testWidgets('P2-2 浮层在场时播放条右键开歌曲操作: 栈上只剩自己这一层', (tester) async {
    await pumpHomeShell(tester);
    // 先压一层"别的浮层"
    unawaited(
      showAppSheet<void>(
        tester.element(find.byType(HomePage)),
        builder: (_) =>
            const SizedBox(height: 200, child: Center(child: Text('旧面板'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('旧面板'), findsOneWidget);
    expect(livePopups(), hasLength(1));

    // 播放条右键菜单入口的前置动作(与 onMenu 里那句同一个函数) + 开自己的面板
    expect(dismissPopupsBeforePlayerBarPopup(), isTrue);
    await openSongActionsSheet(tester);

    expect(find.text('旧面板'), findsNothing, reason: '旧浮层要被收掉(P2-2)');
    expect(livePopups(), hasLength(1), reason: '同一时刻最多一层浮层');
    expect(find.text('歌曲操作'), findsOneWidget);
    await teardownShell(tester);
  });

  testWidgets('P3-6 更新提示: 浮层在场时推迟, 收掉后再弹', (tester) async {
    await pumpHomeShell(tester);
    await openSongActionsSheet(tester);

    // 后台检查完成(home_wiring 订阅的就是这个槽位)
    UpdateCheckHost.pendingPrompt.value = const UpdateInfo(
      latest: 'v9.9.9',
      current: 'v0.0.0',
      isNewer: true,
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // “没丢”的判据: 推迟时**不清**槽位(槽位一变就拉红了, 不靠帧序);
    // 弹窗真的出来时才会清。
    expect(
      UpdateCheckHost.pendingPrompt.value,
      isNotNull,
      reason: '浮层在场 ⇒ 提示推迟而不是丢弃(P3-6)',
    );
    expect(openPopups, hasLength(1), reason: '不许叠在面板上(P3-6)');
    expect(find.textContaining('发现新版本'), findsNothing);
    expect(find.text('歌曲操作'), findsOneWidget, reason: '用户手里那层面板不许被抢');

    // 收掉浮层 ⇒ 推迟的那条提示自己补上(不丢)
    dismissAllPopups();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('发现新版本'), findsOneWidget);
    expect(UpdateCheckHost.pendingPrompt.value, isNull);
    await teardownShell(tester);
  });
}
