import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'adaptive_text.dart';
import 'cover_art.dart';
import 'i18n/i18n.dart';

/// 背景横幅高度: 艺人页 / 他人主页 / 「我的」页共用同一个值(不再各写 120/130/170).
const double kProfileBannerHeight = 220;

/// 身份卡(头像 + 名字 + 别名/签名)相对横幅上浮的距离 —— 让 surface 卡片"贴"在
/// 图片下沿上, 有层次但**不压图**.
const double kProfileIdentityLift = 12;

/// 背景横幅(纯图片区): 取图按真实像素矩形 + 清晰度档位, 点击看全屏原图.
///
/// 为什么不直接用 NetImage: 之前三处横幅都是 `NetImage(width: infinity, height: 170)`,
/// imageCandidates 丢掉非有限宽度后只剩 `param=170y170` —— 一张 170px 的方图被放大
/// 铺满 1080x510 物理像素, 糊成一片. 这里用 LayoutBuilder 拿到真实逻辑宽高,
/// 交给 [NetImage.useQualityTier] 按「逻辑尺寸 x DPR x 档位」求矩形 param.
class ProfileBannerImage extends StatelessWidget {
  const ProfileBannerImage({
    super.key,
    this.url,
    this.height = kProfileBannerHeight,
    this.overlay,
    this.icon = Icons.image,
    this.showFullscreenHint = true,

    /// 看大图时的取图/保存实现可注入(测试用, 不联网不落盘)
    this.fetchOverride,
    this.saveOverride,
  });

  /// 原始直链(不带 param): 全屏查看 + 保存原图都用它
  final String? url;
  final double height;

  /// 右上角追加的操作(如「账号管理」药丸); 「全屏」提示固定在最右侧
  final Widget? overlay;
  final IconData icon;
  final bool showFullscreenHint;
  final Future<Uint8List> Function(String url)? fetchOverride;

  /// 与 saveImageBytes 同签名(命名参数 filename) —— 位置参数版本会和默认实现
  /// 一起被 `??` 推断成裸 Function, 运行期 NoSuchMethodError(见 cover_art.dart)。
  final Future<String> Function(Uint8List bytes, {required String filename})?
  saveOverride;

  String get _src => httpsImageUrl(url);

  bool get _hasImage => _src.isNotEmpty;

  Future<void> _openViewer(BuildContext context) async {
    if (!_hasImage) return;
    await showImageViewer(
      context,
      urls: [_src],
      fetchOverride: fetchOverride,
      saveOverride: saveOverride,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final placeholder = Container(
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: Icon(icon, size: 40, color: scheme.outline),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              if (_hasImage)
                NetImage(
                  url: _src,
                  width: w.isFinite && w > 0 ? w : null,
                  height: height,
                  fit: BoxFit.cover,
                  useQualityTier: true,
                  icon: icon,
                  placeholder: placeholder,
                )
              else
                placeholder,
              // 底部轻渐变: 折叠时顶栏图标仍能读出边界(文字已移到图片下方卡片,
              // 不再靠渐变撑可读性)
              const IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black26],
                      stops: [0.55, 1],
                    ),
                  ),
                ),
              ),
              // 点图 = 看全屏原图 + 保存原图
              if (_hasImage)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openViewer(context),
                  ),
                ),
              Positioned(
                top: 8,
                right: 8,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (overlay != null) ...[
                      overlay!,
                      const SizedBox(width: 6),
                    ],
                    if (_hasImage && showFullscreenHint)
                      const _FullscreenHint(),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 「全屏」提示: 「横幅能点开大图」此前毫无可发现性
class _FullscreenHint extends StatelessWidget {
  const _FullscreenHint();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tr('全屏查看'),
      button: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.38),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.open_in_full, size: 13, color: Colors.white),
            SizedBox(width: 4),
            Text(tr('全屏'), style: TextStyle(color: Colors.white, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

/// 身份卡: 头像 + 名字(+VIP) + 别名/签名 + 可选附加行(footer, 如统计).
///
/// 关键改动: 文字**不再压在图片上** —— 之前白字直接叠在 170 高的横幅上, 背景稍亮
/// 就完全读不出来。现在落在 surface 卡片里, 颜色跟主题走(onSurface/淡色副标题)。
class ProfileIdentity extends StatelessWidget {
  const ProfileIdentity({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleAction,
    this.subtitleMaxLines = 2,
    this.avatarUrl,
    this.vip = false,
    this.avatarSize = 64,
    this.titleStyle,
    this.trailing,
    this.meta,
    this.footer,
  });

  final String title;

  /// 别名/签名(为 null 或空则不占位)
  final String? subtitle;

  /// 简介右侧的行内小动作(「我的」页的「编辑简介」): 与简介同一行,
  /// 不再单独占一个「简介」区块(用户反馈 6: 简介要并进昵称下方, 不要独立条目).
  final Widget? subtitleAction;

  /// 简介最多几行(默认 2; 他人主页/「我的」页用 3 行, 少一次"点开"操作)
  final int subtitleMaxLines;
  final String? avatarUrl;
  final bool vip;
  final double avatarSize;

  /// 主标题样式; 默认 titleMedium w600(艺人名/昵称同一档, 页面不再各自指定)
  final TextStyle? titleStyle;

  /// 名字右侧的追加操作(如关注按钮)
  final Widget? trailing;

  /// 卡片底部附加行(统计/等级等), 占**整卡宽度**、在头像下方单独一行.
  final Widget? footer;

  /// 头像**右侧**、昵称(与副标题)下方的附加行(需求 11: 关注/粉丝/等级/作品数).
  ///
  /// 与 [footer] 的区别只是位置: 这里落在昵称所在的文字列里, 宽度被头像与
  /// trailing 让出的剩余空间约束, 窄屏靠 Wrap 换行, 而不是撑到整卡宽。
  /// 用户页「关注/粉丝/等级」与艺人页「专辑/歌曲数」同一口径都走这里。
  final Widget? meta;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sub = subtitle?.trim() ?? '';
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        // 淡阴影: 主题色相同(卡片内/页面底)时也能看出"这是浮在图上的一层"
        boxShadow: const [
          BoxShadow(
            color: Color(0x22000000),
            blurRadius: 12,
            offset: Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // trailing(关注/编辑按钮)由调用方给, 宽度不受本卡片控制: 不封顶时窄屏会
          // 把昵称区挤到 0 宽再溢出。与 _titleRow/SectionHeader 同一口径 ——
          // 行尾最多吃掉版面的 40%, 其余留给昵称与副标题。
          LayoutBuilder(
            builder: (context, constraints) {
              final maxTrailingWidth = constraints.maxWidth.isFinite
                  ? constraints.maxWidth * 0.4
                  : double.infinity;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 头像: 主题色描边圈(原来固定白边, 浅色主题下与卡片糊在一起)
                  Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.surfaceContainerHighest),
                    ),
                    child: CircleCover(
                      url: avatarUrl,
                      size: avatarSize,
                      icon: Icons.person,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              // 昵称/艺人名走统一长文字组件: 放不下才单向跑马灯(需求 5/9)。
                              child: AdaptiveText(
                                title,
                                // 默认 titleMedium w600: 艺人名与用户昵称**同一档字号**
                                // (此前艺人页自己塞 headlineSmall, 从关注进主页与从搜索进
                                // 主页看到的标题大小不一样), 也留出身份卡右上角动作的位置。
                                style:
                                    titleStyle ??
                                    theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                            if (vip) ...[
                              const SizedBox(width: 6),
                              Container(
                                // token-ok: VIP 徽标内边距与 10sp 字高配套, 放大到 6/2 会把行高顶起来
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE0342C),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text(
                                  'VIP',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (sub.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    sub,
                                    maxLines: subtitleMaxLines,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                ?subtitleAction,
                              ],
                            ),
                          )
                        else if (subtitleAction != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: subtitleAction,
                            ),
                          ),
                        // 统计/作品数等补充信息: 紧跟昵称/别名, 仍在头像右侧这一列里
                        if (meta != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: meta,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxTrailingWidth),
                      child: trailing!,
                    ),
                  ],
                ],
              );
            },
          ),
          if (footer != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: footer!),
        ],
      ),
    );
  }
}

