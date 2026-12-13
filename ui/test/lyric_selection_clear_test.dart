/// 2026-12-13 用户反馈: 选中歌词后不分享、只离开详情页再回来,
/// 顶部仍写着「已选 N 句」且轻点画面切不回歌词面。
///
/// 根因: `collapse()`(切 tab/收起/回搜索)不清选中集合, 而多选态会关掉切面手势
/// (`DetailFaces.tappable = !selecting`) ⇒ 封面面点不动。
/// 口径: 选中是「歌词面 + 多选」的临时态, 任何离开歌词面的路径都必须清掉它。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/detail_faces.dart'
    show DetailFace, clearsLyricSelection;
import 'package:minincm/src/home/lyric_controller.dart';
import 'package:minincm/src/lyric_source.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;

LyricController _make() => LyricController(
  player: () => null,
  pollPlayer: () async {},
  itemExtentOf: () => 56,
  toast: (_) {},
  loaders: LyricSourceLoaders(
    yrc: (_) async => null,
    ttml: (_) async => null,
    lineLevel: (_) async => <rust.LyricLineDto>[
      rust.LyricLineDto(timeMs: BigInt.zero, text: '第一句'),
      rust.LyricLineDto(timeMs: BigInt.from(5000), text: '第二句'),
    ],
  ),
  rawLyricOf: (_) async => '',
);

void main() {
  test('clearsLyricSelection: 切封面面必清, 回歌词面不清(纯函数口径)', () {
    expect(clearsLyricSelection(DetailFace.cover), isTrue);
    expect(clearsLyricSelection(DetailFace.lyrics), isFalse);
  });

  test('collapse(): 收起详情页必须清空选中(否则再进来还写着「已选 N 句」)', () async {
    final c = _make();
    addTearDown(c.dispose);
    c.toggle();
    await c.load(BigInt.from(1));
    expect(c.lines, isNotEmpty, reason: '夹具: 歌词必须真的加载出来');
    c.selectLine(0, longPress: true);
    expect(c.selecting, isTrue, reason: '长按后应进入多选态');

    c.collapse();

    expect(c.visible, isFalse);
    expect(c.selected, isEmpty);
    expect(c.selecting, isFalse, reason: '收起后不能残留多选态');

    // 再展开(等价于「再次打开播放详情」): 仍是干净的歌词面
    c.toggle();
    expect(c.visible, isTrue);
    expect(c.selecting, isFalse);
  });

  test('toggle(): 收起按钮那条路本来就清选中(回归锚点)', () async {
    final c = _make();
    addTearDown(c.dispose);
    c.toggle();
    await c.load(BigInt.from(2));
    c.selectLine(1, longPress: true);
    expect(c.selecting, isTrue);
    c.toggle();
    expect(c.selecting, isFalse);
  });

  test('clearSelection(): 幂等, 空集合不发通知(切封面面时每次都调)', () {
    final c = _make();
    addTearDown(c.dispose);
    var notified = 0;
    c.addListener(() => notified++);
    c.clearSelection();
    expect(notified, 0, reason: '空集合不该发通知(避免切面时多一次重建)');
    c.selectLine(0, longPress: true);
    notified = 0;
    c.clearSelection();
    expect(notified, 1);
    c.clearSelection();
    expect(notified, 1);
  });
}
