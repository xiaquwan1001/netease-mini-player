part of 'feed_view_body.dart';

// ───────────────────────────────────────────────────────────────────────────
// 分类横条的几何口径(渲染与"放几个"共用同一个值, 禁止两处各写 64)
// ───────────────────────────────────────────────────────────────────────────

/// 一个作者 chip 的宽度(头像 40 + 边框 4 + 文字列的实际占位)。
const double kAuthorChipWidth = 64;

// ───────────────────────────────────────────────────────────────────────────
// 「全部艺人」面板的高度口径(内容驱动, 算法见 [_AllArtistsSheetState._contentHeight])
// ───────────────────────────────────────────────────────────────────────────

/// 标题区固定高: `SheetHeader` 的 52(1.0 字号) + 下面那条 `Divider(height: 1)`。
const double _kSheetChromeHeight = 53;

/// 搜索字段行的行高: 输入框本体 40 + 上下 padding 8 + 4。
///
/// 用 [AppMetrics.rowExtent] 表达(1.0 字号下实测 = 52), **不要**写死 52: 大字号下
/// 输入框本体跟着涨, 写死会把最后一行挤出面板(口径见 `_contentHeight` 里的行高)。
double _filterRowHeight(AppMetrics metrics) => metrics.rowExtent(40) + 12;

/// 过滤到 0 行时那行「没有匹配的艺人」: `Padding(16)` 上下 + 11sp 单行。
///
/// 必须计入 [_AllArtistsSheetState._contentHeight], 否则过滤到空时面板会塌到只剩
/// 标题 + 搜索框两条缝。行高不在这里写死: 11sp 单行随字号放大
/// (见 [smallLabelLineHeightFor])。
const double _kEmptyHintPadding = 16;

/// 列表自己的底部 padding(`ListView(padding: EdgeInsets.only(bottom: 16))`)。
const double _kListBottomPadding = 16;

/// 一行艺人(双行裸 `ListTile`: 头像 40 + 名字 + 副标题)的行高。
///
/// **不能**用 `metrics.rowExtent(72)`: 那会把 40dp 头像也乘字号, 2.0 字号算 144
/// 而实测只有 104 ⇒ 每行在面板底部多留 40dp 死白。口径见
/// [avatarTileRowExtentFor]: 只放大两行文字那一段。
///
/// 16/14 是 ListTile 标题(bodyLarge)/副标题(bodyMedium)的字号, 1.5/1.43 是
/// Material 3 的行高系数; 1.0 字号下两行文字 44 + 内边距 16 = 60 < 72, 所以
/// 仍取 72 —— 既有几何逐 dp 不变。
double _artistRowExtent(BuildContext context) => avatarTileRowExtentFor(
  context,
  lines: const [(16, 1.5, 1), (14, 1.43, 1)],
  minExtent: 72,
);

/// 「全部动态」那一行(单行裸 `ListTile`: 头像 40 + 名字)的行高。
///
/// 2026-12-11 起这一行不再带副标题(原来那句「不按艺人筛选」与标题同义),
/// 1.0 字号下是 56; 2.0 字号下文字段 48 + 16 = 64 (头像不缩放, 见 [avatarTileRowExtentFor])。
double _allPostsRowExtent(BuildContext context) =>
    avatarTileRowExtentFor(context, lines: const [(16, 1.5, 1)], minExtent: 56);

/// 「本页动态 · 按互动频率排序」标题行: `Padding(16, 12, 16, 4)` + 11sp 单行。
const double _kAuthorsLabelPadding = 12 + 4;

/// 「已关注 · 本页暂无动态」标题行: `Padding(16, 0, 16, 4)` + 11sp 单行。
const double _kOthersLabelPadding = 4;

/// 两个区块之间的分割线(`Divider(height: 24)`)。
const double _kSectionDividerHeight = 24;

/// 面板高度下限: 空列表(只剩「全部动态」一行)也不被压成一条缝。
const double _kMinPanelHeight = 200;

/// 原实现的比例上限(0.75 屏高)。**必须与原值一致**: 艺人多(内容超过它)时
/// 几何与改前逐 dp 相同 —— 这次只让艺人少的面板收身。
const double _kPanelRatio = 0.75;

/// "进入全部"这类文字更长的入口 chip 宽度。
const double kAuthorChipWideWidth = 84;

/// chip 之间的水平间距(由每个 chip 自己带的 right padding 实现)。
const double kAuthorChipGap = 10;

