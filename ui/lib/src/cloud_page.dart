import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;

import 'adaptive_text.dart';
import 'app_sheet.dart';
import 'async_view.dart';
import 'cover_art.dart';
import 'file_pick.dart' show pickAudioFile;
import 'layout.dart';
import 'net_retry.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'paged_list_view.dart' show OffsetPager;
import 'rust/api_all.dart' as rust;
import 'song_actions.dart';
import 'toast.dart' show showToast;
import 'i18n/i18n.dart';

/// 音乐云盘页(我的 → 音乐云盘).
///
/// 依赖全部注入(取数/删除/播放), 便于 widget 测试不联网、不碰 FFI:
/// - [loadPage]: 拉一页云盘条目(`limit`/`offset`), 生产走 `rust.userCloud`;
/// - [deleteSongs]: 删除(入参是**云盘条目 id**, 即 [rust.CloudSong.id]), 生产走 `rust.cloudDelete`;
/// - [onPlay]: 点行播放, 由入口(mine_view)注入现有播放器; 不注入则行不可点。
///
/// 上传(NOS 分片)本轮不做, 空态文案直接指路官方 App。

/// 云盘一页的条数(上游 limit).
const int kCloudPageSize = 100;

/// 字节数 → 人能读的大小(`3.8 MB` / `512 KB` / `1.2 GB`)。
///
/// 云盘行副标题要显示文件大小, 而 4 000 000 这种原始字节数用户读不出来。
/// 只保留 1 位小数(1024 进制), 0 字节给空串(老数据没 fileSize 时不要显示 "0 B")。
String formatBytes(int bytes) {
  if (bytes <= 0) return '';
  const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  // 字节数不带小数(B 档没有意义), 其余档保留 1 位
  final text = unit == 0 ? value.round().toString() : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

/// 云盘行副标题: 歌手 · 大小(歌手为空就只显示大小)。
String cloudSubtitle(rust.CloudSong song) {
  final size = formatBytes(song.size.toInt());
  if (song.artist.isEmpty) return size;
  return size.isEmpty ? song.artist : '${song.artist} · $size';
}

typedef CloudPageLoader = Future<rust.CloudPage> Function(
  int limit,
  int offset,
);
typedef CloudDeleter = Future<bool> Function(Uint64List ids);

/// 上传本地文件: 入参是本地绝对路径, 返回新歌 id/歌名(生产走 rust.cloudUpload)。
typedef CloudUploader = Future<rust.CloudUploadResult> Function(String path);

/// 云盘条目 → 歌曲菜单/播放用的 [rust.SongDto] 视图.
///
/// 云盘条目没有时长/VIP 等字段, 只填歌曲操作与播放真正用到的身份/展示字段.
rust.SongDto _cloudSongAsSong(rust.CloudSong song) => rust.SongDto(
  id: song.songId,
  name: song.name,
  artist: song.artist,
  artistId: BigInt.zero,
  album: song.album,
  albumId: BigInt.zero,
  coverUrl: song.coverUrl,
  durationMs: BigInt.zero,
  fee: 0,
  vip: false,
  paid: false,
  playable: true,
);

/// 打开音乐云盘页(入口只需一行).
Future<void> showCloudPage(
  BuildContext context, {
  CloudPageLoader? loadPage,
  CloudDeleter? deleteSongs,
  CloudUploader? upload,
  Future<String?> Function()? pickFile,
  void Function(rust.CloudSong song)? onPlay,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => CloudPage(
        loadPage: loadPage,
        deleteSongs: deleteSongs,
        upload: upload,
        pickFile: pickFile,
        onPlay: onPlay,
      ),
    ),
  );
}

class CloudPage extends StatefulWidget {
  const CloudPage({
    super.key,
    this.loadPage,
    this.deleteSongs,
    this.upload,
    this.pickFile,
    this.onPlay,
  });

  final CloudPageLoader? loadPage;
  final CloudDeleter? deleteSongs;

  /// 上传实现(缺省 rust.cloudUpload)
  final CloudUploader? upload;

  /// 选文件实现(缺省跨平台 pickAudioFile); 测试注入固定路径
  final Future<String?> Function()? pickFile;
  final void Function(rust.CloudSong song)? onPlay;

  @override
  State<CloudPage> createState() => _CloudPageState();
}

