import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'net_retry.dart';
import 'popup_routes.dart' show buildAppSheetRoute, dismissPopupRoute;
import 'rust/api_all.dart' as rust;
import 'sheet_header.dart';
import 'state_views.dart';
import 'toast.dart';
import 'i18n/i18n.dart';

/// 桌面端登录弹层(Linux / Windows 共用).
///
/// 为什么不是 WebView: 桌面端没有 Android 那套 CookieManager, 浏览器里 MUSIC_U 是
/// HttpOnly, 读不出来; 而官方网页登录的**扫码通道**会把登录凭据放在轮询响应的
/// Set-Cookie 里, 所以纯 Rust 就能完成整个登录, 也不需要平台代码/系统依赖.
///
/// 四种入口(都在同一弹层里, 不逼用户去命令行):
/// 1. 扫码登录(默认): 手机网易云 App 扫二维码 → 自动轮询 → 成功即落盘;
/// 2. 手机号 + 短信验证码: 走**网页登录**通道(weapi /api/sms/captcha/sent + login/cellphone),
///    与扫码同一族, 不是 App 原生登录族; 命中交互式风控(8821)时提示改回扫码;
/// 3. 导入 Cookie: 浏览器 F12 复制 MUSIC_U(老用户/排查用);
/// 4. 在浏览器打开官方登录页(只是给要手工复制 cookie 的人一个入口).
///
/// 依赖全部注入, 便于 widget 测试(不联网、不碰 FFI).
/// 把 Rust 侧 `ProviderError` 的 `[kind] detail` 文案转成用户能读的一句话.
///
/// 桥那边统一是 `[auth|riskControl|network|notFound|unsupported|internal] detail`,
/// Dart 拿到的是 `Exception: [kind] ...`. 直接把方括号和类型名铺给用户很难看, 但
/// **服务端原文必须留下**(例如「手机号码不符合规范」才是真信息), 所以只换标签、保留前缀
/// (如「发送验证码失败:」)与 detail.
String friendlyLoginError(String raw) {
  final labels = <String, String>{
    'auth': tr('信息有误'),
    'riskControl': tr('被网易云安全风控拦截'),
    'network': tr('网络不通'),
    'notFound': tr('接口不存在'),
    'unsupported': tr('当前版本不支持'),
    'internal': tr('服务端异常'),
    'forbidden': tr('对方设置了隐私限制'),
  };
  final m = RegExp(r'\[(\w+)\]\s*').firstMatch(raw);
  if (m == null) return raw;
  final label = labels[m.group(1)!];
  if (label == null) return raw;
  // 前缀里 Dart 的 `Exception: ` 是噪声, 去掉; 其余前缀(哪个动作失败)保留
  final before = raw
      .substring(0, m.start)
      .replaceFirst(RegExp(r'Exception:\s*$'), '');
  final detail = raw.substring(m.end).trim();
  return detail.isEmpty ? '$before$label' : '$before$label: $detail';
}

class LoginSheet extends StatefulWidget {
  const LoginSheet({
    super.key,
    this.createQr,
    this.checkQr,
    this.sendSms,
    this.verifySms,
    this.commitCookie,
    this.onLoggedIn,
    this.pollInterval = const Duration(seconds: 2),
    this.resendCooldownSeconds = 60,
    this.openWebLogin,
    this.webLogin,
    this.webLoginAvailable = true,
  });

  /// 申请二维码(默认 rust.loginQrCreate)
  final Future<rust.QrLoginKey> Function()? createQr;

  /// 轮询一次(默认 rust.loginQrCheck)
  ///
  /// 第二个参数是易盾验证句柄(官方 code 8821), 拿到后下一轮原样回传; 正常扫码一直是 null.
  final Future<rust.QrLoginCheck> Function(String key, String? secureCaptcha)?
  checkQr;

  /// 发短信验证码(默认 rust.loginSmsSend)
  final Future<rust.SmsCodeSent> Function(String phone, String countryCode)?
  sendSms;

  /// 校验验证码并登录(默认 rust.loginSmsVerify)
  final Future<rust.PhoneLoginResult> Function(
    String phone,
    String code,
    String countryCode,
  )?
  verifySms;

  /// 导入 cookie(默认 rust.loginWithCookie)
  final Future<bool> Function(String cookie)? commitCookie;

  /// 登录成功后的宿主回调(同步账号资料 / 刷新登录态)
  final Future<void> Function()? onLoggedIn;

