import 'package:material_ui/material_ui.dart';

import '../cover_art.dart';
import '../cover_backdrop.dart';
import '../cover_palette.dart';
import '../expandable_text.dart';
import '../format.dart' show formatCountMagnitude;
import '../layout.dart' show kPagePadding;
import '../list_order.dart' show ListOrder;
import '../marquee_text.dart';
import '../order_toggle.dart' show OrderToggle;
import '../rust/api_all.dart' as rust;
import '../i18n/i18n.dart';

/// 歌单详情的纯视图零件(头部卡片 / 筛选条 / 无版权提示): 只吃入参, 不碰网络.

/// 头部卡片: 封面取色渐变背景 + 标题跑马灯 + 创建者/曲目数/标签 + 简介/重试链接.
class PlaylistHeaderCard extends StatelessWidget {
  const PlaylistHeaderCard({
    super.key,
    required this.detail,
    required this.name,
    required this.fallbackCoverUrl,
    required this.palette,
    required this.detailError,
    required this.onRetry,
    this.onOpenCreator,
  });

  /// 歌单详情(拉取失败时为 null: 标题/封面用入参兜底)
  final rust.PlaylistDetail? detail;
  final String name;
  final String? fallbackCoverUrl;
  final CoverPalette? palette;

  /// 详情错误文案(非空时卡片右下角给"点击重试")
  final String? detailError;
  final VoidCallback onRetry;

  /// 「创建者」的点击(进他人主页); null = 不可点(官方/系统歌单 uid 为 0)
  final VoidCallback? onOpenCreator;

  @override
  Widget build(BuildContext context) {
    final d = detail;
    final theme = Theme.of(context);
    // 头部卡片用封面取色渐变做背景; 卡片本体半透明, 让主色调透出来
    return CoverBackdrop(
      palette: palette,
      child: Card(
        color: theme.colorScheme.surface.withValues(alpha: 0.82),
        margin: const EdgeInsets.fromLTRB(0, 12, 0, 0),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 标题用 headlineSmall 级别(之前 titleMedium 显得特别小);
                        // 长标题单行横向滚动播放, 不再截断/竖排
                        MarqueeText(
                          d?.name ?? name,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (d != null && d.creatorName.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: _CreatorLine(
                              creatorName: d.creatorName,
                              onTap: onOpenCreator,
                            ),
                          ),
                        if (d != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              // 播放量按量级显示(13840325 → 1384w+); 首数是精确计数,
                              // 用户要能对上自己的歌单, 保持原样。
                              trArgs('{0} 首 · 播放 {1} 次', <Object?>[
                                d.trackCount,
                                formatCountMagnitude(d.playCount.toInt()),
                              ]),
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        if (d != null && d.tags.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final t in d.tags)
                                  _PlaylistTagChip(tag: t),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  CoverArt(
                    url: d?.coverUrl ?? fallbackCoverUrl,
                    size: 120,
                    radius: 8,
                  ),
                ],
              ),
              if (detailError != null)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: onRetry,
                    child: Text(
                      tr('详情加载失败, 点击重试'),
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                )
              else if (d != null && d.description.trim().isNotEmpty)
                ExpandableText(text: d.description),
            ],
          ),
        ),
      ),
    );
  }
}

/// 页面主行动区(歌单/播客/专辑详情头部卡片的下沿): 播放全部 / 随机播放 / 收藏
/// (本人歌单再加「移出曲目」)。
///
/// 尺寸(2026-12-13 用户反馈「三个按钮占据两行, 应该减少宽度改为一行」):
/// 字号 13 + 图标 18 + `VisualDensity.compact` + 左右内边距 10 + 间距 6
/// ⇒ 360dp 上「播放全部 / 随机播放 / 收藏XX」同一行、中心 y 相同。
///
/// 极窄屏/大字号(宽 < 340dp 或标签 13dp 被放大到 > 16dp ≈ 1.25 号字): 长文案三键
/// ≈306dp 放进 300/320dp 的内宽就会折成两行, 此时换**短文案**(播放/随机/收藏/移出)
/// 并把左右内边距收到 6、按钮间距收到 4 ⇒ 300dp 上 1.25/1.625 两档字号都还是一行。
/// 完整文案改由 tooltip 提供, 免得短文案看不出语义; 宽度/字号够时 tooltip 不挂
/// (不与可见文字重复)。
/// 仍用 [Wrap] 而不是 Row: 四个按钮(本人歌单)在 300dp + 1.625 号字下依旧放不进
/// 一行, 换行比横向溢出好; 三键在极窄屏下是一行(见 narrow_width_audit_test A11)。
/// 按钮顺序不变。
///
/// 语义口径:
///   · 播放全部 = 当前**展示**列表(`_display`:排序/筛选之后)从第一首起播, 与行点击同源;
///   · 随机播放 = 同一批已加载曲目的一个排列(未加载的页不在本地, 无从随机);
///   · 收藏 = 歌单/播客的订阅(与行内红心不是一件事), reused 各页既有实现。
class PlaylistActionRow extends StatelessWidget {
  const PlaylistActionRow({
    super.key,
    required this.onPlayAll,
    required this.onShuffle,
    this.onToggleSubscribe,
    this.subscribeLabel,
    this.subscribed = false,
    this.subscribeBusy = false,
    this.onManage,
    this.managing = false,
  });

