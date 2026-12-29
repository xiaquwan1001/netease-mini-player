import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'i18n/i18n.dart';
import 'platform_capabilities.dart';

/// 文件操作按进程平台路由，不从主题或「非 Android」推断可以执行命令。
/// `ncm/files` v1: probe({capability}) → {protocolVersion, supported}；
/// 操作以能力名调用。取消/拒绝必须用 P1 错误码，null/false 不算成功或取消。
final class FilePlatform {
  FilePlatform({
    required TargetPlatform platform,
    MethodChannel channel = const MethodChannel('ncm/files'),
    this.runProcess = Process.run,
  }) : _channel = channel,
       capabilities = PlatformCapabilities(
         platform: platform,
         probe: (_, capability) async {
           final reply = await channel
               .invokeMethod<Object?>('probe', {'capability': capability.name})
               .timeout(const Duration(seconds: 5));
           if (reply case {
             'protocolVersion': int version,
             'supported': bool ok,
           }) {
             return (protocolVersion: version, supported: ok);
           }
           throw PlatformException(code: 'protocol_mismatch');
         },
       );

  static final current = FilePlatform(
    platform: switch (kIsWeb ? '' : Platform.operatingSystem) {
      'ios' => TargetPlatform.iOS,
      'macos' => TargetPlatform.macOS,
      'linux' => TargetPlatform.linux,
      'windows' => TargetPlatform.windows,
      'android' => TargetPlatform.android,
      _ => TargetPlatform.fuchsia,
    },
  );

  final MethodChannel _channel;
  final PlatformCapabilities capabilities;
  final Future<ProcessResult> Function(String, List<String>) runProcess;

  bool get isApple => capabilities.isApple;
  bool get isAndroid => capabilities.platform == TargetPlatform.android;
  bool get isLinux => capabilities.platform == TargetPlatform.linux;
  bool get isWindows => capabilities.platform == TargetPlatform.windows;
  bool get canRunCommands =>
      capabilities.allows(PlatformCapability.desktopCommands);

  Future<PlatformResult<T>> _request<T>(
    PlatformCapability capability,
    Map<String, Object> arguments,
    PlatformResult<T> Function(Object?) decode,
  ) => capabilities.request<T>(capability, () async {
    final reply = await _channel.invokeMethod<Object?>(
      capability.name,
      arguments,
    );
    return decode(reply);
  });

  static const _invalid = PlatformFailed(
    PlatformFailureKind.hostError,
    retryable: false,
  );

  /// 宿主在授权有效期内将文件复制到指定的应用临时目录，关闭访问后
  /// 只返回唯一文件名。不要把外部 URL 或失去授权的路径传给 Rust。
  /// 宿主须创建普通文件（不能是符号链接），在后续启动时清理过期副本。
  Future<PlatformResult<String>> pickAudio() {
    final directory = '${Directory.systemTemp.path}/cloud_upload';
    return _request(PlatformCapability.pickFile, {'directory': directory}, (
      name,
    ) {
      if (name is! String ||
          name.trim().isEmpty ||
          name == '.' ||
          name == '..' ||
          name.contains(RegExp(r'[/\\:\x00]'))) {
        return _invalid;
      }
      return PlatformOk('$directory/$name');
    });
  }

  /// 目录路径仅用于显示和查找授权，不是写入许可。宿主保存授权书签，
  /// 每次 saveImage 重新解析；授权失效应返回 permission_denied，不换目录。
  Future<PlatformResult<String>> pickDirectory(String title) => _request(
    PlatformCapability.pickDirectory,
    {'title': title},
    (path) => path is String && path.startsWith('/') && !path.contains('\x00')
        ? PlatformOk(path)
        : _invalid,
  );

  static PlatformResult<String> _location(Object? reply) =>
      reply is String && reply.trim().isNotEmpty ? PlatformOk(reply) : _invalid;

  static PlatformResult<void> _confirmed(Object? reply) =>
      reply == true ? const PlatformOk<void>(null) : _invalid;

  static String _filename(String name) {
    final safe = name.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '_').trim();
    return safe.isEmpty || safe == '.' || safe == '..' ? 'MiniNCM' : safe;
  }

  Future<PlatformResult<String>> saveImage(
    Uint8List bytes,
    String filename,
    String directory,
  ) => _request(PlatformCapability.saveImage, {
    'bytes': bytes,
    'filename': _filename(filename),
    if (directory.isNotEmpty) 'directory': directory,
  }, _location);

  Future<PlatformResult<void>> copyImage(Uint8List bytes) =>
      _request(PlatformCapability.copyImage, {'bytes': bytes}, _confirmed);

  Future<PlatformResult<void>> share(
    Uint8List bytes,
    String filename,
    String text,
  ) => _request(PlatformCapability.share, {
    'bytes': bytes,
    'filename': _filename(filename),
    'text': text,
  }, _confirmed);

  /// 由宿主选择保存位置并用 URLSession 下载，成功返回可展示的保存位置。
  Future<PlatformResult<String>> download({
    required String url,
    required String filename,
    required String referer,
    String? userAgent,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.isScheme('https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        (userAgent?.contains(RegExp(r'[\r\n]')) ?? false)) {
      return _invalid;
    }
    return _request(PlatformCapability.download, {
      'url': url,
      'filename': _filename(filename),
      'headers': {
        'Referer': referer,
        if (userAgent != null && userAgent.isNotEmpty) 'User-Agent': userAgent,
      },
    }, _location);
  }
}

/// 兼容现有非空返回值的分享/保存入口；不把宿主错误详情传入提示或日志。
final class FileActionException implements Exception {
  const FileActionException(this.result);
  final PlatformResult<Never> result;

  bool get cancelled => result is PlatformCancelled;

  @override
  String toString() => switch (result) {
    PlatformCancelled() => tr('操作已取消'),
    PlatformUnsupported(alternative: PlatformAlternative.copyImage) => tr(
      '系统分享不可用，请尝试先保存图片',
    ),
    PlatformUnsupported() => tr('系统暂不支持此操作'),
    PlatformFailed(kind: PlatformFailureKind.denied) => tr('访问被拒绝，请检查权限或重新授权'),
    PlatformFailed(kind: PlatformFailureKind.timeout) => tr('操作超时，请稍后重试'),
    PlatformFailed(kind: PlatformFailureKind.noHandler) => tr('没有可处理此操作的应用'),
    _ => tr('系统未能完成此操作'),
  };
}

extension FileActionValue<T> on PlatformResult<T> {
  T requireValue() => switch (this) {
    PlatformOk(:final value) => value,
    PlatformCancelled result => throw FileActionException(result),
    PlatformUnsupported result => throw FileActionException(result),
    PlatformFailed result => throw FileActionException(result),
  };
}
