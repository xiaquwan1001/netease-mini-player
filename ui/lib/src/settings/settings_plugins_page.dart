import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../adaptive_text.dart';
import '../app_sheet.dart';
import '../async_view.dart';
import '../layout.dart' show AppMetrics;
import '../net_retry.dart' show friendlyError;
import '../rust/api_all.dart' as rust;
import '../section_header.dart';
import 'settings_tiles.dart';
import '../state_views.dart' show LoadingView;
import '../toast.dart' show showToast;
import '../i18n/i18n.dart';

/// 本页展示判定视图的能力标签(与 `ncm_provider::Capability::as_str` 同一份字符串)。
const List<String> _routeCaps = ['songUrl', 'search'];

/// 插件导入对话框里「正文之外」的竖向预算: 标题行 + 按钮行 + 上下留白。
///
/// token-ok: 这是"键盘之上留给正文的高度预算", 不是间距 token(不进 layout.dart 的
/// 间距集合)。
const double _kImportDialogChrome = 120;

/// 路由表里的一项: 稳定标签 + 展示名 + 一句解释。
typedef _RouteOption = ({String mode, String title, String? subtitle});

/// 插件二级页(设置 → 关于 → 「插件」).
///
/// 只包一层 FFI(`plugin_status/summaries/failures/rejected/enable/disable/rescan/
/// set_enabled`), 所有决策(缺省不扫描、单插件状态、失败隔离、错误 kind)都在
/// Rust 侧 `PluginHost` 里, 本页**不重复判断**, 只负责呈现与串行调用。
///
/// 并发口径(与 `ncm-ffi/api/plugin.rs` 头注释一致): 这 8 个导出函数共用 `Core`
/// 的唯一一把锁, 重扫/开总开关期间其它域的调用会等待 ⇒ 本页把写操作**串行化**
/// ([_busy] 期间开关与重扫按钮全部禁用), 并且不给后台轮询。
Future<void> showPluginsPage(BuildContext context) {
  return Navigator.of(context)
      .push<void>(MaterialPageRoute<void>(builder: (_) => const PluginsPage()));
}

/// 一次读到的四份视图(状态 + 列表 + 失败 + 拒收).
///
/// 合成一个对象是为了让 [AsyncView] 的**一个** future 覆盖整页四态:
/// 分开取数会出现「状态已回、列表还在转」的混合态, 也会让重扫后的部分刷新看起来
/// 像数据漂了。
class _HostSnapshot {
  const _HostSnapshot({
    required this.status,
    required this.summaries,
    required this.failures,
    required this.rejected,
    this.routeMode,
    this.routePlans = const {},
  });

  final rust.PluginStatusDto status;
  final List<rust.PluginSummaryDto> summaries;
  final List<rust.PluginFailureDto> failures;
  final List<rust.PluginRejectedDto> rejected;

  /// 路由偏好(plugin_route.json); 平台不带插件宿主时为 null, 整段不渲染。
  final rust.PluginRouteModeDto? routeMode;

