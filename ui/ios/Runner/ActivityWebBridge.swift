import CoreFoundation
import Flutter
import Foundation
import WebKit

enum ActivityWebFailure: Equatable {
  case denied
  case unavailable
  case hostError
}

@MainActor
struct ActivityWebTimeout {
  let cancel: () -> Void
}

@MainActor
protocol ActivityWebSessionHandle: AnyObject {
  var onReady: (() -> Void)? { get set }
  var onClosed: (() -> Void)? { get set }
  var onFailed: ((ActivityWebFailure) -> Void)? { get set }
  func start()
  func close()
}

/// ncm/auth 活动页的官方入口、导航域与桌面伪装口径（纯逻辑，可合成测试）。
enum ActivityWebPolicy {
  /// 与 Dart kAnnualReportUrl 完全一致；不接受任何查询追加或改写。
  static let annualReportURLString =
    "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt"
  static let annualReportURL = URL(string: annualReportURLString)!
  static let reportHost = "sg.music.163.com"
  static let reportOrigin = "https://sg.music.163.com"

  /// 三端同口径的网易云桌面客户端 UA；移动 UA 会触发活动页「打开 App」壳。
  static let desktopUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
    "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 " +
    "NeteaseMusicDesktop/3.1.45"

  /// 文档起点注入的隐藏同源 iframe 桌面 jsbridge（与 Android/Linux 一致）。
  /// 只对顶层 sg.music.163.com 生效；回包带 seq；不访问任何凭据。
  static let reportBridgeScript = """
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
"""

  /// 只接受精确匹配的官方活动入口。
  static func isAllowedOpenURLString(_ raw: String?) -> Bool {
    guard let raw, raw == annualReportURLString,
          let parts = URLComponents(string: raw),
          parts.scheme?.lowercased() == "https",
          parts.user == nil,
          parts.password == nil,
          parts.host?.lowercased() == reportHost,
          parts.port == nil || parts.port == 443,
          parts.fragment == nil else {
      return false
    }
    return true
  }

  /// 顶层导航只允许受控官方 HTTPS 域（默认端口、无凭据）。
  static func isAllowedTopLevelNavigation(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "https",
          parts.user == nil,
          parts.password == nil,
          parts.host?.lowercased() == reportHost,
          parts.port == nil || parts.port == 443 else {
      return false
    }
    return true
  }

  /// 同源隐藏 iframe 的 about:blank 文档写入放行；其余子帧同样受控。
  static func isAllowedSubframeNavigation(_ url: URL) -> Bool {
    if url.absoluteString == "about:blank" { return true }
    return isAllowedTopLevelNavigation(url)
  }
}

/// ncm/auth v1 的 iOS 账号网页宿主：probe/loginWeb/projectCookies/openWebPage。
///
/// - probe 按能力逐项探测，登录/投影/活动页宿主互不冒充；
/// - projectCookies 每次关闭旧活动页并换代，投影前只清官方域登录键；
/// - openWebPage 只接受精确官方入口，页面在应用内 WKWebView 呈现，绝不外跳；
/// - 关闭/取消/重复关闭/超时/失败只完成一次回执，旧代次迟到回调丢弃。
@MainActor
final class ActivityWebBridge {
  typealias SessionFactory = @MainActor (URL) -> ActivityWebSessionHandle?
  typealias TimeoutScheduler = @MainActor (
    _ delay: TimeInterval,
    _ fire: @escaping @MainActor () -> Void
  ) -> ActivityWebTimeout

  private final class ActivePage {
    let generation: Int
    let session: ActivityWebSessionHandle
    var result: FlutterResult?
    var timeout: ActivityWebTimeout?
    var ready = false

    init(
      generation: Int,
      result: @escaping FlutterResult,
      session: ActivityWebSessionHandle
    ) {
      self.generation = generation
      self.result = result
      self.session = session
    }
  }

  private struct ProjectionRequest {
    let generation: Int
    let cookie: String?
    let requireLogin: Bool
    let result: FlutterResult
  }

