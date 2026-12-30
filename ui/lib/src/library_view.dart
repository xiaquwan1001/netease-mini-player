import 'net_retry.dart';
import 'playback_bridge.dart' show LoadMoreSongs;
import 'rust/api_all.dart' as rust;

/// 「我的」首批和详情首屏使用完全相同的 ID 窗口, 共用 Rust 的账号缓存。
const playlistPageSize = 100;

/// 「我的」只取首屏, 用 trackIds 总数显示计数。每次点播从独立游标续播,
/// 不依赖预览组件的生命周期, 也不能在切号后继续装进另一个账号的曲目。
class LikedPreview {
  LikedPreview._(this.songs, this.total, this._uid);

  final List<rust.SongDto> songs;
  final int total;
  final BigInt? _uid;

  static Future<LikedPreview?> load(
    Future<List<rust.SongDto>> Function()? override,
  ) async {
    if (override != null) {
      final songs = await override();
      return songs.isEmpty ? null : LikedPreview._(songs, songs.length, null);
    }
    final uid = await rust.myUid();
    final rust.PlaylistSongPageDto page;
    try {
      page = await _page(0);
    } catch (e) {
      // 旧 provider 可能只实现 liked_songs_ordered, 没有按 ID 分页能力。
      // 网络、鉴权等其他错误绝不放大为整单请求。
      if (errorKind(e) != 'unsupported') rethrow;
      final songs = await rust.likedSongs();
      if (songs.isEmpty || uid != await rust.myUid()) return null;
      return LikedPreview._(songs, songs.length, null);
    }
    if (page.songs.isEmpty || uid != await rust.myUid()) return null;
    return LikedPreview._(page.songs, page.total, page.hasMore ? uid : null);
  }

  static Future<rust.PlaylistSongPageDto> _page(int offset) =>
      rust.likedSongsPage(
        offset: offset,
        limit: playlistPageSize,
        descending: false,
      );

  LoadMoreSongs? continuation() {
    final uid = _uid;
    if (uid == null || uid == BigInt.zero) return null;
    var offset = playlistPageSize;
    return () async {
      while (offset < total && uid == await rust.myUid()) {
        final page = await retryNetwork(() => _page(offset));
        if (page.total != total || uid != await rust.myUid()) break;
        offset = page.hasMore ? offset + playlistPageSize : total;
        final playable = page.songs.where((s) => s.playable).toList();
        if (playable.isNotEmpty) return playable;
      }
      return const [];
    };
  }
}

/// 列表可见性策略(与官方一致):
/// - 无版权 **且没被收藏** 的曲目: 搜不出来 / 不显示(官方也是直接消失, 不做交互)
/// - 无版权 **但已在我喜欢里** 的曲目: 保留 + 灰显, 点了只给"暂无版权"提示
/// - 正常曲目: 原样
///
/// 纯函数, 便于单测(UI 里只负责渲染结果和"隐藏了 N 首"的提示)。
List<rust.SongDto> visibleSongs(List<rust.SongDto> all, Set<BigInt> liked) {
  return [
    for (final s in all)
      if (s.playable || liked.contains(s.id)) s,
  ];
}

/// 被隐藏掉的无版权曲目数量(用于列表顶部那句"已隐藏 N 首…")
int hiddenUnplayableCount(List<rust.SongDto> all, Set<BigInt> liked) {
  var n = 0;
  for (final s in all) {
    if (!s.playable && !liked.contains(s.id)) n += 1;
  }
  return n;
}
