import Cocoa
import FlutterMacOS
import WebKit

/// 受控官方网页登录的结果。只包含是否完成与最终 cookie 字符串，
/// 不向调用方或日志暴露页面地址、错误详情或中间状态。
enum AuthWebLoginOutcome: Equatable {
  case authenticated(String)
  case cancelled
  case timedOut
  case unavailable
  case denied
}

/// 纯策略：官方登录域、移动 UA 与 HttpOnly MUSIC_U 判据。
/// 与 Linux/Windows 宿主保持同一口径；测试只用合成域名/状态。
enum AuthWebPolicy {
  static let loginURL = URL(string: "https://music.163.com/m/login")!
  static let alternateLoginURL = URL(string: "https://y.music.163.com/m/login")!
  // 与 Android LoginActivity / 两端桌面宿主同口径：必须移动 UA 才进官方移动授权页。
  static let mobileUserAgent =
    "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 " +
    "(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36"

  /// 只接受官方 music.163.com 子域的 HTTPS 顶层导航；拒绝 userinfo、非 443 端口、
  /// 其它 scheme 与后缀混淆域名。跨域导航返回 false，由 WebView 取消，绝不外跳。
  static func isAllowedNavigation(_ url: URL?) -> Bool {
    guard let url,
      let scheme = url.scheme?.lowercased(), scheme == "https",
      url.user == nil, url.password == nil,
      let host = url.host?.lowercased(), !host.isEmpty,
      url.port == nil || url.port == 443,
      url.absoluteString.rangeOfCharacter(from: .controlCharacters) == nil
    else { return false }
    return host == "music.163.com" || host.hasSuffix(".music.163.com")
  }

  /// 只从官方域收集 cookie：music.163.com 及其子域，或 163.com 根域。
  static func isOfficialCookieDomain(_ domain: String) -> Bool {
    let normalized = domain.lowercased().trimmingCharacters(
      in: CharacterSet(charactersIn: "."))
    guard !normalized.isEmpty else { return false }
    return normalized == "163.com"
      || normalized == "music.163.com"
      || normalized.hasSuffix(".music.163.com")
  }

