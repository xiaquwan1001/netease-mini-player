// 电台发现页(只读): 顶部分类胶囊(dj_catelist) → 选中分类拉推荐电台(dj_recommend_type),
// 「精选」分类显示 dj_category_recommend 的各分类精选.
// 中部榜单页签: 热门/新晋/付费(播客榜) + 主播(最热主播榜).
//
// 命名口径(2026-11): 网易云 8.0 起「电台」在产品层已正式更名「播客」
// (接口仍是 djradio/dj_program, 未迁移)。UI 文案统一叫「播客」，
// 不再混用「电台」。
// 点行打开已有 showPodcastDetail(由调用方注入 onOpenRadio, 以便复用上层播放回调).
// 只读, 不做订阅等写操作; 全部接口匿名可用.
import 'package:material_ui/material_ui.dart';

import 'adaptive_text.dart';
import 'async_view.dart';
import 'cover_art.dart';
import 'error_views.dart';
import 'net_retry.dart';
import 'playback_bridge.dart';
import 'rust/api_all.dart' as rust;
import 'song_actions.dart';
import 'state_views.dart';
import 'format.dart' show formatDurationMs;
import 'layout.dart';
import 'i18n/i18n.dart';

/// 可注入加载器(测试用 mock)
typedef LoadRadioHome = Future<rust.RadioExploreHome?> Function();
typedef LoadRadioRecommend = Future<List<rust.PodcastRadio>> Function(
  BigInt cateId,
);
typedef LoadRadioToplist = Future<rust.RadioToplistDto?> Function(String kind);

/// 点电台行(调用方接 showPodcastDetail + 播放回调)
typedef OnOpenRadio = void Function(
  BuildContext context,
  rust.PodcastRadio radio,
);

class RadioExplorePage extends StatefulWidget {
  const RadioExplorePage({
    super.key,
    this.loadHome,
    this.loadRecommend,
    this.loadToplist,
    this.onOpenRadio,
  });

  final LoadRadioHome? loadHome;
  final LoadRadioRecommend? loadRecommend;
  final LoadRadioToplist? loadToplist;
  final OnOpenRadio? onOpenRadio;

  @override
  State<RadioExplorePage> createState() => _RadioExplorePageState();
}

class _RadioExplorePageState extends State<RadioExplorePage> {
  rust.RadioExploreHome? _home;
  String? _error;
  bool _loading = true;

  /// 当前选中分类: null = 精选(各分类推荐聚合)
  rust.RadioCategory? _selected;
  String _topKind = 'hot';

  // 两块独立换代。重选同一个胶囊也要重新加载，不能只比较分类 ID / 榜单名。
  late Key _recommendKey;
  late Key _toplistKey;

