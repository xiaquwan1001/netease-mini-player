// W3 清理/文档修复的静态护栏（A2/B2/B3/D1/D2/D3）。
//
// 只读源码文本，不启动 widget/FFI —— 任何一项被改回旧形态会在这里先红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _src(String path) => File(path).readAsStringSync();

void main() {
  test('A2: RecommendView 不再保留无人消费的 onOpenRanking/onOpenDailyHistory', () {
    for (final path in <String>[
      'lib/src/recommend_view.dart',
      'lib/src/home/tab_builder.dart',
    ]) {
      final source = _src(path);
      expect(source.contains('onOpenRanking'), isFalse, reason: path);
      expect(source.contains('onOpenDailyHistory'), isFalse, reason: path);
    }
  });

  test('B2: 简介兜底提示不再声称 user/update 未接线', () {
    const oldPhrase = '简介保存还没接入后端接口';
    final source = _src('lib/src/mine/mine_view.dart');
    expect(source.contains(oldPhrase), isFalse);
    expect(source.contains('user/update'), isFalse);
    expect(source.contains('当前入口还没接入后端接口'), isTrue);

    final en = _src('lib/src/i18n/strings_en.dart');
    expect(en.contains(oldPhrase), isFalse);
    expect(en.contains('当前入口还没接入后端接口(未注入保存实现), 暂不生效'), isTrue);
  });

  test('B3: playback_policy 已删零调用购买判定辅助函数', () {
    const deadFn = 'requiresPurchase';
    final source = _src('lib/src/playback_policy.dart');
    expect(source.contains(deadFn), isFalse);
  });

  test('D1: Keystore 注释标明已由 CredentialSync 接线', () {
    for (final path in <String>[
      'android/app/src/main/kotlin/com/minincm/minincm/MainActivity.kt',
      'android/app/src/main/kotlin/com/minincm/minincm/KeystoreChannel.kt',
      'lib/src/keystore.dart',
    ]) {
      final source = _src(path);
      expect(source.contains('Rust identity 侧尚未接线'), isFalse, reason: path);
      expect(source.contains('CredentialSync'), isTrue, reason: path);
    }
  });

  test('D2: LoginActivity 不再读取/声明 EXTRA_URL, 保留默认 LOGIN_URL', () {
    final source = _src(
      'android/app/src/main/kotlin/com/minincm/minincm/LoginActivity.kt',
    );
    expect(source.contains('EXTRA_URL'), isFalse);
    expect(source.contains('LOGIN_URL'), isTrue);
  });

  test('D3: verify-ui-resolutions 头部标注退役并给出替代入口', () {
    final header = _src('../tools/verify-ui-resolutions.sh')
        .split('\n')
        .take(25)
        .join('\n');
    expect(header.contains('退役'), isTrue);
    expect(header.contains('tools/devui/androidtest'), isTrue);
    expect(header.contains('dev-lease'), isTrue);
  });
}
