import Flutter
import Foundation

/// 网页登录流程里从原生 cookie store 读出的最小事实。
///
/// 只携带官方域 cookie；HttpOnly 的 MUSIC_U 也能从 WKHTTPCookieStore 读到。
struct AuthCookie: Equatable {
  let name: String
  let value: String
  let domain: String
  let isHTTPOnly: Bool
  let isSecure: Bool
}

enum AuthWebFailure: Equatable {
  case denied
  case unavailable
  case hostError
}

/// ncm/auth.loginWeb 的受控域与 cookie 口径（纯逻辑，可合成测试）。
enum AuthWebViewPolicy {
  /// 与桌面/Linux 登录页同口径：官方移动授权页。
  static let loginURL = URL(string: "https://music.163.com/m/login")!

  /// 只允许受控官方登录域；拒绝跨域、非 HTTPS、带凭据或非默认端口。
  static let allowedHosts: Set<String> = [
    "music.163.com",
    "y.music.163.com",
  ]

  /// 只接收这些官方域的 cookie；MUSIC_U 可能落在 .music.163.com 或 .163.com。
  static let allowedCookieDomains: Set<String> = [
    "music.163.com",
    "y.music.163.com",
    "163.com",
  ]

  /// 打开登录页前清掉的登录键（保留设备指纹与 remember-me，见 Android LoginCookiePolicy）。
  static let loginCookieKeys: Set<String> = [
    "MUSIC_U",
    "MUSIC_A",
    "__csrf",
    "JSESSIONID-WYYY",
  ]

  static func isAllowedNavigation(_ url: URL) -> Bool {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "https",
          parts.user == nil,
          parts.password == nil,
          let host = parts.host?.lowercased(),
          allowedHosts.contains(host),
          parts.port == nil || parts.port == 443 else {
      return false
    }
    return true
  }

  static func isAllowedCookieDomain(_ domain: String) -> Bool {
    let normalized = domain
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
    return !normalized.isEmpty && allowedCookieDomains.contains(normalized)
  }

  static func shouldClearLoginCookie(name: String) -> Bool {
    loginCookieKeys.contains(name)
  }

  /// 只把官方域、非空、无控制字符的 cookie 拼成字符串；不包含任何账户资料。
  static func cookieHeader(from cookies: [AuthCookie]) -> String? {
    var seen = Set<String>()
    var pairs: [String] = []
    for cookie in cookies {
      let name = cookie.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let value = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !value.isEmpty,
            isAllowedCookieDomain(cookie.domain),
            !name.contains(";"), !name.contains("="), !value.contains(";"),
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            value.rangeOfCharacter(from: .controlCharacters) == nil else {
        continue
      }
      let pair = "\(name)=\(value)"
      if seen.insert(pair).inserted {
        pairs.append(pair)
      }
    }
    return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
  }

  static func containsMusicU(_ header: String?) -> Bool {
    guard let header else { return false }
    for piece in header.split(separator: ";") {
      let pair = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
      guard pair.hasPrefix("MUSIC_U=") else { continue }
      let value = pair.dropFirst("MUSIC_U=".count)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty { return true }
    }
    return false
  }
}

@MainActor
struct AuthWebTimeout {
  let cancel: () -> Void
}

@MainActor
protocol AuthWebSessionHandle: AnyObject {
  var onAuthorized: (([AuthCookie]) -> Void)? { get set }
  var onClosed: (() -> Void)? { get set }
  var onFailed: ((AuthWebFailure) -> Void)? { get set }
  func start()
  func close()
}

/// ncm/auth v1 的 iOS 登录宿主：只承载受控官方登录页与授权回执。
///
/// - `probe({capability})` 只声明 `loginWeb`，且只在 WebView 可用时声明；
/// - `loginWeb` 成功只返回 cookie 字符串，不返回/记录任何账户资料；
/// - 关闭/取消/超时/失败/跨域拒绝都只完成一次回调；
/// - 旧会话（取消、超时、被后续登录取代）的迟到回执按代次丢弃。
@MainActor
final class AuthWebViewBridge {
  typealias SessionFactory = @MainActor (URL) -> AuthWebSessionHandle?
  typealias TimeoutScheduler = @MainActor (
    _ delay: TimeInterval,
    _ fire: @escaping @MainActor () -> Void
  ) -> AuthWebTimeout

  @MainActor
  private final class ActiveLogin {
    let generation: Int
    let result: FlutterResult
    let session: AuthWebSessionHandle
    var timeout: AuthWebTimeout?

