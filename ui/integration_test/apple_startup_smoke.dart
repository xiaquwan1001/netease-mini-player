// Apple 启动/目录重启冒烟测试入口(仅测试构建用, 普通发行入口 lib/main.dart 不引用).
//
// 构建方式: flutter build macos --debug -t integration_test/apple_startup_smoke.dart
//           flutter build ios --simulator --debug -t integration_test/apple_startup_smoke.dart
// 由 tools/apple-smoke.sh 冷启动两次。iOS 用编译期 run 和本轮首启回执识别阶段，
// macOS 由 APPLE_SMOKE_PHASE=first|second 驱动。
//
// 覆盖: 真实 RustLib.init(进程内静态强链符号)、FRB content hash 校验(init 内建,
// 不匹配会抛错)、真实 rust.ping/rust.init、Apple 沙盒可写、专属测试目录第二次启动
// 复用设备标识. 只打印阶段名/错误码, 绝不打印路径、设备标识或凭据.
import 'dart:io' show Directory, File, FileSystemEntity, Platform, exit, stdout;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_io.dart'
    show ExternalLibrary;

import 'apple_startup_probe.dart';

import 'package:minincm/src/playback.dart';
import 'package:minincm/src/rust/api.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

File? _receiptFile;
String _receiptRun = '';
String _receiptPhase = '';
final List<String> _receiptSteps = <String>[];
String? _receiptResult;
String? _receiptCode;

void _writeReceipt() {
  final file = _receiptFile;
  if (file == null) return;
  try {
    file.writeAsStringSync(
      appleSmokeReceiptContent(
        run: _receiptRun,
        phase: _receiptPhase,
        steps: _receiptSteps,
        result: _receiptResult,
        code: _receiptCode,
      ),
      flush: true,
    );
  } catch (_) {}
}

void _initReceipt(String run, String phase) {
  if (!Platform.isIOS) return;
  try {
    final path = '${Directory.systemTemp.path}/$appleSmokeReceiptFile';
    if (FileSystemEntity.isLinkSync(path)) return;
    _receiptFile = File(path);
    _receiptRun = run;
    _receiptPhase = phase;
  } catch (_) {
    _receiptFile = null;
  }
}

void _receiptStep(String step) {
  if (_receiptFile == null) return;
  _receiptSteps.add(step);
  _writeReceipt();
}

