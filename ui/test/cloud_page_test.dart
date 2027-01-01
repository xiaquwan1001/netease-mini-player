import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_sheet.dart';
import 'package:minincm/src/cloud_page.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/state_views.dart';

rust.CloudSong _song(
  int id, {
  String name = '云盘歌曲',
  String artist = '歌手A',
  int size = 4000000,
}) {
  return rust.CloudSong(
    id: BigInt.from(id),
    songId: BigInt.from(id + 1000),
    name: name,
    artist: artist,
    album: '专辑',
    coverUrl: 'http://p1.music.126.net/c.jpg',
    size: BigInt.from(size),
    bitrate: BigInt.from(320000),
    addTime: BigInt.from(1700000000000),
  );
}

rust.CloudPage _page(
  List<rust.CloudSong> songs, {
  bool more = false,
  int count = 1,
}) {
  return rust.CloudPage(
    songs: songs,
    count: BigInt.from(count),
    size: BigInt.from(7000000),
    maxSize: BigInt.from(64424509440),
    more: more,
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required CloudPageLoader loadPage,
  CloudDeleter? deleteSongs,
  CloudUploader? upload,
  Future<String?> Function()? pickFile,
  void Function(rust.CloudSong song)? onPlay,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: CloudPage(
        loadPage: loadPage,
        deleteSongs: deleteSongs,
        upload: upload,
        pickFile: pickFile,
        onPlay: onPlay,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('formatBytes', () {
    test('按 1024 进制给一位小数, 0 字节给空串', () {
      expect(formatBytes(0), '');
      expect(formatBytes(-1), '');
      expect(formatBytes(512), '512 B');
      expect(formatBytes(4000000), '3.8 MB');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1024 * 1024 * 1024), '1.0 GB');
    });
  });

  testWidgets('列表: 显示歌名/歌手/大小, 有容量说明行', (tester) async {
    await _pump(
      tester,
      loadPage: (limit, offset) async =>
          _page(<rust.CloudSong>[_song(11, name: '云盘里的歌')]),
    );

    expect(find.text('音乐云盘'), findsOneWidget);
    expect(find.text('云盘里的歌'), findsOneWidget);
    expect(find.text('歌手A · 3.8 MB'), findsOneWidget);
    // 容量行: 1 首 · 已用 6.7 MB · 共 60.0 GB
    expect(find.textContaining('1 首'), findsOneWidget);
    expect(find.textContaining('已用'), findsOneWidget);
  });

  testWidgets('空态: 云盘没歌时给空态文案', (tester) async {
    await _pump(
      tester,
      loadPage: (limit, offset) async => _page(<rust.CloudSong>[]),
    );
    expect(find.text('云盘还没有歌曲, 点右上角上传音频'), findsOneWidget);
  });

  testWidgets('错误态: 首屏失败给错误文案+重试, 重试成功后出列表', (tester) async {
    var calls = 0;
    await _pump(
      tester,
      loadPage: (limit, offset) async {
        calls += 1;
        // 2026-11-24 起 internal 有中性文案不再露原文; 这里只验「错误可见 + 重试」,
        // 用未知 kind 保留原文的特性传 'boom' 字样。
        if (calls == 1) throw Exception('[weirdKind] boom');
        return _page(<rust.CloudSong>[_song(11)]);
      },
    );
    expect(find.textContaining('boom'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('云盘歌曲'), findsOneWidget);
  });

  testWidgets('加载更多: more=true 时显示按钮, 点击追加下一页', (tester) async {
    final offsets = <int>[];
    await _pump(
      tester,
      loadPage: (limit, offset) async {
        offsets.add(offset);
        if (offset == 0) {
          return _page(<rust.CloudSong>[_song(1, name: '第一页')], more: true);
        }
        return _page(<rust.CloudSong>[_song(2, name: '第二页')]);
      },
    );

    expect(find.text('第一页'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(offsets, <int>[0, 1], reason: '第二次请求的 offset 应该是已加载条数');
    expect(find.text('第一页'), findsOneWidget, reason: '追加而不是替换');
    expect(find.text('第二页'), findsOneWidget);
    expect(find.text('已全部加载'), findsOneWidget);
  });

  testWidgets('删除: 确认后调用删除回调并把行移除', (tester) async {
    final requested = <List<int>>[];
    await _pump(
      tester,
      loadPage: (limit, offset) async => _page(<rust.CloudSong>[
        _song(11, name: '要删的歌'),
        _song(12, name: '留着的歌'),
      ]),
      deleteSongs: (Uint64List ids) async {
        requested.add(ids.map((v) => v.toInt()).toList());
        return true;
      },
    );

    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('要删的歌'), findsWidgets);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(requested, <List<int>>[
      <int>[11],
    ], reason: '删除用云盘条目 id');
    expect(find.text('要删的歌'), findsNothing);
    expect(find.text('留着的歌'), findsOneWidget);
    expect(find.text('已从云盘删除'), findsOneWidget);
  });

  testWidgets('写入契约: 删除当前唯一一行但还有下一页，从新边界补齐', (tester) async {
    final offsets = <int>[];
    await _pump(
      tester,
      loadPage: (_, offset) async {
        offsets.add(offset);
        return offsets.length == 1
            ? _page([_song(11)], count: 2, more: true)
            : _page([_song(12, name: '下一首')]);
      },
      deleteSongs: (_) async => true,
    );
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(offsets, [0, 0]);
    expect(find.text('下一首'), findsOneWidget);
  });

  testWidgets('写入契约: 云盘删歌更新容量和首数，丢弃按旧 offset 发出的续页', (tester) async {
    final offsets = <int>[];
    final more = Completer<rust.CloudPage>();
    await _pump(
      tester,
      loadPage: (_, offset) async {
        offsets.add(offset);
        if (offset == 2) return more.future;
        if (offset == 1) return _page([_song(13, name: '下一首')], count: 2);
        return _page([_song(11), _song(12)], more: true, count: 3);
      },
      deleteSongs: (_) async => true,
    );
    await tester.tap(find.text('加载更多'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    more.complete(_page([_song(99, name: '旧页')], count: 99));
    await tester.pumpAndSettle();
    expect(find.text('旧页'), findsNothing);
    expect(find.textContaining('2 首 · 已用 2.9 MB'), findsOneWidget);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(offsets, [0, 2, 1]);
    expect(find.text('下一首'), findsOneWidget);
  });

  testWidgets('删除: 取消时不调用回调', (tester) async {
    var called = 0;
    await _pump(
      tester,
      loadPage: (limit, offset) async =>
          _page(<rust.CloudSong>[_song(11, name: '要删的歌')]),
      deleteSongs: (Uint64List ids) async {
        called += 1;
        return true;
      },
    );

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(called, 0);
    expect(find.text('要删的歌'), findsOneWidget);
  });

  testWidgets('点击播放: 把该行条目交给注入的播放回调', (tester) async {
    final played = <String>[];
    await _pump(
      tester,
      loadPage: (limit, offset) async =>
          _page(<rust.CloudSong>[_song(11, name: '点我播放')]),
      onPlay: (song) => played.add(song.name),
    );

    await tester.tap(find.text('点我播放'));
    await tester.pumpAndSettle();
    expect(played, <String>['点我播放']);
  });

  testWidgets('下拉刷新: 重新从 offset 0 拉一页', (tester) async {
    final offsets = <int>[];
    await _pump(
      tester,
      loadPage: (limit, offset) async {
        offsets.add(offset);
        return _page(<rust.CloudSong>[
          _song(11, name: offsets.length == 1 ? '旧歌' : '新歌'),
        ]);
      },
    );

    expect(find.text('旧歌'), findsOneWidget);
    await tester.fling(find.byType(ListView), const Offset(0, 320), 1000);
    await tester.pumpAndSettle();

    expect(offsets, <int>[0, 0]);
    expect(find.text('新歌'), findsOneWidget);
    expect(find.text('旧歌'), findsNothing);
  });

  group('上传', () {
    testWidgets('写入契约: 云盘打开系统选择器期间连点不重复选取、上传', (tester) async {
      var picks = 0;
      var uploads = 0;
      final pick = Completer<String?>();
      await _pump(
        tester,
        loadPage: (_, _) async => _page([_song(1)]),
        pickFile: () {
          picks++;
          return pick.future;
        },
        upload: (_) async {
          uploads++;
          return rust.CloudUploadResult(
            songId: BigInt.one,
            name: '上传',
            instant: false,
          );
        },
      );
      await tester.tap(find.byTooltip('上传音频到云盘'));
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      final icon = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(LoadingView),
      );
      expect(icon, findsOneWidget);
      expect(tester.getSize(icon), const Size.square(18));
      await tester.tap(find.byTooltip('上传音频到云盘'));
      pick.complete('/tmp/music.mp3');
      await tester.pumpAndSettle();
      expect(picks, 1);
      expect(uploads, 1);
    });

    for (final fail in [false, true]) {
      testWidgets('写入契约: 云盘上传完成只关闭自己的进度框，失败=$fail', (tester) async {
        final gate = Completer<rust.CloudUploadResult>();
        var loads = 0;
        await _pump(
          tester,
          loadPage: (_, _) async => _page([_song(++loads)]),
          pickFile: () async => '/tmp/music.mp3',
          upload: (_) => gate.future,
        );
        await tester.tap(find.byTooltip('上传音频到云盘'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final progress = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(LoadingView),
        );
        expect(progress, findsOneWidget);
        expect(tester.getSize(progress), const Size.square(22));
        expect(tester.widget<LoadingView>(progress).strokeWidth, 2.5);
        final dialog = tester.element(find.byType(AlertDialog));
        unawaited(
          showAppDialog<void>(
            dialog,
            builder: (_) => const AlertDialog(title: Text('另一层')),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        if (fail) {
          gate.completeError(StateError('失败'));
        } else {
          gate.complete(
            rust.CloudUploadResult(
              songId: BigInt.two,
              name: '新歌',
              instant: true,
            ),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('另一层'), findsOneWidget);
        expect(
          find.byType(CircularProgressIndicator, skipOffstage: false),
          findsNothing,
        );
        expect(loads, fail ? 1 : 2);
      });
    }

    testWidgets('选文件 → 上传 → 刷新列表并提示', (tester) async {
      var loads = 0;
      String? pickedPath;
      await _pump(
        tester,
        loadPage: (limit, offset) async {
          loads += 1;
          return _page([_song(1, name: '旧歌')]);
        },
        pickFile: () async => '/tmp/a.mp3',
        upload: (path) async {
          pickedPath = path;
          return rust.CloudUploadResult(
            songId: BigInt.from(42),
            name: '新歌',
            instant: false,
          );
        },
      );
      expect(loads, 1);
      await tester.tap(find.byTooltip('上传音频到云盘'));
      await tester.pumpAndSettle();
      expect(pickedPath, '/tmp/a.mp3');
      expect(loads, 2); // 上传成功后刷新
      expect(find.textContaining('已上传'), findsOneWidget);
    });

    testWidgets('秒传: 提示"已有同一文件"', (tester) async {
      await _pump(
        tester,
        loadPage: (limit, offset) async => _page([_song(1)]),
        pickFile: () async => '/tmp/a.mp3',
        upload: (_) async => rust.CloudUploadResult(
          songId: BigInt.from(7),
          name: '重复歌',
          instant: true,
        ),
      );
      await tester.tap(find.byTooltip('上传音频到云盘'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已有同一文件'), findsOneWidget);
    });

    testWidgets('取消选文件: 不发上传、不提示失败', (tester) async {
      var uploaded = false;
      await _pump(
        tester,
        loadPage: (limit, offset) async => _page([_song(1)]),
        pickFile: () async => null,
        upload: (_) async {
          uploaded = true;
          return rust.CloudUploadResult(
            songId: BigInt.zero,
            name: '',
            instant: false,
          );
        },
      );
      await tester.tap(find.byTooltip('上传音频到云盘'));
      await tester.pumpAndSettle();
      expect(uploaded, isFalse);
      expect(find.textContaining('上传失败'), findsNothing);
    });

    testWidgets('上传失败: 关掉进度框并给错误文案', (tester) async {
      await _pump(
        tester,
        loadPage: (limit, offset) async => _page([_song(1)]),
        pickFile: () async => '/tmp/a.mp3',
        upload: (_) async => throw Exception('[weirdKind] 转码失败'),
      );
      await tester.tap(find.byTooltip('上传音频到云盘'));
      await tester.pumpAndSettle();
      expect(find.textContaining('上传失败'), findsOneWidget);
      // 进度对话框必须已经关闭(否则 barrier 会一直挡住页面)
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });
}
