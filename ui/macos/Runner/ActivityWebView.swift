import Cocoa
import CoreFoundation
import FlutterMacOS
import WebKit

/// 活动页单次打开的终态：只完成一次，不自动回退系统浏览器或 `ncm/open`。
enum ActivityWebOutcome: Equatable {
  case completed
  case cancelled
  case denied
  case timedOut
  case failed
  case unavailable
}

/// 纯策略：官方活动页入口、桌面客户端 UA 与隐藏 iframe jsbridge。
/// 与 Android `ReportWebBridge` / Linux、Windows `webview_host.cc` 同口径。
enum ActivityWebPolicy {
  /// 唯一允许的活动页入口（精确匹配，禁止追加/篡改查询串）。
  static let annualReportUrl =
    "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt"
  /// 桌面客户端 UA（>=3.1.45）：移动 UA 会被活动页套「打开 App」唤醒壳。
  static let desktopUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
    "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 " +
    "NeteaseMusicDesktop/3.1.45"

  /// 文档起点注入的桌面协议桥：仅顶层 sg.music.163.com 生效，
  /// 用同源隐藏 iframe 伪装 window.parent，postMessage 回包带 seq。
  static let bridgeScript = #"""
(function () {
  if (window !== window.top || location.origin !== 'https://sg.music.163.com') return;
  var proxy = null;
  function ensureParent() {
    if (proxy) return proxy;
    var host = document.body || document.documentElement;
    if (!host) return window;
    var frame = document.createElement('iframe');
    frame.setAttribute('aria-hidden', 'true');
    frame.style.cssText = 'display:none;width:0;height:0;border:0;';
    host.appendChild(frame);
    proxy = frame.contentWindow;
    var doc = proxy.document;
    doc.open();
    doc.write('<!doctype html><html><body><script>' +
      'window.addEventListener("message", function (e) {' +
      '  var d;' +
      '  try { d = JSON.parse(e.data); } catch (err) { return; }' +
      '  if (!d || d.type !== "jsbridge" || !d.isFromMnb) return;' +
      '  var result;' +
      '  if (d.method === "user.isLogin") result = {code: 200, login: true};' +
      '  else if (d.method === "annualReport.saveImage") result = {code: 200, status: "success"};' +
      '  else result = {code: 200};' +
      '  e.source.postMessage(JSON.stringify({' +
      '    type: "jsbridge", isFromMnb: false, seq: d.seq, result: result' +
      '  }), "*");' +
      '});' +
      '</script></body></html>');
    doc.close();
    return proxy;
  }
  try {
    Object.defineProperty(window, 'parent', {
      get: function () { return ensureParent(); },
      configurable: true
    });
  } catch (e) {}
})();
"""#

  /// 只接受精确核准的官方入口；其它地址/带凭据/追加参数一律拒绝。
  static func allowedEntryURL(_ raw: String) -> URL? {
    guard raw == annualReportUrl,
      raw.rangeOfCharacter(from: .controlCharacters) == nil,
      raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      let components = URLComponents(string: raw),
      components.scheme?.lowercased() == "https",
      components.user == nil, components.password == nil,
      let host = components.host?.lowercased(), host == "sg.music.163.com",
      components.port == nil || components.port == 443,
      let url = components.url, url.absoluteString == annualReportUrl
    else { return nil }
    return url
  }

  /// 顶层导航只允许受控官方域 HTTPS（`163.com` 及子域）；拒绝 userinfo、
  /// 非 443 端口、其它 scheme、后缀混淆域名与控制字符。子资源不在此列。
  static func isAllowedTopLevelNavigation(_ url: URL?) -> Bool {
    guard let url,
      let scheme = url.scheme?.lowercased(), scheme == "https",
      url.user == nil, url.password == nil,
      let host = url.host?.lowercased(), !host.isEmpty,
      url.port == nil || url.port == 443,
      url.absoluteString.rangeOfCharacter(from: .controlCharacters) == nil
    else { return false }
    return host == "163.com" || host.hasSuffix(".163.com")
  }
}

/// 活动页驱动抽象：生产实现是隔离的非持久化模态 WKWebView，
/// 测试注入合成替身，不联网、不创建真实页面。
@MainActor
protocol ActivityWebPageDriver: AnyObject {
  var isAvailable: Bool { get }
  func present(
    url: URL,
    completion: @escaping @MainActor (ActivityWebOutcome) -> Void
  ) -> Bool
  func close()
}

/// 单次活动页请求的状态机：同一时刻只有一个有效代次。
/// 新投影/新打开会先取消旧页面；关闭/取消/超时/失败只回调一次，
/// 旧代次的迟到回调被丢弃，重复关闭不会二次完成。
@MainActor
final class ActivityWebSession {
  private let driver: ActivityWebPageDriver
  private var pending: (@MainActor (ActivityWebOutcome) -> Void)?
  private var generation: UInt64 = 0

  var isAvailable: Bool { driver.isAvailable }
  var isActive: Bool { pending != nil }

  init(driver: ActivityWebPageDriver) {
    self.driver = driver
  }

  @discardableResult
  func present(
    url: URL,
    completion: @escaping @MainActor (ActivityWebOutcome) -> Void
  ) -> Bool {
    if pending != nil { finish(.cancelled) }
    guard driver.isAvailable else { return false }
    generation &+= 1
    let current = generation
    pending = completion
    let started = driver.present(url: url) { [weak self] outcome in
      self?.complete(generation: current, outcome: outcome)
    }
    if !started {
      if generation == current {
        pending = nil
        generation &+= 1
      }
      return false
    }
    return true
  }

  /// 换号/注销/新投影时关闭仍在打开的活动页，旧代次迟到回调被丢弃。
  func cancelActive() {
    guard pending != nil else { return }
    finish(.cancelled)
  }

  private func complete(generation: UInt64, outcome: ActivityWebOutcome) {
    guard generation == self.generation, pending != nil else { return }
    finish(outcome)
  }

  private func finish(_ outcome: ActivityWebOutcome) {
    guard let callback = pending else { return }
    pending = nil
    generation &+= 1
    driver.close()
    callback(outcome)
  }
}

/// 生产驱动：活动页专用非持久化 WKWebView + 模态子窗 + 关闭按钮。
/// 页面 cookie 只来自 `projectCookies` 投影；不打开外部浏览器、不写日志。
@MainActor
final class WKWebViewActivityDriver: NSObject, ActivityWebPageDriver,
  NSWindowDelegate, WKNavigationDelegate, WKUIDelegate
{
  static let windowSize = NSSize(width: 520, height: 820)

  var isAvailable: Bool {
    NSClassFromString("WKWebView") != nil
      && NSClassFromString("WKWebsiteDataStore") != nil
  }

  private let parentWindow: () -> NSWindow?
  private let timeout: TimeInterval
  private let dataStore: WKWebsiteDataStore
  private var window: NSWindow?
  private var webView: WKWebView?
  private var completion: (@MainActor (ActivityWebOutcome) -> Void)?
  private var timeoutTimer: Timer?
  private var isSheet = false

  init(
    parentWindow: @escaping () -> NSWindow?,
    timeout: TimeInterval,
    dataStore: WKWebsiteDataStore
  ) {
    self.parentWindow = parentWindow
    self.timeout = timeout
    self.dataStore = dataStore
    super.init()
  }

  func present(
    url: URL,
    completion: @escaping @MainActor (ActivityWebOutcome) -> Void
  ) -> Bool {
    guard isAvailable, self.completion == nil, window == nil else {
      return false
    }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    let userContent = WKUserContentController()
    userContent.addUserScript(
      WKUserScript(
        source: ActivityWebPolicy.bridgeScript,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
      ))
    configuration.userContentController = userContent

    let frame = NSRect(origin: .zero, size: Self.windowSize)
    guard let webView = Self.makeWebView(
      frame: frame, configuration: configuration)
    else { return false }
    webView.customUserAgent = ActivityWebPolicy.desktopUserAgent
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = false
    webView.autoresizingMask = [.width, .height]

    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: false)
    window.title = "MiniNCM"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentView = webView
    window.minSize = NSSize(width: 320, height: 480)
    window.center()

    self.window = window
    self.webView = webView
    self.completion = completion
    startTimeout()
    present(window)
    webView.load(URLRequest(url: url))
    return true
  }

  func close() {
    timeoutTimer?.invalidate()
    timeoutTimer = nil
    let current = window
    window = nil
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView?.stopLoading()
    webView = nil
    if let current {
      current.delegate = nil
      if isSheet {
        current.sheetParent?.endSheet(current)
        isSheet = false
      }
      if NSApp.modalWindow === current { NSApp.stopModal() }
      current.orderOut(nil)
      current.close()
    }
  }

  private static func makeWebView(
    frame: NSRect, configuration: WKWebViewConfiguration
  ) -> WKWebView? {
    WKWebView(frame: frame, configuration: configuration)
  }

  private func present(_ window: NSWindow) {
    if let parent = parentWindow(), parent.isVisible, parent.sheetParent == nil {
      parent.beginSheet(window, completionHandler: nil)
      isSheet = true
      return
    }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, self.window === window, self.completion != nil
      else { return }
      NSApp.runModal(for: window)
    }
  }

  private func startTimeout() {
    let timer = Timer(
      timeInterval: timeout, target: self, selector: #selector(timeoutTick),
      userInfo: nil, repeats: false)
    RunLoop.main.add(timer, forMode: .common)
    timeoutTimer = timer
  }

  @objc private func timeoutTick() {
    finish(.timedOut)
  }

  /// 任何终态只提交一次回调；关闭窗口并清理 delegate/timer。
  private func finish(_ outcome: ActivityWebOutcome) {
    guard let callback = completion else { return }
    completion = nil
    close()
    callback(outcome)
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    guard let callback = completion else { return }
    completion = nil
    timeoutTimer?.invalidate()
    timeoutTimer = nil
    let current = window
    window = nil
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView?.stopLoading()
    webView = nil
    if let current {
      current.delegate = nil
      if isSheet {
        current.sheetParent?.endSheet(current)
        isSheet = false
      }
      if NSApp.modalWindow === current { NSApp.stopModal() }
    }
    callback(.completed)
  }

  // MARK: - WKNavigationDelegate

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard webView === self.webView, completion != nil else {
      decisionHandler(.cancel)
      return
    }
    // 子 frame 只允许 http(s) 资源（官方 CDN 可能跨域）；其它 scheme 拒绝。
    if let frame = navigationAction.targetFrame, !frame.isMainFrame {
      if let url = navigationAction.request.url,
        let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http"
      {
        decisionHandler(.allow)
      } else {
        decisionHandler(.cancel)
      }
      return
    }
    // 顶层导航只允许受控官方域 HTTPS；弹窗（targetFrame == nil）与跨域
    // 导航一律取消并明确失败，绝不外跳系统浏览器。
    guard navigationAction.targetFrame != nil,
      ActivityWebPolicy.isAllowedTopLevelNavigation(
        navigationAction.request.url)
    else {
      decisionHandler(.cancel)
      finish(.denied)
      return
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard webView === self.webView, completion != nil else { return }
    let nsError = error as NSError
    // 导航被我们主动取消（关闭/拒绝）时不再二次失败。
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      return
    }
    finish(.failed)
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!,
    withError error: Error
  ) {
    guard webView === self.webView, completion != nil else { return }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      return
    }
    finish(.failed)
  }

  /// 明确不接受自签名/无效证书：一律走系统默认校验。
  func webView(
    _ webView: WKWebView,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (
      URLSession.AuthChallengeDisposition, URLCredential?
    ) -> Void
  ) {
    guard webView === self.webView, completion != nil else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.performDefaultHandling, nil)
  }

  // MARK: - WKUIDelegate

  /// 弹窗一律拒绝。
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    nil
  }
}

/// macOS `ncm/auth` v1 完整宿主：loginWeb（复用 D3 登录会话）+
/// webCookie → projectCookies + openWebPage 活动页。活动页使用独立
/// 非持久化 cookie store，只接受 `projectCookies` 投影后的登录态。
@MainActor
final class AccountWebBridge {
  static let channelName = "ncm/auth"
  static let protocolVersion = 1
  static let defaultTitle = "MiniNCM"

  private let loginSession: AuthWebLoginSession
  private let projector: AccountCookieProjector
  private let activitySession: ActivityWebSession
  private weak var messenger: FlutterBinaryMessenger?
  private var channel: FlutterMethodChannel?
  private var projectionGeneration: UInt64 = 0
  private var pendingProjection: (generation: UInt64, result: FlutterResult)?
  private var projectedLogin = false

  convenience init(timeout: TimeInterval = 600) {
    let dataStore = WKWebsiteDataStore.nonPersistent()
    self.init(
      loginDriver: WKWebViewLoginDriver(
        parentWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
        timeout: timeout
      ),
      cookieStore: WKCookieStore(dataStore: dataStore),
      activityDriver: WKWebViewActivityDriver(
        parentWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
        timeout: timeout,
        dataStore: dataStore
      )
    )
  }

  init(
    loginDriver: AuthWebViewDriver,
    cookieStore: WebCookieStore,
    activityDriver: ActivityWebPageDriver
  ) {
    self.loginSession = AuthWebLoginSession(driver: loginDriver)
    self.projector = AccountCookieProjector(store: cookieStore)
    self.activitySession = ActivityWebSession(driver: activityDriver)
  }

  func register(with messenger: FlutterBinaryMessenger) {
    guard self.messenger !== messenger else { return }
    channel?.setMethodCallHandler(nil)
    let channel = FlutterMethodChannel(
      name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    self.messenger = messenger
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "probe":
      handleProbe(call, result: result)
    case "webViewAvailable":
      result(loginSession.isAvailable)
    case "loginWeb":
      handleLogin(call, result: result)
    case "projectCookies":
      handleProjectCookies(call, result: result)
    case "openWebPage":
      handleOpenWebPage(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 逐项探测；不合格式或未知能力返回 supported=false，不崩溃。
  private func handleProbe(_ call: FlutterMethodCall, result: FlutterResult) {
    var supported = false
    if let arguments = call.arguments as? [String: Any], arguments.count == 1,
      let capability = arguments["capability"] as? String
    {
      switch capability {
      case "loginWeb":
        supported = loginSession.isAvailable
      case "webCookie":
        supported = projector.isAvailable
      case "openWebPage":
        supported = activitySession.isAvailable
      default:
        supported = false
      }
    }
    result([
      "protocolVersion": Self.protocolVersion, "supported": supported,
    ] as [String: Any])
  }

  private func handleLogin(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard let title = Self.loginTitle(from: call.arguments) else {
      result(FlutterError(code: "denied", message: nil, details: nil))
      return
    }
    let started = loginSession.begin(title: title) { outcome in
      switch outcome {
      case .authenticated(let cookie):
        result(cookie)
      case .cancelled:
        result(FlutterError(code: "cancelled", message: nil, details: nil))
      case .timedOut:
        result(FlutterError(code: "timeout", message: nil, details: nil))
      case .unavailable:
        result(FlutterError(code: "unsupported", message: nil, details: nil))
      case .denied:
        result(FlutterError(code: "denied", message: nil, details: nil))
      }
    }
    if !started {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
    }
  }

  private func handleProjectCookies(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard let arguments = call.arguments as? [String: Any],
      arguments.count == 2,
      let rawRequireLogin = arguments["requireLogin"],
      let requireLogin = Self.boolArgument(rawRequireLogin),
      let rawCookie = arguments["cookie"]
    else {
      result(Self.invalidArguments)
      return
    }
    let cookie: String?
    if rawCookie is NSNull {
      cookie = nil
    } else if let value = rawCookie as? String {
      cookie = value
    } else {
      result(Self.invalidArguments)
      return
    }

    // 每次投影都立即关闭仍在打开的活动页，并让旧投影/旧页面回调失效。
    projectionGeneration &+= 1
    let generation = projectionGeneration
    projectedLogin = false
    activitySession.cancelActive()
    if let previous = pendingProjection {
      pendingProjection = nil
      previous.result(false)
    }
    pendingProjection = (generation, result)
    projector.project(activeCookie: cookie, requireLogin: requireLogin) {
      [weak self] ok in
      guard let self else { return }
      guard self.projectionGeneration == generation,
        let pending = self.pendingProjection,
        pending.generation == generation
      else { return }
      self.pendingProjection = nil
      self.projectedLogin = ok && requireLogin
      result(ok)
    }
  }

  private func handleOpenWebPage(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard let arguments = call.arguments as? [String: Any],
      arguments.count == 1,
      let raw = arguments["url"] as? String,
      let url = ActivityWebPolicy.allowedEntryURL(raw)
    else {
      result(FlutterError(code: "web_page_denied", message: nil, details: nil))
      return
    }
    // 页面 cookie 只能来自紧邻的 projectCookies 投影；缺投影/缺宿主显式失败。
    guard projectedLogin else {
      result(false)
      return
    }
    projectedLogin = false
    guard activitySession.isAvailable else {
      result(false)
      return
    }
    let started = activitySession.present(url: url) { outcome in
      switch outcome {
      case .completed:
        result(true)
      case .cancelled:
        result(FlutterError(code: "cancelled", message: nil, details: nil))
      case .denied:
        result(FlutterError(code: "web_page_denied", message: nil, details: nil))
      case .timedOut:
        result(FlutterError(code: "timeout", message: nil, details: nil))
      case .failed:
        result(FlutterError(code: "failed", message: nil, details: nil))
      case .unavailable:
        result(FlutterError(code: "unsupported", message: nil, details: nil))
      }
    }
    if !started {
      result(false)
    }
  }

  private static var invalidArguments: FlutterError {
    FlutterError(code: "protocol_mismatch", message: nil, details: nil)
  }

  /// 严格区分 Bool 与数字：Flutter 标准编解码把 Bool/Int 都还原为 NSNumber，
  /// 这里只接受 CFBoolean，避免 `requireLogin: 1` 被误当 true。
  private static func boolArgument(_ raw: Any) -> Bool? {
    guard let number = raw as? NSNumber,
      CFGetTypeID(number) == CFBooleanGetTypeID()
    else { return nil }
    return number.boolValue
  }

  /// 仅接受无参数（Apple v1）或仅含 title 的旧桌面形态；其它参数一律拒绝，
  /// 不接受 URL、cookie、UA 等外部注入。窗口标题只作展示，不参与鉴权。
  private static func loginTitle(from arguments: Any?) -> String? {
    guard let arguments, !(arguments is NSNull) else { return defaultTitle }
    guard let map = arguments as? [String: Any],
      Set(map.keys).isSubset(of: ["title"])
    else { return nil }
    guard let raw = map["title"] else { return defaultTitle }
    guard let title = raw as? String else { return nil }
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return defaultTitle }
    return trimmed.count <= 160 ? trimmed : String(trimmed.prefix(160))
  }
}
