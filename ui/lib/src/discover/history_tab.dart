import 'package:material_ui/material_ui.dart';

import '../async_view.dart';
import '../daily_cache.dart';
import '../daily_refresh.dart' show DailyRefresh;
import '../error_views.dart' show FullError;
import '../net_retry.dart' show friendlyError, retryNetwork;
import '../playback_bridge.dart';
import '../rust/api_all.dart' as rust;
import '../state_views.dart';
import '../song_actions.dart' show SongActionSource;
import '../song_tile.dart' show SongRow;
import 'discover_types.dart';
import '../i18n/i18n.dart';

/// 历史日推的一行: 在线日期 / 本地缓存日期 / 两者都有(合并去重后只留一行).
///
/// 2026-12-03 化简(用户口径): 日推的本地存储只留曲目, 所以这里不再有歌单字段,
/// 也不再做"歌单清单与更早某天相同/某首歌更早已出现过"的展示折叠 —— 那些是
/// 旧数据缺陷(某天只留了 2~3 首, 隔天重复)在显示层的补丁, 根因已在
/// `daily_cache.dart` 修掉(短响应不再被锁死、零点窗口内取到的缓存会重取)。
class _HistoryEntry {
  const _HistoryEntry({
    required this.date,
    required this.remote,
    this.songs = const <rust.SongDto>[],
  });

  /// YYYY-MM-DD
  final String date;

  /// 服务端历史日推里有这一天(VIP 才能取到曲目)
  final bool remote;

  /// 这一天本地缓存的推荐**曲目**(可能为空; 已按 id 去重).
  /// 在线日期不展示它 —— 接口结果更新。
  final List<rust.SongDto> songs;

  bool get hasLocal => songs.isNotEmpty;
}

/// 在线日期取失败、本地也没有缓存时的整屏错误: 文案已经过 [friendlyError],
/// 包成异常只是为了让 [AsyncView] 把它当"错误态"渲染(不让它再被重试一遍)。
class _HistoryDatesError implements Exception {
  const _HistoryDatesError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 「历史日推」页签: 在线日期 + 本地缓存按日期合并去重, 内部还有一层
/// "某一天的日推"二级页(返回键先回日期列表, 见 [PopScope]).
///
/// 两级各自是一块整页加载, 四态都收敛到 [AsyncView]:
/// - 日期列表([_HistoryDatesView]): 在线日期失败但本地有缓存时**不整屏报错**,
///   降级成列表顶部一行提示(见 [_HistoryDatesViewState._remoteError]);
/// - 某一天([_HistoryDayView]): 曲目加载, 空态仍保留"返回日期列表"头部。
class HistoryTab extends StatefulWidget {
  const HistoryTab({
    super.key,
    required this.loadDates,
    required this.loadSongs,
    this.loadLocalDays,
  });

  final DateListLoader loadDates;
  final HistorySongsLoader loadSongs;

  /// 本地缓存的天(设置里关掉缓存时由上层传 null)
  final LocalDaysLoader? loadLocalDays;

  @override
  State<HistoryTab> createState() => HistoryTabState();
}

class HistoryTabState extends State<HistoryTab>
    with AutomaticKeepAliveClientMixin {
  /// 选中的日期(非空时展示那一天的曲目)
  _HistoryEntry? _selected;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    DailyRefresh.tick.addListener(_onDailyRefresh);
  }

  @override
  void dispose() {
    DailyRefresh.tick.removeListener(_onDailyRefresh);
    super.dispose();
  }

  /// 账号变化/跨天/清缓存信号: 若正开着某一天的二级页, 退回日期列表,
  /// 让日期列表按新身份重取(否则会继续展示旧账号那天的快照曲目)。
  void _onDailyRefresh() {
    if (mounted && _selected != null) _closeDay();
  }

  void _openDay(_HistoryEntry entry) => setState(() => _selected = entry);

  void _closeDay() => setState(() => _selected = null);

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final selected = _selected;
    // 审查 P1-7.14: 「某一天的日推」是本页内部的二级层级,
    // 系统返回键 / AppBar 返回箭头都应先退回日期列表, 而不是直接关掉整页。
    return PopScope(
      canPop: selected == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _selected == null) return;
        _closeDay();
      },
      child: selected == null
          ? _HistoryDatesView(
              loadDates: widget.loadDates,
              loadLocalDays: widget.loadLocalDays,
              onOpen: _openDay,
            )
          : _HistoryDayView(
              // 换日期要重建四态, 不能复用上一天的 future
              key: ValueKey<String>(selected.date),
              entry: selected,
              loadSongs: widget.loadSongs,
              onClose: _closeDay,
            ),
    );
  }
}

/// 日期列表(一级): 在线最近 5 次 + 本地缓存按日期合并去重.
class _HistoryDatesView extends StatefulWidget {
  const _HistoryDatesView({
    required this.loadDates,
    required this.onOpen,
    this.loadLocalDays,
  });

  final DateListLoader loadDates;
  final LocalDaysLoader? loadLocalDays;
  final void Function(_HistoryEntry entry) onOpen;