  /// 轮询间隔(测试可缩短)
  final Duration pollInterval;

  /// 短信重发冷却秒数(测试可设为 0)
  final int resendCooldownSeconds;

  /// 用系统浏览器打开官方登录页(可空: 测试/无实现时不显示按钮)
  final Future<void> Function()? openWebLogin;

  /// 在应用内官方移动端授权页登录并返回 cookie(可空: 不显示「网页登录」页签).
  ///
  /// 桌面端(Linux WebKitGTK / Windows WebView2)注入 [Auth.loginWeb];
  /// 返回 null 表示用户放弃或没拿到登录态。
  final Future<String?> Function()? webLogin;

  /// 平台内嵌 WebView 是否可用; false 时「网页登录」页签显示降级文案
  /// (引导改用扫码 / 导入 Cookie), 不静默失败。
  final bool webLoginAvailable;

  @override
  State<LoginSheet> createState() => LoginSheetState();
}

class LoginSheetState extends State<LoginSheet> {
  // 0 = 扫码, 1 = 手机号验证码, 2 = 导入 cookie
  int _tab = 0;

  rust.QrLoginKey? _qr;
  rust.QrLoginState _state = rust.QrLoginState.pending;

  /// 易盾验证句柄(官方 code 8821)
  ///
  /// 只做**透传**: 服务端在 `QrLoginCheck.secureCaptcha` 里给什么, 下一轮就原样带回去
  /// (官方 PC 客户端也是这么用的)。本仓没有易盾 SDK, 正常扫码一直为 null。
  String? _captcha;
  String? _error;
  bool _creating = false;
  bool _committing = false;
  Timer? _timer;
  final _cookieCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _ccCtrl = TextEditingController(text: '86');
  final _codeCtrl = TextEditingController();
  bool _sending = false;
  bool _verifying = false;
  bool _webBusy = false;
  int _cooldown = 0;
  Timer? _cooldownTimer;

  /// 导入 Cookie 页的「怎么获取?」展开状态(#6: 长步骤不再塞进 helperText)
  bool _cookieHelp = false;