  LoadRadioHome get _loadHome =>
      widget.loadHome ?? () => retryNetwork(() => rust.radioExploreHome());

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final home = await _loadHome();
      if (!mounted) return;
      setState(() {
        _home = home;
        _recommendKey = UniqueKey();
        _toplistKey = UniqueKey();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  void _selectCategory(rust.RadioCategory? cat) {
    setState(() {
      _selected = cat;
      _recommendKey = UniqueKey();
    });
  }

  void _selectToplist(String kind) {
    setState(() {
      _topKind = kind;
      _toplistKey = UniqueKey();
    });
  }

  void _openRadio(rust.PodcastRadio radio) {
    widget.onOpenRadio?.call(context, radio);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('播客广场'))),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) return const LoadingView();
    if (_error != null) {
      return ListView(
        children: [
          const SizedBox(height: 80),
          Icon(
            Icons.cloud_off,
            size: 48,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              trArgs('加载失败: {0}', <Object?>[_error]),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: FilledButton(onPressed: _load, child: Text(tr('重试'))),
          ),
        ],
      );
    }
    final home = _home;
    final categories = home?.categories ?? const <rust.RadioCategory>[];
    final selected = _selected;
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
            sliver: SliverMainAxisGroup(
              slivers: [
                SliverToBoxAdapter(
                  child: _CategoryChips(
                    categories: categories,
                    selectedId: selected?.id,
                    onSelected: _selectCategory,
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 12)),
                if (selected == null)
                  SliverList.list(children: _buildPicks(context, home))
                else
                  _buildRecommend(context, selected),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
                _ToplistTabs(
                  kind: _topKind,
                  onKindChanged: _selectToplist,
                  requestKey: _toplistKey,
                  load: widget.loadToplist,
                  onOpenRadio: (ctx, radio) => _openRadio(radio),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildPicks(BuildContext context, rust.RadioExploreHome? home) {
    final picks = home?.picks ?? const <rust.RadioPick>[];
    if (picks.isEmpty) {
      return [
        SizedBox(height: 32),
        EmptyView(
          padding: EdgeInsets.zero,
          icon: Icons.radio,
          title: tr('暂无精选播客'),
        ),
        SizedBox(height: 32),
      ];
    }
    return [
      for (final g in picks) ...[
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Text(
            g.categoryName,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final r in g.radios)
          _RadioRow(
            radio: r,
            trailing: r.playCount > BigInt.zero ? _fmtCount(r.playCount) : '',
            onTap: () => _openRadio(r),
          ),
      ],
    ];
  }

  Widget _buildRecommend(BuildContext context, rust.RadioCategory category) {
    final load = widget.loadRecommend;
    return _radioList<List<rust.PodcastRadio>>(
      requestKey: _recommendKey,
      load: () =>
          load?.call(category.id) ?? rust.radioRecommend(cateId: category.id),
      emptyText: tr('该分类暂无推荐播客'),
      emptyIcon: Icons.radio,
      rows: (list) => [
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Text(
            trArgs('「{0}」推荐播客', <Object?>[category.name]),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        for (final r in list)
          _RadioRow(
            radio: r,
            trailing: r.playCount > BigInt.zero ? _fmtCount(r.playCount) : '',
            onTap: () => _openRadio(r),
          ),
      ],
    );
  }
}

/// 分类和榜单各自持有 AsyncView，切换时旧结果失效，滚出屏幕后不重取。
/// 四态都返回 sliver，长列表仍由同一个滚动视口按需构建行。
Widget _radioList<T extends Object>({
  required Key requestKey,
  required Future<T?> Function() load,
  required String emptyText,
  IconData? emptyIcon,
  required List<Widget> Function(T data) rows,
}) {
  return AsyncView<T?>(
    key: requestKey,
    load: load,
    emptyText: emptyText,
    loadingBuilder: (_) => const SliverToBoxAdapter(
      child: LoadingView(padding: EdgeInsets.all(24)),
    ),
    errorBuilder: (_, error, retry) => SliverToBoxAdapter(
      child: FullError(
        message: trArgs('加载失败: {0}', <Object?>[friendlyError(error)]),
        onRetry: retry,
      ),
    ),
    emptyBuilder: (_) => SliverToBoxAdapter(
      child: EmptyView(
        padding: EdgeInsets.symmetric(vertical: emptyIcon == null ? 24 : 32),
        icon: emptyIcon,
        title: emptyText,
      ),
    ),
    builder: (_, data, _) => SliverList.list(children: rows(data!)),
  );
}

// ---------------- 分类胶囊 ----------------

class _CategoryChips extends StatelessWidget {
  const _CategoryChips({
    required this.categories,
    required this.selectedId,
    required this.onSelected,
  });

  final List<rust.RadioCategory> categories;
  final BigInt? selectedId;
  final void Function(rust.RadioCategory? cat) onSelected;

  @override
  Widget build(BuildContext context) {
    // chip 条高度由标签实测高决定(见 layout.dart 的 chipStripHeightFor):
    // 写死 40 时 1.625 字号下 chip 被纵向压扁。
    return SizedBox(
      height: chipStripHeightFor(context),
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: Text(tr('精选')),
              selected: selectedId == null,
              onSelected: (_) => onSelected(null),
            ),
          ),
          for (final c in categories)
            Padding(
              padding: EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(c.name),
                selected: selectedId == c.id,
                onSelected: (_) => onSelected(c),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------- 推荐电台行 ----------------

class _RadioRow extends StatelessWidget {
  const _RadioRow({required this.radio, required this.onTap, this.trailing});

  final rust.PodcastRadio radio;
  final VoidCallback onTap;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      if (radio.djName.isNotEmpty) radio.djName,
      if (radio.programCount > BigInt.zero)
        trArgs('{0} 集', <Object?>[radio.programCount]),
      if (trailing != null && trailing!.isNotEmpty) trailing!,
    ].join(' · ');
    return ListTile(
      // token-ok: 父容器(外层 ListView)已做 kPagePadding(12) 水平内缩,
      // 行内再加就是三重叠加; 0 让头像与页面标题线严格共线
      // (列表行审计 C 级: 这 5 处不是缺陷, 是「父容器已内缩」的正确写法)
      contentPadding: EdgeInsets.zero,
      leading: CoverArt(url: radio.coverUrl, size: 48, radius: 6),
      title: AdaptiveText(radio.name),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle, overflow: TextOverflow.ellipsis, maxLines: 1),
      trailing: Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

// ---------------- 榜单页签 ----------------

class _ToplistTabs extends StatelessWidget {
  const _ToplistTabs({
    required this.kind,
    required this.onKindChanged,
    required this.requestKey,
    required this.load,
    required this.onOpenRadio,
  });

  final String kind;
  final void Function(String kind) onKindChanged;
  final Key requestKey;
  final LoadRadioToplist? load;
  final OnOpenRadio onOpenRadio;

  static List<(String, String)> get _kinds => <(String, String)>[
    ('hot', tr('热门')),
    ('new', tr('新晋')),
    ('pay', tr('付费')),
    ('popular', tr('主播')),
    ('program', tr('节目')),
  ];

  @override
  Widget build(BuildContext context) {
    return SliverMainAxisGroup(
      slivers: [
        SliverList.list(
          children: [
            Text(tr('播客榜单'), style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            SizedBox(
              height: chipStripHeightFor(context),
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final (k, label) in _kinds)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(label),
                        selected: kind == k,
                        onSelected: (_) => onKindChanged(k),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        _radioList<rust.RadioToplistDto>(
          requestKey: requestKey,
          load: () async {
            final t = await (load?.call(kind) ?? rust.radioToplist(kind: kind));
            if (t == null ||
                (t.radios.isEmpty && t.djs.isEmpty && t.programs.isEmpty)) {
              return null;
            }
            return t;
          },
          emptyText: tr('该榜单暂无数据'),
          rows: (t) => _buildEntries(context, t),
        ),
      ],
    );
  }

  /// 节目榜单曲旁路: 播放点击仍打开节目/播放链, 长按、右键和行尾按钮则
  /// 共用歌曲菜单, 且三处都把同一个 `program.song` 传下去。
  Widget _programRow(BuildContext context, rust.RadioRankedProgramDto ranked) {
    final program = ranked.program;
    final song = program.song;
    final menuAction = song == null
        ? null
        : songMenuAction(context, song, source: SongActionSource.radio);
    return songMenuTile(
      onMenu: menuAction,
      builder: (onLongPress) => ListTile(
        // token-ok: 父容器(外层 ListView)已做 kPagePadding(12) 水平内缩,
        // 行内再加就是三重叠加; 0 让封面/序号与页面标题线严格共线
        // (列表行审计 C 级: 这 5 处不是缺陷, 是「父容器已内缩」的正确写法)
        contentPadding: EdgeInsets.zero,
        leading: _rankBadge(ranked.rank, program.coverUrl ?? ''),
        title: AdaptiveText(program.name),
        subtitle: Text(
          [
            if (program.radioName.isNotEmpty) program.radioName,
            if (program.djName.isNotEmpty) program.djName,
            formatDurationMs(program.durationMs),
          ].join(' · '),
          overflow: TextOverflow.ellipsis,
          maxLines: 1,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(song != null ? Icons.play_arrow : Icons.chevron_right),
            if (menuAction != null)
              SongOverflowButton(song: song!, source: SongActionSource.radio),
          ],
        ),
        onTap: () => _openProgram(context, program),
        onLongPress: onLongPress,
      ),
    );
  }

  /// 节目榜点行: 有音频且播放能力可用时直接播放(走 PlaybackBridge 单入口);
  /// 无音频本体回落打开所属电台详情(只读榜单接口部分节目不带 song).
  void _openProgram(BuildContext context, rust.PodcastProgramDto p) {
    final song = p.song;
    if (song != null && PlaybackBridge.instance.canPlaySongs) {
      PlaybackBridge.instance.playSongs([song], 0);
      return;
    }
    onOpenRadio(
      context,
      rust.PodcastRadio(
        id: p.radioId,
        name: p.radioName.isEmpty ? p.name : p.radioName,
        description: p.description,
        djName: p.djName,
        djId: BigInt.zero,
        programCount: BigInt.zero,
        playCount: BigInt.zero,
        subCount: BigInt.zero,
      ),
    );
  }

  List<Widget> _buildEntries(BuildContext context, rust.RadioToplistDto t) {
    return [
      // 节目榜也可能带有可播放的 SongDto。它不是普通播客资源行: 这里的动作对象
      // 必须是 program.song, 不能把 program.id 传给歌曲菜单；没有 song 的节目
      // 保持原来的「打开所属播客」旁路。
      for (final pr in t.programs) _programRow(context, pr),
      for (final r in t.radios)
        ListTile(
          // token-ok: 父容器(外层 ListView)已做 kPagePadding(12) 水平内缩,
          // 行内再加就是三重叠加; 0 让封面/序号与页面标题线严格共线
          // (列表行审计 C 级: 这 5 处不是缺陷, 是「父容器已内缩」的正确写法)
          contentPadding: EdgeInsets.zero,
          leading: _rankBadge(r.rank, r.coverUrl),
          title: AdaptiveText(r.name),
          subtitle: Text(
            [
              r.djName,
              if (r.programCount > BigInt.zero)
                trArgs('{0} 集', <Object?>[r.programCount]),
              _fmtCount(r.playCount),
            ].where((s) => s.isNotEmpty).join(' · '),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => onOpenRadio(
            context,
            rust.PodcastRadio(
              id: r.radioId,
              name: r.name,
              coverUrl: r.coverUrl.isEmpty ? null : r.coverUrl,
              description: r.rcmdText,
              djName: r.djName,
              // 排行榜通道不带 dj.userId; 详情页会用 podcastRadio 补齐
              djId: BigInt.zero,
              programCount: r.programCount,
              playCount: r.playCount,
              subCount: r.subCount,
            ),
          ),
        ),
      // 主播榜: 用户行, 不跳详情(电台详情需要 radioId)
      for (final d in t.djs)
        ListTile(
          // token-ok: 父容器(外层 ListView)已做 kPagePadding(12) 水平内缩,
          // 行内再加就是三重叠加; 0 让封面/序号与页面标题线严格共线
          // (列表行审计 C 级: 这 5 处不是缺陷, 是「父容器已内缩」的正确写法)
          contentPadding: EdgeInsets.zero,
          leading: _rankBadge(d.rank, d.avatarUrl),
          title: AdaptiveText(d.nickname),
          subtitle: Text(
            trArgs('热度 {0} · 粉丝 {1}', <Object?>[
              _fmtCount(d.score),
              _fmtCount(d.followedCount),
            ]),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
        ),
    ];
  }

  Widget _rankBadge(int rank, String imageUrl) {
    return SizedBox(
      width: 48,
      height: 48,
      child: Stack(
        children: [
          CoverArt(url: imageUrl, size: 48, radius: 6),
          Positioned(
            left: 0,
            top: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: rank <= 3 ? Colors.deepOrange : Colors.black54,
                borderRadius: const BorderRadius.only(
                  bottomRight: Radius.circular(6),
                ),
              ),
              child: Text(
                '$rank',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _fmtCount(BigInt n) {
  final v = n.toInt();
  if (v < 10000) return '$v';
  final w = v / 10000;
  final s = w >= 100
      ? w.round().toString()
      : w.toStringAsFixed(1).replaceAll('.0', '');
  return trArgs('{0}万', <Object?>[s]);
}