  @override
  State<_HistoryDatesView> createState() => _HistoryDatesViewState();
}

class _HistoryDatesViewState extends State<_HistoryDatesView> {
  /// 在线侧失败、本地还有内容时的降级提示(不整屏报错, 见 [_load]).
  String? _remoteError;

  late Future<List<_HistoryEntry>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
    // 历史日推把**本地缓存的每一天**也合并进来: 跨天(多了一天)或者用户在设置里
    // 清空了日推缓存之后, 这张列表必须跟着变 —— 否则页面上还列着已经删掉的那几天。
    DailyRefresh.tick.addListener(_onDailyListsChanged);
  }

  @override
  void dispose() {
    DailyRefresh.tick.removeListener(_onDailyListsChanged);
    super.dispose();
  }

  void _onDailyListsChanged() {
    if (mounted) _reload();
  }

  /// 重试/刷新日期列表. 用块体: 箭头体会把 Future 变成 setState 回调的返回值,
  /// Flutter 会因此断言失败(AsyncView._reload 同款注释)。
  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  /// 在线日期与本地缓存并行加载: 本地读盘失败只是"少几行", 不能拖垮整页.
  ///
  /// 走 [AsyncView.future] 形态(而不是 load): 这一块的"取数"要合并两个来源,
  /// 在线那条自己套 [retryNetwork], 由本方法决定是降级还是整屏报错。
  Future<List<_HistoryEntry>> _load() async {
    _remoteError = null;
    final localLoader = widget.loadLocalDays;
    final localFuture = localLoader == null
        ? Future<List<DailyCacheDay>>.value(const <DailyCacheDay>[])
        : localLoader().catchError((_) => const <DailyCacheDay>[]);
    List<String>? dates;
    String? remoteError;
    try {
      dates = await retryNetwork(widget.loadDates);
    } catch (e) {
      remoteError = friendlyError(e);
    }
    final local = await localFuture;
    if (dates == null) {
      if (local.isEmpty) {
        // 在线侧失败且本地也没有缓存时才整屏报错(带重试按钮)。
        throw _HistoryDatesError(remoteError ?? '');
      }
      _remoteError = remoteError;
    }
    return _merge(dates ?? const [], local);
  }

  @override
  Widget build(BuildContext context) {
    return AsyncView<List<_HistoryEntry>>(
      future: _future,
      onRetry: _reload,
      emptyText: tr('最近 5 次日推仅黑胶 VIP 可见'),
      loadingBuilder: (_) => const LoadingView(),
      emptyBuilder: (_) => EmptyView(
        icon: Icons.vpn_key_outlined,
        title: tr('最近 5 次日推仅黑胶 VIP 可见\n(开通后明天再来就会出现在这里)'),
      ),
      errorBuilder: (_, error, retry) => FullError(
        message: error is _HistoryDatesError
            ? error.message
            : friendlyError(error),
        onRetry: retry,
      ),
      builder: (context, entries, reload) => _list(context, entries, reload),
    );
  }

  Widget _list(
    BuildContext context,
    List<_HistoryEntry> entries,
    VoidCallback reload,
  ) {
    final remoteError = _remoteError;
    final hasRemoteError = remoteError != null;
    // 非分页: 在线最近 5 次 + 本地缓存天, 条数有限
    return ListView.separated(
      itemCount: entries.length + (hasRemoteError ? 1 : 0),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        if (hasRemoteError && i == 0) {
          return ListTile(
            leading: const Icon(Icons.cloud_off_outlined),
            title: Text(tr('在线历史日推获取失败')),
            subtitle: Text(remoteError),
            trailing: TextButton(onPressed: reload, child: Text(tr('重试'))),
          );
        }
        final entry = entries[hasRemoteError ? i - 1 : i];
        return ListTile(
          leading: Icon(
            entry.remote ? Icons.history : Icons.offline_pin_outlined,
          ),
          title: Row(
            children: [
              Text(entry.date),
              if (entry.hasLocal) ...[
                const SizedBox(width: 8),
                const _LocalBadge(),
              ],
            ],
          ),
          subtitle: Text(_subtitleOf(entry)),
          onTap: () => widget.onOpen(entry),
        );
      },
    );
  }
}

/// 某一天的日推(二级): 在线日期取曲目, 纯本地日期直接展示缓存曲目.
class _HistoryDayView extends StatelessWidget {
  const _HistoryDayView({
    super.key,
    required this.entry,
    required this.loadSongs,
    required this.onClose,
  });

  final _HistoryEntry entry;
  final HistorySongsLoader loadSongs;

