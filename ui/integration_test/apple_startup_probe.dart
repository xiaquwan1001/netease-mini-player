// Apple 启动/目录重启探针的纯逻辑(只在测试入口和单测里使用, 不进普通发行包).
//
// 探针只输出阶段名/错误码, 绝不打印真实目录、设备标识或凭据.
import 'dart:convert';

const String appleSmokeProbeSubdir = 'apple-smoke-probe';
const String appleSmokeDeviceDigestFile = 'smoke_device_digest.txt';
const List<String> appleSmokeCommonStages = <String>[
  'data_dir',
  'sandbox_write',
  'rust_lib_init',
  'frb_hash',
  'ffi_ping',
  'rust_init',
];

/// 仅接受 Debug 宿主的 Application Support 目录，不在意外位置清理/创建文件。
bool isUsableAppleDataDir(String? dir, {required bool ios}) {
  if (dir == null || !dir.startsWith('/') || dir.contains(RegExp(r'[\r\n]'))) {
    return false;
  }
  final parts = dir.split('/').skip(1);
  if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
    return false;
  }
  final platform = ios ? 'ios' : 'macos';
  return dir.endsWith(
    '/Library/Application Support/io.github.xiaquwan1001.minincm.$platform.dev',
  );
}

/// 专属测试目录: 固定在原生根下的独立子目录, 不碰真实设置的根目录。
String appleSmokeProbeDir(String nativeDir) {
  final base = nativeDir.endsWith('/')
      ? nativeDir.substring(0, nativeDir.length - 1)
      : nativeDir;
  return '$base/$appleSmokeProbeSubdir';
}

String appleSmokePhaseStage(String phase) => phase == 'first'
    ? 'device_identity_first_launch'
    : 'device_identity_reused';

List<String> appleSmokeRequiredStages(String phase) => <String>[
  ...appleSmokeCommonStages,
  appleSmokePhaseStage(phase),
];

String _fnv1a32(String value, int offset) {
  var hash = offset;
  for (final byte in utf8.encode(value)) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// 设备标识的稳定摘要: 用于跨两次启动比对, 落盘内容不含原始标识。
String appleSmokeDigest(String value) =>
    '${_fnv1a32(value, 0x811c9dc5)}${_fnv1a32(value, 0x9e3779b9)}';
