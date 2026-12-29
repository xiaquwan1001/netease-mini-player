// 隐私回归: 未登录时账号页不能把"上一次登录留下的昵称/会员标"当成当前账号展示.
//
// 2026-11-10 用户报: 装好的 deb、没登录的情况下, 空账号的占位显示成上次登录的
// 昵称 + VIP 标. 根因是账号簿(accounts.json)里的缓存被无脑渲染, 且会员标只看
// active 不看登录态. 这组用例锁死两个不变量:
//   1) 未登录: 头部一定是「未登录」, 且**没有任何 VIP 标**;
//   2) 账号簿仍可展示昵称(它就是一本地址簿), 但要标明「当前未登录」.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/settings_account_page.dart';

rust.InitInfo info({required bool loggedIn}) => rust.InitInfo(
  dataDir: '/tmp/minincm',
  deviceId: 'dev-1',
  loggedIn: loggedIn,
  vip: false,
  providers: const [],
);

rust.AccountDto account(
  int id,
  String nickname, {
  bool active = false,
  bool vip = true,
}) => rust.AccountDto(
  userId: BigInt.from(id),
  nickname: nickname,
  active: active,
  vip: vip,
);

Widget host(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('未登录: 账号簿里的昵称/会员标不得冒充当前账号', (tester) async {
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: false),
          usesLoginSheet: true,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => [account(1822714196, '下去玩', active: true)],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 头部: 未登录
    expect(find.text('未登录'), findsOneWidget);
    // 账号簿里仍能看到那个账号(它就是一本地址簿), 但标成"上次登录"
    expect(find.text('下去玩'), findsOneWidget);
    expect(find.text('上次登录 · 点击重新登录'), findsOneWidget);
    // 关键断言: 一个 VIP 标都不许有
    expect(find.text('VIP'), findsNothing);
    // 未登录必须给出登录入口(桌面端以前这里是空的, 只能去命令行导 cookie)
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
  });

  testWidgets('已登录: 当前账号才显示 VIP 标', (tester) async {
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: true),
          usesLoginSheet: true,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => [account(1, '小明', active: true)],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 头部与账号簿行都会显示昵称
    expect(find.text('小明'), findsNWidgets(2));
    // 头部 + 账号簿行: 2 个 VIP 标
    expect(find.text('VIP'), findsNWidgets(2));
  });

  // 2026-11 用户报: 退出账号后账号簿里的那行点不动, 只能重新扫码。
  testWidgets('未登录: 点账号簿里的账号即可重新登录, 登录态就地翻转', (tester) async {
    rust.AccountDto? switched;
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: false),
          usesLoginSheet: true,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => [account(1822714196, '下去玩', active: true)],
          onSwitchAccount: (a) async {
            switched = a;
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('未登录'), findsOneWidget);
    await tester.tap(find.text('下去玩'));
    await tester.pumpAndSettle();

    expect(switched?.nickname, '下去玩');
    // 切号成功 = 已登录: 头部不再显示「未登录」, 账号行变成「当前账号」
    expect(find.text('未登录'), findsNothing);
    expect(find.text('当前账号'), findsOneWidget);
  });

  testWidgets('账号页不再展示凭据存储(已挪到设置 → 关于)', (tester) async {
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: true),
          usesLoginSheet: false,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => [account(1, '小明', active: true)],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('凭据存储'), findsNothing);
    // 清除凭据的说明不再出现「出二手」这类让人不知所云的文案
    expect(find.textContaining('出二手'), findsNothing);
  });

  testWidgets('账号簿为空时没有"清除本机凭据"入口', (tester) async {
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: false),
          usesLoginSheet: true,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('清除本机登录凭据'), findsNothing);
  });

  testWidgets('清除本机凭据: 二次确认后才调用回调', (tester) async {
    var purged = 0;
    await tester.pumpWidget(
      host(
        AccountPage(
          info: info(loggedIn: true),
          usesLoginSheet: false,
          onLogin: () {},
          onLogout: () async => true,
          loadAccounts: () async => [account(1, '小明', active: true)],
          onPurgeLocal: () async {
            purged++;
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('清除本机登录凭据'));
    await tester.pumpAndSettle();
    expect(find.text('清除本机登录凭据?'), findsOneWidget);
    expect(find.textContaining('重新扫码'), findsNothing);

    // 取消: 不执行
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(purged, 0);

    await tester.tap(find.text('清除本机登录凭据'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '清除'));
    await tester.pumpAndSettle();
    expect(purged, 1);
  });

  testWidgets('300dp + 1.25 字号: 长昵称账号簿不溢出', (tester) async {
    await pumpNarrow(
      tester,
      AccountPage(
        info: info(loggedIn: true),
        usesLoginSheet: true,
        onLogin: () {},
        onLogout: () async => true,
        loadAccounts: () async => [
          account(1, '一个昵称特别特别长用于窄屏回归测试的账号', active: true),
        ],
        onPurgeLocal: () async => true,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // 头部当前账号 + 账号簿行: 同一昵称出现两次
    expect(find.text('一个昵称特别特别长用于窄屏回归测试的账号'), findsNWidgets(2));
  });
}

/// 窄屏 + 大字号回归宿主: 300dp 宽 + 1.25 字号(builder 层注入, 对弹层也生效).
Future<void> pumpNarrow(WidgetTester tester, Widget home) async {
  tester.view.physicalSize = const Size(300, 640);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.25)),
        child: child!,
      ),
      home: home,
    ),
  );
}