  /// 退回日期列表(本页内部二级层级, 不是 Navigator.pop)
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    // 纯本地日期: 没有在线取数, 直接展示缓存曲目(不进四态)
    if (!entry.remote) return _content(context, const <rust.SongDto>[]);
    return AsyncView<List<rust.SongDto>>(
      load: () => loadSongs(entry.date),
      refreshOn: DailyRefresh.tick,
      emptyText: tr('这一天没有记录'),
      loadingBuilder: (_) => const LoadingView(),
      // 空态也要保留头部(返回日期列表 + 当天标题), 所以不用统一空态而是 emptyBuilder
      emptyBuilder: (context) => _content(context, const <rust.SongDto>[]),
      errorBuilder: (_, error, retry) =>
          FullError(message: friendlyError(error), onRetry: retry),
      builder: (context, songs, _) => _content(context, songs),
    );
  }

  /// 当天头部副标题: 在线日期报接口给的曲目数(本地补上在线缺的时说明来源);
  /// 纯本地日期报缓存里的曲目数。
  String _headerSubtitle(List<rust.SongDto> songs, int remoteCount) {
    if (!entry.remote) return trArgs('缓存 {0} 首', <Object?>[entry.songs.length]);
    if (songs.length > remoteCount) {
      // 在线这天的接口会截断(2026-12-07 现场 12-06 只回了 2 首, 本地有 34 首),
      // 补上后曲目数大于在线返回的条数 —— 说清楚数字从哪来。
      return trArgs('{0} 首（本地缓存补 {1} 首）', <Object?>[
        songs.length,
        songs.length - remoteCount,
      ]);
    }
    return trArgs('{0} 首', <Object?>[songs.length]);
  }

  Widget _content(BuildContext context, List<rust.SongDto> remoteSongs) {
    // 同一天只出一份曲目: 在线在前, **本地缓存补上在线缺的**(按 id 去重)。
    // 不能只信在线: 这天的历史接口会截断(现场只回 2 首), 而列表行还写着
    // 「含缓存曲目」—— 点进去只有 2 首, 用户看到的就是「存储错位」。
    // 也不能只信本地: 在线结果更新(含「不感兴趣」删掉的那首)。
    final songs = entry.remote
        ? DailySongsCache.dedupeSongs([...remoteSongs, ...entry.songs])
        : DailySongsCache.dedupeSongs(entry.songs);
    final rows = <Widget>[];
    if (entry.remote && songs.isEmpty) {
      rows.add(ListTile(dense: true, title: Text(tr('这一天没有记录'))));
    }
    final source = entry.date == DailyRefresh.todayKey()
        ? SongActionSource.dailyRecommend
        : SongActionSource.other;
    Widget songRow(rust.SongDto s, int i) => SongRow.pageIndexed(
      song: s,
      indexText: '${i + 1}',
      // 只有今天的日推仍接受当天专属的「不感兴趣」操作; 历史日期只是回看,
      // 不能把历史曲目冒充当天日推交给菜单或播放队列。
      menuSource: source,
      // 同「推荐歌曲」页签: 点播不退出历史日推列表, 但队列来源必须保留日期能力。
      onTap: s.playable
          ? () => PlaybackBridge.instance.playSongs(songs, i, source: source)
          : null,
    );
    for (var i = 0; i < songs.length; i++) {
      rows.add(songRow(songs[i], i));
    }
    return Column(
      children: [
        ListTile(
          dense: true,
          leading: IconButton(
            tooltip: tr('返回日期列表'),
            icon: const Icon(Icons.arrow_back),
            onPressed: onClose,
          ),
          title: Text(trArgs('{0} 的日推', <Object?>[entry.date])),
          subtitle: Text(_headerSubtitle(songs, remoteSongs.length)),
        ),
        const Divider(height: 1),
        Expanded(child: ListView(children: rows)),
      ],
    );
  }
}

/// 在线日期 + 本地缓存按日期合并去重(同一天只留一行), 日期倒序.
///
/// 两条口径:
/// 1. **同一天只出一行**: 在线与本地合成一条;
/// 2. **不伪造天**: 本地没有曲目的天直接跳过(文件在 ≠ 这天有内容)。
List<_HistoryEntry> _merge(List<String> remote, List<DailyCacheDay> local) {
  final byDate = <String, _HistoryEntry>{};
  for (final raw in remote) {
    final date = raw.trim();
    if (date.isEmpty || byDate.containsKey(date)) continue;
    byDate[date] = _HistoryEntry(date: date, remote: true);
  }
  for (final day in local) {
    final songs = DailySongsCache.dedupeSongs(day.songs);
    if (songs.isEmpty) continue;
    final existing = byDate[day.date];
    byDate[day.date] = _HistoryEntry(
      date: day.date,
      remote: existing?.remote ?? false,
      songs: songs,
    );
  }
  final dates = byDate.keys.toList()..sort();
  return [for (final date in dates.reversed) byDate[date]!];
}

String _subtitleOf(_HistoryEntry entry) {
  if (entry.remote) {
    return entry.hasLocal ? tr('查看这一天的每日推荐(含缓存曲目)') : tr('查看这一天的每日推荐');
  }
  return trArgs('缓存的每日推荐: {0} 首', <Object?>[entry.songs.length]);
}

/// 「本地」标记: 这一天的内容来自本地缓存(设置里关掉缓存后不会出现).
class _LocalBadge extends StatelessWidget {
  const _LocalBadge();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        tr('本地'),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
        ),
      ),
    );
  }
}