  /// 能力标签 -> 路由**判定**视图。只取本页展示的两个能力, 纯判定(不发请求、不改状态)。
  final Map<String, rust.PluginRoutePlanDto> routePlans;
}

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  late Future<_HostSnapshot> _future;

  /// 有写操作在飞(单插件启停 / 重扫 / 总开关). 期间禁用所有写入口。
  bool _busy = false;

  /// 正在重扫(重扫按钮换成行内 spinner, 不换整页加载态)。
  bool _rescanning = false;

  /// 最近一次拉到的日志(`null` = 还没拉过)。**取走语义**: 每次拉取只给新日志。
  List<rust.PluginLogDto>? _logs;

  /// 日志拉取在飞(按钮换行内 spinner)。
  bool _pullingLogs = false;

  @override
  void initState() {
    super.initState();
    _future = _loadHost();
  }

  /// 读四份视图。`supported == false`(Android)时读类返回空视图, 这里直接短路,
  /// 不再多发三次无意义调用。
  Future<_HostSnapshot> _loadHost() async {
    final status = await rust.pluginStatus();
    if (!status.supported) {
      return _HostSnapshot(
        status: status,
        summaries: const [],
        failures: const [],
        rejected: const [],
      );
    }
    // 三个读类同时发起(Rust 侧串行持锁, 但省掉三次往返的排队开销)。
    final summariesFuture = rust.pluginSummaries();
    final failuresFuture = rust.pluginFailures();
    final rejectedFuture = rust.pluginRejected();
    final routeModeFuture = rust.pluginRouteMode();
    // 判定视图是"这次会走谁"的只读诊断, 与路由偏好同批取, 不额外多一轮往返。
    final planFutures = <String, Future<rust.PluginRoutePlanDto>>{
      for (final cap in _routeCaps) cap: rust.pluginRoutePlan(cap: cap),
    };
    return _HostSnapshot(
      status: status,
      summaries: await summariesFuture,
      failures: await failuresFuture,
      rejected: await rejectedFuture,
      routeMode: await routeModeFuture,
      routePlans: {
        for (final entry in planFutures.entries) entry.key: await entry.value,
      },
    );
  }

  /// 首屏失败后的重试(换 future, 由 [AsyncView] 走它自己的错误态)。
  void _retryInitial() {
    setState(() {
      _future = _loadHost();
    });
  }

  /// 写操作统一壳: 置忙 → 执行 → **重新取数** → 提示。
  ///
  /// 返回值非 null 时作为成功提示; 失败一律 [friendlyError](错误词表与其它域同一份,
  /// 这里不按文本猜)。取数失败时保留旧内容(只弹提示), 不让页面闪回错误态。
  Future<void> _run(
    Future<String?> Function() action, {
    bool rescan = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _rescanning = rescan;
    });
    try {
      final message = await action();
      final snapshot = await _loadHost();
      if (!mounted) return;
      // Future.value: 换数据但**不重挂载** [AsyncView], 已渲染的内容不闪回加载态。
      setState(() {
        _future = Future<_HostSnapshot>.value(snapshot);
      });
      if (message != null) showToast(context, message);
    } catch (e) {
      if (!mounted) return;
      showToast(context, friendlyError(e), isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _rescanning = false;
        });
      }
    }
  }

  /// 总开关: 二次确认 + 风险文案(打开会**真的执行**本机插件目录里的脚本)。
  Future<void> _toggleHost(bool enable) async {
    final confirmed = await showAppDialog<bool>(
      context,
      builder: (ctx) => AlertDialog(
        title: Text(enable ? tr('启用插件宿主?') : tr('停用插件宿主?')),
        content: Text(
          enable
              ? tr(
                  '插件是放在本机插件目录里的脚本, 打开总开关后会真的执行它们。\n'
                  '只打开你信任的插件; 插件能访问的域名受清单白名单限制'
                  '(清单没写 = 所有出站请求都被拒绝)。',
                )
              : tr(
                  '关闭后会立即摘掉已装载的插件, 插件目录与单个插件的启用状态都会保留, '
                  '下次打开时按原状态重新装载。',
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(enable ? tr('启用') : tr('停用')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await rust.pluginSetEnabled(enabled: enable);
      return enable ? tr('插件宿主已启用') : tr('插件宿主已停用');
    });
  }

  /// 单插件启停(宿主总开关没开时 Rust 回 `forbidden`, 这里提前禁掉入口)。
  Future<void> _togglePlugin(rust.PluginSummaryDto summary, bool enable) {
    return _run(() async {
      if (enable) {
        await rust.pluginEnable(id: summary.id);
      } else {
        await rust.pluginDisable(id: summary.id);
      }
      return enable
          ? trArgs('已启用 {0}', <Object?>[summary.id])
          : trArgs('已停用 {0}', <Object?>[summary.id]);
    });
  }

  /// 路由偏好: `auto` / `builtin` / `plugin:<id>`。
  ///
  /// 落盘与校验都在 Rust 侧(plugin_set_route_mode); 本页只回传稳定标签。
  /// 选中的 id 后来不存在**不算错误** —— 判定按 selectionMissing 回内置, 并显示在判定行里。
  Future<void> _setRoute(String mode) {
    return _run(() async {
      final applied = await rust.pluginSetRouteMode(mode: mode);
      return trArgs('音源路由已切到 {0}', <Object?>[_routeModeLabel(applied)]);
    });
  }

  /// 拉取插件日志(`lx.log` / `console.*`)。
  ///
  /// **取走语义**: 拉一次清一次, 页面只显示最近一批; 不后台轮询(拉取要拿 `Core` 的
  /// 唯一一把锁, 轮询会拖慢别的域调用)。
  Future<void> _pullLogs() async {
    if (_busy || _pullingLogs) return;
    setState(() => _pullingLogs = true);
    try {
      final logs = await rust.pluginLogs();
      if (!mounted) return;
      setState(() => _logs = logs);
    } catch (e) {
      if (!mounted) return;
      showToast(context, friendlyError(e), isError: true);
    } finally {
      if (mounted) setState(() => _pullingLogs = false);
    }
  }

  /// 导入一个插件: 弹层收 id/名称/版本/白名单/事件 + **三种来源之一**
  /// (粘贴文本 / 本机文件绝对路径 / URL)。
  ///
  /// 三条入口在 Rust 侧各自收口(`plugin_install_script` / `plugin_install_file` /
  /// `plugin_install_url`), 落盘与校验全在那边: 本页只收集字段、串行调用、重取数。
  /// 导入**不**自动启用 —— 装进来后单插件开关仍默认关闭(与目录导入同一套纪律)。
  Future<void> _importPlugin() async {
    final spec = await showAppDialog<_ImportSpec>(
      context,
      builder: (_) => const _ImportPluginDialog(),
    );
    if (spec == null || !mounted) return;
    await _run(rescan: true, () async {
      // 三选一: Rust 侧三条入口同一套落盘/校验纪律, 本页只负责选入口。
      final result = switch (spec.kind) {
        _ImportKind.paste => await rust.pluginInstallScript(
          id: spec.id,
          name: spec.name,
          version: spec.version,
          source: spec.text,
          lxEvents: spec.lxEvents,
          requestDomains: spec.requestDomains,
        ),
        _ImportKind.file => await rust.pluginInstallFile(
          id: spec.id,
          name: spec.name,
          version: spec.version,
          path: spec.text,
          lxEvents: spec.lxEvents,
          requestDomains: spec.requestDomains,
        ),
        _ImportKind.url => await rust.pluginInstallUrl(
          id: spec.id,
          name: spec.name,
          version: spec.version,
          url: spec.text,
          lxEvents: spec.lxEvents,
          requestDomains: spec.requestDomains,
        ),
      };
      return trArgs('已导入 {0}({1}): 装载 {2} · 未启用 {3} · 失败 {4}', <Object?>[
        spec.id,
        _importKindLabel(spec.kind),
        result.loaded.length,
        result.skipped.length,
        result.failed.length,
      ]);
    });
  }

  /// 卸载一个插件: **二次确认**(删的是盘上真东西, 不可撤销)。
  ///
  /// 文案把边界说完整: 删插件目录(脚本/清单/它自己的 `data/`), 路由选择回「自动」,
  /// 内置音源不受影响。成功后重取数(列表里就没有它了)。
  Future<void> _uninstall(rust.PluginSummaryDto summary) async {
    final confirmed = await showAppDialog<bool>(
      context,
      builder: (ctx) => AlertDialog(
        title: Text(trArgs('卸载 {0}?', <Object?>[summary.id])),
        content: Text(
          trArgs(
            '会从插件目录删除「{0}」这个子目录: 脚本、清单, 以及它自己的本地数据 data/。\n如果音源路由正指向它, 会自动回到「自动」; 内置音源不受影响。',
            <Object?>[summary.id],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('卸载')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      final result = await rust.pluginUninstall(id: summary.id);
      return trArgs('已卸载 {0}: 装载 {1} · 未启用 {2}', <Object?>[
        summary.id,
        result.loaded.length,
        result.skipped.length,
      ]);
    });
  }

  /// 重扫: 扫盘 + 全量重建 provider 视图(没有热重载)。
  Future<void> _rescan() {
    return _run(rescan: true, () async {
      final result = await rust.pluginRescan();
      return trArgs('重扫完成: 装载 {0} · 未启用 {1} · 失败 {2}', <Object?>[
        result.loaded.length,
        result.skipped.length,
        result.failed.length,
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 与其它设置二级页同一骨架(AppBar / 行留白 / 底部手势区留白都由它给),
    // 区块标题也统一成 SectionTitle(带图标的小组标题), 不再用更大的 SectionHeader。
    return SettingsPageList(
      title: tr('插件'),
      children: (context) => [
        AsyncView<_HostSnapshot>(
          future: _future,
          onRetry: _retryInitial,
          emptyText: tr('没有插件数据'),
          builder: (context, snapshot, _) => _body(context, snapshot),
        ),
      ],
    );
  }

  Widget _body(BuildContext context, _HostSnapshot snapshot) {
    final status = snapshot.status;
    if (!status.supported) return _unsupported(context, status.error);
    final theme = Theme.of(context);
    final bodySmall = theme.textTheme.bodySmall;
    final routeOptions = _routeOptions(snapshot);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(tr('宿主'), icon: Icons.extension_outlined),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.power_settings_new_outlined),
                title: Text(tr('启用插件宿主')),
                subtitle: Text(tr('关闭时不扫描插件目录; 打开后会执行目录里的本地脚本')),
                value: status.enabled,
                onChanged: _busy ? null : _toggleHost,
              ),
              const Divider(height: 1),
              ListTile(
                leading: Icon(
                  status.active
                      ? Icons.check_circle_outline
                      : Icons.pause_circle_outline,
                ),
                title: Text(tr('运行状态')),
                subtitle: AdaptiveText(
                  _hostStateText(status),
                  mode: AdaptiveTextMode.wrap,
                  maxLines: 2,
                  style: bodySmall,
                ),
              ),
              if (status.root.isNotEmpty) ...[
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(tr('插件目录')),
                  subtitle: SelectableText(status.root, style: bodySmall),
                ),
              ],
              if (status.error != null) ...[
                const Divider(height: 1),
                ListTile(
                  leading: Icon(
                    Icons.error_outline,
                    color: theme.colorScheme.error,
                  ),
                  title: Text(tr('宿主失败原因')),
                  subtitle: AdaptiveText(
                    status.error!,
                    mode: AdaptiveTextMode.wrap,
                    maxLines: 3,
                    style: bodySmall?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (snapshot.routeMode != null) ...[
          const SizedBox(height: 16),
          SectionTitle(tr('音源路由'), icon: Icons.alt_route),
          AdaptiveText(
            tr('取直链/搜索时优先用谁。这里只改本机偏好 —— 判定、回落与失败切换都在 Rust 侧, 页面不重复判断。'),
            mode: AdaptiveTextMode.wrap,
            maxLines: 2,
            style: bodySmall,
          ),
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < routeOptions.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _routeTile(
                    context,
                    routeOptions[i],
                    snapshot.routeMode!.mode,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < _routeCaps.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _planTile(
                    context,
                    _routeCaps[i],
                    snapshot.routePlans[_routeCaps[i]],
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        SectionTitle(
          tr('插件'),
          icon: Icons.widgets_outlined,
          trailing: _pluginActions(status),
        ),
        AdaptiveText(
          tr('重扫会扫盘并装载插件, 期间其它后台调用要排队, 完成前按钮不可再点。'),
          mode: AdaptiveTextMode.wrap,
          maxLines: 2,
          style: bodySmall,
        ),
        const SizedBox(height: 8),
        if (snapshot.summaries.isEmpty)
          _emptyPlugins(context, status)
        else
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < snapshot.summaries.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _pluginTile(context, snapshot.summaries[i], status),
                ],
              ],
            ),
          ),
        if (snapshot.failures.isNotEmpty) ...[
          const SizedBox(height: 16),
          SectionTitle(tr('失败'), icon: Icons.report_outlined),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < snapshot.failures.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _detailTile(
                    context,
                    title: snapshot.failures[i].id,
                    detail: snapshot.failures[i].detail,
                  ),
                ],
              ],
            ),
          ),
        ],
        if (snapshot.rejected.isNotEmpty) ...[
          const SizedBox(height: 16),
          SectionTitle(tr('被拒收'), icon: Icons.block_outlined),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < snapshot.rejected.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _detailTile(
                    context,
                    title: snapshot.rejected[i].entry,
                    detail: snapshot.rejected[i].detail,
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        SectionTitle(
          tr('日志'),
          icon: Icons.article_outlined,
          trailing: _pullLogsButton(),
        ),
        AdaptiveText(
          tr('脚本的 lx.log / console.* 按需拉取; 拉一次清一次(取走语义), 不做后台轮询。'),
          mode: AdaptiveTextMode.wrap,
          maxLines: 2,
          style: bodySmall,
        ),
        const SizedBox(height: 8),
        _logsCard(context),
      ],
    );
  }

  /// 拉取按钮: 在飞换行内 spinner; 与其它写入口共用 `_busy` 闸门。
  Widget _pullLogsButton() {
    if (_pullingLogs) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: LoadingView.inline(size: 16),
      );
    }
    return TextButton(
      onPressed: _busy ? null : _pullLogs,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: Size.zero,
      ),
      child: Text(tr('拉取日志')),
    );
  }

  /// 日志卡片: 一插件一条, 多行等宽显示(`lx.log` 原文, 不再加工)。
  Widget _logsCard(BuildContext context) {
    final theme = Theme.of(context);
    final logs = _logs;
    if (logs == null) {
      return AdaptiveText(
        tr('还没拉取过。'),
        mode: AdaptiveTextMode.wrap,
        maxLines: 2,
        style: theme.textTheme.bodySmall,
      );
    }
    if (logs.isEmpty) {
      return AdaptiveText(
        tr('暂时没有新日志。'),
        mode: AdaptiveTextMode.wrap,
        maxLines: 2,
        style: theme.textTheme.bodySmall,
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < logs.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.terminal_outlined),
              title: AdaptiveText(logs[i].id, mode: AdaptiveTextMode.ellipsis),
              subtitle: SelectableText(
                logs[i].lines.join('\n'),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 当前平台不带插件宿主(Android): 只解释原因, 不摆任何写入口。
  Widget _unsupported(BuildContext context, String? reason) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          Icon(
            Icons.extension_off_outlined,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 8),
          Text(tr('当前平台不支持插件'), style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          AdaptiveText(
            reason ?? tr('插件宿主只在桌面端编译, 本机版本没有这条通道。'),
            mode: AdaptiveTextMode.wrap,
            maxLines: 3,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _emptyPlugins(BuildContext context, rust.PluginStatusDto status) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Text(
        status.enabled
            ? tr('插件目录里还没有插件: 放一个带清单的插件目录后点「重扫」。')
            : tr('总开关未打开, 打开后才会扫描插件目录。'),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }

  /// 「导入 + 重扫」两个入口(标题行 trailing; 在飞/写操作期间整体禁用)。
  Widget _pluginActions(rust.PluginStatusDto status) {
    // 导入要写插件目录并重扫: 总开关没开(<顺>没有注册表)时入口禁用, 与其它写操作一致。
    final canImport = status.enabled && !_busy && !_rescanning;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton(
          onPressed: canImport ? _importPlugin : null,
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            minimumSize: Size.zero,
          ),
          child: Text(tr('导入')),
        ),
        const SizedBox(width: 4),
        _rescanButton(),
      ],
    );
  }

  /// 重扫入口: 在飞时换成行内 spinner(按钮不可再点, 避免重复扫盘叠锁)。
  Widget _rescanButton() {
    if (_rescanning) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 8),
        child: LoadingView.inline(size: 16),
      );
    }
    return TextButton(
      onPressed: _busy ? null : _rescan,
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        minimumSize: Size.zero,
      ),
      child: Text(tr('重扫')),
    );
  }

  Widget _pluginTile(
    BuildContext context,
    rust.PluginSummaryDto summary,
    rust.PluginStatusDto status,
  ) {
    final theme = Theme.of(context);
    final bodySmall = theme.textTheme.bodySmall;
    final hasError = summary.error != null;
    // 宿主没开 / 条目本身坏 / 有写操作在飞 ⇒ 不可切换。
    final canToggle = status.enabled && !hasError && !_busy;
    final domainsText = summary.requestDomains.isEmpty
        ? tr('出站: 全部拒绝(清单没有白名单)')
        : trArgs('出站: {0}', <Object?>[summary.requestDomains.join(', ')]);
    // 脚本 inited 握手自报的平台代号(空 = 未声明/没声明 sources); 只展示, 不参与路由。
    final sourcesText = summary.sources.isEmpty
        ? tr('平台: 未声明')
        : trArgs('平台: {0}', <Object?>[summary.sources.join(', ')]);
    // 卸载入口与启停同排: 坏条目(error != null)也允许卸载(这是清垃圾的唯一入口),
    // 但宿主总开关没开或有写操作在飞时禁用(与其它写入口同口径)。
    final canUninstall = status.enabled && !_busy;
    return Row(
      children: [
        Expanded(
          child: SwitchListTile(
            secondary: const Icon(Icons.extension_outlined),
            value: summary.enabled,
            onChanged: canToggle
                ? (value) => _togglePlugin(summary, value)
                : null,
            isThreeLine: true,
            title: AdaptiveText(summary.name, mode: AdaptiveTextMode.ellipsis),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AdaptiveText(
                  '${summary.id} · v${summary.version}',
                  mode: AdaptiveTextMode.ellipsis,
                  style: bodySmall,
                ),
                const SizedBox(height: 2),
                AdaptiveText(
                  hasError
                      ? trArgs('未能装载: {0}', <Object?>[summary.error])
                      : domainsText,
                  mode: AdaptiveTextMode.wrap,
                  maxLines: 2,
                  style: hasError
                      ? bodySmall?.copyWith(color: theme.colorScheme.error)
                      : bodySmall,
                ),
                if (!hasError) ...[
                  const SizedBox(height: 2),
                  AdaptiveText(
                    sourcesText,
                    mode: AdaptiveTextMode.wrap,
                    maxLines: 2,
                    style: bodySmall,
                  ),
                ],
              ],
            ),
          ),
        ),
        IconButton(
          onPressed: canUninstall ? () => _uninstall(summary) : null,
          icon: const Icon(Icons.delete_outline),
          tooltip: tr('卸载'),
          visualDensity: VisualDensity.compact,
        ),
      ],
    );
  }

  /// 失败 / 拒收的只读行: 键(id 或目录名) + 原因。
  Widget _detailTile(
    BuildContext context, {
    required String title,
    required String detail,
  }) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(Icons.error_outline, color: theme.colorScheme.error),
      title: AdaptiveText(title, mode: AdaptiveTextMode.ellipsis),
      subtitle: AdaptiveText(
        detail,
        mode: AdaptiveTextMode.wrap,
        maxLines: 3,
        style: theme.textTheme.bodySmall,
      ),
    );
  }

  /// 可选项: 自动 / 只用内置 / 每个**能装载**的插件(坏条目不进列表 —— 它本来就跑不起来)。
  List<_RouteOption> _routeOptions(_HostSnapshot snapshot) => [
    (mode: 'auto', title: tr('自动'), subtitle: tr('只有一个可用插件时用它; 多个候选不一致时回落内置')),
    (mode: 'builtin', title: tr('只用内置'), subtitle: tr('始终走网易云官方接口, 不使用插件')),
    // 选项标题只用 id 形态(与上面「插件」分区的名称不重名, 免得同一页出现两条同名行)。
    for (final summary in snapshot.summaries)
      if (summary.error == null)
        (
          mode: 'plugin:${summary.id}',
          title: trArgs('优先用 {0}', <Object?>[summary.id]),
          subtitle: null,
        ),
  ];

  Widget _routeTile(
    BuildContext context,
    _RouteOption option,
    String selected,
  ) {
    final theme = Theme.of(context);
    final isSelected = selected == option.mode;
    final subtitle = option.subtitle;
    return ListTile(
      leading: const Icon(Icons.alt_route),
      title: AdaptiveText(option.title, mode: AdaptiveTextMode.ellipsis),
      subtitle: subtitle == null
          ? null
          : AdaptiveText(
              subtitle,
              mode: AdaptiveTextMode.wrap,
              maxLines: 2,
              style: theme.textTheme.bodySmall,
            ),
      trailing: Icon(
        isSelected ? Icons.check_circle : Icons.radio_button_unchecked,
        color: isSelected ? theme.colorScheme.primary : null,
      ),
      onTap: (_busy || isSelected) ? null : () => _setRoute(option.mode),
    );
  }

  /// 判定行: 纯只读(判定 = "会走谁", 实际走了谁看日志/诊断)。
  Widget _planTile(
    BuildContext context,
    String cap,
    rust.PluginRoutePlanDto? plan,
  ) {
    final text = plan == null
        ? tr('判定不可用')
        : '${plan.target} · ${plan.reason} — ${plan.detail}';
    return ListTile(
      leading: const Icon(Icons.alt_route),
      title: Text(trArgs('当前判定 · {0}', <Object?>[_capLabel(cap)])),
      subtitle: AdaptiveText(
        text,
        mode: AdaptiveTextMode.wrap,
        maxLines: 2,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }

  String _routeModeLabel(rust.PluginRouteModeDto mode) {
    if (mode.mode == 'auto') return tr('自动');
    if (mode.mode == 'builtin') return tr('只用内置');
    final id = mode.pluginId;
    return id == null ? mode.mode : trArgs('插件 {0}', <Object?>[id]);
  }

  String _capLabel(String cap) => switch (cap) {
    'songUrl' => tr('取直链'),
    'search' => tr('搜索'),
    _ => cap,
  };

  /// 一句话回答「插件现在能不能用、为什么不能用」。
  String _hostStateText(rust.PluginStatusDto status) {
    final loaded = status.loaded.isEmpty
        ? tr('没有已装载的插件')
        : trArgs('已装载 {0} 个: {1}', <Object?>[
            status.loaded.length,
            status.loaded.join(', '),
          ]);
    if (status.active) {
      return status.failed == 0
          ? loaded
          : trArgs('{0}; 另有 {1} 条失败', <Object?>[loaded, status.failed]);
    }
    if (!status.enabled) return tr('总开关未打开 —— 不扫描插件目录');
    return tr('总开关已打开, 但宿主没有跑起来(见下面的失败原因)');
  }
}

/// 导入来源: 与 Rust 侧三条入口一一对应(粘贴文本 / 本机文件 / URL)。
enum _ImportKind { paste, file, url }

String _importKindLabel(_ImportKind kind) => switch (kind) {
  _ImportKind.paste => tr('粘贴文本'),
  _ImportKind.file => tr('本机文件'),
  _ImportKind.url => 'URL',
};

/// 来源字段的展示名(用于校验文案与标签)。
String _payloadLabel(_ImportKind kind) => switch (kind) {
  _ImportKind.paste => tr('脚本正文'),
  _ImportKind.file => tr('文件路径'),
  _ImportKind.url => 'URL',
};

/// 浅层形态校验(真正的规则与落盘都在 Rust 侧): 协议必须是 https 且带主机名。
bool _looksHttpsUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
}

