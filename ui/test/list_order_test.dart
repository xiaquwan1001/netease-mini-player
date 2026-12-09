// S1 排序地基: `applyListOrder` 是页面/队列共用的唯一顺序出口。
//
// 口径(audit/a-order.md §7 A1):
//   · asc 恒等(返回**同一个** list, 不是拷贝 —— 调用方靠这一点省一次分配);
//   · desc 逆序且**不改入参**(真相在 `_songs` / `PlayQueue.items`, 就地翻转会把
//     播放现场一起改掉);
//   · 空表/单元素表在两种顺序下内容等价;
//   · 泛型元素(不是只有 SongDto)照样能用。
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/list_order.dart';

void main() {
  test('asc 原样返回同一个 list', () {
    final items = [3, 1, 2];
    final out = applyListOrder(items, ListOrder.asc);
    expect(out, [3, 1, 2]);
    expect(identical(out, items), isTrue, reason: 'asc 不许白拷一份');
  });

  test('desc 逆序, 且不改入参', () {
    final items = [3, 1, 2];
    final out = applyListOrder(items, ListOrder.desc);
    expect(out, [2, 1, 3]);
    expect(items, [3, 1, 2], reason: '入参(真相)必须原样');
    expect(identical(out, items), isFalse, reason: 'desc 必须返回新 list');
  });

  test('两次 desc 抵消回原顺序', () {
    final items = ['a', 'b', 'c', 'd'];
    final back = applyListOrder(
      applyListOrder(items, ListOrder.desc),
      ListOrder.desc,
    );
    expect(back, items);
  });

  test('空表/单元素表: 两种顺序内容等价', () {
    for (final order in ListOrder.values) {
      expect(applyListOrder(<int>[], order), isEmpty);
      expect(applyListOrder([7], order), [7]);
    }
  });

  test('泛型: 元素类型与元素本身不被改写', () {
    const a = (id: 1, name: '甲');
    const b = (id: 2, name: '乙');
    final out = applyListOrder(<({int id, String name})>[a, b], ListOrder.desc);
    expect(out, [b, a]);
    expect(out.first.name, '乙');
  });
}
