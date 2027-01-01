import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 记录平台实际收到的每次写入, 不访问开发机剪贴板。
List<String> trackClipboard(WidgetTester tester, {bool fail = false}) {
  final writes = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      if (fail) throw PlatformException(code: 'unavailable');
      writes.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return writes;
}
