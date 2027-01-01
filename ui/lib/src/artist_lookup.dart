import 'package:material_ui/material_ui.dart';

import 'app_sheet.dart' show showAppDialog;
import 'rust/api_all.dart' as rust;
import 'i18n/i18n.dart';

/// 「显示名 → 艺人主页」的公共解析层(专辑详情 / 歌曲菜单共用)。
///
/// 为什么需要它: 上游的曲目 `ar[]` 与专辑 `artist` 只保证给了**名字**, 有些条目
/// `id` 直接是 0(实测 `Someday (feat. Kiri)` 的 Lvndr / Kiri), 而 multimatch
/// (`searchExact`) 的索引又覆盖不到厂牌/社团类署名(实测专辑 AD:HOUSE 4 的
/// "Diverse System", 真实 artistId = 19185)。所以解析必须两步走:
/// 先 multimatch 同名, 再退到综合搜索的「艺人」板块做**大小写不敏感**同名兜底。
/// 解析不出来就回 [BigInt.zero], 由调用方提示, 不要猜第一个命中(会跳错人)。

/// 多艺人分隔符: "A / B"、"A、B"、"A & B" 都拆开(专辑页原有口径)。
final RegExp _kArtistSeparator = RegExp(r'\s*(?:/|、|,|，|&|＆)\s*');

/// 把一行艺人署名拆成名字列表(去空白、去空串, 保序)。
List<String> splitArtistLine(String line) => line
    .split(_kArtistSeparator)
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();

/// SongDto 只带第一位艺人的 ID。按原始署名比对，不能用去掉空项后的
/// [splitArtistLine] 首项，否则第一位缺名时会把 ID 误给下一位。
BigInt songArtistIdForName(rust.SongDto song, String name) {
  if (song.artistId <= BigInt.zero || name.isEmpty) return BigInt.zero;
  final first = song.artist.split(_kArtistSeparator).first.trim();
  return first == name ? song.artistId : BigInt.zero;
}

/// 多艺人时弹窗选一位; 返回 null = 用户取消。
Future<String?> pickArtistName(BuildContext context, List<String> names) {
  if (names.isEmpty) return Future<String?>.value();
  if (names.length == 1) return Future<String?>.value(names.first);
  return showAppDialog<String>(
    context,
    builder: (ctx) => SimpleDialog(
      title: Text(tr('选择艺人')),
      children: [
        for (final n in names)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, n),
            child: Text(n),
          ),
      ],
    ),
  );
}

/// 按显示名解析艺人 id; 0 = 解析不出来。
///
/// [exact] / [searchAll] 是测试注入点(默认走 Rust 桥); 生产路径一次点击最多
/// 多打两次只读接口。
Future<BigInt> resolveArtistIdByName(
  String name, {
  Future<rust.SearchExact> Function(String keywords)? exact,
  Future<rust.SearchBundleDto> Function(String keywords)? searchAll,
}) async {
  final wanted = name.trim();
  if (wanted.isEmpty) return BigInt.zero;
  final loadExact = exact ?? (k) => rust.searchExact(keywords: k);
  final loadAll = searchAll ?? (k) => rust.searchAll(keywords: k, limit: 30);
  try {
    final hit = await loadExact(wanted);
    for (final a in hit.artists) {
      if (a.name == wanted) return a.id;
    }
  } catch (_) {
    // 精确搜索失败不该挡住下一级兜底
  }
  try {
    final bundle = await loadAll(wanted);
    final lower = wanted.toLowerCase();
    for (final a in bundle.artists) {
      if (a.name.trim().toLowerCase() == lower) return a.id;
    }
  } catch (_) {
    // 兜底也失败: 交给调用方提示"没有找到艺人"
  }
  return BigInt.zero;
}
