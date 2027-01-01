import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../app_meta.dart';
import '../app_settings.dart';
import '../app_sheet.dart';
import '../daily_cache.dart';
import '../daily_refresh.dart' show DailyRefresh;
import '../debug_report.dart';
import '../diag_upload.dart';
import '../net_retry.dart';
import '../rust/api_all.dart' as rust;
import '../section_header.dart';
import '../state_views.dart';
import '../toast.dart' show showToast;
import 'settings_tiles.dart';
import '../i18n/i18n.dart';

/// 诊断与数据二级页(审查 P1-7.9: 原是设置页里的「诊断」+「数据」两个一级分组).
///
/// Rust 通道自检 / 设备 ID / 数据目录都是开发者向内容, 不该占设置首页;
/// 2026-11 设置页 IA 重组后由**设置首页 → 「数据与诊断」**直接进入(原先还套一层
/// 「关于」), 顺手把「每日推荐缓存」并进来 —— 它也是"本机数据"这件事。
Future<void> showDiagnosticsPage(
  BuildContext context, {
  rust.InitInfo? info,

  /// 测试注入: FFI ping
  Future<String> Function()? ping,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => DiagnosticsPage(info: info, ping: ping),
    ),
  );
}

class DiagnosticsPage extends StatelessWidget {
  const DiagnosticsPage({
    super.key,
    this.info,
    this.ping,
    this.diagEndpoint = kDiagUploadEndpoint,
  });

  final rust.InitInfo? info;
  final Future<String> Function()? ping;

  /// 诊断上传端点。默认取构建期常量; **测试注入**(传空串 = 未配置, 演练禁用分支)。
  final String diagEndpoint;

