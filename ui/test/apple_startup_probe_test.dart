// Apple 启动探针纯逻辑单测(不访问设备/账号/FFI).
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/apple_startup_probe.dart';

void main() {
  test('Apple 数据目录必须是可用的绝对路径', () {
    const base = '/Library/Application Support/io.github.xiaquwan1001.minincm';
    for (final wrong in <String?>[
      null,
      '',
      '/',
      'ncm-data',
      '/tmp/a\nb',
      '/tmp',
      '$base.ios',
      '/tmp/..$base.ios.dev',
      '$base.macos.dev',
    ]) {
      expect(isUsableAppleDataDir(wrong, ios: true), isFalse);
    }
    expect(isUsableAppleDataDir('/sandbox$base.ios.dev', ios: true), isTrue);
    expect(isUsableAppleDataDir('/sandbox$base.macos.dev', ios: false), isTrue);
  });

  test('专属探针目录固定在原生根之下', () {
    expect(
      appleSmokeProbeDir('/Library/Application Support/app'),
      '/Library/Application Support/app/$appleSmokeProbeSubdir',
    );
    expect(
      appleSmokeProbeDir('/Library/Application Support/app/'),
      '/Library/Application Support/app/$appleSmokeProbeSubdir',
    );
  });

  test('设备标识摘要稳定且可区分', () {
    expect(appleSmokeDigest('device-a'), appleSmokeDigest('device-a'));
    expect(appleSmokeDigest('device-a'), isNot(appleSmokeDigest('device-b')));
    expect(appleSmokeDigest('device-a'), hasLength(16));
    expect(appleSmokeDigest('device-a').contains('device-a'), isFalse);
  });

  test('阶段回执只输出固定字段与步骤', () {
    final text = appleSmokeReceiptContent(
      run: 'run-1',
      phase: 'first',
      steps: appleSmokeReceiptStartupSteps,
      result: 'PASS',
    );
    expect(text, contains('APPLE_SMOKE_RECEIPT v1\n'));
    expect(text, contains('run=run-1\n'));
    expect(text, contains('phase=first\n'));
    expect(text, contains('step=dart_main\n'));
    expect(text, contains('step=binding_ready\n'));
    expect(text, contains('step=data_dir_request\n'));
    expect(text, contains('step=data_dir_response\n'));
    expect(text, endsWith('result=PASS\n'));
    expect(appleSmokeReceiptFile, 'apple_smoke_receipt.txt');
    expect(
      appleSmokeReceiptContent(
        run: 'r',
        phase: 'second',
        steps: appleSmokeReceiptStartupSteps,
        result: 'FAIL',
        code: 'data_dir_unavailable',
      ),
      endsWith('result=FAIL\ncode=data_dir_unavailable\n'),
    );
  });

  test('两次启动的必需阶段覆盖真实初始化与设备标识复用', () {
    expect(
      appleSmokeRequiredStages('first'),
      containsAll(<String>[
        'data_dir',
        'sandbox_write',
        'rust_lib_init',
        'frb_hash',
        'ffi_ping',
        'rust_init',
        'device_identity_first_launch',
      ]),
    );
    expect(
      appleSmokeRequiredStages('second'),
      containsAll(<String>[
        'rust_lib_init',
        'frb_hash',
        'rust_init',
        'device_identity_reused',
      ]),
    );
  });
}