    init(generation: Int, result: @escaping FlutterResult, session: AuthWebSessionHandle) {
      self.generation = generation
      self.result = result
      self.session = session
    }
  }

  static let system = AuthWebViewBridge(
    available: { WKAuthWebSession.isAvailable() },
    makeSession: { url in WKAuthWebSession.make(url: url) },
    timeout: 180,
    scheduleTimeout: AuthWebViewBridge.systemTimeout
  )

  private let available: @MainActor () -> Bool
  private let makeSession: SessionFactory
  private let timeout: TimeInterval
  private let scheduleTimeout: TimeoutScheduler
  private var active: ActiveLogin?
  private var generation = 0

  init(
    available: @escaping @MainActor () -> Bool,
    makeSession: @escaping SessionFactory,
    timeout: TimeInterval,
    scheduleTimeout: @escaping TimeoutScheduler
  ) {
    self.available = available
    self.makeSession = makeSession
    self.timeout = timeout
    self.scheduleTimeout = scheduleTimeout
  }

  static func systemTimeout(
    delay: TimeInterval,
    fire: @escaping @MainActor () -> Void
  ) -> AuthWebTimeout {
    let item = DispatchWorkItem {
      Task { @MainActor in fire() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    return AuthWebTimeout { item.cancel() }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "probe":
      result(probeReply(call.arguments))
    case "loginWeb":
      loginWeb(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// 解绑引擎/重建通道时关闭仍打开的登录页，并只完成一次取消回执。
  func cancelActive() {
    guard let current = active else { return }
    complete(current.generation) { result in
      result(FlutterError(code: "cancelled", message: nil, details: nil))
    }
  }

  private func probeReply(_ arguments: Any?) -> [String: Any] {
    guard let map = arguments as? [String: Any],
          map.count == 1,
          let capability = map["capability"] as? String else {
      return ["protocolVersion": 1, "supported": false]
    }
    let supported = capability == "loginWeb" && available()
    return ["protocolVersion": 1, "supported": supported]
  }

  private func loginWeb(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    // Dart 在 Apple 只传 null；不接受 URL/title 等额外输入，避免改写受控入口。
    guard call.arguments == nil else {
      result(FlutterError(code: "denied", message: nil, details: nil))
      return
    }
    guard available() else {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
      return
    }
    guard active == nil else {
      result(FlutterError(code: "not_ready", message: nil, details: nil))
      return
    }
    let url = AuthWebViewPolicy.loginURL
    guard let session = makeSession(url) else {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
      return
    }

    generation &+= 1
    let expected = generation
    let current = ActiveLogin(generation: expected, result: result, session: session)
    active = current
    session.onAuthorized = { [weak self] cookies in
      self?.authorized(generation: expected, cookies: cookies)
    }
    session.onClosed = { [weak self] in
      self?.cancelled(generation: expected)
    }
    session.onFailed = { [weak self] failure in
      self?.failed(generation: expected, failure: failure)
    }
    current.timeout = scheduleTimeout(timeout) { [weak self] in
      self?.timedOut(generation: expected)
    }
    session.start()
  }

  private func authorized(generation: Int, cookies: [AuthCookie]) {
    guard let current = active, current.generation == generation else { return }
    guard let header = AuthWebViewPolicy.cookieHeader(from: cookies),
          AuthWebViewPolicy.containsMusicU(header) else {
      // 还没有 HttpOnly MUSIC_U：不当作成功，继续等下一次轮询。
      return
    }
    complete(generation) { result in result(header) }
  }

  private func cancelled(generation: Int) {
    complete(generation) { result in
      result(FlutterError(code: "cancelled", message: nil, details: nil))
    }
  }

  private func timedOut(generation: Int) {
    complete(generation) { result in
      result(FlutterError(code: "timeout", message: nil, details: nil))
    }
  }

  private func failed(generation: Int, failure: AuthWebFailure) {
    let code: String
    switch failure {
    case .denied:
      code = "denied"
    case .unavailable:
      code = "unsupported"
    case .hostError:
      code = "hostError"
    }
    complete(generation) { result in
      result(FlutterError(code: code, message: nil, details: nil))
    }
  }

  /// 一次性收尾：先摘掉 active 与全部回调，再关闭会话并回执，迟到事件自然丢弃。
  private func complete(_ generation: Int, reply: (FlutterResult) -> Void) {
    guard let current = active, current.generation == generation else { return }
    active = nil
    current.timeout?.cancel()
    let session = current.session
    session.onAuthorized = nil
    session.onClosed = nil
    session.onFailed = nil
    session.close()
    reply(current.result)
  }
}