  @override
  Widget build(BuildContext context) {
    return SettingsPageList(
      title: tr('诊断与数据'),
      children: (context) => [
        SectionTitle(tr('诊断'), icon: Icons.bug_report_outlined),
        Card(
          margin: EdgeInsets.zero,
          child: ChannelSelfCheckTile(ping: ping),
        ),
        const SizedBox(height: 16),
        SectionTitle(tr('匿名诊断'), icon: Icons.shield_outlined),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              // AppSettings 是单例; 本页没有外层 AnimatedBuilder,
              // 不监听的话点了开关视觉不动(设置值其实已变)。
              // 只订阅诊断域: 其它域(音量滑块/交互记录)的写入不再重建这一块。
              AppSettingsScopedBuilder(
                domains: const {AppSettingsDomain.diagnostics},
                builder: (context) => SwitchListTile(
                  secondary: const Icon(Icons.shield_outlined),
                  title: Text(tr('允许匿名发送 debug 数据')),
                  subtitle: Text(
                    tr(
                      '只收环境与设置(版本/系统/屏幕/开关), 不含昵称、uid、cookie; '
                      '打开后仍需手动点下面一行才会生成',
                    ),
                  ),
                  value: AppSettings.instance.anonymousDebug,
                  onChanged: (value) {
                    AppSettings.instance.update(anonymousDebug: value);
                  },
                ),
              ),
              const Divider(height: 1),
              _OneClickDiagTile(
                dataDir: info?.dataDir,
                info: info,
                endpoint: diagEndpoint,
              ),
              const Divider(height: 1),
              _AnonymousReportTile(dataDir: info?.dataDir, info: info),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionTitle(tr('数据'), icon: Icons.data_object),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.badge_outlined),
                title: Text(tr('设备 ID')),
                subtitle: SelectableText(
                  info?.deviceId ?? tr('初始化中…'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(tr('数据目录')),
                subtitle: SelectableText(
                  info?.dataDir ?? '-',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // 每日推荐缓存(2026-11 用户需求; 原先平铺在设置首页, IA 重组后
        // 归「数据与诊断」): 存了什么 / 占用多少 / 保留天数 / 两个分开的清理动作。
        // 2026-12-01 用户反馈: 以前只有一句「歌单 + 单曲」和一颗含糊的「立即清理」,
        // 用户不知道它删的是什么(歌? 本地歌单?) —— 现在把范围、占用与动作都写在行上。
        SectionTitle(tr('每日推荐缓存'), icon: Icons.sd_storage_outlined),
        Card(
          margin: EdgeInsets.zero,
          child: _DailyCacheTile(dataDir: info?.dataDir),
        ),
      ],
    );
  }
}

/// 「一键匿名提交」: 小白点一下 → Worker 代理建 issue → 回一个编号/链接。
///
/// 设计约束(见 tools/diag-worker/README.md):
/// - 用户主动点才发, 开关默认关;
/// - 端点未配置(作者还没部署 Worker)时整行禁用, 只保留本地生成;
/// - GitHub token 只在 Worker 侧, 客户端拿不到, issue 作者也不暴露用户;
/// - 上传失败**一定**留一份本地文件: 小白不会两手空空(`retryable` 只决定提示口径)。
class _OneClickDiagTile extends StatefulWidget {
  const _OneClickDiagTile({
    required this.dataDir,
    this.info,
    required this.endpoint,
  });

  final String? dataDir;
  final rust.InitInfo? info;
  final String endpoint;

  @override
  State<_OneClickDiagTile> createState() => _OneClickDiagTileState();
}

class _OneClickDiagTileState extends State<_OneClickDiagTile> {
  bool _busy = false;

  bool get _configured => widget.endpoint.trim().isNotEmpty;

  /// UUIDv4(幂等键): 不引 uuid 依赖, 用 Random.secure 拼 16 字节。
  /// 同一次点击内复用同一个 id, Worker 据此不会重复建单。
  static String _clientId() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
    bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
        '${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!AppSettings.instance.anonymousDebug) {
      showToast(context, tr('先在上面打开「允许匿名发送 debug 数据」'), isError: true);
      return;
    }
    setState(() => _busy = true);
    // 先落盘: 无论上传成败, 用户手里都有那份 JSON(失败时这就是兜底)
    String? localPath;
    try {
      localPath = await DebugReport.write(
        dataDir: widget.dataDir,
        info: widget.info,
      );
      final payload = await DebugReport.build(info: widget.info);
      final result = await DiagUploader(endpoint: widget.endpoint)
          .upload(payload, clientId: _clientId());
      if (!mounted) return;
      await _showSubmitted(result);
    } on DiagUploadError catch (e) {
      if (!mounted) return;
      showToast(
        context,
        e.retryable
            ? trArgs('上传失败({0}), 诊断包已存本地: {1}', <Object?>[
                e.code,
                localPath ?? '-',
              ])
            : trArgs('提交被拒绝({0}): {1}', <Object?>[e.code, e.message]),
        isError: true,
      );
    } catch (e) {
      if (!mounted) return;
      showToast(
        context,
        trArgs('生成失败: {0}', <Object?>[describeError(e)]),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 提交成功后给"编号 + 链接 + 复制"三件套: 用户不需要知道 GitHub 存在。
  Future<void> _showSubmitted(DiagUploadResult result) async {
    final url = result.url;
    await showAppDialog<void>(
      context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('已提交')),
        content: Text(
          trArgs(
            '诊断编号 #{0}\n\n作者会在 GitHub 上处理这条反馈; 想跟踪进度可以复制下面的链接:\n{1}',
            <Object?>[result.number, url],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('知道了')),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(
                ClipboardData(text: '#${result.number} $url'),
              );
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) showToast(context, tr('已复制编号与链接'));
            },
            child: Text(tr('复制')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _configured && !_busy;
    return ListTile(
      leading: _busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.cloud_upload_outlined),
      title: Text(tr('一键匿名提交')),
      subtitle: Text(
        _configured
            ? tr('不用账号、不用填表: 点一下就提交给作者(失败会留在本地)')
            : tr('作者还没配置接收端, 先只支持本地生成'),
      ),
      trailing: const Icon(Icons.chevron_right),
      enabled: enabled,
      onTap: enabled ? _submit : null,
    );
  }
}

/// 「生成匿名诊断包」: 落盘一份不含账号身份的 JSON, 交给用户自己贴到 issue。
///
/// 不做自动上传: 没有自建端点, 也不该偷偷发数据(见 DebugReport 的注释)。
class _AnonymousReportTile extends StatelessWidget {
  const _AnonymousReportTile({required this.dataDir, this.info});

  final String? dataDir;
  final rust.InitInfo? info;

  Future<void> _generate(BuildContext context) async {
    if (!AppSettings.instance.anonymousDebug) {
      showToast(context, tr('先在上一行打开「允许匿名发送 debug 数据」'), isError: true);
      return;
    }
    try {
      final path = await DebugReport.write(dataDir: dataDir, info: info);
      if (!context.mounted) return;
      showToast(context, trArgs('已生成匿名诊断包: {0}', <Object?>[path]));
    } catch (e) {
      if (!context.mounted) return;
      showToast(
        context,
        trArgs('生成失败: {0}', <Object?>[describeError(e)]),
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.description_outlined),
      title: Text(tr('生成匿名诊断包')),
      subtitle: Text(tr('保存到数据目录的 debug/ 下, 由你自己决定发给谁')),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _generate(context),
    );
  }
}

/// 「Rust 通道自检」: 调用 FFI ping, 展示返回值与耗时. 可注入 ping 便于测试.
class ChannelSelfCheckTile extends StatefulWidget {
  const ChannelSelfCheckTile({super.key, this.ping});

  /// 默认走 rust.ping(name: 'selftest')
  final Future<String> Function()? ping;

  @override
  State<ChannelSelfCheckTile> createState() => _ChannelSelfCheckTileState();
}

class _ChannelSelfCheckTileState extends State<ChannelSelfCheckTile> {
  bool _running = false;
  String? _result;
  String? _error;
  int _elapsedMs = 0;

  Future<void> _run() async {
    if (_running) return; // 防重入: 连点只跑一次
    setState(() {
      _running = true;
      _result = null;
      _error = null;
    });
    final sw = Stopwatch()..start();
    try {
      final value = await (widget.ping ?? () => rust.ping(name: 'selftest'))();
      sw.stop();
      if (!mounted) return;
      setState(() {
        _result = value;
        _elapsedMs = sw.elapsedMilliseconds;
      });
    } catch (e) {
      sw.stop();
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _elapsedMs = sw.elapsedMilliseconds;
      });
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final subtitle = _running
        ? tr('正在自检…')
        : _result != null
        ? trArgs('通道正常 ({0} ms): {1}', <Object?>[_elapsedMs, _result])
        : _error != null
        ? trArgs('通道异常 ({0} ms): {1}', <Object?>[_elapsedMs, _error])
        : tr('调用 Rust FFI ping 验证 Dart⇄Rust 通道');
    return ListTile(
      leading: _running
          ? const LoadingView.inline(size: 22)
          : Icon(
              _result != null
                  ? Icons.check_circle_outline
                  : _error != null
                  ? Icons.error_outline
                  : Icons.monitor_heart_outlined,
              color: _result != null
                  ? Theme.of(context).colorScheme.primary
                  : _error != null
                  ? Theme.of(context).colorScheme.error
                  : null,
            ),
      title: Text(tr('Rust 通道自检')),
      subtitle: Text(subtitle),
      onTap: _running ? null : _run,
    );
  }
}

/// 每日推荐缓存的说明 + 两个**职责分开**的清理动作。
///
/// 2026-12-01 用户反馈: 这一块以前只有「歌单 + 单曲」两字和一颗「立即清理」,
/// 用户不知道——
/// - **存的是什么**: 是每日推荐的**曲目清单**(用来"同一天只拉一次"与离线查看),
///   **不含歌单**(歌单每次现取, 2026-12-03 用户口径), 也不是音频文件/本地歌单/
///   收藏, 不含登录凭据;
/// - **多大**: 以前不显示占用, 用户只能靠"删了才变"感知;
/// - **删到哪**: 「立即清理」其实只是"按保留天数删更早的", 保留天数下拉框一改
///   **还会立刻触发一次删除** —— 调一个范围却顺带删东西, 违反一控件一职责。
///
/// 现在四行各司其职: ①只读的"存了什么/占用/账号"; ②保留天数(只写设置, 不删文件);
/// ③「清理过期缓存」(按保留天数删更早的, 今天与最近 N 天不动);
/// ④「清空当前账号的全部日推缓存」(连今天一起删, 二次确认)。
class _DailyCacheTile extends StatefulWidget {
  const _DailyCacheTile({required this.dataDir});

