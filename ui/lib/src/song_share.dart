import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'app_sheet.dart';
import 'clipboard_image.dart';
import 'cover_art.dart';
import 'file_platform.dart';
import 'image_io.dart';
import 'net_retry.dart';
import 'platform_capabilities.dart';
import 'platform_is.dart' show isAndroidPlatform;
import 'rust/api_all.dart' as rust;
import 'share_qr.dart';
import 'sheet_header.dart';
import 'toast.dart';
import 'i18n/i18n.dart';

/// 歌曲分享: 生成一张带封面 + 歌词 + 二维码的分享卡片, 再交给系统分享/保存.
///
/// 设计的几个硬约束:
/// - **不引平台插件**: Android 走自建 `ncm/share` 通道(FileProvider + ACTION_SEND),
///   Linux/Windows 点击分享 = 把分享图写入系统剪贴板(图片数据); 保存按钮才落盘
///   到图片保存目录(设置可改, 默认 ~/Pictures/MiniNCM).
/// - 卡片是普通 Flutter widget, 在面板里**先给用户预览**, 再用 RepaintBoundary
///   截图导出 PNG —— 预览与导出的像素一致, 不维护第二套排版代码.
/// - 二维码指向官方网页(https://music.163.com/song?id=...) —— 扫码即达,
///   不依赖本 App 的深链 scheme.

/// 分享卡片里的二维码内容(官方网页, 任何扫码器都能打开)
String songShareUrl(BigInt trackId) =>
    'https://music.163.com/song?id=${trackId.toString()}';

/// 分享卡片歌词行数上限(**唯一口径**).
///
/// 卡片高度自适应、面板已可滚动, 所以 12 句以内一律完整显示: 旧版把卡片写死在
/// 6 行(`maxLines` 写死 6)再叠一层 `max: 6` 的截断, 用户选十几句歌词只看到几句.
const int kShareMaxLyricLines = 12;

/// 卡片标题行里的一行歌词: 去掉首尾空白, 空行丢弃
List<String> shareableLyricLines(
  Iterable<String> lines, {
  int max = kShareMaxLyricLines,
}) {
  final out = <String>[];
  for (final raw in lines) {
    final t = raw.trim();
    if (t.isEmpty || t == '♪') continue;
    out.add(t);
    if (out.length >= max) break;
  }
  return out;
}

/// 平台分享桥. Apple: 系统分享面板; Android: `ncm/share`; Linux/Windows: 系统剪贴板。
///
/// 「保存字节到图库/图片目录」已抽到 [saveImageBytes](见 `image_io.dart`),
/// 因为看大图的"保存原图"也要用, 而 `song_share.dart` 依赖 `cover_art.dart`(反向依赖会成环).
class SongShare {
  static const MethodChannel _channel = MethodChannel('ncm/share');

