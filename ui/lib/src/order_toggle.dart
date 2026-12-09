import 'package:material_ui/material_ui.dart';

import 'i18n/i18n.dart';
import 'list_order.dart';

/// 列表「正序 ⇄ 倒序」的 icon-only 开关(40dp).
///
/// 只表达"下一档是什么"(tooltip)与当前档位([order]); 翻转由调用方做 —— 歌单页重排
/// 展示列表, 队列面板走真实重排, 两种语义不在控件里分叉。
///
/// 40dp + `shrinkWrap`: 与筛选框、「定位正在播放」同一行时, 默认 48dp 的命中区会在
/// 300dp 窄屏上把筛选框挤到只剩图标宽。
///
/// 这里**不设 `visualDensity: compact`**: ButtonStyleButton 会把密度差减进约束里
/// (compact = 每轴 −8), 与 `constraints: 40×40` 叠起来实测只有 32dp —— 与"40dp"
/// 的口径自相矛盾。要的就是 40dp 方盒, 所以直接用约束表达(与 `_SheetIconButton` 同款)。
class OrderToggle extends StatelessWidget {
  const OrderToggle({super.key, required this.order, required this.onPressed});

  /// 当前展示顺序(决定 tooltip 文案)
  final ListOrder order;

  /// 切到另一档
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: const ValueKey('order-toggle'),
      icon: const Icon(Icons.swap_vert, size: 18),
      iconSize: 18,
      padding: EdgeInsets.zero,
      style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
      tooltip: order == ListOrder.asc ? tr('倒序排列') : tr('正序排列'),
      onPressed: onPressed,
    );
  }
}