/// 横条至少展示多少个作者 chip —— **手机预算的兜底下限**。
///
/// 之前是写死 8 且与屏宽无关: 1280 的桌面窗口与 360 的手机放同样多个,
/// 宽屏右侧留一大片空白(用户 2026-11-18: "数量可以更多, 与动态主视图等宽")。
/// 但也不能反过来按"刚好铺满"算: 360dp 上只铺得下 2 个作者, 视野比改之前更窄。
/// 所以取「铺得下多少就放多少, 但不低于 8」—— 成品是**只增不减**。
const int kAuthorChipMinVisible = 8;

/// 横条按**实际可用宽**能放下多少个作者 chip(纯函数, 便于单测)。
///
/// [availableWidth] 必须是 LayoutBuilder 给的真实可用宽(不是 MediaQuery 窗口宽:
/// 桌面有内容限宽盒、横条还可能嵌在别的容器里)。
/// [fixedLeading]/[fixedTrailing] 是两条**固定入口**("全部" / "进入全部"),
/// 它们也占位, 漏算就会让宽屏多挤掉一个作者。
/// 结果永不超过 [total], 永不低于 [minVisible](至少 1)。
int visibleAuthorCountFor({
  required double availableWidth,
  required double chipWidth,
  required double gap,
  int fixedLeading = 1,
  int fixedTrailing = 1,
  required int total,
  int minVisible = kAuthorChipMinVisible,
}) {
  if (total <= 0) return 0;
  // 无限宽(无约束容器 / 测试里的 unbounded): 全部放出
  if (!availableWidth.isFinite) return total;
  final slot = chipWidth + gap;
  var fit = slot <= 0
      ? 0
      : (availableWidth / slot).floor() - (fixedLeading + fixedTrailing);
  if (fit < minVisible) fit = minVisible;
  if (fit < 1) fit = 1;
  return fit > total ? total : fit;
}

/// 按名字过滤(纯函数, 便于单测): 空 query = 原样返回; 首尾空白忽略, 英文忽略大小写,
/// 中文按子串匹配(`name.toLowerCase().contains(query.trim().toLowerCase())`)。
///
/// 面板的过滤全在内存里做(已加载的本页作者 + 已关注列表), 不新增请求。
List<T> filterByQuery<T>(List<T> items, String query, String Function(T) name) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return items;
  return [
    for (final item in items)
      if (name(item).toLowerCase().contains(q)) item,
  ];
}

/// artistId → 艺人**绑定账号**的 userId(「全部艺人」面板里已关注区块那一行)。
///
/// 两套 id 不同: `artistId` 是艺人页/作品的主键, 而动态流 `/api/event/get/{uid}`
/// 要的是账号 uid(见 `ncm-domain` 里 `Artist` 与 `ArtistDetail` 的注释)。多数主歌手
/// 没有绑定账号 —— 实测薛之谦 artistId 5781 的动态 count=0, 其 uid 97137413 才是 17 条。
/// 所以拿 artistId 直接当 uid 请求只会得到空列表(用户看到的「选中后什么都没有」)。
///
/// 返回 null = 没有绑定账号(或绑定成 0), 调用方据此**别再发注定空的请求**。
Future<BigInt?> defaultArtistUserId(BigInt artistId) async {
  final detail = await rust.artistDetail(artistId: artistId);
  final uid = detail.userId;
  return (uid == null || uid == BigInt.zero) ? null : uid;
}

/// 横向艺人分类: "全部" + 互动频率最高的若干发布者 + 末尾"进入全部"入口
class _ArtistFilterBar extends StatelessWidget {
  const _ArtistFilterBar({
    required this.authors,
    required this.totalAuthors,
    required this.selected,
    required this.onSelected,
    required this.onOpenAll,
  });

  /// 已按互动频率排序的**全部**本页发布者(截断交给 [visibleAuthorCountFor]:
  /// 放几个由实际可用宽决定, 不再由调用方写死)
  final List<_Author> authors;

  /// 本页发布者总数(> authors.length 时"进入全部"才有意义)
  final int totalAuthors;
  final BigInt? selected;

  /// 选中回调: null = 「全部」; 否则带上作者快照(名字/头像), 供 FeedView
  /// 把选中艺人钉在横条上并切换到 ta 自己的动态流。
  final void Function(_Author? author) onSelected;
  final Future<void> Function() onOpenAll;

