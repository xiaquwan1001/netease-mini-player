/// 列表的展示顺序(纯 Dart, 不依赖 Flutter —— 页面/队列/单测共用同一份口径).
///
/// 只表达"这一屏怎么排", 不表达协议序: 服务端返回的顺序永远当 [asc],
/// [desc] 就是把它反过来。是否是倒序属于**当前列表实例的视图状态**, 不写全局、
/// 不持久化(PLAN §2): 否则会串味到别的列表。
enum ListOrder {
  /// 正序: 服务端/来源顺序原样
  asc,

  /// 倒序: 来源顺序反过来
  desc,
}

/// 按 [order] 返回列表: [ListOrder.asc] 原样返回入参, [ListOrder.desc] 返回一份新的
/// 逆序 list。
///
/// 不改入参(调用方的 `_songs`/`PlayQueue.items` 都是真相, 就地翻转会连队列/缓存过夜的
/// 现场一起改掉); 空表与单元素表在两种顺序下都返回原样的等价内容。
List<T> applyListOrder<T>(List<T> items, ListOrder order) {
  if (order == ListOrder.asc) return items;
  return List<T>.of(items.reversed);
}
