import 'package:material_ui/material_ui.dart';

import '../layout.dart';
import '../platform.dart' show currentProcessPlatform;
import '../rust/api_all.dart' as rust;
import '../section_header.dart';
import 'settings_about_page.dart';
import 'settings_appearance_page.dart';
import 'settings_audio_page.dart';
import 'settings_diagnostics_page.dart';
import 'settings_plugins_page.dart';
import 'settings_system_page.dart';
import 'settings_tiles.dart' show kSettingsTileTheme;
import '../i18n/i18n.dart';

// 旧调用点与既有测试是从本文件拿这些符号的(主题三档 / 纯黑口径 / 关闭行为谓词)。
// 实体已按主题搬进各自二级页, 这里只做**再导出**, 不重复实现 —— 门禁脚本与
// 单测的 import 因此零改动。
export 'settings_about_page.dart' show AboutSettingsPage, showAboutPage;
export 'settings_appearance_page.dart'
    show
        AppearanceSettingsPage,
        ThemeChoice,
        applyThemeChoice,
        isOledDarkEffective,
        oledDarkLabel,
        showAppearancePage,
        themeChoiceLabel,
        themeChoiceOf;
export 'settings_system_page.dart'
    show
        SystemSettingsPage,
        shouldShowCloseBehaviorTile,
        showSystemPage,
        showUpdateIntervalSheet;

/// 设置首页: **只有主题入口**, 每项进一个二级页(2026-11 用户反馈:
/// 「设置页面内容很乱, 需要整改为按照不同主题划分二级页面」)。
///
/// 分组与落点(旧位置 → 新位置见 docs 内的 IA 表):
/// - 账号与同步 → settings_account_page.dart(账号簿/切换/添加/退出登录/清除凭据;
///   入口由宿主通过 [onOpenAccounts] 注入, 仍是全 App 唯一的账号面)。
/// - 播放与音质 → settings_audio_page.dart(精细音量/响度/淡入淡出/解码缓存/
///   歌词来源/自定义响度曲线 + 本轮的取链音质、跳过 VIP、歌单内点歌、定时关闭)。
/// - 外观与布局 → settings_appearance_page.dart(主题/纯黑/主题色/字号/卡片排列/
///   网格列数/封面清晰度)。
/// - 通知与系统 → settings_system_page.dart(关闭主窗口时/切到搜索清空/自动检查更新)。
/// - 插件与音源 → settings_plugins_page.dart(总开关/插件清单/音源路由)。
/// - 数据与诊断 → settings_diagnostics_page.dart(日推缓存/匿名诊断/设备 ID/数据目录)。
/// - 关于 → settings_about_page.dart(版本与许可/开源仓库/检查更新/更新日志/凭据存储)。
///
/// 「清空搜索历史」仍然只在动作发生处(搜索落地页, 审查 P1-7.11), 不进设置。
///
/// 两个分组是审计 P8 的结论: 7 个入口原先平铺在同一张 Card 里, 账号/内容类
/// 与系统/诊断类没有语义分界; 现在拆成「账号与内容」「系统」两张 Card,
/// 行形态、入口文案、二级页均不变。
class SettingsView extends StatelessWidget {
  const SettingsView({super.key, required this.info, this.onOpenAccounts});

  /// 诊断二级页要展示设备 ID / 数据目录
  final rust.InitInfo? info;

  /// 打开账号管理二级页(不传则不显示入口, 测试/无宿主时用)
  final VoidCallback? onOpenAccounts;

  @override
  Widget build(BuildContext context) {
    final loggedIn = info?.loggedIn == true;
    final accountEntries = <Widget>[
      if (onOpenAccounts != null)
        _SettingsEntry(
          icon: Icons.manage_accounts_outlined,
          title: tr('账号与同步'),
          subtitle: loggedIn
              ? tr('已登录 · 切换账号 / 添加账号 / 退出登录')
              : tr('未登录 · 登录后可同步收藏与歌单'),
          onTap: onOpenAccounts!,
        ),
      _SettingsEntry(
        icon: Icons.graphic_eq,
        title: tr('播放与音质'),
        subtitle: currentProcessPlatform == TargetPlatform.iOS
            ? tr('精细音量 · 响度均衡 · 音质与歌词来源 · 定时停止播放')
            : tr('精细音量 · 响度均衡 · 淡入淡出 · 音质与歌词来源 · 定时关闭'),
        onTap: () => showAudioSettingsPage(context),
      ),
      _SettingsEntry(
        icon: Icons.palette_outlined,
        title: tr('外观与布局'),
        subtitle: tr('主题模式 · 主题色 · 界面字号 · 卡片排列 · 网格列数 · 封面清晰度'),
        onTap: () => showAppearancePage(context),
      ),
      _SettingsEntry(
        icon: Icons.extension_outlined,
        title: tr('插件与音源'),
        subtitle: tr('总开关 / 已装载插件 / 音源路由 / 导入与日志'),
        onTap: () => showPluginsPage(context),
      ),
    ];
    final systemEntries = <Widget>[
      _SettingsEntry(
        icon: Icons.desktop_windows_outlined,
        title: tr('通知与系统'),
        subtitle: shouldShowCloseBehaviorTile(currentProcessPlatform)
            ? tr('关闭主窗口行为 · 切到搜索时清空 · 自动检查更新')
            : tr('切到搜索时清空 · 自动检查更新'),
        onTap: () => showSystemPage(context),
      ),
      _SettingsEntry(
        icon: Icons.monitor_heart_outlined,
        title: tr('数据与诊断'),
        subtitle: tr('每日推荐缓存 · 匿名诊断 · 设备 ID · 数据目录'),
        onTap: () => showDiagnosticsPage(context, info: info),
      ),
      _SettingsEntry(
        icon: Icons.info_outline,
        title: tr('关于'),
        subtitle: tr('版本与许可 · 检查更新 · 凭据存储 · 开源仓库'),
        onTap: () => showAboutPage(context),
      ),
    ];
    return ListTileTheme(
      // 页面本身已有 12dp 横向留白; ListTile 默认再吃 16dp → 文字距屏 28dp。
      // 统一收紧到 12(叠后 24), 与列表类内容的基线一致(2026-11 布局审计 #1)。
      data: kSettingsTileTheme,
      child: ListView(
        padding: kPageInsets.copyWith(bottom: listBottomPadding(context)),
        children: [
          SectionTitle(tr('账号与内容'), icon: Icons.person_outline),
          _SettingsGroupCard(entries: accountEntries),
          const SizedBox(height: kSectionGap),
          SectionTitle(tr('系统'), icon: Icons.settings_outlined),
          _SettingsGroupCard(entries: systemEntries),
        ],
      ),
    );
  }
}

/// 一个设置分组: 一张 Card, 行间用 [Divider] 分隔(与拆组前的行形态完全一致)。
class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({required this.entries});

  final List<Widget> entries;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: kCardMargin,
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            entries[i],
          ],
        ],
      ),
    );
  }
}

/// 首页的主题入口行: 图标 + 标题 + 一句"这一页里有什么" + 右侧箭头。
///
/// 副标题用 [Text] 的 maxLines 2 + ellipsis(窄屏/大字号下长副标题必须收住,
/// 与设置二级页里的入口行同一口径)。
class _SettingsEntry extends StatelessWidget {
  const _SettingsEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