  static func system(authBridge: AuthWebViewBridge) -> ActivityWebBridge {
    let provider = ActivityDataStoreProvider()
    return ActivityWebBridge(
      authBridge: authBridge,
      cookieStore: WKWebCookieStore(provider: provider),
      loginWebAvailable: { WKAuthWebSession.isAvailable() },
      cookieHostAvailable: { WKWebCookieStore.isAvailable() },
      activityAvailable: { WKActivityWebSession.isAvailable() },
      makeSession: { url in
        WKActivityWebSession.make(url: url, dataStore: provider.resolve())
      },
      timeout: 30,
      scheduleTimeout: ActivityWebBridge.systemTimeout
    )
  }

  private let authBridge: AuthWebViewBridge
  private let cookieStore: WebCookieStoreHandle
  private let loginWebAvailable: @MainActor () -> Bool
  private let cookieHostAvailable: @MainActor () -> Bool
  private let activityAvailable: @MainActor () -> Bool
  private let makeSession: SessionFactory
  private let timeout: TimeInterval
  private let scheduleTimeout: TimeoutScheduler
  private var generation = 0
  private var activePage: ActivePage?
  private var projectionQueue: [ProjectionRequest] = []
  private var projectionRunning = false

  init(
    authBridge: AuthWebViewBridge,
    cookieStore: WebCookieStoreHandle,
    loginWebAvailable: @escaping @MainActor () -> Bool,
    cookieHostAvailable: @escaping @MainActor () -> Bool,
    activityAvailable: @escaping @MainActor () -> Bool,
    makeSession: @escaping SessionFactory,
    timeout: TimeInterval,
    scheduleTimeout: @escaping TimeoutScheduler
  ) {
    self.authBridge = authBridge
    self.cookieStore = cookieStore
    self.loginWebAvailable = loginWebAvailable
    self.cookieHostAvailable = cookieHostAvailable
    self.activityAvailable = activityAvailable
    self.makeSession = makeSession
    self.timeout = timeout
    self.scheduleTimeout = scheduleTimeout
  }