  /// 四种分享面板共用同一份截图。只有宿主明确支持复制且用户确认，
  /// 才能用复制图片替代不可用的系统分享；取消、拒绝和失败不降级。
  static Future<String> shareCard(
    BuildContext context,
    GlobalKey boundary, {
    required String filename,
    required String text,
    FilePlatform? files,
  }) async {
    final png = await capturePng(boundary);
    if (png == null) return tr('生成图片失败');
    if (!context.mounted) throw const FileActionException(PlatformCancelled());
    try {
      return await shareImage(
        png,
        filename: filename,
        text: text,
        files: files,
      );
    } on FileActionException catch (error) {
      final result = error.result;
      if (result is! PlatformUnsupported ||
          result.alternative != PlatformAlternative.copyImage) {
        rethrow;
      }
      final host = files ?? FilePlatform.current;
      final available = await host.capabilities.probe(
        PlatformCapability.copyImage,
      );
      // 两者均不支持时保留分享错误，提示用户手动保存；探测出错则展示原因。
      if (available is PlatformUnsupported) rethrow;
      available.requireValue();
      if (!context.mounted) {
        throw const FileActionException(PlatformCancelled());
      }
      final confirmed = await showAppDialog<bool>(
        context,
        builder: (dialogContext) => AlertDialog(
          title: Text(tr('系统分享不可用')),
          content: Text(tr('要改为将图片复制到剪贴板吗？')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(tr('取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(tr('复制')),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) {
        throw const FileActionException(PlatformCancelled());
      }
      await copyImageToClipboard(png, files: host);
      return tr('图片已复制到剪贴板');
    }
  }

  /// 不自行降级；调用方必须区分明确取消与成功。
  static Future<String> shareImage(
    Uint8List png, {
    required String filename,
    String text = '',
    FilePlatform? files,
    @visibleForTesting Future<void> Function(Uint8List png)? copyImage,
  }) async {
    final host = files ?? FilePlatform.current;
    if (host.isApple) {
      (await host.share(png, filename, text)).requireValue();
      return tr('已打开系统分享');
    }
    if (files?.isAndroid ?? isAndroidPlatform) {
      await _channel.invokeMethod<bool>('shareImage', {
        'bytes': png,
        'filename': filename,
        'text': text,
      });
      return tr('已打开系统分享');
    }
    if (copyImage != null) {
      await copyImage(png);
    } else {
      await copyImageToClipboard(png, files: host);
    }
    return tr('图片已复制到剪贴板');
  }

  /// 与保存原图共用同一条平台路径，返回位置供界面提示。
  static Future<String> saveImage(
    Uint8List png, {
    required String filename,
    FilePlatform? files,
  }) => saveImageBytes(png, filename: filename, files: files);
}

/// 把 [boundaryKey] 对应的 RepaintBoundary 导出成 PNG 字节.
///
/// 调用前必须已经完成一帧布局和绘制(面板里预览过就满足); 未挂载/未绘制时返回 null.
Future<Uint8List?> capturePng(
  GlobalKey boundaryKey, {
  double pixelRatio = 2,
}) async {
  final object = boundaryKey.currentContext?.findRenderObject();
  if (object is! RenderRepaintBoundary) return null;
  // 卡片可能被预览容器缩小过, 用 2x 采样保证文字清晰
  final image = await object.toImage(pixelRatio: pixelRatio);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// 分享卡片(纯展示, 不含交互): 封面 + 曲名/艺人 + 可选歌词 + 二维码.
///
/// 尺寸: 固定 [width] x **自适应高度**(Column 都是 `mainAxisSize.min`),
/// 由外层 RepaintBoundary 截图, 预览与导出是同一份 widget, 不写第二套排版.
///
/// 排版口径(2026-12 回归 ⑥⑦; 340 卡片 / 内 padding 20 ⇒ 内容宽 300):
/// | 元素 | 尺寸 |
/// | --- | --- |
/// | 封面 | 铺满内容宽的正方形 `width - 40`(340 卡片上 300), 圆角 16; `showCover: false` 时整块不挂 |
/// | 曲名 | 20 / w700, height 1.25, 最多 **4 行** |
/// | 艺人 / 专辑 | 13 / 11, 各最多 **2 行** |
/// | 歌词块 | 13, 最多 [kShareMaxLyricLines] 行(按实际行数给 `maxLines`, 不写死) |
/// | 二维码 | 60 + 白边 4*2 ⇒ 68 见方, 与左侧小字列**垂直居中** |
///
/// 为什么封面要铺满: 旧版是 88 缩略图 + 右侧文字列, 二维码块(84+12)反而比封面
/// 更大更重, 视觉主体跑偏(诉求⑦)。封面独占一行后, 标题也拿到了整行宽度,
/// 4 行内基本不需要省略号(诉求⑥)。
/// 长文本策略: `softWrap: true` 天然让中文按字换行、无空格英文长串由 Flutter
/// 按字符断行(不需要插零宽空格), `TextOverflow.ellipsis` 只在超过行数上限时兜底。
class SongShareCard extends StatelessWidget {
  const SongShareCard({
    super.key,
    required this.song,
    this.lyricLines = const [],
    this.width = 340,
    this.accent,
    this.showCover = true,
  });

  final rust.SongDto song;

  /// 选中的歌词(最多 [kShareMaxLyricLines] 行, 调用方已过滤空行)
  final List<String> lyricLines;
  final double width;

  /// 强调色(歌词块左边框 + 品牌字). null ⇒ 跟主题走
  /// (`Theme.of(context).colorScheme.primary`), 不再硬编码品牌红.
  final Color? accent;

  /// 是否画封面. false = 纯文字卡片(封面与其下方间距都不挂), 面板里的
  /// 「纯文字卡片」开关就是切这一位.
  final bool showCover;

  /// 卡片内 padding 与内容宽: 封面边长直接由它推出, 改动同步在 [build] 的
  /// `EdgeInsets.all` 上(两者共用 [_padding] 这个常量, 不会各改各的)。
  static const double _padding = 20;

  /// 曲名最多行数: 4 行 ≈ 中文 60 字 / 英文 40 字符长串,**按需增高**而不截断
  static const int _titleMaxLines = 4;

  /// 副标题(艺人/专辑)最多行数
  static const int _subtitleMaxLines = 2;

  /// 二维码边长(逻辑像素, 不含 ShareQrCode 自带的白边)。
  /// 48 以下在 340 卡片里会糊掉模块, 64 以上又开始抢封面; 60 是两边都不亏的档。
  static const double _qrSize = 60;

  /// 二维码白边(扫码静区). 旧版 6 在 60 的码块上像相框, 收到 4 仍满足
  /// 静区下限(白边/码块 ≥ 4/60), 小尺寸下也扫得出。
  static const double _qrPadding = 4;

  @override
  Widget build(BuildContext context) {
    const bg = Color(0xFF15171C);
    const fg = Color(0xFFF3F4F6);
    const muted = Color(0xFF9AA0AC);
    // 卡片底色/文字色是固定深色卡(不是主题 surface); 只有强调色跟主题
    final accentColor = accent ?? Theme.of(context).colorScheme.primary;
    // 封面 = 铺满内容宽的正方形(cover_art 只接受显式边长, 所以在这里算)
    final coverSize = width - _padding * 2;
    return Container(
      width: width,
      padding: const EdgeInsets.all(_padding),
      decoration: const BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.all(Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showCover) ...[
            CoverArt(url: song.coverUrl, size: coverSize, radius: 16),
            const SizedBox(height: 16),
          ],
          Text(
            song.name,
            maxLines: _titleMaxLines,
            softWrap: true,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: fg,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            song.artist,
            maxLines: _subtitleMaxLines,
            softWrap: true,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: muted, fontSize: 13),
          ),
          if (song.album.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              '《${song.album}》',
              maxLines: _subtitleMaxLines,
              softWrap: true,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: muted, fontSize: 11),
            ),
          ],
          if (lyricLines.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF1E2129),
                borderRadius: BorderRadius.circular(12),
                border: Border(left: BorderSide(color: accentColor, width: 3)),
              ),
              child: Text(
                lyricLines.join('\n'),
                // 行数上限 = 实际给的句数(调用方已按 kShareMaxLyricLines 收口),
                // 不写死数字: 否则卡片上永远只画得出前几行
                maxLines: lyricLines.length,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: fg, fontSize: 13, height: 1.6),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('扫码听这首歌'),
                      style: TextStyle(
                        color: fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tr('网易云音乐'),
                      style: TextStyle(color: muted, fontSize: 11),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      tr('轻音 MiniNCM'),
                      style: TextStyle(
                        color: accentColor.withValues(alpha: 0.85),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              // 二维码 60 + 白边 4*2 = 68 见方: 旧版 84 让「扫码听」块占掉半张卡片
              // 宽度, 右下还留一大片空白(诉求⑦)。尺寸/白边只在这两个常量里维护。
              const SizedBox(width: 12),
              ShareQrCode(
                data: songShareUrl(song.id),
                size: _qrSize,
                padding: _qrPadding,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 分享面板: 预览卡片 → 分享 / 保存 / 复制链接.
Future<void> showSongShareSheet(
  BuildContext context, {
  required rust.SongDto song,
  List<String> lyricLines = const [],
  @visibleForTesting FilePlatform? saveFiles,
}) {
  return showAppSheet<void>(
    context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => _SongShareSheet(
      song: song,
      lyricLines: lyricLines,
      saveFiles: saveFiles,
    ),
  );
}

class _SongShareSheet extends StatefulWidget {
  const _SongShareSheet({
    required this.song,
    required this.lyricLines,
    this.saveFiles,
  });

  final FilePlatform? saveFiles;
  final rust.SongDto song;
  final List<String> lyricLines;

  @override
  State<_SongShareSheet> createState() => _SongShareSheetState();
}

class _SongShareSheetState extends State<_SongShareSheet> {
  final GlobalKey _boundary = GlobalKey();
  final SheetToastController _toast = SheetToastController();
  bool _busy = false;

  /// 「纯文字卡片」: 开 = 卡片不画封面. 只在本面板生命周期内有效(不持久化).
  bool _textOnly = false;

  /// 三个动作按钮统一的紧凑尺寸(360dp 宽下三等分不换行).
  static const EdgeInsets _actionPadding = EdgeInsets.symmetric(
    horizontal: 8,
    vertical: 10,
  );

  String get _filename {
    String safe(String s) => s.replaceAll(RegExp(r'[/\:*?"<>|]'), '_').trim();
    final base = '${safe(widget.song.artist)} - ${safe(widget.song.name)}';
    return '${base.isEmpty ? 'song' : base}.png';
  }

  Future<void> _run(Future<String> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    // 面板还在就画在面板内(根 messenger 的 SnackBar 会被 bottom sheet 裁掉),
    // 面板被关掉则退回根 messenger。两者都在 await 前取好。
    final messenger = ScaffoldMessenger.maybeOf(context);
    void notify(String message, {bool isError = false}) {
      if (mounted) {
        _toast.show(message, isError: isError);
      } else if (messenger != null) {
        showToastWith(messenger, message, isError: isError);
      }
    }

    try {
      final msg = await action();
      notify(msg);
    } on FileActionException catch (e) {
      if (!e.cancelled) notify(e.toString(), isError: true);
    } catch (e) {
      notify(trArgs('分享失败: {0}', <Object?>[describeError(e)]), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<Uint8List?> _png() => capturePng(_boundary, pixelRatio: 2);

  @override
  Widget build(BuildContext context) {
    // label 字族必须留在主题里: `ButtonStyle.textStyle` 是整份替换(不与
    // bodyMedium merge), 裸 `TextStyle(fontSize: 13)` 会连 fontFamily 一起丢掉 ——
    // arm64 Linux 引擎没有 fontconfig、主题靠 theme.dart 显式挂 CJK, 那样按钮
    // 与开关标题的中文会整片空白。
    final actionTextStyle = Theme.of(context).textTheme.labelLarge
        ?.copyWith(fontSize: 13);
    return SafeArea(
      child: SheetToastHost(
        controller: _toast,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHeader(title: tr('分享歌曲')),
              Flexible(
                child: SingleChildScrollView(
                  // 卡片宽度跟着面板走: 300dp 窄屏上按面板宽缩, 宽屏封顶 340
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth.isFinite
                          ? (constraints.maxWidth - 4).clamp(240.0, 340.0)
                          : 340.0;
                      return Center(
                        child: RepaintBoundary(
                          key: _boundary,
                          child: SongShareCard(
                            song: widget.song,
                            lyricLines: widget.lyricLines,
                            width: width,
                            showCover: !_textOnly,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              // 封面是分享图里最占高的一块; 不要封面时能多留出整屏预览空间
              SwitchListTile(
                value: _textOnly,
                onChanged: (v) => setState(() => _textOnly = v),
                dense: true,
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.text_fields, size: 18),
                title: Text(tr('纯文字卡片'), style: actionTextStyle),
              ),
              const SizedBox(height: 8),
              // 分享 / 保存 / 复制链接 同一行三等分(旧版复制链接单独占一行,
              // 固定把预览图挤小了): 统一紧凑尺寸, 整块高 ≤ 56dp.
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        padding: _actionPadding,
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        textStyle: actionTextStyle,
                      ),
                      onPressed: _busy
                          ? null
                          : () => _run(
                              () => SongShare.shareCard(
                                context,
                                _boundary,
                                filename: _filename,
                                text:
                                    '${widget.song.artist} - ${widget.song.name}',
                                files: widget.saveFiles,
                              ),
                            ),
                      icon: const Icon(Icons.share),
                      label: Text(tr('分享')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: _actionPadding,
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        textStyle: actionTextStyle,
                      ),
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              final png = await _png();
                              if (png == null) return tr('生成图片失败');
                              final path = await SongShare.saveImage(
                                png,
                                filename: _filename,
                                files: widget.saveFiles,
                              );
                              return trArgs('已保存到 {0}', <Object?>[path]);
                            }),
                      icon: const Icon(Icons.download_outlined),
                      label: Text(tr('保存')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: _actionPadding,
                        visualDensity: VisualDensity.compact,
                        iconSize: 18,
                        textStyle: actionTextStyle,
                      ),
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: songShareUrl(widget.song.id)),
                        );
                        _toast.show(tr('已复制分享链接'));
                      },
                      icon: const Icon(Icons.link),
                      label: Text(tr('复制链接')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
