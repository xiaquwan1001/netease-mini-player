import 'package:material_ui/material_ui.dart';

import 'app_sheet.dart';
import 'cover_art.dart';
import 'layout.dart' show AppMetrics, coverCardStripHeight;
import 'net_retry.dart';
import 'playback_bridge.dart';
import 'rust/api_all.dart' as rust;
import 'sheet_header.dart';
import 'state_views.dart';
import 'song_actions.dart';
import 'song_tile.dart' show SongRow;
import 'i18n/i18n.dart';

/// 相似歌曲面板: 上半是相似歌曲(点击整批起播), 下半是相似歌单.
///
/// 数据: simi_song / simi_playlist(都以 song id 为种子)
typedef SimilarSongsLoader = Future<List<rust.SongDto>> Function(
  BigInt songId,
  int limit,
);
typedef SimilarPlaylistsLoader = Future<List<rust.Playlist>> Function(
  BigInt songId,
  int limit,
);

// ───────────────────────────────────────────────────────────────────────────
// 面板高度口径(内容驱动, 算法见 [_SimilarSheetState._contentHeight])
//
// 以前是死板的「0.8 屏高」: 797 屏上 638dp, 而 5 条相似歌曲只占 ~350dp, 底部空出
// ~290dp 纯黑。现在 = 标题 + 歌曲行 × 行高 + 歌单区块, 比例上限仍是 0.8 屏高。
// ───────────────────────────────────────────────────────────────────────────

/// 标题区固定高: `SheetHeader` 的 52(1.0 字号, 含 40 封面) + 下面那条 `Divider(1)`。
const double _kSheetChromeHeight = 53;

/// 内容列表自己的底部 padding(`ListView(padding: EdgeInsets.only(bottom: 16))`)。
const double _kListBottomPadding = 16;

/// 「相似歌单」区块的开销: `Divider(height: 24)` + 一行 14sp 标题(含 6 底部内边距)。
/// 条高本身不在这里 —— 它由 [coverCardStripHeight] 按字号算。
const double _kPlaylistSectionChrome = 24 + 26;

/// 面板高度下限: 空结果/加载失败时也要放得下空态与重试行。
const double _kMinPanelHeight = 200;

/// 原实现的比例上限(0.8 屏高)。**必须与原值一致**: 内容超过它时几何与改前逐 dp 相同。
const double _kPanelRatio = 0.8;

Future<void> showSimilarSongs(
  BuildContext context, {
  required rust.SongDto song,
  required void Function(rust.Playlist playlist) onOpenPlaylist,
  SimilarSongsLoader? loadSongs,
  SimilarPlaylistsLoader? loadPlaylists,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => SafeArea(
      child: _SimilarSheet(
        song: song,
        onOpenPlaylist: onOpenPlaylist,
        loadSongs:
            loadSongs ??
            (id, limit) => rust.similarSongs(songId: id, limit: limit),
        loadPlaylists:
            loadPlaylists ??
            (id, limit) => rust.similarPlaylists(songId: id, limit: limit),
      ),
    ),
  );
}

class _SimilarSheet extends StatefulWidget {
  const _SimilarSheet({
    required this.song,
    required this.onOpenPlaylist,
    required this.loadSongs,
    required this.loadPlaylists,
  });

  final rust.SongDto song;
  final void Function(rust.Playlist playlist) onOpenPlaylist;
  final SimilarSongsLoader loadSongs;
  final SimilarPlaylistsLoader loadPlaylists;

  @override
  State<_SimilarSheet> createState() => _SimilarSheetState();
}

class _SimilarSheetState extends State<_SimilarSheet> {
  List<rust.SongDto>? _songs;
  List<rust.Playlist>? _playlists;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final results = await Future.wait([
        retryNetwork(() => widget.loadSongs(widget.song.id, 30)),
        retryNetwork(() => widget.loadPlaylists(widget.song.id, 12)),
      ]);
      if (!mounted) return;
      setState(() {
        _songs = results[0] as List<rust.SongDto>;
        _playlists = results[1] as List<rust.Playlist>;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = friendlyError(e));
    }
  }

  /// 面板内容高: 标题区 + 歌曲行 + (有相似歌单时)那一段区块。
  ///
  /// 歌曲行是 `SongRow.cardPreview`, 行高由 [layout.dart] 的 `rowHeightBox` 定成
  /// 56 × 系统字号, 所以用 [AppMetrics.rowExtent] 的默认基准; 行数还没拿到
  /// (取数中/出错) 时返回 null ⇒ 调用方传 `double.infinity`, 退回旧的 0.8 屏高。
  double? _contentHeight(AppMetrics metrics) {
    final songs = _songs;
    if (songs == null) return null;
    final playlists = _playlists;
    return _kSheetChromeHeight +
        _kListBottomPadding +
        songs.length * metrics.rowExtent() +
        (playlists != null && playlists.isNotEmpty
            ? _kPlaylistSectionChrome +
                  coverCardStripHeight(
                    context,
                    cover: 100,
                    lines: const [(11, 2)],
                  )
            : 0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final songs = _songs;
    final playlists = _playlists;
    // 高度内容驱动(2026-12-02 自适应留白): 由「标题 + 歌曲行 × 行高 + 歌单区块」
    // 定高, 比例上限仍是 0.8 屏高 ⇒ 长结果(内容超过上限)的几何与改前逐 dp 相同,
    // 只有 5~10 条这种短结果面板收身。
    final metrics = AppMetrics.of(context);
    final height = metrics.sheetHeightFor(
      contentHeight: _contentHeight(metrics) ?? double.infinity,
      ratio: _kPanelRatio,
      minHeight: _kMinPanelHeight,
    );
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SheetHeader(
            title: trArgs('和《{0}》相似', <Object?>[widget.song.name]),
            subtitle: widget.song.artist,
            leading: CoverArt(url: widget.song.coverUrl, size: 40, radius: 4),
          ),
          const Divider(height: 1),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: theme.colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(onPressed: _load, child: Text(tr('重试'))),
                ],
              ),
            )
          else if (songs == null)
            const Expanded(child: LoadingView())
          else
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  if (songs.isEmpty)
                    EmptyView(
                      padding: EdgeInsets.all(16),
                      title: tr('没有找到相似歌曲'),
                    ),
                  for (var i = 0; i < songs.length; i++)
                    SongRow.cardPreview(
                      song: songs[i],
                      // 行尾 "..." = 统一歌曲菜单(相似歌曲没有专属来源, 用 other)
                      menuSource: SongActionSource.other,
                      tapOnlyWhenPlayable: true,
                      onTap: () {
                        Navigator.pop(context);
                        PlaybackBridge.instance.playSongs(songs, i);
                      },
                    ),
                  if (playlists != null && playlists.isNotEmpty) ...[
                    const Divider(height: 24),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Text(
                        tr('相似歌单'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    // 条高 = 封面 100 + 间距 4 + 两行 11sp 标签(labelSmall)+ 2 余量,
                    // 不再写死 150(1.625 字号下两行标签要 51.9, 卡片会竖溢 6dp)。
                    SizedBox(
                      height: coverCardStripHeight(
                        context,
                        cover: 100,
                        lines: const [(11, 2)],
                      ),
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: playlists.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (context, i) {
                          final pl = playlists[i];
                          return SizedBox(
                            width: 100,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () {
                                Navigator.pop(context);
                                widget.onOpenPlaylist(pl);
                              },
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  CoverArt(
                                    url: pl.coverUrl,
                                    size: 100,
                                    radius: 8,
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    pl.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