class _CloudPageState extends State<CloudPage> {
  /// 分页状态(条目/offset/是否还有更多)交给统用的 [OffsetPager], 本页只负责排版.
  ///
  /// 没有直接换成 [PagedListView]: 那个组件只能整体重载, 而云盘页要在列表里就地
  /// 删除一行(重载会丢掉已翻到的页与滚动位置), 首行还要显示每页随包带回的容量
  /// 信息; 上游也只给 `more` 标志, 没有 cursor 可用.
  late final OffsetPager<rust.CloudSong> _pager = OffsetPager<rust.CloudSong>(
    pageSize: kCloudPageSize,
    load: _loadPage,
  );
  late Future<List<rust.CloudSong>> _future;
  bool _loadingMore = false;
  bool _deleting = false;
  bool _uploading = false;

  /// 云盘容量(第一页带回来的 count/size/maxSize, 只用于 AppBar 下的说明行)
  int _total = 0;
  int _used = 0;
  int _capacity = 0;

  CloudPageLoader get _loader =>
      widget.loadPage ??
      (limit, offset) => rust.userCloud(limit: limit, offset: offset);
  CloudDeleter get _deleter =>
      widget.deleteSongs ?? (ids) => rust.cloudDelete(ids: ids);
  CloudUploader get _uploader =>
      widget.upload ?? (path) => rust.cloudUpload(filePath: path);

  @override
  void initState() {
    super.initState();
    _future = _pager.fetch(reset: true);
  }

  /// 取一页并与 [OffsetPager] 对接: 顺带记下容量信息(上游把 count/size/maxSize
  /// 放在每一页的返回值里)。
  Future<({List<rust.CloudSong> items, bool hasMore})> _loadPage(
    int limit,
    int offset,
  ) async {
    final page = await _loader(limit, offset);
    _total = page.count.toInt();
    _used = page.size.toInt();
    _capacity = page.maxSize.toInt();
    return (items: page.songs, hasMore: page.more && page.songs.isNotEmpty);
  }