/// 完整资料横幅 = 背景图(可点看全屏) + 身份卡(头像/名字/别名/签名/统计).
///
/// 艺人页因为横幅要挂在 SliverAppBar 的 flexibleSpace 里, 自己组合
/// [ProfileBannerImage] + [ProfileIdentity](身份卡放 body, 不跟着折叠被裁).
class ProfileBanner extends StatelessWidget {
  const ProfileBanner({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleAction,
    this.subtitleMaxLines = 2,
    this.avatarUrl,
    this.imageUrl,
    this.vip = false,
    this.avatarSize = 64,
    this.titleStyle,
    this.overlay,
    this.trailing,
    this.meta,
    this.footer,
    this.height = kProfileBannerHeight,
    this.fetchOverride,
    this.saveOverride,
  });

  final String title;
  final String? subtitle;
  final Widget? subtitleAction;
  final int subtitleMaxLines;
  final String? avatarUrl;
  final String? imageUrl;
  final bool vip;
  final double avatarSize;
  final TextStyle? titleStyle;
  final Widget? overlay;
  final Widget? trailing;
  final Widget? meta;
  final Widget? footer;
  final double height;
  final Future<Uint8List> Function(String url)? fetchOverride;
  final Future<String> Function(Uint8List bytes, {required String filename})?
  saveOverride;

  @override
  Widget build(BuildContext context) {
    // 身份卡「压在」图下沿 kProfileIdentityLift: 用 Stack 让两者真正重叠。
    //
    // 之前是 Transform.translate(-12) + 一条 12dp 的 surface 补色条: transform 不改
    // 布局占位, 于是卡片底下**多出**一条 12dp 纯色横条(用户报「昵称/关注数下面还遮了
    // 一条横条, 点漏出来的部分也进账号管理」)。Stack 不产生额外高度, 也不用补色条。
    return Stack(
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ProfileBannerImage(
            url: imageUrl,
            height: height,
            overlay: overlay,
            fetchOverride: fetchOverride,
            saveOverride: saveOverride,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(top: height - kProfileIdentityLift),
          child: ProfileIdentity(
            title: title,
            subtitle: subtitle,
            subtitleAction: subtitleAction,
            subtitleMaxLines: subtitleMaxLines,
            avatarUrl: avatarUrl,
            vip: vip,
            avatarSize: avatarSize,
            titleStyle: titleStyle,
            trailing: trailing,
            meta: meta,
            footer: footer,
          ),
        ),
      ],
    );
  }
}