  /// null = 不可播(列表还没落地/为空), 按钮禁用而不是消失(位置稳定)
  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;

  /// 收藏/取消收藏; null = 这一页不提供收藏(未登录 / 我喜欢的音乐 / 详情未落地)
  final VoidCallback? onToggleSubscribe;

  /// 未收藏时的收藏文案(「收藏歌单」/「收藏播客」); null = 不显示收藏按钮
  final String? subscribeLabel;
  final bool subscribed;
  final bool subscribeBusy;

  /// 「移出曲目」模式的入口(本人歌单才有); null = 不显示
  final VoidCallback? onManage;
  final bool managing;

  /// 极窄屏上限: 与 song_tile 的极窄屏口径一致(用户的 vivo 逻辑宽只有 300dp)。
  /// 窄屏排版审计按这两个常量预测按钮文案, 所以是公开的。
  static const double shortLabelMaxWidth = 340;

  /// 字号上限: 标签 13dp 放大到 16dp(≈1.25 号字)以上时三键长文案同样放不进一行。
  static const double shortLabelMaxScaledSize = 16;

  @override
  Widget build(BuildContext context) {
    // 四个按钮共用一套紧凑尺寸(见类注释): 只在 styleFrom 里写一遍, 免得
    // 「移出曲目」还停在默认尺寸把行高又顶上去。
    final shortLabels =
        MediaQuery.sizeOf(context).width < shortLabelMaxWidth ||
        MediaQuery.textScalerOf(context).scale(13) > shortLabelMaxScaledSize;
    // 短文案模式把内边距/间距再收紧一档: 300dp 内宽 276 下 1.625 号字的三键
    // (「已收藏」是3字) 也刚好不比一行宽 —— 内边距 8 时实测 280.4, 收成 6+间距 4
    // 后 259.1, 给真机 CJK 度量留 ~17dp 余量。
    final compactPadding = EdgeInsets.symmetric(
      horizontal: shortLabels ? 6 : 10,
    );
    const compactIcon = 18.0;
    // label 字族必须留在主题里: `ButtonStyle.textStyle` 是**整份替换**
    // (Material 里 AnimatedDefaultTextStyle 不再与 bodyMedium merge), 裸
    // `TextStyle(fontSize: 13)` 会把 fontFamily 一起丢掉 —— arm64 Linux 引擎没有
    // fontconfig、主题靠 theme.dart 显式挂 CJK, 那样按钮标签会整片空白。
    final compactText = Theme.of(context).textTheme.labelLarge
        ?.copyWith(fontSize: 13);
    // 短文案模式才挂 tooltip: 完整文案留在 tooltip 里保证可发现性。
    Widget withFullLabelTooltip(String full, Widget child) =>
        shortLabels ? Tooltip(message: full, child: child) : child;
    final playAllLabel = tr('播放全部');
    final shuffleLabel = tr('随机播放');
    final subscribeLabelFull = subscribed ? tr('取消收藏') : subscribeLabel;
    final manageLabelFull = managing ? tr('结束移出曲目') : tr('移出曲目');
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadding, 8, kPagePadding, 0),
      child: Wrap(
        spacing: shortLabels ? 4 : 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          withFullLabelTooltip(
            playAllLabel,
            FilledButton.tonalIcon(
              onPressed: onPlayAll,
              style: FilledButton.styleFrom(
                padding: compactPadding,
                visualDensity: VisualDensity.compact,
                // 命中区靠 padded 兜住(compact 下 = 48 − 密度调整 8 = 40dp, 比
                // 视觉高 32dp 多 8dp); 改成 shrinkWrap 命中区会掉到视觉高, 不许改。
                tapTargetSize: MaterialTapTargetSize.padded,
                textStyle: compactText,
              ),
              icon: const Icon(Icons.play_arrow, size: compactIcon),
              label: Text(shortLabels ? tr('播放') : playAllLabel),
            ),
          ),
          withFullLabelTooltip(
            shuffleLabel,
            OutlinedButton.icon(
              onPressed: onShuffle,
              style: OutlinedButton.styleFrom(
                padding: compactPadding,
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.padded,
                textStyle: compactText,
              ),
              icon: const Icon(Icons.shuffle, size: compactIcon),
              label: Text(shortLabels ? tr('随机') : shuffleLabel),
            ),
          ),
          if (subscribeLabel != null)
            withFullLabelTooltip(
              subscribeLabelFull!,
              OutlinedButton.icon(
                onPressed: subscribeBusy ? null : onToggleSubscribe,
                style: OutlinedButton.styleFrom(
                  padding: compactPadding,
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.padded,
                  textStyle: compactText,
                ),
                icon: Icon(
                  subscribed ? Icons.favorite : Icons.favorite_border,
                  size: compactIcon,
                ),
                label: Text(
                  shortLabels
                      ? (subscribed ? tr('已收藏') : tr('收藏'))
                      : subscribeLabelFull,
                ),
              ),
            ),
          if (onManage != null)
            withFullLabelTooltip(
              manageLabelFull,
              TextButton.icon(
                onPressed: onManage,
                style: TextButton.styleFrom(
                  padding: compactPadding,
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.padded,
                  textStyle: compactText,
                ),
                icon: const Icon(
                  Icons.remove_circle_outline,
                  size: compactIcon,
                ),
                label: Text(
                  shortLabels
                      ? (managing ? tr('结束移出') : tr('移出'))
                      : manageLabelFull,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 页面级筛选条: 本地过滤 + 正序/倒序切换 + "定位正在播放"
class PlaylistFilterBar extends StatelessWidget {
  const PlaylistFilterBar({
    super.key,
    required this.controller,
    this.focusNode,
    required this.filter,
    required this.onChanged,
    required this.onClear,
    required this.order,
    required this.onToggleOrder,
    required this.canLocate,
    required this.onLocate,
  });

  final TextEditingController controller;

  /// 筛选框焦点(AppBar 常驻搜索按钮滚到筛选条后 requestFocus)
  final FocusNode? focusNode;
  final String filter;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  /// 曲目列表当前的展示顺序(只影响本页视图, 不重排已在播的队列)
  final ListOrder order;

  /// 切到另一档顺序
  final VoidCallback onToggleOrder;

  /// 当前队列正是这个歌单(或本页刚点播过)时才显示"定位正在播放"
  final bool canLocate;
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('筛选本页曲目'),
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: filter.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: onClear,
                      ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OrderToggle(order: order, onPressed: onToggleOrder),
          if (canLocate) ...[
            const SizedBox(width: 8),
            // icon-only(2026-12-09): 排序键进来后 300dp 窄屏放不下带文字的按钮
            // (`FilledButton.tonalIcon` 的 6 个字标签会被挤成两行); tooltip 承载文案。
            IconButton.filledTonal(
              tooltip: tr('定位正在播放'),
              icon: const Icon(Icons.my_location, size: 18),
              iconSize: 18,
              padding: EdgeInsets.zero,
              // 不设 visualDensity(compact 会把 40dp 约束减成 32dp, 见 OrderToggle 注释)
              style: const ButtonStyle(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              onPressed: onLocate,
            ),
          ],
        ],
      ),
    );
  }
}

/// 无版权曲目隐藏提示(顶部一行)
class PlaylistHiddenNote extends StatelessWidget {
  const PlaylistHiddenNote({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // 与页面级水平留白一致(原来这里 16, 和上下列表/卡片 12 对不齐)
      padding: const EdgeInsets.fromLTRB(kPagePadding, 4, kPagePadding, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          trArgs('已隐藏 {0} 首无版权曲目', <Object?>[count]),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    );
  }
}

/// 「创建者: xxx」一行: 有 uid 时是链接(主色 + 下划线, 点进他人主页),
/// 没有 uid(官方/系统歌单)时就是普通文字。
class _CreatorLine extends StatelessWidget {
  const _CreatorLine({required this.creatorName, this.onTap});

  final String creatorName;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall;
    final label = Text(
      trArgs('创建者: {0}', <Object?>[creatorName]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: onTap == null
          ? style
          : style?.copyWith(
              color: theme.colorScheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: theme.colorScheme.primary,
            ),
    );
    if (onTap == null) return label;
    return InkWell(onTap: onTap, child: label);
  }
}

/// 标签胶囊(流派/场景)
class _PlaylistTagChip extends StatelessWidget {
  const _PlaylistTagChip({required this.tag});

  final String tag;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(tag, style: Theme.of(context).textTheme.labelSmall),
    );
  }
}

/// 编辑模式的顶部横幅: 提示"点击曲目即可移出" + 完成按钮
class PlaylistEditingBanner extends StatelessWidget {
  const PlaylistEditingBanner({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.secondaryContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            const Icon(Icons.remove_circle_outline, size: 16),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                tr('移出曲目模式: 点击曲目即可移出歌单'),
                style: TextStyle(fontSize: 12),
              ),
            ),
            TextButton(onPressed: onDone, child: Text(tr('完成'))),
          ],
        ),
      ),
    );
  }
}