/// 导入弹层收集到的字段(全部是用户输入; 校验与落盘都在 Rust 侧)。
class _ImportSpec {
  const _ImportSpec({
    required this.kind,
    required this.id,
    required this.name,
    required this.version,
    required this.text,
    required this.lxEvents,
    required this.requestDomains,
  });

  /// 来源种类(决定调哪条 FFI)。
  final _ImportKind kind;
  final String id;
  final String name;
  final String version;

  /// 按 [kind] 解释: 粘贴时的脚本正文 / 文件的绝对路径 / 抓取 URL。
  final String text;
  final List<String> lxEvents;
  final List<String> requestDomains;
}

/// 导入弹层: id / 名称 / 版本 / 事件 / 出站白名单 + 脚本正文。
///
/// 只做**必填**与形态的浅校验(空串直接拦下, 不发给 Rust 换一个错误);
/// 真正的规则(id 字符集/版本/白名单/事件名)由 `PluginManifest::validate` 判, 错误按
/// `friendlyError` 回显 —— 页面不复制一份清单规则。
class _ImportPluginDialog extends StatefulWidget {
  const _ImportPluginDialog();

  @override
  State<_ImportPluginDialog> createState() => _ImportPluginDialogState();
}

class _ImportPluginDialogState extends State<_ImportPluginDialog> {
  final _id = TextEditingController();
  final _name = TextEditingController();
  final _version = TextEditingController(text: '1.0.0');
  final _events = TextEditingController(text: 'musicUrl');
  final _domains = TextEditingController();

