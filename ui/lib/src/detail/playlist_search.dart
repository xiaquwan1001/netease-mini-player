import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Uint64List;

import '../net_retry.dart';
import '../rust/api_all.dart' as rust;

/// 磁盘只存可搜索文本。成员、顺序和权限分别以当前 ID 序列和当前会话详情为准。
String _text(rust.SongDto song) =>
    '${song.name}\n${song.artist}\n${song.album}'.toLowerCase();

bool matchesPlaylistSong(rust.SongDto song, String query) =>
    _text(song).contains(query);

class PlaylistChanged implements Exception {}

/// 一次打开歌单对应一个实例, 切序或增删时丢弃。跨关键词复用已回包的详情,
/// 不把尚未补齐的搜索结果混进普通分页游标。
class PlaylistSearch {
  PlaylistSearch({
    required this.playlistId,
    required this.special,
    required this.descending,
    required this.uid,
    this.dataDir,
  });

  final BigInt playlistId;
  final bool special;
  final bool descending;
  final BigInt uid;
  final String? dataDir;
  static const _batch = 500;
  static const _maxAge = Duration(days: 7);
  static const _maxBytes = 4 << 20;
  static const _maxFiles = 16;
  final _songs = <BigInt, rust.SongDto>{};
  final _labels = <BigInt, (int, String)>{};
  final _missing = <BigInt>{};
  List<BigInt>? _ids;
  Future<void> _tail = Future.value();
  bool _dirty = false;

  bool get ready => _ids != null;
  int get total => _ids?.length ?? 0;
  bool get complete =>
      ready &&
      _ids!.every((id) => _songs.containsKey(id) || _missing.contains(id));
  List<rust.SongDto> get ordered => [
    for (final id in _ids ?? const <BigInt>[]) ?_songs[id],
  ];

  void _add(rust.SongDto song) {
    _songs[song.id] = song;
    _missing.remove(song.id);
    final text = _text(song);
    if (_labels[song.id]?.$2 == text) return;
    _labels[song.id] = (DateTime.now().millisecondsSinceEpoch, text);
    _dirty = true;
  }

  Future<void> _checkAccount() async {
    if (uid != await rust.myUid()) throw PlaylistChanged();
  }

  /// 串接不同关键词的调度, 旧请求最多留下两个在途批次。回包按 ID 入表,
  /// 复用其详情但绝不发布旧关键词的结果。失败不能堵住下一次重试。
  Future<void> scan({
    required String query,
    required List<rust.SongDto> loaded,
    required int expectedTotal,
    required bool Function() current,
    required void Function() changed,
  }) {
    final job = _tail.then((_) async {
      if (!current()) return;
      await _checkAccount();
      if (!ready) {
        final source = await retryNetwork(
          () => rust.playlistSearchSource(
            playlistId: playlistId,
            special: special,
          ),
        );
        await _checkAccount();
        if (source.ids.length != expectedTotal) throw PlaylistChanged();
        final members = source.ids.toSet();
        if (loaded.any((s) => !members.contains(s.id))) throw PlaylistChanged();
        if (!current()) return;
        await _read(members);
        for (final song in source.songs) {
          if (members.contains(song.id)) _add(song);
        }
        _ids = (descending ? source.ids.toList().reversed : source.ids)
            .toList();
      }
      final ids = _ids!;
      for (final song in loaded) {
        _add(song);
      }
      if (!current()) return;
      changed();
      final hits = <BigInt>[];
      final unknown = <BigInt>[];
      for (final id in ids) {
        if (_songs.containsKey(id) || _missing.contains(id)) continue;
        final label = _labels[id]?.$2;
        if (label == null) {
          unknown.add(id);
        } else if (label.contains(query)) {
          hits.add(id);
        }
      }
      // 先补已命中的歌曲(确认本账号的版权与收费状态), 再建新增部分的索引。
      var failed = false;
      final pendingBatches = <List<BigInt>>[];
      for (final group in [hits, unknown]) {
        for (var start = 0; start < group.length; start += _batch) {
          pendingBatches.add(
            group.sublist(start, (start + _batch).clamp(0, group.length)),
          );
        }
      }
      var cursor = 0;
      Future<void> worker() async {
        while (!failed && current() && cursor < pendingBatches.length) {
          final chunk = pendingBatches[cursor++];
          try {
            await _checkAccount();
            if (!current()) return;
            final request = Uint64List.fromList([
              for (final id in chunk) id.toInt(),
            ]);
            final songs = await retryNetwork(
              () => rust.playlistSearchBatch(ids: request),
            );
            await _checkAccount();
            final pending = chunk.toSet();
            for (final song in songs) {
              if (pending.remove(song.id)) _add(song);
            }
            // 缺曲不跨打开缓存, 也不因缺曲而改变下一批的边界。
            _missing.addAll(pending);
            if (current()) changed();
          } catch (_) {
            failed = true;
            rethrow;
          }
        }
      }

      try {
        await Future.wait([worker(), worker()]);
      } finally {
        if (current() && _dirty) await _save();
      }
    });
    _tail = job.catchError((Object _) {});
    return job;
  }