  @override
  void initState() {
    super.initState();
    _startQr();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cooldownTimer?.cancel();
    _cookieCtrl.dispose();
    _phoneCtrl.dispose();
    _ccCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<rust.QrLoginKey> Function() get _createQr =>
      widget.createQr ?? rust.loginQrCreate;

  Future<rust.QrLoginCheck> Function(String, String?) get _checkQr =>
      widget.checkQr ??
      (key, captcha) => rust.loginQrCheck(key: key, secureCaptcha: captcha);

  Future<void> _startQr() async {
    _timer?.cancel();
    setState(() {
      _creating = true;
      _error = null;
      _state = rust.QrLoginState.pending;
      _captcha = null;
    });
    try {
      final key = await _createQr();
      if (!mounted) return;
      setState(() {
        _qr = key;
        _creating = false;
      });
      _timer = Timer.periodic(widget.pollInterval, (_) => _tick());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = trArgs('申请二维码失败: {0}', <Object?>[describeError(e)]);
      });
    }
  }

  Future<void> _tick() async {
    final key = _qr;
    // 弹层已关闭 / 还没拿到 key / 用户切到别的登录方式时不再轮询
    if (key == null || !mounted || _tab != 0) return;
    try {
      final check = await _checkQr(key.key, _captcha);
      if (!mounted) return;
      // 期间用户重新申请了新码: 丢弃这次结果
      if (_qr?.key != key.key) return;
      setState(() {
        _state = check.state;
        // 8821 之后服务端可能下发句柄: 下一轮原样带回去, 不解析
        _captcha = check.secureCaptcha;
      });
      switch (check.state) {
        case rust.QrLoginState.confirmed:
          _timer?.cancel();
          await _finishLogin();
        case rust.QrLoginState.expired:
          _timer?.cancel();
        case rust.QrLoginState.failed:
          _timer?.cancel();
          setState(
            () => _error = trArgs('扫码失败(code={0})', <Object?>[check.code]),
          );
        case rust.QrLoginState.captcha:
          // 官方 8821: 需要在手机上完成易盾安全验证。扫码会话没结束, **继续轮询**;
          // 本仓不做整套易盾 UI(没有 SDK), 只把状态透到文案层。
          break;
        case rust.QrLoginState.unknown:
          _timer?.cancel();
          setState(
            () => _error = trArgs('扫码状态异常(code={0})', <Object?>[check.code]),
          );
        case rust.QrLoginState.pending:
        case rust.QrLoginState.scanned:
          break;
      }
    } catch (e) {
      if (!mounted) return;
      // 轮询失败(网络抖动)不当成登录失败, 下一轮继续; 连续失败由用户手动刷新
      setState(() => _error = null);
    }
  }

  Future<void> _finishLogin() async {
    try {
      await widget.onLoggedIn?.call();
    } catch (_) {
      // 同步资料失败不影响登录态(凭据已落盘)
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop(true);
    if (messenger != null) {
      showToastWith(messenger, tr('登录成功'));
    }
  }

  Future<rust.SmsCodeSent> Function(String phone, String countryCode)
  get _sendSms =>
      widget.sendSms ??
      (phone, cc) => rust.loginSmsSend(phone: phone, countryCode: cc);

  Future<rust.PhoneLoginResult> Function(
    String phone,
    String code,
    String countryCode,
  )
  get _verifySms =>
      widget.verifySms ??
      (phone, code, cc) =>
          rust.loginSmsVerify(phone: phone, code: code, countryCode: cc);

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    if (seconds <= 0) return;
    setState(() => _cooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _cooldown -= 1);
      if (_cooldown <= 0) t.cancel();
    });
  }

  Future<void> _sendCode() async {
    final phone = _phoneCtrl.text.trim();
    if (phone.isEmpty) {
      setState(() => _error = tr('先填手机号'));
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final sent = await _sendSms(phone, _ccCtrl.text.trim());
      if (!mounted) return;
      setState(() => _sending = false);
      // 服务端说多久有效就按多久冷却, 下限用 resendCooldownSeconds(默认 60s,
      // 免得连点把号码打进频率限制; 测试传 0 时关掉冷却)
      final min = widget.resendCooldownSeconds;
      _startCooldown(
        min <= 0 ? 0 : (sent.expiresIn >= min ? sent.expiresIn : min),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = trArgs('发送验证码失败: {0}', <Object?>[describeError(e)]);
      });
    }
  }

  Future<void> _phoneLogin() async {
    final phone = _phoneCtrl.text.trim();
    final code = _codeCtrl.text.trim();
    if (phone.isEmpty) {
      setState(() => _error = tr('先填手机号'));
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = tr('先填收到的短信验证码'));
      return;
    }
    setState(() {
      _verifying = true;
      _error = null;
    });
    try {
      await _verifySms(phone, code, _ccCtrl.text.trim());
      if (!mounted) return;
      setState(() => _verifying = false);
      await _finishLogin();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _error = trArgs('登录失败: {0}', <Object?>[describeError(e)]);
      });
    }
  }

  Future<void> _startWebLogin() async {
    final login = widget.webLogin;
    if (login == null) return;
    setState(() {
      _webBusy = true;
      _error = null;
    });
    try {
      final cookie = await login();
      if (!mounted) return;
      if (cookie == null || cookie.trim().isEmpty) {
        // 用户关闭登录页 = 放弃, 不是错误
        setState(() => _webBusy = false);
        return;
      }
      final commit = widget.commitCookie ?? rust.loginWithCookie;
      final ok = await commit(cookie);
      if (!mounted) return;
      setState(() => _webBusy = false);
      if (!ok) {
        setState(() => _error = tr('cookie 里没有 MUSIC_U, 登录未生效'));
        return;
      }
      await _finishLogin();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _webBusy = false;
        _error = trArgs('登录失败: {0}', <Object?>[describeError(e)]);
      });
    }
  }

  Future<void> _importCookie() async {
    final text = _cookieCtrl.text.trim();
    if (text.isEmpty) {
      setState(() => _error = tr('先粘贴 cookie(MUSIC_U=...)'));
      return;
    }
    setState(() {
      _committing = true;
      _error = null;
    });
    try {
      final commit = widget.commitCookie ?? rust.loginWithCookie;
      final ok = await commit(text);
      if (!mounted) return;
      setState(() => _committing = false);
      if (!ok) {
        setState(() => _error = tr('cookie 里没有 MUSIC_U, 登录未生效'));
        return;
      }
      await _finishLogin();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _committing = false;
        _error = trArgs('导入失败: {0}', <Object?>[describeError(e)]);
      });
    }
  }

  String get _statusText {
    switch (_state) {
      case rust.QrLoginState.scanned:
        return tr('已扫码, 请在手机上点「确认登录」');
      case rust.QrLoginState.expired:
        return tr('二维码已过期, 点「刷新二维码」重来');
      case rust.QrLoginState.failed:
        return tr('扫码失败, 请重试');
      case rust.QrLoginState.confirmed:
        return tr('登录成功');
      case rust.QrLoginState.captcha:
        return tr('需要在手机上完成安全验证, 完成后会自动继续');
      case rust.QrLoginState.unknown:
        return tr('扫码状态异常, 请点「刷新二维码」重试');
      case rust.QrLoginState.pending:
        return tr('等待扫码…');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      // 键盘避让: 导入 cookie 时输入框不被挡住
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHeader(
                title: tr('登录网易云账号'),
                onClose: () => Navigator.of(context).pop(false),
              ),
              SegmentedButton<int>(
                segments: [
                  ButtonSegment(value: 0, label: Text(tr('扫码登录'))),
                  ButtonSegment(value: 1, label: Text(tr('手机号登录'))),
                  if (widget.webLogin != null)
                    ButtonSegment(value: 3, label: Text(tr('网页登录'))),
                  ButtonSegment(value: 2, label: Text(tr('导入 Cookie'))),
                ],
                selected: {_tab},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() => _tab = v.first),
              ),
              const SizedBox(height: 16),
              if (_tab == 0)
                ..._qrTab(theme)
              else if (_tab == 1)
                ..._phoneTab(theme)
              else if (_tab == 3)
                ..._webTab(theme)
              else
                ..._cookieTab(theme),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  friendlyLoginError(_error!),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _qrTab(ThemeData theme) {
    final qr = _qr;
    return [
      Center(
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: _creating || qr == null
              ? const SizedBox(width: 200, height: 200, child: LoadingView())
              : Opacity(
                  // 过期/失败时灰掉二维码, 避免用户扫一个无效码
                  opacity:
                      (_state == rust.QrLoginState.expired ||
                          _state == rust.QrLoginState.failed)
                      ? 0.25
                      : 1,
                  child: QrImageView(
                    data: qr.url,
                    size: 200,
                    padding: EdgeInsets.zero,
                    backgroundColor: Colors.white,
                  ),
                ),
        ),
      ),
      const SizedBox(height: 12),
      Text(
        _statusText,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium,
      ),
      const SizedBox(height: 4),
      Text(
        tr('手机打开网易云音乐 → 右上角「扫一扫」. 这是官方网页登录通道, 不在本机保存密码.'),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          TextButton.icon(
            onPressed: _creating ? null : _startQr,
            icon: const Icon(Icons.refresh),
            label: Text(tr('刷新二维码')),
          ),
          if (widget.openWebLogin != null)
            TextButton.icon(
              onPressed: widget.openWebLogin,
              icon: const Icon(Icons.open_in_browser),
              label: Text(tr('在浏览器打开登录页')),
            ),
        ],
      ),
    ];
  }

  List<Widget> _phoneTab(ThemeData theme) {
    final busy = _sending || _verifying;
    final hint = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    // 命中风控(8821)时不要只甩一个 code, 直接把用户引回已知稳路径
    final risk = (_error ?? '').contains('riskControl');
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: TextField(
              controller: _ccCtrl,
              enabled: !busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              decoration: InputDecoration(
                labelText: tr('区号'),
                prefixText: '+',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _phoneCtrl,
              enabled: !busy,
              keyboardType: TextInputType.phone,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(15),
              ],
              decoration: InputDecoration(
                labelText: tr('手机号'),
                // #8: 以前 hintText 是 '13800138000' —— 空输入框点一下/读屏会把假号码
                // 当示例念出来, 用户误以为要照这个填。占位不再放任何号码,
                // 口径挪到 helperText(区号在左边那个框, 这里只填号码本身).
                helperText: tr('只填号码, 区号在左边'),
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _codeCtrl,
              enabled: !busy,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              onSubmitted: (_) => _phoneLogin(),
              decoration: InputDecoration(
                labelText: tr('短信验证码'),
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 56,
            child: OutlinedButton(
              onPressed: (_sending || _cooldown > 0 || _verifying)
                  ? null
                  : _sendCode,
              child: Text(
                _cooldown > 0
                    ? trArgs('{0}s 后重发', <Object?>[_cooldown])
                    : (_sending ? tr('发送中…') : tr('获取验证码')),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: _verifying ? null : _phoneLogin,
        child: _verifying ? const LoadingView.inline(size: 18) : Text(tr('登录')),
      ),
      const SizedBox(height: 8),
      Text(
        tr('验证码由网易云下发, 本机不保存密码; 走的是官方网页登录通道(与扫码同一族), 不是 App 原生登录.'),
        textAlign: TextAlign.center,
        style: hint,
      ),
      if (risk) ...[
        const SizedBox(height: 6),
        Text(
          tr('这次命中网易云的安全风控(8821), 手机号登录暂时走不通 —— 请改用「扫码登录」, 那条路是已知稳路径.'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ],
    ];
  }

  /// 内嵌官方网页登录页(桌面端 Linux WebKitGTK / Windows WebView2).
  ///
  /// 缺 WebView 依赖时不能静默失败: 明示本机不可用并引导扫码 / 导入 Cookie.
  List<Widget> _webTab(ThemeData theme) {
    final hint = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (!widget.webLoginAvailable) {
      return [
        Text(
          tr(
            '当前系统缺少 WebView 组件(WebKitGTK / WebView2), 无法在应用内打开官方登录页; '
            '请改用「扫码登录」或「导入 Cookie」。',
          ),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          tr(
            'Linux 可安装 libwebkit2gtk-4.1-0, Windows 需安装 Microsoft Edge WebView2 Runtime。',
          ),
          style: hint,
        ),
      ];
    }
    return [
      Text(
        tr(
          '在应用内打开官方移动端授权页, 支持手机号 + 短信验证码与安全验证; '
          '登录态会在成功后直接写入本机 Rust 会话(不保存密码)。',
        ),
        style: hint,
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _webBusy ? null : _startWebLogin,
        icon: _webBusy
            ? LoadingView.inline(size: 18)
            : const Icon(Icons.open_in_browser),
        label: Text(_webBusy ? tr('等待登录完成…') : tr('打开官方登录页')),
      ),
    ];
  }

  /// 导入 Cookie 页.
  ///
  /// #6(2026-11-21): 以前只有一句 helperText(「浏览器登录 music.163.com 后, F12 →
  /// Application → Cookies 复制 MUSIC_U」), 用户反馈"约等于没用" —— 缺"先登录"、
  /// 缺具体列(Storage → Cookies → 选域)、缺该点哪一列复制、也没说要不要带前缀。
  /// 长步骤塞进 helperText 会把输入框挤成两行糊字, 所以改成: helperText 只留一行
  /// **口径**(粘贴格式), 步骤收进可点的「怎么获取?」, 展开后才显示。
  ///
  /// 文案与实现对齐(Rust `cookie_has_music_u` + `merge_device_cookie`):
  /// - 认的是 cookie 串里出现非空的 `MUSIC_U=`**键值对**, 所以整行/整串都能粘;
  ///   只粘"值"(没有 `MUSIC_U=` 前缀)一律判失败;
  /// - 多余的键不报错, 会一起并进会话 cookie(incoming 覆盖同名键), 所以多粘几条无害。
  List<Widget> _cookieTab(ThemeData theme) {
    final hint = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return [
      TextField(
        controller: _cookieCtrl,
        minLines: 3,
        maxLines: 6,
        enabled: !_committing,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        autocorrect: false,
        enableSuggestions: false,
        style: theme.textTheme.bodySmall,
        decoration: InputDecoration(
          labelText: 'Cookie',
          hintText: 'MUSIC_U=...; __csrf=...',
          border: OutlineInputBorder(),
          helperText: tr('粘整行 MUSIC_U=... 即可; 只填值(不带前缀)认不出来'),
          helperMaxLines: 2,
        ),
      ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => setState(() => _cookieHelp = !_cookieHelp),
          icon: Icon(_cookieHelp ? Icons.expand_less : Icons.expand_more),
          label: Text(tr('怎么获取?')),
        ),
      ),
      if (_cookieHelp) ...[
        for (final step in _cookieHelpSteps)
          Padding(
            padding: EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 20, // token-ok: 序号列宽按内容定, 不是间距
                  child: Text(step.$1, style: hint),
                ),
                Expanded(child: Text(step.$2, style: hint)),
              ],
            ),
          ),
        const SizedBox(height: 6),
      ],
      const SizedBox(height: 12),
      FilledButton(
        onPressed: _committing ? null : _importCookie,
        child: _committing ? LoadingView.inline(size: 18) : Text(tr('导入并登录')),
      ),
    ];
  }

  /// 「怎么获取?」的步骤(编号, 文案). 只写实现支持的路径, 不写"大概这样"。
  static List<(String, String)> get _cookieHelpSteps => <(String, String)>[
    (
      '1',
      tr(
        '在电脑浏览器(Chrome / Edge)打开 music.163.com 并先登录 —— 没登录过就没有 '
        'MUSIC_U 这条可复制。',
      ),
    ),
    (
      '2',
      tr(
        '按 F12 打开开发者工具 → 顶部选「Application(应用)」→ 左侧 Storage 下点 '
        '「Cookies」→ 选中 https://music.163.com。',
      ),
    ),
    ('3', tr('在列表里找 Name 是 MUSIC_U 的那一行 → 双击它的 Value 列 → 全选 → 复制。')),
    (
      '4',
      tr(
        '粘到上面输入框: MUSIC_U=<刚复制的值>。整条 cookie(比如 '
        'MUSIC_U=...; __csrf=...)一起粘也行, 多出来的键不会报错, 会被一起并入登录态。',
      ),
    ),
    (
      '5',
      tr(
        'Firefox: F12 → 「存储(Storage)」→ Cookie → https://music.163.com → 右键 '
        'MUSIC_U → 「复制」→「值」; Firefox 复制出来只有值, 记得自己补上 MUSIC_U= 前缀。',
      ),
    ),
    ('6', tr('手机上取不到(移动浏览器没有开发者工具): 请改用「扫码登录」或「手机号登录」。')),
  ];
}