  /// 三种来源共用一个输入框(按 [_kind] 解释内容), 切换来源时内容保留。
  final _payload = TextEditingController();

  /// 当前选中的来源(缺省粘贴文本, 与历史行为一致)。
  _ImportKind _kind = _ImportKind.paste;
  String? _error;

  @override
  void dispose() {
    _id.dispose();
    _name.dispose();
    _version.dispose();
    _events.dispose();
    _domains.dispose();
    _payload.dispose();
    super.dispose();
  }

  static List<String> _splitCsv(String text) => text
      .split(RegExp(r'[,，\s]+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();

  void _submit() {
    final id = _id.text.trim();
    final name = _name.text.trim();
    final version = _version.text.trim();
    final payload = _payload.text;
    if (id.isEmpty || name.isEmpty || version.isEmpty) {
      setState(() => _error = tr('id / 名称 / 版本都不能为空'));
      return;
    }
    if (payload.trim().isEmpty) {
      setState(
        () => _error = trArgs('{0}不能为空', <Object?>[_payloadLabel(_kind)]),
      );
      return;
    }
    // URL 的形态在这里先拦一道(省一次往返): Rust 侧在抓取之前也会再判一次。
    if (_kind == _ImportKind.url && !_looksHttpsUrl(payload)) {
      setState(() => _error = tr('只接受 https:// 开头的链接'));
      return;
    }
    Navigator.of(context).pop(
      _ImportSpec(
        kind: _kind,
        id: id,
        name: name,
        version: version,
        text: payload,
        lxEvents: _splitCsv(_events.text),
        requestDomains: _splitCsv(_domains.text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(tr('导入音源插件')),
      content: ConstrainedBox(
        // 长表单(5 个单行输入 + 6~12 行脚本正文)不封顶时对话框顶出屏幕, 键盘弹出后
        // 「导入」整行被压在键盘下面(审查 P1-3)。`_kImportDialogChrome` = 标题 + 按钮行
        // + 上下留白的预算; 上限取 AppMetrics 的屏幕可用高(屏高 − 系统竖向内缩 −
        // 键盘)再减这个预算 —— 形状与改动前一致, 只是不再自己碰 `size.height`, 并且
        // 3 键导航/横屏时会跟着让位。
        constraints: BoxConstraints(
          maxHeight: math.max(
            160.0,
            AppMetrics.of(context).screenAvailHeight - _kImportDialogChrome,
          ),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 来源三选一: 粘贴正文 / 本机文件绝对路径 / URL(没有文件选择器依赖, 所以收路径)。
              SegmentedButton<_ImportKind>(
                segments: [
                  ButtonSegment(
                    value: _ImportKind.paste,
                    label: Text(tr('粘贴文本')),
                    icon: Icon(Icons.edit_note),
                  ),
                  ButtonSegment(
                    value: _ImportKind.file,
                    label: Text(tr('本机文件')),
                    icon: Icon(Icons.folder_open),
                  ),
                  ButtonSegment(
                    value: _ImportKind.url,
                    label: Text('URL'),
                    icon: Icon(Icons.link),
                  ),
                ],
                selected: {_kind},
                showSelectedIcon: false,
                onSelectionChanged: (selection) => setState(() {
                  _kind = selection.first;
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _id,
                decoration: InputDecoration(
                  labelText: 'id',
                  helperText: tr('小写字母/数字/下划线/短横, 全区唯一'),
                ),
              ),
              TextField(
                controller: _name,
                decoration: InputDecoration(labelText: tr('名称')),
              ),
              TextField(
                controller: _version,
                decoration: InputDecoration(labelText: tr('版本')),
              ),
              TextField(
                controller: _events,
                decoration: InputDecoration(
                  labelText: tr('注册事件'),
                  helperText: tr('逗号分隔(musicUrl / request / search)'),
                ),
              ),
              TextField(
                controller: _domains,
                decoration: InputDecoration(
                  labelText: tr('出站白名单'),
                  helperText: tr(
                    '逗号分隔(api.example.com / *.example.com); 留空 = 全部拒绝',
                  ),
                ),
              ),
              if (_kind == _ImportKind.paste)
                TextField(
                  controller: _payload,
                  minLines: 6,
                  maxLines: 12,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                  decoration: InputDecoration(
                    labelText: tr('脚本正文'),
                    alignLabelWithHint: true,
                    helperText: tr('粘贴 LX 兼容脚本(lx.on / lx.request ...)'),
                  ),
                )
              else if (_kind == _ImportKind.file)
                TextField(
                  controller: _payload,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                  ),
                  decoration: InputDecoration(
                    labelText: tr('文件绝对路径'),
                    helperText: tr('本机 .js 文件的绝对路径(UTF-8, ≤ 2 MiB)'),
                  ),
                )
              else
                TextField(
                  controller: _payload,
                  style: theme.textTheme.bodySmall,
                  decoration: InputDecoration(
                    labelText: tr('脚本 URL'),
                    helperText: tr('只接受 https:// 直链(≤ 2 MiB, 最多跟随 3 次重定向)'),
                  ),
                ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('取消')),
        ),
        FilledButton(onPressed: _submit, child: Text(tr('导入'))),
      ],
    );
  }
}