  static func systemTimeout(
    delay: TimeInterval,
    fire: @escaping @MainActor () -> Void
  ) -> ActivityWebTimeout {
    let item = DispatchWorkItem {
      Task { @MainActor in fire() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    return ActivityWebTimeout { item.cancel() }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "probe":
      result(probeReply(call.arguments))
    case "loginWeb":
      authBridge.handle(call, result: result)
    case "projectCookies":
      projectCookies(call, result: result)
    case "openWebPage":
      openWebPage(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 通道解绑/引擎重建：关闭登录页与活动页，彻底更换代次。
  func cancelActive() {
    authBridge.cancelActive()
    generation &+= 1
    closeActivePageForNewGeneration()
  }

  private func probeReply(_ arguments: Any?) -> [String: Any] {
    guard let map = arguments as? [String: Any],
          map.count == 1,
          let capability = map["capability"] as? String else {
      return ["protocolVersion": 1, "supported": false]
    }
    let supported: Bool
    switch capability {
    case "loginWeb":
      supported = loginWebAvailable()
    case "webCookie":
      supported = cookieHostAvailable()
    case "openWebPage":
      supported = activityAvailable()
    default:
      supported = false
    }
    return ["protocolVersion": 1, "supported": supported]
  }

  private static func strictBool(_ value: Any?) -> Bool? {
    guard let value, !(value is NSNull) else { return nil }
    if let number = value as? NSNumber {
      guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
      return number.boolValue
    }
    return value as? Bool
  }

  private static func parseProjectionArguments(
    _ arguments: Any?
  ) -> (cookie: String?, requireLogin: Bool)? {
    guard let map = arguments as? [String: Any],
          map.count == 2,
          Set(map.keys) == Set(["cookie", "requireLogin"]),
          let requireLogin = strictBool(map["requireLogin"]) else {
      return nil
    }
    let rawCookie: String?
    if map["cookie"] == nil || map["cookie"] is NSNull {
      rawCookie = nil
    } else if let string = map["cookie"] as? String {
      rawCookie = string
    } else {
      return nil
    }
    return (cookie: rawCookie, requireLogin: requireLogin)
  }

  private func projectCookies(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let arguments = Self.parseProjectionArguments(call.arguments) else {
      result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
      return
    }
    generation &+= 1
    let expected = generation
    // 换号/注销/切号：立即关闭仍打开的活动页，旧回调按代次失效。
    closeActivePageForNewGeneration()
    guard cookieHostAvailable() else {
      result(false)
      return
    }
    projectionQueue.append(
      ProjectionRequest(
        generation: expected,
        cookie: arguments.cookie,
        requireLogin: arguments.requireLogin,
        result: result
      ))
    if !projectionRunning {
      runNextProjection()
    }
  }

  private func runNextProjection() {
    guard !projectionQueue.isEmpty else {
      projectionRunning = false
      return
    }
    projectionRunning = true
    let request = projectionQueue.removeFirst()
    Task { @MainActor [weak self] in
      guard let self else {
        request.result(false)
        return
      }
      let ok: Bool
      if request.generation != self.generation {
        ok = false
      } else {
        let projector = WebCookieProjector(store: self.cookieStore) { [weak self] in
          guard let self else { return false }
          return request.generation == self.generation
        }
        ok = await projector.run(
          cookie: request.cookie, requireLogin: request.requireLogin)
      }
      request.result(request.generation == self.generation ? ok : false)
      self.projectionRunning = false
      self.runNextProjection()
    }
  }

  private func openWebPage(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard let map = call.arguments as? [String: Any],
          map.count == 1,
          let raw = map["url"] as? String,
          ActivityWebPolicy.isAllowedOpenURLString(raw) else {
      result(FlutterError(code: "web_page_denied", message: nil, details: nil))
      return
    }
    guard activityAvailable() else {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
      return
    }
    guard let session = makeSession(ActivityWebPolicy.annualReportURL) else {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
      return
    }
    generation &+= 1
    let expected = generation
    closeActivePageForNewGeneration()

    let current = ActivePage(generation: expected, result: result, session: session)
    activePage = current
    session.onReady = { [weak self] in
      self?.pageReady(generation: expected)
    }
    session.onClosed = { [weak self] in
      self?.pageClosed(generation: expected)
    }
    session.onFailed = { [weak self] failure in
      self?.pageFailed(generation: expected, failure: failure)
    }
    current.timeout = scheduleTimeout(timeout) { [weak self] in
      self?.pageTimedOut(generation: expected)
    }
    session.start()
  }

  private func pageReady(generation: Int) {
    guard let current = activePage, current.generation == generation,
          !current.ready else { return }
    current.ready = true
    current.timeout?.cancel()
    current.timeout = nil
    guard let reply = current.result else { return }
    current.result = nil
    reply(true)
  }

  private func pageClosed(generation: Int) {
    guard let current = activePage, current.generation == generation else { return }
    activePage = nil
    current.timeout?.cancel()
    let session = current.session
    detach(session)
    let reply = current.result
    current.result = nil
    session.close()
    if let reply {
      reply(FlutterError(code: "cancelled", message: nil, details: nil))
    }
  }

  private func pageFailed(generation: Int, failure: ActivityWebFailure) {
    guard let current = activePage, current.generation == generation else { return }
    activePage = nil
    current.timeout?.cancel()
    let session = current.session
    detach(session)
    let reply = current.result
    current.result = nil
    session.close()
    if let reply {
      let code: String
      switch failure {
      case .denied:
        code = "denied"
      case .unavailable:
        code = "unsupported"
      case .hostError:
        code = "hostError"
      }
      reply(FlutterError(code: code, message: nil, details: nil))
    }
  }

  private func pageTimedOut(generation: Int) {
    guard let current = activePage, current.generation == generation,
          let reply = current.result else { return }
    activePage = nil
    current.result = nil
    current.timeout?.cancel()
    let session = current.session
    detach(session)
    session.close()
    reply(FlutterError(code: "timeout", message: nil, details: nil))
  }

  private func detach(_ session: ActivityWebSessionHandle) {
    session.onReady = nil
    session.onClosed = nil
    session.onFailed = nil
  }

  private func closeActivePageForNewGeneration() {
    guard let current = activePage else { return }
    activePage = nil
    current.timeout?.cancel()
    let session = current.session
    detach(session)
    let reply = current.result
    current.result = nil
    session.close()
    if let reply {
      reply(FlutterError(code: "cancelled", message: nil, details: nil))
    }
  }
}