Future<Never> _exitAfterOutput(int status) async {
  await stdout.flush();
  // flush 只保证写到了管道。simctl --console 还要异步转发，进程立即退出
  // 会截断尾部阶段。仅在模拟器探针收尾时让出事件循环，宿主仍逐项验标。
  if (Platform.isIOS) {
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  exit(status);
}

Future<Never> _fail(String phase, String stage, String code) async {
  _receiptResult = 'FAIL';
  _receiptCode = code;
  _writeReceipt();
  stdout.writeln('APPLE_SMOKE_STAGE $stage FAIL $code');
  stdout.writeln('APPLE_SMOKE_RESULT FAIL phase=$phase code=$code');
  return _exitAfterOutput(1);
}

void _stagePass(String stage) {
  _receiptStep(stage);
  stdout.writeln('APPLE_SMOKE_STAGE $stage PASS');
}

Future<Never> _finishPass(String phase) async {
  _receiptResult = 'PASS';
  _writeReceipt();
  stdout.writeln('APPLE_SMOKE_RESULT PASS phase=$phase');
  return _exitAfterOutput(0);
}

String? _iosPhase(String run) {
  // 宿主拒绝已装开发包的模拟器。只有全新容器或本轮完整首启回执才可运行。
  try {
    final file = File('${Directory.systemTemp.path}/$appleSmokeReceiptFile');
    if (FileSystemEntity.isLinkSync(file.path)) return null;
    if (!file.existsSync()) return 'first';
    if (file.lengthSync() > 4096) return null;
    final expected = appleSmokeReceiptContent(
      run: run,
      phase: 'first',
      steps: [
        ...appleSmokeReceiptStartupSteps,
        ...appleSmokeRequiredStages('first'),
      ],
      result: 'PASS',
    );
    return file.readAsStringSync() == expected ? 'second' : null;
  } catch (_) {
    return null;
  }
}

Future<void> main() async {
  final run = Platform.isIOS
      ? const String.fromEnvironment('APPLE_SMOKE_RUN')
      : Platform.environment['APPLE_SMOKE_RUN'] ?? '';
  if (run.isEmpty) await _fail('invalid', 'launch', 'missing_run');
  final phase = Platform.isIOS
      ? _iosPhase(run)
      : Platform.environment['APPLE_SMOKE_PHASE'] ?? '';
  if (phase == null) {
    await _fail('invalid', 'launch', 'invalid_prior_receipt');
  }
  if (phase != 'first' && phase != 'second') {
    stdout.writeln('APPLE_SMOKE_RESULT FAIL phase=invalid code=bad_phase');
    await _exitAfterOutput(2);
  }
  _initReceipt(run, phase);
  _receiptStep(appleSmokeReceiptStartupSteps[0]);
  WidgetsFlutterBinding.ensureInitialized();
  _receiptStep(appleSmokeReceiptStartupSteps[1]);
  if (!kDebugMode || (!Platform.isIOS && !Platform.isMacOS)) {
    await _fail(phase, 'platform', 'not_apple');
  }

  String? nativeDir;
  _receiptStep(appleSmokeReceiptStartupSteps[2]);
  try {
    nativeDir = await Playback().dataDir();
  } catch (_) {
    await _fail(phase, 'data_dir', 'data_dir_unavailable');
  }
  _receiptStep(appleSmokeReceiptStartupSteps[3]);
  if (!isUsableAppleDataDir(nativeDir, ios: Platform.isIOS)) {
    await _fail(phase, 'data_dir', 'data_dir_invalid');
  }
  final probeDir = appleSmokeProbeDir(nativeDir!);
  final directory = Directory(probeDir);
  try {
    if (await FileSystemEntity.isLink(probeDir)) {
      await _fail(phase, 'data_dir', 'probe_dir_link');
    }
    if (phase == 'first') {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
      await directory.create(recursive: true);
    } else if (!await directory.exists()) {
      await _fail(phase, 'data_dir', 'probe_dir_missing');
    }
  } catch (_) {
    await _fail(phase, 'data_dir', 'probe_dir_unavailable');
  }
  _stagePass('data_dir');

  const probeText = 'apple-smoke-write-probe';
  final probeFile = File('$probeDir/.write_probe');
  try {
    await probeFile.writeAsString(probeText, flush: true);
    final readBack = await probeFile.readAsString();
    await probeFile.delete();
    if (readBack != probeText) {
      await _fail(phase, 'sandbox_write', 'write_probe_mismatch');
    }
  } catch (_) {
    await _fail(phase, 'sandbox_write', 'sandbox_not_writable');
  }
  _stagePass('sandbox_write');

  // Apple 目标由 Pod 静态库强链进进程; 与 lib/main.dart 同一方式解析符号.
  try {
    await RustLib.init(
      externalLibrary: ExternalLibrary.process(iKnowHowToUseIt: true),
    );
  } catch (_) {
    await _fail(phase, 'rust_lib_init', 'rust_lib_init_failed');
  }
  _stagePass('rust_lib_init');
  // RustLib.init 默认 forceSameCodegenVersion=true, 会调用 Rust 导出的
  // frb_get_rust_content_hash 并与 Dart 侧 rustContentHash 比对; 走到这里即一致.
  _stagePass('frb_hash');

  try {
    final pong = await rust.ping(name: 'apple-smoke');
    if (pong != 'pong from rust: apple-smoke') {
      await _fail(phase, 'ffi_ping', 'ffi_ping_mismatch');
    }
  } catch (_) {
    await _fail(phase, 'ffi_ping', 'ffi_ping_failed');
  }
  _stagePass('ffi_ping');

  rust.InitInfo? info;
  try {
    info = await rust.init(dataDir: probeDir);
  } catch (_) {
    await _fail(phase, 'rust_init', 'rust_init_failed');
  }
  final initInfo = info;
  if (initInfo.deviceId.isEmpty) {
    await _fail(phase, 'rust_init', 'missing_device_id');
  }
  if (initInfo.loggedIn) {
    await _fail(phase, 'rust_init', 'unexpected_logged_in');
  }
  var sameDir = false;
  try {
    sameDir =
        Directory(initInfo.dataDir).resolveSymbolicLinksSync() ==
        Directory(probeDir).resolveSymbolicLinksSync();
  } catch (_) {
    sameDir = false;
  }
  if (!sameDir) {
    await _fail(phase, 'rust_init', 'rust_data_dir_mismatch');
  }
  _stagePass('rust_init');

  final digest = appleSmokeDigest('$run\n$probeDir\n${initInfo.deviceId}');
  final digestFile = File('$probeDir/$appleSmokeDeviceDigestFile');
  if (phase == 'first') {
    try {
      await digestFile.writeAsString(digest, flush: true);
    } catch (_) {
      await _fail(phase, 'device_identity', 'digest_write_failed');
    }
    _stagePass(appleSmokePhaseStage(phase));
  } else {
    var prior = '';
    try {
      if (!await digestFile.exists()) {
        await _fail(phase, 'device_identity', 'digest_missing');
      }
      prior = (await digestFile.readAsString()).trim();
    } catch (_) {
      await _fail(phase, 'device_identity', 'digest_read_failed');
    }
    if (prior != digest) {
      await _fail(phase, 'device_identity', 'device_identity_changed');
    }
    _stagePass(appleSmokePhaseStage(phase));
  }
  await _finishPass(phase);
}
