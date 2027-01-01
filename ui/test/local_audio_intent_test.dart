// 「打开方式」交给本应用的本地音频: 清单注册 + 意图解析 + 起播参数/云端分支跳过。
//
// 这里锁的三件事:
// 1) AndroidManifest 里 MainActivity 真的有 ACTION_VIEW + audio/* + DEFAULT(没有它,
//    文件管理器里根本不会出现本应用, 后面两条全是空谈);
// 2) 原生交来的通道参数 → LocalAudioOpenIntent 的解析口径(缺路径/带错误);
// 3) 收到本地音频意图 → Playback.play 的实参(trackId 哨兵/标题/空歌手/file:// URI),
//    且**不走**云端分支(不取直链、不写听歌历史)。
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:minincm/src/app_settings.dart';
import 'package:minincm/src/home/lyric_controller.dart';
import 'package:minincm/src/home/playback_coordinator.dart';
import 'package:minincm/src/local_audio.dart';
import 'package:minincm/src/playback.dart';
import 'package:minincm/src/queue.dart';
import 'package:minincm/src/rust/api_all.dart' as rust;
import 'package:minincm/src/rust/frb_generated.dart';

/// Rust 侧替身: 用例只关心"云端接口有没有被调", 所以取链/历史都只记账。
class _FakeApi implements RustLibApi {
  final List<BigInt> songUrlCalls = <BigInt>[];
  final List<BigInt> rememberPlayCalls = <BigInt>[];

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  Future<rust.StreamUrl> crateApiAccountSongUrl({
    required BigInt trackId,
    required String level,
    String? name,
    String? singer,
    String? albumName,
    BigInt? interval,
  }) async {
    songUrlCalls.add(trackId);
    return rust.StreamUrl(
      url: 'http://m801.music.126.net/track.mp3',
      quality: level,
      isTrial: false,
    );
  }

  @override
  Future<bool> crateApiSearchRememberPlay({required rust.SongDto song}) async {
    rememberPlayCalls.add(song.id);
    return true;
  }

  @override
  Future<rust.PlaybackTuningDto> crateApiPlaybackPlayerConfigure({
    required double gainDb,
    required int fadeMs,
    String? eqText,
    required double gainSlewDbPerSec,
  }) async => rust.PlaybackTuningDto(
    gainDb: gainDb,
    fadeMs: fadeMs,
    eqFilters: 0,
    eqPreampDb: 0,
    gainSlewDbPerSec: gainSlewDbPerSec,
  );
}

typedef _PlayCall = ({
  BigInt trackId,
  String url,
  String title,
  String artist,
  BigInt? durationMs,
});

/// 播放门面替身: 只记 play 的实参, 播放态按入参造一个"播放中"。
class _FakePlayback extends Playback {
  final List<_PlayCall> plays = <_PlayCall>[];

  @override
  Future<PlayerView> state() async => PlayerView.empty;

  @override
  Future<PlayerView> play({
    required BigInt trackId,
    required String url,
    required String title,
    required String artist,
    BigInt? durationMs,
    Uint8List? artwork,
    BigInt? startPositionMs,
  }) async {
    plays.add((
      trackId: trackId,
      url: url,
      title: title,
      artist: artist,
      durationMs: durationMs,
    ));
    return PlayerView(
      trackId: trackId,
      playing: true,
      positionMs: BigInt.zero,
      durationMs: durationMs ?? BigInt.zero,
      volume: 1.0,
    );
  }
}

/// 最短可用的播放协调器(队列/歌词真, 其余副作用只记账)。
class _Harness {
  _Harness() {
    coordinator = PlaybackCoordinator(
      playback: playback,
      queue: queue,
      lyric: lyric,
      dataDirOf: () => null,
      libraryTitleOf: () => '正在播放',
      toast: toasts.add,
      toastError: errors.add,
      dragActive: () => false,
      seekTo: (_) async {},
      onPlaybackStarted: (_, _) {},
      onRestored: () {},
      guideOf: () => QueueGuide.none,
      guideNext: () async => null,
      queueChanged: () {},
      syncCoverPalette: () async {},
      syncActionState: () async {},
    );
  }

  final _FakePlayback playback = _FakePlayback();
  final PlayQueue<rust.SongDto> queue = PlayQueue<rust.SongDto>();
  final List<String> toasts = <String>[];
  final List<String> errors = <String>[];

  late final LyricController lyric = LyricController(
    player: () => coordinator.player,
    pollPlayer: () => coordinator.poll(),
    itemExtentOf: () => 56,
    toast: toasts.add,
  );

  late final PlaybackCoordinator coordinator;