  @override
  Widget build(BuildContext context) {
    if (authors.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      // 定高横滑条: 头像/内边距固定, 只有 11sp 标签随字号涨(写死 84 时 1.625 下竖溢 4dp)
      height: avatarStripHeightFor(context),
      // 用 LayoutBuilder 的**真实可用宽**算放几个(MediaQuery 窗口宽会把内容限宽盒、
      // 嵌入容器的内缩都算漏)。
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 末尾"进入全部"比普通 chip 宽 20, 先扣掉, 让"刚好铺满"的算式落在实宽上
          final usable =
              constraints.maxWidth -
              2 * kPagePadding -
              (kAuthorChipWideWidth - kAuthorChipWidth);
          final count = visibleAuthorCountFor(
            availableWidth: usable,
            chipWidth: kAuthorChipWidth,
            gap: kAuthorChipGap,
            total: authors.length,
          );
          return ListView(
            scrollDirection: Axis.horizontal,
            // 水平内边距与动态列表同口径(kPagePadding): 横条与主视图左右边缘共线
            padding: const EdgeInsets.fromLTRB(
              kPagePadding,
              8,
              kPagePadding,
              4,
            ),
            children: [
              _AuthorChip(
                label: tr('全部'),
                avatarUrl: null,
                icon: Icons.all_inclusive,
                selected: selected == null,
                onTap: () => onSelected(null),
                scheme: scheme,
              ),
              for (final a in authors.take(count))
                _AuthorChip(
                  label: a.name,
                  avatarUrl: a.avatarUrl,
                  selected: selected == a.userId,
                  onTap: () => onSelected(a),
                  scheme: scheme,
                ),
              // 末尾固定一个"进入全部": 浏览所有艺人(本页 + 已关注)
              _AuthorChip(
                label: totalAuthors > count
                    ? trArgs('进入全部({0})', <Object?>[totalAuthors])
                    : tr('进入全部'),
                avatarUrl: null,
                icon: Icons.grid_view,
                selected: false,
                onTap: onOpenAll,
                scheme: scheme,
                wide: true,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 横条上的一个 chip: 整块(含圆形头像)只做**页内聚焦**。
///
/// 用户口径(2026-11-18): 横条点头像**不再**进用户空间详情, 与点 chip 其它位置
/// 完全一致 —— 同一块区域给出两种结果最容易误触; 想进这个人的主页请点下方
/// 动态卡片里的头像(那里是唯一的主页入口)。
class _AuthorChip extends StatelessWidget {
  const _AuthorChip({
    required this.label,
    required this.avatarUrl,
    required this.selected,
    required this.onTap,
    required this.scheme,
    this.icon,
    this.wide = false,
  });

  final String label;
  final String? avatarUrl;
  final bool selected;
  final VoidCallback onTap;
  final ColorScheme scheme;
  final IconData? icon;

  /// "进入全部"这类文字较长的入口用更宽的格子
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: kAuthorChipGap),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: SizedBox(
          width: wide ? kAuthorChipWideWidth : kAuthorChipWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    width: 2,
                    color: selected ? scheme.primary : Colors.transparent,
                  ),
                ),
                child: icon != null
                    ? CircleAvatar(
                        radius: 20,
                        backgroundColor: selected
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerHighest,
                        child: Icon(icon, size: 20, color: scheme.primary),
                      )
                    // 头像只是装饰, **不**包 UserAvatarTap(见类注释):
                    // 整个 chip 交给外层 InkWell 做页内聚焦。
                    : CircleCover(url: avatarUrl, size: 40),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "进入全部": 本页发布者(按互动频率) + 已关注但本页没发动态的艺人,
/// 顶部一行搜索框按名字在内存里过滤这两份列表。
/// 选中后把作者快照回传给 FeedView, 由它设置分类筛选(已关注的行只带 artistId,
/// 绑定账号由 FeedView 现查, 见 [defaultArtistUserId])。
class _AllArtistsSheet extends StatefulWidget {
  const _AllArtistsSheet({
    required this.authors,
    required this.selected,
    required this.selectedArtistId,
    required this.loadSubscribed,
  });

  final List<_Author> authors;

  /// 当前筛选的用户账号 id(null = 全部动态)
  final BigInt? selected;

  /// 当前筛选艺人的 **artistId**(可能为 null: 从横条选的本页作者只有 userId)。
  ///
  /// 「已关注」区块的行只有 artistId ⇒ 勾选态必须靠它比对, 否则那一块永远不显示
  /// 「正在看这位」(userId 与 artistId 是两套 id, 永不相等)。
  final BigInt? selectedArtistId;

  final Future<List<rust.Artist>> Function() loadSubscribed;

  @override
  State<_AllArtistsSheet> createState() => _AllArtistsSheetState();
}

class _AllArtistsSheetState extends State<_AllArtistsSheet> {
  List<rust.Artist>? _subscribed;
  String? _error;

  /// 搜索框(内存过滤, 不发请求)
  final TextEditingController _filter = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _clearQuery() {
    _filter.clear();
    setState(() => _query = '');
  }

  Future<void> _load() async {
    try {
      final list = await retryNetwork(widget.loadSubscribed);
      if (!mounted) return;
      setState(() => _subscribed = list);
    } catch (e) {
      if (!mounted) return;
      // 关注列表拉不到不算错: 本页发布者照样能选
      setState(() => _error = friendlyError(e));
    }
  }

  /// 已关注但本页没发过动态的艺人(按关注列表顺序)
  List<rust.Artist> get _others {
    final list = _subscribed ?? const <rust.Artist>[];
    if (list.isEmpty) return const [];
    final inFeed = {for (final a in widget.authors) a.userId};
    final seen = <BigInt>{};
    return [
      for (final a in list)
        if (!inFeed.contains(a.id) && seen.add(a.id)) a,
    ];
  }

  /// 过滤后的本页作者(顺序不变)
  List<_Author> get _filteredAuthors =>
      filterByQuery(widget.authors, _query, (a) => a.name);

  /// 过滤后的已关注艺人(顺序不变)
  List<rust.Artist> get _filteredOthers =>
      filterByQuery(_others, _query, (a) => a.name);

  /// 过滤后一个可选项都没有 ⇒ 列表里只放一行「没有匹配的艺人」。
  ///
  /// 只在真的输入了关键词时成立: 没输入而本页/已关注都空时, 那一行文案没有意义
  /// (面板只剩「全部动态」一行, 属正常空态)。
  bool get _noMatch {
    if (_query.trim().isEmpty) return false;
    // 关注列表还在飞时先别断言「没有匹配」: 已关注区块的行数不可知,
    // 否则会出现「没有匹配的艺人」与加载中同时挂在一块的怪异中间态。
    if (_subscribed == null && _error == null) return false;
    return _filteredAuthors.isEmpty && _filteredOthers.isEmpty;
  }

  /// 面板内容高: 标题区 + 搜索字段行 + 「全部动态」行 + 本页艺人区块 + 已关注区块。
  ///
  /// 行数一律按**过滤后**的算: 过滤到 2 位却仍占满屏高, 等于把 2026-12-02 修的
  /// 「底部一大片空白」再制造一遍。
  /// 已关注列表还没回来时行数不可知 ⇒ 返回 null, 调用方传 `double.infinity`,
  /// 即「0.75 屏高与可用高取小」的旧行为(取回来之后才收身到内容高)。
  double? _contentHeight(BuildContext context, AppMetrics metrics) {
    if (_subscribed == null && _error == null) return null; // 取数中: 行数不可知
    final row = _artistRowExtent(context);
    final label = smallLabelLineHeightFor(context);
    final authors = _filteredAuthors;
    final others = _filteredOthers;
    // 固定区 + 搜索字段行 + 「全部动态」行(单行) + 它下面那条 `Divider(height: 1)`
    var height =
        _kSheetChromeHeight +
        _filterRowHeight(metrics) +
        _kListBottomPadding +
        _allPostsRowExtent(context) +
        1;
    if (authors.isNotEmpty) {
      height += _kAuthorsLabelPadding + label + authors.length * row;
    }
    if (others.isNotEmpty) {
      height +=
          _kSectionDividerHeight +
          _kOthersLabelPadding +
          label +
          others.length * row;
    }
    if (_noMatch) height += 2 * _kEmptyHintPadding + label;
    return height;
  }

  /// 搜索字段行: 形状抄歌单页的筛选条(`isDense` + `OutlineInputBorder` + 放大镜 +
  /// 有内容时清除按钮), 但不 autofocus —— 面板一开就弹键盘会盖住列表。
  Widget _filterRow(AppMetrics metrics, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, 4),
      child: SizedBox(
        // 定高: 这一行的高度已按 [_filterRowHeight] 计入面板内容高, 列表行高
        // 跟着 textScaler 涨, 这里必须同口径, 否则大字号下最后一行被裁。
        height: metrics.rowExtent(40),
        child: TextField(
          controller: _filter,
          onChanged: (value) => setState(() => _query = value),
          textInputAction: TextInputAction.search,
          style: theme.textTheme.bodyMedium,
          decoration: InputDecoration(
            isDense: true,
            hintText: tr('搜索艺人'),
            border: const OutlineInputBorder(),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 6,
            ),
            prefixIcon: const Icon(Icons.search, size: 18),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 32,
            ),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: tr('清空'),
                    icon: const Icon(Icons.clear, size: 18),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    onPressed: _clearQuery,
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 32,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final authors = _filteredAuthors;
    final others = _filteredOthers;
    // 高度内容驱动(2026-12-02 自适应留白): 以前是死板的 0.75 屏高, 本页只有
    // 2~3 位艺人时底部空 ~160dp。现在 = 标题 + 行数 × 行高 + 两处区块标题;
    // 比例上限仍是 0.75 屏高 ⇒ 艺人多的面板几何与改前逐 dp 相同。
    final metrics = AppMetrics.of(context);
    final height = metrics.sheetHeightFor(
      contentHeight: _contentHeight(context, metrics) ?? double.infinity,
      ratio: _kPanelRatio,
      minHeight: _kMinPanelHeight,
    );
    return Padding(
      // 键盘避让: 面板是 showAppSheet(isScrollControlled: true) 打开的, 框架在这条
      // 分支上只 removePadding(removeTop: true) —— viewInsets 原样透传、面板底边仍贴
      // 屏底, 有了输入框就会整块沉到键盘底下。这里只抬位置; 高度算式
      // (sheetHeightFor) 里已经扣过键盘, 不许重复扣(同 comment/replies_sheet.dart)。
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SheetHeader(
              title: tr('全部艺人'),
              trailing: Text(
                trArgs('共 {0} 位', <Object?>[authors.length + others.length]),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.outline,
                ),
              ),
            ),
            const Divider(height: 1),
            _filterRow(metrics, theme),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
                  // 点这一行 = 取消筛选, 回到全部动态
                  ListTile(
                    leading: const CircleAvatar(
                      child: Icon(Icons.all_inclusive, size: 18),
                    ),
                    // 只有标题: 副标题曾经是「不按艺人筛选」, 与标题同义重复、
                    // 用户读不出信息(2026-12-11 反馈), 已删。
                    title: Text(tr('全部动态')),
                    trailing: widget.selected == null
                        ? Icon(Icons.check, color: scheme.primary)
                        : null,
                    // 回传作者快照(userId == 0 = 全部动态), 见 [_ArtistFilterBar.onSelected]
                    onTap: () => Navigator.of(context)
                        .pop(_Author(userId: BigInt.zero, name: tr('全部动态'))),
                  ),
                  const Divider(height: 1),
                  if (authors.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      child: Text(
                        tr('本页动态 · 按互动频率排序'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.outline,
                        ),
                      ),
                    ),
                  for (final a in authors)
                    ListTile(
                      // 整行(含头像与名字) = 筛选(把 userId 弹回 FeedView)。
                      // 2026-11-14 用户反馈 12: 这一栏的用途是"看这个人的动态",
                      // 以前头像是另一条路(进主页)、名字又是筛动态, 同一行两种结果;
                      // 现在统一成筛动态, 主页入口只留在下方的动态卡片里。
                      leading: CircleCover(url: a.avatarUrl, size: 40),
                      title: Text(
                        a.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(a.subtitle),
                      trailing: widget.selected == a.userId
                          ? Icon(Icons.check, color: scheme.primary)
                          : null,
                      onTap: () => Navigator.of(context).pop(a),
                    ),
                  if (_noMatch)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: Text(
                          tr('没有匹配的艺人'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.outline,
                          ),
                        ),
                      ),
                    ),
                  if (_subscribed == null && _error == null)
                    const LoadingView(
                      size: 20,
                      padding: EdgeInsets.symmetric(vertical: 16),
                    ),
                  if (others.isNotEmpty) ...[
                    const Divider(height: 24),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                      child: Text(
                        tr('已关注 · 本页暂无动态'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.outline,
                        ),
                      ),
                    ),
                    for (final a in others)
                      ListTile(
                        leading: ArtistAvatarTap(
                          artistId: a.id,
                          name: a.name,
                          child: CircleCover(url: a.avatarUrl, size: 40),
                        ),
                        title: Text(
                          a.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(tr('暂无动态')),
                        // 勾选只看 **artistId**: 这一块的行只有 artistId,
                        // 拿它跟 userId(selected) 比永远不会命中(两套 id)。
                        trailing: widget.selectedArtistId == a.id
                            ? Icon(Icons.check, color: scheme.primary)
                            : null,
                        // 这一块只有 artistId(a 是 rust.Artist): userId 填 0 当「待解析」
                        // 哨兵, 由 FeedView 现查绑定账号(传 artistId 当 uid 只会拿到空列表)。
                        // 「全部动态」行也是 userId == 0, 两者靠 artistId != null 区分。
                        onTap: () => Navigator.of(context).pop(
                          _Author(
                            userId: BigInt.zero,
                            artistId: a.id,
                            name: a.name,
                            avatarUrl: a.avatarUrl,
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