  final String? dataDir;

  @override
  State<_DailyCacheTile> createState() => _DailyCacheTileState();
}

/// 当前账号日推缓存目录的占用(只数日期文件, 别的附属文件不算)。
class _CacheUsage {
  const _CacheUsage({required this.days, required this.bytes});

  final int days;
  final int bytes;

  static String sizeLabel(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _DailyCacheTileState extends State<_DailyCacheTile> {
  DateTime? _lastCleanup;
  bool _cleaning = false;
  _CacheUsage? _usage;

  /// 当前账号的缓存分区键; null = 还没解析出来(此时按钮不可用, 不会误清别的账号)。
  String? _accountKey;

  DailySongsCache? get _cache {
    final dir = widget.dataDir;
    final key = _accountKey;
    if (dir == null || dir.isEmpty || key == null) return null;
    return DailySongsCache(dataDir: dir, accountKey: key);
  }

  @override
  void initState() {
    super.initState();
    _resolveAccount();
  }

  Future<void> _resolveAccount() async {
    final key = await DailySongsCache.resolveAccountKey();
    if (!mounted) return;
    setState(() => _accountKey = key);
    await _refresh();
  }

  /// 重读"上次清理时间"与目录占用(两个都是磁盘真值, 不缓存)。
  Future<void> _refresh() async {
    final cache = _cache;
    if (cache == null) return;
    final at = await cache.lastCleanup();
    final usage = await _measure(cache);
    if (!mounted) return;
    setState(() {
      _lastCleanup = at;
      _usage = usage;
    });
  }

  /// 占用统一由 [DailySongsCache.usage] 量(与「清理」扫的是同一批文件)。
  Future<_CacheUsage> _measure(DailySongsCache cache) async {
    final usage = await cache.usage();
    return _CacheUsage(days: usage.days, bytes: usage.bytes);
  }

  /// 保留天数**只写设置, 不删任何文件**(一控件一职责)。
  ///
  /// 它只决定"以后自动清理与「清理过期缓存」按几天算"; 想立刻生效就点下面那颗
  /// 按钮 —— 那是用户明确选择的第二个动作。
  Future<void> _setDays(int days) async {
    await AppSettings.instance.update(dailyCacheDays: days);
    if (mounted) setState(() {});
  }

  /// 按当前保留天数删更早的日期文件(今天与最近 N 天保留)。
  Future<void> _cleanup() async {
    if (_cleaning) return;
    // 账号键通常 initState 就解析完了; 万一用户手比 FFI 快, 这里补一次,
    // 否则按钮会"点了没反应"。
    if (_accountKey == null) await _resolveAccount();
    final cache = _cache;
    if (cache == null) return;
    setState(() => _cleaning = true);
    try {
      final removed = await cache.cleanup(
        keepDays: AppSettings.instance.dailyCacheDays,
      );
      await _refresh();
      if (!mounted) return;
      showToast(
        context,
        removed == 0
            ? tr('没有超出保留天数的缓存')
            : trArgs('已删除 {0} 天的过期记录', <Object?>[removed]),
      );
    } catch (e) {
      if (!mounted) return;
      showToast(
        context,
        trArgs('清理失败: {0}', <Object?>[describeError(e)]),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  /// 清空**当前账号**的全部日推缓存(含今天), 二次确认。
  ///
  /// 与上一颗按钮的区别写在对话框里: 这是破坏性的"重新开始", 下次进推荐页要
  /// 重新联网; 别的账号的目录不受影响。
  Future<void> _clearAccount() async {
    if (_cleaning) return;
    final key = _accountKey;
    final dir = widget.dataDir;
    if (key == null || dir == null || dir.isEmpty) return;
    final ok = await showAppDialog<bool>(
      context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('清空这个账号的日推缓存?')),
        content: Text(
          trArgs(
            '会删掉账号 {0} 的全部日期记录(含今天)。\n下次打开推荐页要重新联网; 其它账号的缓存不受影响。\n不涉及音频文件、登录凭据与云端歌单/收藏。',
            <Object?>[key],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(tr('清空')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _cleaning = true);
    try {
      await DailySongsCache.purgeAccount(dataDir: dir, accountKey: key);
      await _refresh();
      // 当前账号的清单没了: 让已经打开的推荐页/日推页重新取一次。
      DailyRefresh.bump();
      if (!mounted) return;
      showToast(context, trArgs('已清空账号 {0} 的日推缓存', <Object?>[key]));
    } catch (e) {
      if (!mounted) return;
      showToast(
        context,
        trArgs('清空失败: {0}', <Object?>[describeError(e)]),
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _cleaning = false);
    }
  }

  String get _cleanupLabel {
    final at = _lastCleanup;
    if (at == null) return tr('还没有清理过');
    String two(int v) => v.toString().padLeft(2, '0');
    return trArgs('上次清理: {0}-{1}-{2} {3}:{4}', <Object?>[
      at.year,
      two(at.month),
      two(at.day),
      two(at.hour),
      two(at.minute),
    ]);
  }

  /// "存了什么 / 多大 / 哪个账号"——一行只读说明, 三个事实都写全。
  String get _scopeLabel {
    final key = _accountKey;
    final usage = _usage;
    // 两行封顶: 第一行说"存的是什么"(顺带排掉用户最容易误解的三样),
    // 第二行说"哪个账号 / 占多大"。三行会在 1.25 字号下被 ListTile 挤掉尾部。
    final meta = <String>[
      if (key != null) trArgs('当前账号: {0}', <Object?>[key]),
      if (usage != null)
        trArgs('占用 {0} · {1} 天记录', <Object?>[
          _CacheUsage.sizeLabel(usage.bytes),
          usage.days,
        ]),
    ];
    return [
      tr('每日推荐的曲目清单(不含歌单, 不含音频文件、登录凭据与云端收藏)'),
      if (meta.isNotEmpty) meta.join(' · '),
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final theme = Theme.of(context);
    final keepDays = settings.dailyCacheDays;
    // keepDays=0 是「不落盘」: 拼「删除早于{0}的记录」会得到「删除早于关闭的记录」这种别扭句,
    // 所以整句换成「不自动清理」口径(两分支都要带上 {0} = 上次清理结果)。
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(tr('存了什么')),
          subtitle: Text(_scopeLabel),
          isThreeLine: true,
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.event_repeat_outlined),
          title: Text(tr('保留天数')),
          subtitle: Text(
            keepDays <= 0
                ? tr('关闭: 不落盘, 每次进推荐页都联网拉取; 改动不会删除现有文件')
                : tr('决定自动清理与「清理过期缓存」删到哪一天; 改动本身不删文件'),
          ),
          trailing: DropdownButton<int>(
            value: keepDays,
            underline: const SizedBox.shrink(),
            items: [
              for (final days in AppSettings.dailyCacheOptions)
                DropdownMenuItem(
                  value: days,
                  child: Text(AppSettings.dailyCacheLabel(days)),
                ),
            ],
            onChanged: (value) {
              if (value != null) _setDays(value);
            },
          ),
        ),
        const Divider(height: 1),
        ListTile(
          leading: _cleaning
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.cleaning_services_outlined),
          title: Text(tr('清理过期缓存')),
          subtitle: Text(
            keepDays <= 0
                ? trArgs('不自动清理旧记录(今天的也不会删)\n{0}', <Object?>[_cleanupLabel])
                : trArgs('删除早于{0}的记录(今天的不会删)\n{1}', <Object?>[
                    trArgs('最近 {0} 天', <Object?>[keepDays]),
                    _cleanupLabel,
                  ]),
          ),
          isThreeLine: true,
          onTap: _cleaning ? null : _cleanup,
        ),
        const Divider(height: 1),
        ListTile(
          leading: Icon(
            Icons.delete_forever_outlined,
            color: theme.colorScheme.error,
          ),
          title: Text(
            tr('清空当前账号的全部记录'),
            style: TextStyle(color: theme.colorScheme.error),
          ),
          subtitle: Text(tr('含今天, 下次进推荐页要重新联网; 不影响其它账号')),
          onTap: _cleaning ? null : _clearAccount,
        ),
      ],
    );
  }
}
