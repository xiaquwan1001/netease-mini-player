import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/playback_state.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/settings_view.dart';

import 'support/fakes.dart';
import 'support/temp_dir.dart';

/// 共享工厂 + 播放现场口径: 字段按 id 派生(序列化往返要能区分每首)。
rust.SongDto _song(int id, {String? cover}) => fakeSong(
  id: id,
  name: '歌曲 $id',
  artist: '歌手 $id',
  artistId: 1000 + id,
  album: '专辑 $id',
  albumId: 2000 + id,
  coverUrl: cover,
  durationMs: 200000 + id,
  vip: id.isOdd,
);

void main() {
  group('状态记忆: 播放现场序列化', () {
    test('往返: 队列/下标/位置/模式/标题都保住', () {
      final state = SavedPlayback(
        songs: [
          _song(1),
          _song(2, cover: 'http://p1.music.126.net/a.jpg'),
        ],
        index: 1,
        positionMs: 42000,
        mode: PlayMode.shuffle,
        libraryTitle: '我喜欢的音乐',
      );
      final back = decodePlayback(encodePlayback(state))!;
      expect(back.songs.length, 2);
      expect(back.current.id, BigInt.from(2));
      expect(back.current.coverUrl, 'http://p1.music.126.net/a.jpg');
      expect(back.current.vip, isFalse);
      expect(back.songs.first.vip, isTrue);
      expect(back.index, 1);
      expect(back.positionMs, 42000);
      expect(back.mode, PlayMode.shuffle);
      expect(back.libraryTitle, '我喜欢的音乐');
    });

    test('本地项不写入文件，截断长队列也不能把当前曲进度移给别的歌', () {
      for (final current in [2, SavedPlayback.maxSongs + 1]) {
        final text = encodePlayback(
          SavedPlayback(
            songs: [
              _song(-1),
              for (var i = 1; i <= SavedPlayback.maxSongs + 1; i++) _song(i),
            ],
            index: current,
            positionMs: 12345,
          ),
        );
        final raw = jsonDecode(text) as Map;
        final songs = raw['songs'] as List;
        expect(songs.length, lessThanOrEqualTo(SavedPlayback.maxSongs));
        expect(songs.map((s) => s['id']), isNot(contains('-1')));
        final back = decodePlayback(text)!;
        expect(back.current.id, BigInt.from(current));
        expect(back.positionMs, 12345);
      }
    });

    test('坏 JSON / 空队列 / 非对象 一律返回 null(启动流程不能被打断)', () {
      expect(decodePlayback(''), isNull);
      expect(decodePlayback('{'), isNull);
      expect(decodePlayback('[1,2,3]'), isNull);
      expect(decodePlayback('{"songs":[]}'), isNull);
      expect(decodePlayback('{"songs":[{"name":"没有 id"}]}'), isNull);
    });

    test('下标越界 / 负数位置被钳住; 重复曲目去重; 未知模式回落列表循环', () {
      final json =
          '{"index":99,"positionMs":-5,"mode":"nope",'
          '"songs":[{"id":"7","name":"a"},{"id":"7","name":"a"},{"id":"8","name":"b"}]}';
      final back = decodePlayback(json)!;
      expect(back.songs.length, 2, reason: '重复 id 要去掉, 否则队列下标对不上');
      expect(back.index, 1);
      expect(back.positionMs, 0);
      expect(back.mode, PlayMode.repeatAll);
    });

    test('缺字段的曲目按不可播处理, 不抛异常', () {
      final back = decodePlayback('{"songs":[{"id":"5"}]}')!;
      final song = back.current;
      expect(song.name, '');
      expect(song.durationMs, BigInt.zero);
      expect(song.vip, isFalse);
      expect(song.playable, isTrue);
    });

    test('混合队列保存按当前曲目 ID 对齐, 过滤本地哨兵后仍恢复云端 31', () {
      final json = jsonEncode({
        'version': 1,
        'index': 2,
        'positionMs': 1234,
        'mode': 'repeatAll',
        'currentTrackId': '31',
        'songs': [
          songToJson(_song(-1)),
          songToJson(_song(31)),
          songToJson(_song(32)),
        ],
      });
      final back = decodePlayback(json)!;
      expect(back.songs.map((s) => s.id.toInt()), [31, 32]);
      expect(back.index, 0);
      expect(back.current.id, BigInt.from(31));
    });

    test('落盘/读取/清除: play_state.json 往返', () async {
      final dir = await Directory.systemTemp.createTemp('ncm-play-state');
      addTearDown(() => deleteTempDirQuietly(dir));
      final store = PlaybackStateStore(dir.path);
      expect(await store.load(), isNull);

      await store.save(
        SavedPlayback(songs: [_song(3)], index: 0, positionMs: 1234),
      );
      final back = await store.load();
      expect(back, isNotNull);
      expect(back!.current.id, BigInt.from(3));
      expect(back.positionMs, 1234);
      expect(File('${dir.path}/play_state.json').existsSync(), isTrue);

      await store.clear();
      expect(await store.load(), isNull);
    });

    test('save/clear 并发按调用顺序串行: clear 不被旧 save 写回', () async {
      final dir = await Directory.systemTemp.createTemp('ncm-play-state');
      addTearDown(() => deleteTempDirQuietly(dir));
      final store = PlaybackStateStore(dir.path);

      final saving = store.save(
        SavedPlayback(songs: [_song(3)], index: 0, positionMs: 1234),
      );
      final clearing = store.clear();
      await Future.wait([saving, clearing]);

      expect(await store.load(), isNull, reason: '清空队列后旧 save 晚到落地会把已删现场写回来');
    });

    test('连续两次 save: 后一次快照胜出(首个写盘被延迟时也不许旧快照后写回)', () async {
      final dir = await Directory.systemTemp.createTemp('ncm-play-state');
      addTearDown(() => deleteTempDirQuietly(dir));
      final realFile = File('${dir.path}/play_state.json');
      final realTmp = File('${dir.path}/play_state.json.tmp');
      final realDir = Directory(dir.path);

      // 用 IOOverrides 只给「第一次 save 的写盘」注入延迟(不改进生产 API):
      // 串行实现下第二次必然排在第一次之后并胜出; 旧的非串行实现里第二次先落地,
      // 第一次 300ms 后写回同一 .tmp 再 rename, 把后一次快照覆盖掉。
      await IOOverrides.runZoned(
        () async {
          final store = PlaybackStateStore(dir.path);
          final first = store.save(
            SavedPlayback(songs: [_song(3)], index: 0, positionMs: 1111),
          );
          final second = store.save(
            SavedPlayback(songs: [_song(4)], index: 0, positionMs: 2222),
          );
          await Future.wait([first, second]);
        },
        createFile: (path) => _DelayedWriteFile(
          path.endsWith('.tmp') ? realTmp : realFile,
          (contents) async {
            if (contents.contains('"positionMs":1111')) {
              await Future<void>.delayed(const Duration(milliseconds: 300));
            }
          },
        ),
        createDirectory: (path) => _PassthroughDirectory(realDir),
      );

      final back = await PlaybackStateStore(dir.path).load();
      expect(back, isNotNull);
      expect(back!.current.id, BigInt.from(4));
      expect(back.positionMs, 2222);
    });
  });

  group('设置: 主题模式三档 + 独立「纯黑 (OLED)」开关', () {
    final settings = AppSettings.instance;
    late ThemeMode beforeMode;
    late bool beforeOled;
    setUp(() {
      beforeMode = settings.themeMode;
      beforeOled = settings.oledDark;
    });
    tearDown(() {
      settings.update(themeMode: beforeMode, oledDark: beforeOled);
    });

    test('三档 → themeMode 映射与回读一致, 且切档不覆写 oledDark', () {
      settings.update(themeMode: ThemeMode.dark, oledDark: true);

      applyThemeChoice(settings, ThemeChoice.system);
      expect(settings.themeMode, ThemeMode.system);
      expect(themeChoiceOf(settings), ThemeChoice.system);
      // 关键回归: 切到「跟随系统」不得把纯黑关掉(二者正交)
      expect(settings.oledDark, isTrue);

      applyThemeChoice(settings, ThemeChoice.light);
      expect(settings.themeMode, ThemeMode.light);
      expect(themeChoiceOf(settings), ThemeChoice.light);
      expect(settings.oledDark, isTrue);

      applyThemeChoice(settings, ThemeChoice.dark);
      expect(settings.themeMode, ThemeMode.dark);
      expect(themeChoiceOf(settings), ThemeChoice.dark);
      expect(settings.oledDark, isTrue);
    });

    test('跟随系统 + 纯黑可同时为真', () {
      applyThemeChoice(settings, ThemeChoice.system);
      settings.update(oledDark: true);
      expect(themeChoiceOf(settings), ThemeChoice.system);
      expect(settings.oledDark, isTrue);
    });

    test('旧配置(oledDark=true 且 themeMode=dark)显示为「深色 + 纯黑开」', () {
      settings.update(themeMode: ThemeMode.dark, oledDark: true);
      expect(themeChoiceOf(settings), ThemeChoice.dark);
      expect(settings.oledDark, isTrue);
    });

    test('纯黑只在深色基底生效, 浅色档不改 themeMode', () {
      // 深色基底(深色档 / 跟随系统且系统深色)才吃 oledDark
      expect(
        isOledDarkEffective(
          themeMode: ThemeMode.dark,
          platformBrightness: Brightness.light,
        ),
        isTrue,
      );
      expect(
        isOledDarkEffective(
          themeMode: ThemeMode.system,
          platformBrightness: Brightness.dark,
        ),
        isTrue,
      );
      expect(
        isOledDarkEffective(
          themeMode: ThemeMode.system,
          platformBrightness: Brightness.light,
        ),
        isFalse,
      );
      expect(
        isOledDarkEffective(
          themeMode: ThemeMode.light,
          platformBrightness: Brightness.dark,
        ),
        isFalse,
      );

      // 浅色 + 纯黑: 开关保持开, 主题档仍是浅色(不静默改成深色)
      settings.update(themeMode: ThemeMode.light, oledDark: true);
      expect(themeChoiceOf(settings), ThemeChoice.light);
      expect(settings.oledDark, isTrue);
      expect(oledDarkLabel(effective: false), contains('仅在深色时生效'));
      expect(oledDarkLabel(effective: true), contains('#000000'));
    });
  });
}

/// 测试用 File 代理: 让匹配 [delayIf] 的那次写盘先等一会, 用来固定两次 save 的完成顺序。
class _DelayedWriteFile implements File {
  _DelayedWriteFile(this._inner, this._delayIf);

  final File _inner;
  final Future<void> Function(String contents) _delayIf;

  @override
  String get path => _inner.path;

  @override
  File get absolute => _inner.absolute;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _inner.readAsString(encoding: encoding);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await _delayIf(contents);
    await _inner.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    return this;
  }

  @override
  Future<File> rename(String newPath) => _inner.rename(newPath);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _inner.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('unexpected File call: ${invocation.memberName}');
}

/// 测试用 Directory 代理: 只转发 [create], 其余调用直接报错(避免悄悄绕过断言)。
class _PassthroughDirectory implements Directory {
  _PassthroughDirectory(this._inner);

  final Directory _inner;

  @override
  String get path => _inner.path;

  @override
  Future<Directory> create({bool recursive = false}) async {
    await _inner.create(recursive: recursive);
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'unexpected Directory call: ${invocation.memberName}',
  );
}