  /// 只在用户明确点选「切到完整列表」时补队列, 不阻塞点中歌曲起播。
  Future<List<rust.SongDto>> expand(bool Function() current) async {
    await scan(
      query: '',
      loaded: const [],
      expectedTotal: total,
      current: current,
      changed: () {},
    );
    await _checkAccount();
    return ordered;
  }

  File? get _file {
    final root = dataDir;
    if (root == null || root.isEmpty || uid <= BigInt.zero) return null;
    return File('$root/cache/playlist-search/uid-$uid/$playlistId.json');
  }

  Future<void> _read(Set<BigInt> members) async {
    final file = _file;
    if (file == null) return;
    try {
      if (!await file.exists() || await file.length() > _maxBytes) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final rows =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      for (final entry in rows.entries) {
        final id = BigInt.tryParse(entry.key);
        if (id == null || !members.contains(id)) {
          _dirty = true;
          continue;
        }
        if (entry.value case [int time, String label]) {
          if (time <= now &&
              now - time < _maxAge.inMilliseconds &&
              label.isNotEmpty) {
            _labels[id] = (time, label);
          }
        }
      }
    } catch (_) {
      // 坏缓存按首次打开处理, 不影响网络结果。
    }
  }

  Future<void> _save() async {
    final file = _file;
    if (file == null) return;
    final tmp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      await _checkAccount();
      final bytes = utf8.encode(
        jsonEncode({
          for (final e in _labels.entries)
            e.key.toString(): [e.value.$1, e.value.$2],
        }),
      );
      if (bytes.length > _maxBytes) return;
      await file.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      await _checkAccount();
      await tmp.rename(file.path);
      _dirty = false;
      final files = <File>[];
      await for (final f in file.parent.list(followLinks: false)) {
        if (f is File && f.path.endsWith('.json')) files.add(f);
      }
      if (files.length <= _maxFiles) return;
      final times = {for (final f in files) f: await f.lastModified()};
      files.sort((a, b) => times[b]!.compareTo(times[a]!));
      for (final old in files.skip(_maxFiles)) {
        await old.delete();
      }
    } catch (_) {
      // 空间不足或清理竞态只损失这次增量, 不把搜索变成错误态。
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
    }
  }

  static Future<void> purge(String dataDir, {String? accountKey}) async {
    if (dataDir.isEmpty) return;
    final root = '$dataDir/cache/playlist-search';
    if (accountKey != null && !RegExp(r'^uid-[0-9]+$').hasMatch(accountKey)) {
      return;
    }
    final dir = Directory(accountKey == null ? root : '$root/$accountKey');
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // 与日推一样, 本地清理失败不阻塞切号。
    }
  }
}