/// 打开登录弹层; 返回是否登录成功.
///
/// 弹层路由记在 [_openLoginRoute]: 切底部 tab 时由 `app_shell.dart` 的
/// `dismissAllPopups()` 统一收起(它认得这条 route, 见 popup_routes.dart)——
/// 用户 2026-11-17 反馈「切栏目后登录弹窗还挂着」.
Future<bool> showLoginSheet(
  BuildContext context, {
  Future<rust.QrLoginKey> Function()? createQr,
  Future<rust.QrLoginCheck> Function(String key, String? secureCaptcha)?
  checkQr,
  Future<rust.SmsCodeSent> Function(String phone, String countryCode)? sendSms,
  Future<rust.PhoneLoginResult> Function(
    String phone,
    String code,
    String countryCode,
  )?
  verifySms,
  Future<bool> Function(String cookie)? commitCookie,
  Future<void> Function()? onLoggedIn,
  Future<void> Function()? openWebLogin,
  Future<String?> Function()? webLogin,
  bool webLoginAvailable = true,
  Duration pollInterval = const Duration(seconds: 2),
  int resendCooldownSeconds = 60,
}) async {
  final navigator = Navigator.of(context);
  final route = buildAppSheetRoute<bool>(
    context: context,
    settings: const RouteSettings(name: loginSheetRouteName),
    builder: (_) => LoginSheet(
      createQr: createQr,
      checkQr: checkQr,
      sendSms: sendSms,
      verifySms: verifySms,
      commitCookie: commitCookie,
      onLoggedIn: onLoggedIn,
      openWebLogin: openWebLogin,
      webLogin: webLogin,
      webLoginAvailable: webLoginAvailable,
      pollInterval: pollInterval,
      resendCooldownSeconds: resendCooldownSeconds,
    ),
  );
  _openLoginRoute = route;
  try {
    final ok = await navigator.push(route);
    return ok == true;
  } finally {
    if (identical(_openLoginRoute, route)) _openLoginRoute = null;
  }
}

/// 登录弹层路由名(排查/测试用).
const String loginSheetRouteName = 'login-sheet';

/// 当前打开的登录弹层路由; null = 没开.
ModalBottomSheetRoute<bool>? _openLoginRoute;

/// 登录弹层是否还开着(宿主/测试用).
bool get loginSheetOpen => _openLoginRoute != null;

/// 收起登录弹层: **只**关自己那条 route, 不碰其它弹层/对话框.
///
/// 切 tab 的主路径已经改成 `app_shell.dart` 的 `dismissAllPopups()`(一次收掉所有
/// 浮层); 这个函数保留给「只想关登录弹层」的场合与既有测试.
void dismissLoginSheet() {
  final route = _openLoginRoute;
  if (route == null) return;
  _openLoginRoute = null;
  // 只摘自己: 是栈顶就 pop, 上面还压着别的浮层就 removeRoute(不误关上层)。
  // 与队列面板的 close() 共用同一份实现(见 popup_routes.dart)。
  dismissPopupRoute(route);
}