  Future<void> _refresh() async {
    final next = _pager.fetch(reset: true);
    // 用块体: 箭头体把 Future 当 setState 回调返回值, Flutter 会断言失败
    setState(() {
      _future = next;
    });
    // RefreshIndicator 要等取数结束才收起转圈
    await next.catchError((_) => <rust.CloudSong>[]);
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_pager.hasMore) return;
    setState(() {
      _loadingMore = true;
    });
    try {
      final next = _pager.fetch(reset: false);
      await next;
      if (mounted) {
        setState(() {
          _future = next;
        });
      }
    } catch (e) {
      if (mounted) {
        showToast(
          context,
          trArgs('加载更多失败: {0}', <Object?>[friendlyError(e)]),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _loadingMore = false;
        });
      }
    }
  }

  /// 上传: 选文件 → 调 Rust 五步流程(查重/取 token/上传/转码/发布)。
  /// Rust 是阻塞式一次调用(最长约 1 分钟), 所以这里用不可取消的进度对话框。
  Future<void> _upload() async {
    if (_uploading) return;
    final String? path;
    try {
      path = await (widget.pickFile ?? pickAudioFile)();
    } catch (e) {
      if (mounted) {
        showToast(
          context,
          trArgs('选择文件失败: {0}', <Object?>[friendlyError(e)]),
          isError: true,
        );
      }
      return;
    }
    if (path == null || !mounted) return;
    final upload = _uploader;
    setState(() => _uploading = true);
    final navigator = Navigator.of(context, rootNavigator: true);
    var dialogShown = true;
    unawaited(
      showAppDialog<void>(
        context,
        barrierDismissible: false,
        builder: (_) => const _UploadingDialog(),
      ).then((_) => dialogShown = false),
    );
    try {
      final result = await upload(path);
      if (dialogShown) navigator.pop();
      if (!mounted) return;
      showToast(
        context,
        result.instant
            ? trArgs('云盘里已有同一文件, 已直接收录「{0}」', <Object?>[result.name])
            : trArgs('已上传「{0}」, 正在刷新列表', <Object?>[result.name]),
      );
      await _refresh();
    } catch (e) {
      if (dialogShown) navigator.pop();
      if (mounted) {
        showToast(
          context,
          trArgs('上传失败: {0}', <Object?>[friendlyError(e)]),
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _delete(rust.CloudSong song) async {
    if (_deleting) return;
    final ok = await showAppDialog<bool>(
      context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('从云盘删除')),
        content: Text(trArgs('「{0}」删除后需要重新上传才能恢复。', <Object?>[song.name])),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _deleting = true;
    });
    try {
      final done = await _deleter(Uint64List.fromList(<int>[song.id.toInt()]));
      if (!mounted) return;
      if (!done) {
        showToast(context, tr('删除失败，请稍后重试'), isError: true);
        return;
      }
      setState(() {
        _pager.removeWhere((s) => s.id == song.id);
        _future = Future<List<rust.CloudSong>>.value(_pager.items);
      });
      showToast(context, tr('已从云盘删除'));
    } catch (e) {
      if (mounted) {
        showToast(
          context,
          trArgs('删除失败: {0}', <Object?>[friendlyError(e)]),
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _deleting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('音乐云盘')),
        actions: [
          IconButton(
            tooltip: tr('上传音频到云盘'),
            icon: _uploading
                // token-ok: 进度图标固定 18dp, 与 IconButton 图标同档
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file_outlined),
            onPressed: _uploading ? null : _upload,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: AsyncView<List<rust.CloudSong>>(
          future: _future,
          onRetry: _refresh,
          emptyText: tr('云盘还没有歌曲, 点右上角上传音频'),
          builder: (context, songs, reload) => _list(context, songs, reload),
        ),
      ),
    );
  }

  Widget _list(
    BuildContext context,
    List<rust.CloudSong> songs,
    VoidCallback reload,
  ) {
    final bodySmall = Theme.of(context).textTheme.bodySmall;
    return ListView.builder(
      // 内容不足一屏时也要能下拉刷新
      physics: const AlwaysScrollableScrollPhysics(),
      // 底部 = 呼吸量 + 还没被底部条吃掉的手势区(见 listBottomPadding)
      padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
      itemCount: songs.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) return _capacityLine(context, bodySmall);
        if (index == songs.length + 1) {
          return _footer(context, songs, bodySmall);
        }
        final song = songs[index - 1];
        final actionsHost = AppActions.maybeOf(context);
        final menuSong = _cloudSongAsSong(song);
        final VoidCallback? menuAction = actionsHost == null
            ? null
            : () => showSongActionsSheet(
                context,
                menuSong,
                actionsHost,
                source: SongActionSource.other,
              );
        // 行高统一 56 × 系统字号(列表行审计 C 级 · 纵向 pitch)
        return LayoutBuilder(
          builder: (context, box) => rowHeightBox(
            context,
            GestureDetector(
              onSecondaryTap: menuAction,
              child: ListTile(
                contentPadding: kCardRowPadding,
                leading: CoverArt(url: song.coverUrl, size: 48, radius: 6),
                title: AdaptiveText(song.name),
                subtitle: Text(
                  cloudSubtitle(song),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: capRowTrailing(
                  box.maxWidth,
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: tr('删除'),
                        icon: const Icon(Icons.delete_outline),
                        onPressed: _deleting ? null : () => _delete(song),
                      ),
                      if (actionsHost != null)
                        SongOverflowButton(
                          song: menuSong,
                          host: actionsHost,
                          size: 20,
                          source: SongActionSource.other,
                        ),
                    ],
                  ),
                ),
                onTap: widget.onPlay == null
                    ? null
                    : () => widget.onPlay!(song),
                onLongPress: menuAction == null
                    ? null
                    : () {
                        if (isAndroidPlatform) HapticFeedback.selectionClick();
                        menuAction();
                      },
              ),
            ),
          ),
        );
      },
    );
  }

  /// AppBar 下面的容量/条数说明行(上游没给就整行不显示, 不占位)
  Widget _capacityLine(BuildContext context, TextStyle? style) {
    final parts = <String>[
      if (_total > 0) trArgs('{0} 首', <Object?>[_total]),
      if (_used > 0) trArgs('已用 {0}', <Object?>[formatBytes(_used)]),
      if (_capacity > 0) trArgs('共 {0}', <Object?>[formatBytes(_capacity)]),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: kSectionHeaderPadding,
      child: Text(parts.join(' · '), style: style),
    );
  }

  Widget _footer(
    BuildContext context,
    List<rust.CloudSong> songs,
    TextStyle? style,
  ) {
    if (songs.isEmpty) return const SizedBox.shrink();
    if (_pager.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: kSectionHeaderGap),
        child: Center(
          child: TextButton(
            onPressed: _loadingMore ? null : _loadMore,
            child: Text(_loadingMore ? tr('加载中…') : tr('加载更多')),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: kSectionHeaderGap),
      child: Center(child: Text(tr('已全部加载'), style: style)),
    );
  }
}

/// 上传进度对话框: 上传+转码+发布是 Rust 里一次调用, 只能给不确定进度。
class _UploadingDialog extends StatelessWidget {
  const _UploadingDialog();

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Row(
        children: [
          // token-ok: 对话框内进度圈固定 22dp, 不参与页面栅格
          SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
          SizedBox(width: kSectionGap),
          Expanded(
            child: Text(tr('正在上传并等待云端转码…\n(大文件可能需要几十秒)'), softWrap: true),
          ),
        ],
      ),
    );
  }
}