  /// 按 Linux/Windows 的 "name=value; ..." 口径拼装 cookie，过滤非官方域、
  /// 空值、控制字符与重复名，避免把非登录域内容带回 Dart。
  static func cookieString(from cookies: [AuthWebCookie]) -> String? {
    var seen = Set<String>()
    var parts: [String] = []
    for cookie in cookies {
      let name = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !value.isEmpty, !name.contains("="),
        !name.contains(";"), !seen.contains(name),
        isOfficialCookieDomain(cookie.domain),
        name.rangeOfCharacter(from: .controlCharacters) == nil,
        value.rangeOfCharacter(from: .controlCharacters) == nil
      else { continue }
      seen.insert(name)
      parts.append("\(name)=\(value)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: "; ")
  }

  /// MUSIC_U 必须存在且值非空；名称大小写与分隔符口径与两端宿主一致。
  static func hasMusicU(_ cookie: String) -> Bool {
    for pair in cookie.split(separator: ";") {
      let trimmed = String(pair).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let eq = trimmed.firstIndex(of: "=") else { continue }
      let name = String(trimmed[..<eq]).trimmingCharacters(
        in: .whitespacesAndNewlines)
      let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(
        in: .whitespacesAndNewlines)
      if name == "MUSIC_U" && !value.isEmpty { return true }
    }
    return false
  }
}

struct AuthWebCookie: Equatable {
  let name: String
  let value: String
  let domain: String
}

/// 登录窗驱动程序抽象：生产实现是模态 WKWebView，测试用合成状态替身，
/// 不发起真实登录、网络或账号操作。
@MainActor
protocol AuthWebViewDriver: AnyObject {
  var isAvailable: Bool { get }
  func startLogin(
    title: String,
    completion: @escaping @MainActor (AuthWebLoginOutcome) -> Void
  ) -> Bool
  func close()
}

/// 单次登录请求的状态机：同一时刻只有一个有效代次。
/// 关闭/取消/超时/换号后递增代次并清空回执，迟到的 cookie 或关闭事件被丢弃；
/// 任何终态只回调一次，重复关闭不会二次完成。
@MainActor
final class AuthWebLoginSession {
  private let driver: AuthWebViewDriver
  private var pending: (@MainActor (AuthWebLoginOutcome) -> Void)?
  private var generation: UInt64 = 0

  var isAvailable: Bool { driver.isAvailable }
  var isActive: Bool { pending != nil }

  init(driver: AuthWebViewDriver) {
    self.driver = driver
  }

  /// 新请求若在旧请求进行中到达（含换号后重新打开），先以取消完成旧请求，
  /// 再开启新代次；旧代次的迟到回执因代次不匹配被丢弃。
  @discardableResult
  func begin(
    title: String,
    completion: @escaping @MainActor (AuthWebLoginOutcome) -> Void
  ) -> Bool {
    if pending != nil { finish(.cancelled) }
    guard driver.isAvailable else { return false }
    generation &+= 1
    let current = generation
    pending = completion
    let started = driver.startLogin(title: title) { [weak self] outcome in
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

  private func complete(generation: UInt64, outcome: AuthWebLoginOutcome) {
    guard generation == self.generation, pending != nil else { return }
    finish(outcome)
  }

  private func finish(_ outcome: AuthWebLoginOutcome) {
    guard let callback = pending else { return }
    pending = nil
    generation &+= 1
    driver.close()
    callback(outcome)
  }
}

/// macOS `ncm/auth` v1 登录宿主。当前只声明并实现 loginWeb（以及兼容
/// webViewAvailable 查询）；webCookie / openWebPage 由活动页宿主另行接线。
@MainActor
final class AuthWebBridge {
  static let channelName = "ncm/auth"
  static let protocolVersion = 1
  static let defaultTitle = "MiniNCM"

  private let session: AuthWebLoginSession
  private weak var messenger: FlutterBinaryMessenger?
  private var channel: FlutterMethodChannel?

  convenience init(timeout: TimeInterval = 600) {
    self.init(
      driver: WKWebViewLoginDriver(
        parentWindow: { NSApp.keyWindow ?? NSApp.mainWindow },
        timeout: timeout
      )
    )
  }

  init(driver: AuthWebViewDriver) {
    self.session = AuthWebLoginSession(driver: driver)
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
      guard let arguments = call.arguments as? [String: Any],
        arguments.count == 1, let capability = arguments["capability"] as? String
      else {
        result(FlutterError(code: "protocol_mismatch", message: nil, details: nil))
        return
      }
      let supported = capability == "loginWeb" && session.isAvailable
      result([
        "protocolVersion": Self.protocolVersion, "supported": supported,
      ] as [String: Any])
    case "webViewAvailable":
      result(session.isAvailable)
    case "loginWeb":
      guard let title = Self.loginTitle(from: call.arguments) else {
        result(FlutterError(code: "denied", message: nil, details: nil))
        return
      }
      let started = session.begin(title: title) { outcome in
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
    default:
      result(FlutterMethodNotImplemented)
    }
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

/// 生产驱动：非持久化 WKWebView 数据仓库 + 模态子窗 + WKHTTPCookieStore 轮询。
/// 不写日志、不落盘、不打开外部浏览器；跨域顶层导航被取消，弹窗被拒绝。
@MainActor
final class WKWebViewLoginDriver: NSObject, AuthWebViewDriver, NSWindowDelegate,
  WKNavigationDelegate, WKUIDelegate
{
  static let loginPollInterval: TimeInterval = 1.5
  static let windowSize = NSSize(width: 520, height: 820)

  var isAvailable: Bool {
    NSClassFromString("WKWebView") != nil
      && NSClassFromString("WKWebsiteDataStore") != nil
  }

  private let parentWindow: () -> NSWindow?
  private let timeout: TimeInterval
  private var window: NSWindow?
  private var webView: WKWebView?
  private var completion: (@MainActor (AuthWebLoginOutcome) -> Void)?
  private var pollTimer: Timer?
  private var timeoutTimer: Timer?
  private var pollInFlight = false
  private var triedAlternate = false
  private var lastRequestedURL: URL?
  private var isSheet = false

  init(parentWindow: @escaping () -> NSWindow?, timeout: TimeInterval) {
    self.parentWindow = parentWindow
    self.timeout = timeout
    super.init()
  }

  func startLogin(
    title: String,
    completion: @escaping @MainActor (AuthWebLoginOutcome) -> Void
  ) -> Bool {
    guard isAvailable, self.completion == nil, window == nil else {
      return false
    }
    let configuration = WKWebViewConfiguration()
    let store = WKWebsiteDataStore.nonPersistent()
    configuration.websiteDataStore = store
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    guard let webView = Self.makeWebView(configuration: configuration) else {
      return false
    }
    webView.customUserAgent = AuthWebPolicy.mobileUserAgent
    webView.navigationDelegate = self
    webView.uiDelegate = self
    webView.allowsBackForwardNavigationGestures = false
    webView.autoresizingMask = [.width, .height]

    let frame = NSRect(origin: .zero, size: Self.windowSize)
    let window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable, .resizable],
      backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.contentView = webView
    window.minSize = NSSize(width: 320, height: 480)
    window.center()

    self.window = window
    self.webView = webView
    self.completion = completion
    self.triedAlternate = false
    self.pollInFlight = false
    self.lastRequestedURL = nil
    startTimers()
    present(window)
    // 先清空非持久化仓库里的旧 cookie 再加载，避免复用上一会话登录态。
    Self.clearCookies(in: store) { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.completion != nil, self.webView === webView
        else { return }
        self.loadInitialPage()
      }
    }
    return true
  }

  func close() {
    pollTimer?.invalidate()
    pollTimer = nil
    timeoutTimer?.invalidate()
    timeoutTimer = nil
    pollInFlight = false
    let store = webView?.configuration.websiteDataStore
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView = nil
    lastRequestedURL = nil
    if let window = window {
      window.delegate = nil
      self.window = nil
      if isSheet {
        window.sheetParent?.endSheet(window)
        isSheet = false
      }
      if NSApp.modalWindow === window { NSApp.stopModal() }
      window.orderOut(nil)
      window.close()
    }
    if let store { Self.clearCookies(in: store) {} }
  }

  /// WKHTTPCookieStore 没有 deleteAllCookies；逐条删除后再继续，
  /// 保证非持久化仓库的旧登录态在加载前/关闭后清空。
  private static func clearCookies(
    in store: WKWebsiteDataStore,
    completion: @escaping () -> Void
  ) {
    let cookieStore = store.httpCookieStore
    cookieStore.getAllCookies { cookies in
      guard !cookies.isEmpty else {
        DispatchQueue.main.async { completion() }
        return
      }
      let group = DispatchGroup()
      for cookie in cookies {
        group.enter()
        cookieStore.delete(cookie) { group.leave() }
      }
      group.notify(queue: .main) { completion() }
    }
  }

  private static func makeWebView(
    configuration: WKWebViewConfiguration
  ) -> WKWebView? {
    let frame = NSRect(origin: .zero, size: windowSize)
    let webView = WKWebView(frame: frame, configuration: configuration)
    return webView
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

  private func startTimers() {
    let poll = Timer(
      timeInterval: Self.loginPollInterval, target: self,
      selector: #selector(pollTick), userInfo: nil, repeats: true)
    RunLoop.main.add(poll, forMode: .common)
    pollTimer = poll
    let limit = Timer(
      timeInterval: timeout, target: self, selector: #selector(timeoutTick),
      userInfo: nil, repeats: false)
    RunLoop.main.add(limit, forMode: .common)
    timeoutTimer = limit
  }

  private func loadInitialPage() {
    guard let webView, completion != nil else { return }
    lastRequestedURL = AuthWebPolicy.loginURL
    webView.load(URLRequest(url: AuthWebPolicy.loginURL))
  }

  @objc private func timeoutTick() {
    finish(.timedOut)
  }

  @objc private func pollTick() {
    guard completion != nil, !pollInFlight, let webView else { return }
    pollInFlight = true
    let store = webView.configuration.websiteDataStore
    store.httpCookieStore.getAllCookies { [weak self] cookies in
      DispatchQueue.main.async {
        guard let self else { return }
        self.pollInFlight = false
        guard self.completion != nil, self.webView === webView else { return }
        let mapped = cookies.map {
          AuthWebCookie(name: $0.name, value: $0.value, domain: $0.domain)
        }
        guard let cookie = AuthWebPolicy.cookieString(from: mapped),
          AuthWebPolicy.hasMusicU(cookie)
        else { return }
        self.finish(.authenticated(cookie))
      }
    }
  }

  /// 任何终态只提交一次回调；关闭窗口并清理非持久化 cookie。
  private func finish(_ outcome: AuthWebLoginOutcome) {
    guard let callback = completion else { return }
    completion = nil
    close()
    callback(outcome)
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    guard let callback = completion else { return }
    completion = nil
    pollTimer?.invalidate()
    pollTimer = nil
    timeoutTimer?.invalidate()
    timeoutTimer = nil
    pollInFlight = false
    let window = self.window
    let store = webView?.configuration.websiteDataStore
    self.window = nil
    window?.delegate = nil
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    webView = nil
    lastRequestedURL = nil
    if let store { Self.clearCookies(in: store) {} }
    if isSheet, let window {
      window.sheetParent?.endSheet(window)
      isSheet = false
    }
    if let window, NSApp.modalWindow === window { NSApp.stopModal() }
    callback(.cancelled)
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
    // 子 frame 资源可加载；顶层导航只允许受控官方域 HTTPS，弹窗/新窗口一律取消。
    if let frame = navigationAction.targetFrame, !frame.isMainFrame {
      decisionHandler(.allow)
      return
    }
    guard navigationAction.targetFrame != nil,
      AuthWebPolicy.isAllowedNavigation(navigationAction.request.url)
    else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard webView === self.webView, completion != nil, !triedAlternate,
      lastRequestedURL == AuthWebPolicy.loginURL
    else { return }
    let nsError = error as NSError
    // 仅初次登录入口的 TLS 握手/网络中断换到官方备用入口一次；不忽略证书错误、
    // 不重放登录表单。
    let recoverable: Set<Int> = [-1200, -1004, -1005, -1001]
    guard nsError.domain == NSURLErrorDomain,
      recoverable.contains(nsError.code)
    else { return }
    triedAlternate = true
    lastRequestedURL = AuthWebPolicy.alternateLoginURL
    webView.load(URLRequest(url: AuthWebPolicy.alternateLoginURL))
  }

  // MARK: - WKUIDelegate

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    nil
  }
}
