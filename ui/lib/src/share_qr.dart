import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// 分享卡片里的二维码(动态 / 歌曲两处共用).
///
/// 两处原先是各写一份同样的 Container + QrImageView 参数表, 只有 data / size 不同,
/// 收成一处后口径只在这里维护:
/// - 二维码必须落在**白底**上, 深色卡片里直接画深色码会扫不出来;
/// - 眼(定位角)与数据模块统一方形 + 近黑 `#101114`, 缩到 48~60 逻辑像素仍可扫
///   (歌曲卡片现在取 60);
/// - 四周白边 = 扫码器需要的**静区**, 不是可省的 padding, 也不得 < 4 —— 否则
///   码块贴在深色卡片上, 相机取景框找不到边; 但静区过大(旧版在 60 的码块上
///   给了 6)会让这块看着像相框, 所以按调用方给的 [padding] 收口(歌曲卡片 4);
/// - `gapless: true` 去掉模块间细缝, 小尺寸下不会因抗锯齿糊成一片。
///
/// 调用方只决定 [data](官方网页链接)、[size](动态卡片 76 / 歌曲卡片 60)与
/// [padding](静区逻辑像素, 歌曲卡片 4 / 其它用默认 6)。
/// 卡片里**不要**再给这个块额外套 padding —— 四周留白由卡片布局负责。
class ShareQrCode extends StatelessWidget {
  const ShareQrCode({
    super.key,
    required this.data,
    required this.size,
    this.padding = 6,
  });

  final String data;
  final double size;

  /// 白边(扫码静区)逻辑像素. 渲染口径 = `size + padding*2` 见方.
  final double padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(padding),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
      child: QrImageView(
        data: data,
        version: QrVersions.auto,
        size: size,
        gapless: true,
        backgroundColor: Colors.white,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Color(0xFF101114),
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Color(0xFF101114),
        ),
      ),
    );
  }
}
