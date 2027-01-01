/// 消息中心各页签共用的小件。
///
/// 页签的错误行原先在这里另写了一份 `MessageErrorRow`, 与 `error_views.InlineError`
/// 同构; 四态收口到 AsyncView 后统一用 `InlineError` 表达, 那份实现已删除。
///
/// 相对时间本身也只有一份实现(在 `format.dart`), 这里只是消息页的入口名 ——
/// 页签原先 import 的是本文件, 保留 re-export 免得它们为了改名而改 import。
library;

import 'package:material_ui/material_ui.dart';

import '../cover_art.dart';
import '../layout.dart' show capRowTrailing;
import '../user_nav.dart';

export '../format.dart' show relativeTime;

/// 消息中心三个页签(通知/评论、@我、私信)同构的列表行:
/// 头像(可点进用户主页, 见 [UserAvatarTap], `CircleCover` 44dp) + 标题/副标题
/// (省略号封口) + 右侧附加区(宽度封顶 45%, 列表行审计 B11) + 整行 onTap。
///
/// 页签间的真实差异只用参数表达, 不留插槽: 头像占位图标、副标题行数
/// (通知/评论与 @我 折 2 行, 私信 1 行)、[trailingExtra](相对时间 /
/// 未读徽标 / chevron 的组合由页签自己拼)。
class MessageUserRow extends StatelessWidget {
  const MessageUserRow({
    super.key,
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
    this.avatarIcon = Icons.person_outline,
    required this.title,
    this.subtitle,
    this.subtitleMaxLines = 1,
    this.trailingExtra,
    this.onTap,
  });

  /// 头像跳主页用的用户 id(拿不到就传 `BigInt.zero`, [UserAvatarTap] 自行判空)
  final BigInt userId;

  /// 头像跳主页带的昵称(null = 不传)
  final String? nickname;

  final String? avatarUrl;

  /// 头像占位图标(无图时显示; 通知/评论与 @我 各有主题图标)
  final IconData avatarIcon;

  final String title;

  /// null = 不显示副标题(不占行高; 空串仍渲染空副标题, 与改造前一致)
  final String? subtitle;

  final int subtitleMaxLines;

  /// 右侧附加区(在 [capRowTrailing] 里封顶 45% 行宽); null = 无。
  final Widget? trailingExtra;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) => ListTile(
        leading: UserAvatarTap(
          userId: userId,
          nickname: nickname,
          child: CircleCover(url: avatarUrl, size: 44, icon: avatarIcon),
        ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: subtitle == null
            ? null
            : Text(
                subtitle!,
                maxLines: subtitleMaxLines,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: trailingExtra == null
            ? null
            : capRowTrailing(box.maxWidth, trailingExtra!),
        onTap: onTap,
      ),
    );
  }
}
