import Foundation

/// 投影到 WebView cookie store 的最小 cookie 事实。
///
/// 纯值类型，便于用合成 store 测试：不携带/打印任何账户资料。
struct WebCookieRecord: Equatable {
  let name: String
  let value: String
  let domain: String
  let path: String
  let isSecure: Bool
  let isHTTPOnly: Bool
  let expiresAt: Date?
}

/// 受控官方 cookie store 抽象；真实实现见 `WKWebCookieStore`。
@MainActor
protocol WebCookieStoreHandle: AnyObject {
  func loadCookies() async -> [WebCookieRecord]
  func storeCookie(_ cookie: WebCookieRecord) async
  func removeCookie(_ cookie: WebCookieRecord) async
}

/// ncm/auth.projectCookies 的受控域与清理口径（与 Android CookieProjector 对齐）。
enum WebCookiePolicy {
  /// 官方年度报告活动入口（与 Dart kAnnualReportUrl 完全一致）。
  static let activityURL = URL(
    string: "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt")!

  /// 投影目标：`.music.163.com` 覆盖活动域 sg.music.163.com 与官方父域。
  static let injectedDomain = ".music.163.com"

  /// 只清受控官方域的登录键；host-only 与 `.domain` 都按规范化域名匹配。
  static let controlledOfficialDomain = "163.com"

  /// 登录键与 AuthWebViewPolicy 共用一份；设备指纹/remember-me 不在其中。
  static func shouldClear(_ cookie: WebCookieRecord) -> Bool {
    AuthWebViewPolicy.shouldClearLoginCookie(
      name: cookie.name.trimmingCharacters(in: .whitespacesAndNewlines))
      && isControlledOfficialDomain(cookie.domain)
  }

  static func normalizedDomain(_ domain: String) -> String {
    domain
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .trimmingCharacters(in: CharacterSet(charactersIn: "."))
  }

  /// 163.com 及其子域（sg.music.163.com / music.163.com / y.music.163.com）
  /// 一律视作受控官方域；evil163.com / not163.com 不命中。
  static func isControlledOfficialDomain(_ domain: String) -> Bool {
    let normalized = normalizedDomain(domain)
    guard !normalized.isEmpty else { return false }
    return normalized == controlledOfficialDomain
      || normalized.hasSuffix("." + controlledOfficialDomain)
  }

  /// 把 Rust cookie 串解析为 key/value；值里的 `=` 原样保留。
  /// 去空白、空键、空值以及带控制字符的畸形项，不记录原始内容。
  static func injectionPairs(from raw: String?) -> [(name: String, value: String)] {
    guard let raw, !raw.isEmpty else { return [] }
    var pairs: [(name: String, value: String)] = []
    for piece in raw.split(separator: ";", omittingEmptySubsequences: true) {
      let trimmed = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let separator = trimmed.firstIndex(of: "=") else { continue }
      let name = String(trimmed[..<separator])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let valueStart = trimmed.index(after: separator)
      let value = String(trimmed[valueStart...])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !value.isEmpty,
            !name.contains(";"), !name.contains("="),
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            value.rangeOfCharacter(from: .controlCharacters) == nil else {
        continue
      }
      pairs.append((name: name, value: value))
    }
    return pairs
  }

  static func injectedCookie(name: String, value: String) -> WebCookieRecord {
    WebCookieRecord(
      name: name,
      value: value,
      domain: injectedDomain,
      path: "/",
      isSecure: true,
      isHTTPOnly: false,
      expiresAt: nil
    )
  }

  /// 输入 Rust cookie 串里的 MUSIC_U 唯一值集合；不唯一即不能作为已登录投影。
  static func musicUValues(from raw: String?) -> Set<String> {
    Set(injectionPairs(from: raw).filter { $0.name == "MUSIC_U" }.map { $0.value })
  }

  /// 模拟网页实际发送口径：只校验域/路径/HTTPS/过期，不因 HttpOnly 过滤。
  static func readableMusicU(
    from cookies: [WebCookieRecord],
    for url: URL,
    now: Date = Date()
  ) -> Set<String> {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let host = parts.host?.lowercased(),
          parts.scheme?.lowercased() == "https" else {
      return []
    }
    let requestPath = parts.path.isEmpty ? "/" : parts.path
    var values = Set<String>()
    for cookie in cookies where cookie.name == "MUSIC_U" {
      if let expiresAt = cookie.expiresAt, expiresAt <= now { continue }
      guard domainMatches(cookieDomain: cookie.domain, host: host),
            pathMatches(cookiePath: cookie.path, requestPath: requestPath) else {
        continue
      }
      if cookie.isSecure && parts.scheme?.lowercased() != "https" { continue }
      if !cookie.value.isEmpty { values.insert(cookie.value) }
    }
    return values
  }

  private static func domainMatches(cookieDomain: String, host: String) -> Bool {
    let raw = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if raw.hasPrefix(".") {
      let domain = String(raw.dropFirst())
      guard !domain.isEmpty else { return false }
      return host == domain || host.hasSuffix("." + domain)
    }
    return host == raw
  }

  private static func pathMatches(cookiePath: String, requestPath: String) -> Bool {
    let path = cookiePath.isEmpty ? "/" : cookiePath
    if path == "/" { return true }
    if requestPath == path { return true }
    let prefix = path.hasSuffix("/") ? path : path + "/"
    return requestPath.hasPrefix(prefix)
  }
}

/// ncm/auth.projectCookies 的纯算法：先清登录键 → 逐条注入 Rust 会话 → 可选核对。
@MainActor
struct WebCookieProjector {
  let store: WebCookieStoreHandle
  let isCurrent: @MainActor () -> Bool

  init(store: WebCookieStoreHandle, isCurrent: @escaping @MainActor () -> Bool) {
    self.store = store
    self.isCurrent = isCurrent
  }

  func run(cookie: String?, requireLogin: Bool) async -> Bool {
    let existing = await store.loadCookies()
    guard isCurrent() else { return false }
    for record in existing where WebCookiePolicy.shouldClear(record) {
      guard isCurrent() else { return false }
      await store.removeCookie(record)
    }
    guard isCurrent() else { return false }

    if let cookie, !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      for pair in WebCookiePolicy.injectionPairs(from: cookie) {
        guard isCurrent() else { return false }
        await store.storeCookie(
          WebCookiePolicy.injectedCookie(name: pair.name, value: pair.value))
      }
    }
    guard isCurrent() else { return false }
    if !requireLogin { return true }

    // 必须确认实际活动域能读到与输入唯一一致的 MUSIC_U；不能把匿名页当成成功。
    let expected = WebCookiePolicy.musicUValues(from: cookie)
    guard expected.count == 1 else { return false }
    let stored = await store.loadCookies()
    guard isCurrent() else { return false }
    let actual = WebCookiePolicy.readableMusicU(from: stored, for: WebCookiePolicy.activityURL)
    return actual == expected
  }
}