  void dispose() {
    coordinator.dispose();
    lyric.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AndroidManifest: MainActivity 注册为音频「打开方式」', () {
    // 只读一块 <activity android:name=".MainActivity"> ... </activity>, 不用正则:
    // 以后清单里再加 intent-filter(或调换属性顺序)也不会误判。
    String mainActivityBlock(String xml) {
      final cleaned = xml.replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');
      var from = 0;
      while (true) {
        final open = cleaned.indexOf('<activity', from);
        expect(open, greaterThanOrEqualTo(0), reason: 'MainActivity 不存在');
        final close = cleaned.indexOf('</activity>', open);
        final block = cleaned.substring(open, close);
        if (block.contains('android:name=".MainActivity"')) return block;
        from = close + 1;
      }
    }

    test('ACTION_VIEW + audio/* + CATEGORY_DEFAULT + content/file', () {
      final file = File('android/app/src/main/AndroidManifest.xml');
      expect(file.existsSync(), isTrue, reason: '工作目录应为 ui/');
      final block = mainActivityBlock(file.readAsStringSync());
      expect(block, contains('android.intent.action.VIEW'));
      expect(block, contains('android.intent.category.DEFAULT'));
      expect(block, contains('android:mimeType="audio/*"'));
      expect(block, contains('android:scheme="content"'));
      expect(block, contains('android:scheme="file"'));
      expect(block, contains('android:exported="true"'));
    });
  });

  group('LocalAudioOpenIntent.fromChannel', () {
    test('路径/标题/MIME 原样解析', () {
      final intent = LocalAudioOpenIntent.fromChannel(<String, Object?>{
        'path': '/data/user/0/com.minincm.minincm/cache/opened_audio/晴天.mp3',
        'title': '晴天',
        'mimeType': 'audio/mpeg',
        'uri': 'content://media/external/audio/media/42',
        'error': null,
      });
      expect(intent, isNotNull);
      expect(intent!.path, endsWith('/晴天.mp3'));
      expect(intent.title, '晴天');
      expect(intent.mimeType, 'audio/mpeg');
      expect(intent.error, isNull);
    });

    test('标题缺失时用文件名; 缺路径也没有错误原因 ⇒ null', () {
      final noTitle = LocalAudioOpenIntent.fromChannel(<String, Object?>{
        'path': '/tmp/a/b.flac',
      });
      expect(noTitle!.title, 'b.flac');
      expect(LocalAudioOpenIntent.fromChannel(<String, Object?>{}), isNull);
    });

    test('原生读不到文件时带错误原因(只提示, 不播)', () {
      final failed = LocalAudioOpenIntent.fromChannel(<String, Object?>{
        'path': '',
        'title': 'x',
        'error': '读不到这个文件',
      });
      expect(failed!.error, '读不到这个文件');
      expect(failed.path, isEmpty);
    });
  });

  group('收到本地音频意图 → 起播参数', () {
    final api = _FakeApi();

    setUpAll(() => RustLib.initMock(api: api));

    setUp(() {
      api.songUrlCalls.clear();
      api.rememberPlayCalls.clear();
      AppSettings.instance.loudnessNormalize = false;
      AppSettings.instance.cacheLimitMb = 0;
      AppSettings.instance.notifyListeners();
    });

    test(
      'play(trackId=-1, url=file://, title=文件名, artist 空), 且不取链/不写历史',
      () async {
        final h = _Harness();
        addTearDown(h.dispose);

        await h.coordinator.playLocalAudio(
          const LocalAudioOpenIntent(
            path: '/data/user/0/com.minincm.minincm/cache/opened_audio/晴天.mp3',
            title: '晴天',
          ),
        );

        expect(h.errors, isEmpty);
        expect(h.playback.plays, hasLength(1));
        final call = h.playback.plays.single;
        expect(call.trackId, localAudioTrackId, reason: '哨兵 id: 云端曲目恒为正');
        expect(
          call.url,
          'file:///data/user/0/com.minincm.minincm/cache/opened_audio/'
          '%E6%99%B4%E5%A4%A9.mp3',
          reason: '本地路径要转成 file:// URI, Media3 才按本地文件选数据源',
        );
        expect(call.title, '晴天');
        expect(call.artist, isEmpty, reason: '本地文件没有歌手信息');
        expect(call.durationMs, isNull, reason: '本地时长未知, 不编造');

        // 队列换成这一个文件: 播放条标题读 queue.current, 否则会显示上一首
        expect(h.queue.items, hasLength(1));
        expect(h.queue.current!.id, localAudioTrackId);
        expect(h.queue.current!.name, '晴天');

        // 云端分支一个都不许走
        expect(api.songUrlCalls, isEmpty, reason: '本地文件不取直链');
        expect(api.rememberPlayCalls, isEmpty, reason: '本地文件不写听歌历史');
        expect(h.coordinator.player!.trackId, localAudioTrackId);
      },
    );

    test('本地哨兵展开歌词不调用任何云端歌词接口', () async {
      final h = _Harness();
      addTearDown(h.dispose);

      await h.lyric.load(localAudioTrackId);

      expect(api.songUrlCalls, isEmpty);
      expect(api.rememberPlayCalls, isEmpty);
    });

    test('原生报错(读不到文件)时只提示, 不上播放器', () async {
      final h = _Harness();
      addTearDown(h.dispose);

      await h.coordinator.playLocalAudio(
        const LocalAudioOpenIntent(path: '', title: 'x', error: '读不到这个文件'),
      );

      expect(h.playback.plays, isEmpty);
      expect(h.errors, hasLength(1));
      expect(h.errors.single, contains('读不到这个文件'));
    });
  });
}
