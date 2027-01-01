/// 系统「打开方式」交来的本地音频(AndroidManifest 里 MainActivity 的
/// `ACTION_VIEW` + `audio/*` 过滤器)。
///
/// 原生侧(MainActivity)先把 `content://` 落盘成应用私有 cache 里的绝对路径
/// (外部 URI 的读权限只活在那一次 Intent 里), 再经 `ncm/player#openLocalAudio`
/// 把路径 + 标题交过来; 真正的播放走 `PlaybackCoordinator.playLocalAudio`。
class LocalAudioOpenIntent {
  const LocalAudioOpenIntent({
    required this.path,
    required this.title,
    this.mimeType,
    this.uri,
    this.error,
  });

  /// 已落盘的绝对路径(原生读不到 uri 时为空串, 同时 [error] 非 null)。
  final String path;

  /// 展示用标题。原生取 `OpenableColumns.DISPLAY_NAME`, 去掉扩展名;
  /// 取不到时用文件名。播放条/队列显示的就是它。
  final String title;

  /// 原始 MIME(诊断用; 判定入口在 Manifest 的 `audio/*` 过滤器)
  final String? mimeType;

  /// 原始 uri(`content://` 或 `file://`), 只用于日志/诊断。
  final String? uri;

  /// 原生侧失败原因(无读权限/文件消失)。非 null 时只提示、不播放。
  final String? error;

  /// 通道参数 → 意图。缺路径又没有错误原因 ⇒ null(原生口径漂了, 不猜路径)。
  static LocalAudioOpenIntent? fromChannel(Object? arguments) {
    if (arguments is! Map) return null;
    final path = _text(arguments['path']);
    final error = _text(arguments['error']);
    if (path.isEmpty && error.isEmpty) return null;
    final title = _text(arguments['title']);
    return LocalAudioOpenIntent(
      path: path,
      title: title.isNotEmpty ? title : fileNameOf(path),
      mimeType: _nullableText(arguments['mimeType']),
      uri: _nullableText(arguments['uri']),
      error: error.isEmpty ? null : error,
    );
  }

  static String _text(Object? value) => value is String ? value.trim() : '';

  static String? _nullableText(Object? value) {
    final text = _text(value);
    return text.isEmpty ? null : text;
  }
}

/// 路径的最后一段(标题兜底; 空路径给空串)
String fileNameOf(String path) {
  final cut = path.lastIndexOf('/');
  return cut < 0 ? path : path.substring(cut + 1);
}

/// 本地音频在播放器里的哨兵 trackId。
///
/// 云端曲目 id 恒为正, -1 不会被真实曲目占用; 所有需要云端轨迹的分支
/// (取直链 / 歌词 / 听歌历史 / 喜欢 / 响度缓存 / 现场记忆)都以它为准跳过。
const int localAudioTrackIdValue = -1;

/// [localAudioTrackIdValue] 的 BigInt 形式(播放通道与 [PlayerView.trackId] 用)
final BigInt localAudioTrackId = BigInt.from(localAudioTrackIdValue);

/// 这个 trackId 是不是本地音频的哨兵值
bool isLocalAudioTrackId(BigInt? trackId) =>
    trackId != null && trackId.toInt() == localAudioTrackIdValue;
