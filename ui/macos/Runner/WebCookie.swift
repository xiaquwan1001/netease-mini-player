import Foundation
import WebKit

/// 单条 cookie 投影记录（跨 Store 抽象，不直接暴露 WebKit 类型）。
struct WebCookieRecord: Equatable {
  let name: String
  let value: String
  let domain: String
  let path: String
  let secure: Bool
  let httpOnly: Bool
}

/// 受控官方 cookie 存储抽象：生产实现包装活动页专用的非持久化
/// `WKHTTPCookieStore`，测试注入内存替身。所有回调都必须在主线程触发。
@MainActor
protocol WebCookieStore: AnyObject {
  var isAvailable: Bool { get }
  func allCookies(completion: @escaping @MainActor ([WebCookieRecord]) -> Void)
  func setCookie(
    _ cookie: WebCookieRecord,
    completion: @escaping @MainActor (Bool) -> Void
  )
  func deleteCookies(
    names: Set<String>,
    domains: Set<String>,
    completion: @escaping @MainActor (Bool) -> Void
  )
}

/// 纯策略：与 Android `CookieProjector` / `LoginCookiePolicy` 同口径。
/// 只删登录凭据，保留设备指纹与 remember-me；不记录任何 cookie 值。
enum WebCookiePolicy {
  static let reportHost = "sg.music.163.com"
  static let injectionDomain = ".music.163.com"
  static let loginKeys: Set<String> = [
    "MUSIC_U", "MUSIC_A", "__csrf", "JSESSIONID-WYYY",
  ]
  /// 受控官方域：`sg.music.163.com` / `music.163.com` / `163.com`，
  /// 同时覆盖 host-only 与 `.domain` 两种 cookie。
  static let controlledDomains: Set<String> = [
    "sg.music.163.com", "music.163.com", "163.com",
  ]

  static func normalizedDomain(_ domain: String) -> String {
    domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
      .lowercased()
  }

  static func isControlledDomain(_ domain: String) -> Bool {
    controlledDomains.contains(normalizedDomain(domain))
  }

  /// 判断一条 cookie 是否会随请求发送到 `host`。
  /// 前导点表示域 cookie（匹配子域），否则按 host-only 精确匹配。
  static func matchesHost(_ cookieDomain: String, host: String) -> Bool {
    let normalizedHost = host.lowercased()
    let raw = cookieDomain.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if raw.hasPrefix(".") {
      let suffix = normalizedDomain(raw)
      guard !suffix.isEmpty else { return false }
      return normalizedHost == suffix || normalizedHost.hasSuffix("." + suffix)
    }
    return raw == normalizedHost
  }

  /// 把 Rust 会话串解析成有效 `key=value`；值里的 `=` 原样保留，
  /// 拒绝控制字符与嵌入分隔符（避免 cookie 头/Set-Cookie 注入）。
  static func injectionPairs(_ raw: String?) -> [(name: String, value: String)] {
    guard let raw, !raw.isEmpty else { return [] }
    var pairs: [(name: String, value: String)] = []
    for piece in raw.split(separator: ";", omittingEmptySubsequences: true) {
      let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let eq = trimmed.firstIndex(of: "=") else { continue }
      let name = String(trimmed[..<eq])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let value = String(trimmed[trimmed.index(after: eq)...])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !value.isEmpty,
        !name.contains("="), !name.contains(";"), !name.contains(" "),
        name.rangeOfCharacter(from: .controlCharacters) == nil,
        value.rangeOfCharacter(from: .controlCharacters) == nil
      else { continue }
      pairs.append((name, value))
    }
    return pairs
  }

  /// 输入串里唯一的 `MUSIC_U` 值；缺失、多个不同值或非法格式均视为不唯一。
  static func singleMusicUser(_ raw: String?) -> String? {
    let values = injectionPairs(raw).filter { $0.name == "MUSIC_U" }
      .map { $0.value }
    let unique = Set(values)
    guard unique.count == 1, let only = values.first else { return nil }
    return only
  }

  static func projectedCookie(name: String, value: String) -> WebCookieRecord {
    WebCookieRecord(
      name: name, value: value, domain: injectionDomain, path: "/",
      secure: true, httpOnly: name == "MUSIC_U")
  }

  /// 能在指定域读到（且未过期，读取方已过滤）的 `MUSIC_U` 值集合。
  static func visibleMusicUsers(
    from cookies: [WebCookieRecord], host: String
  ) -> Set<String> {
    Set(
      cookies.filter {
        $0.name == "MUSIC_U" && !$0.value.isEmpty
          && matchesHost($0.domain, host: host)
      }.map { $0.value }
    )
  }
}

/// 投影协调器：清受控官方域登录键 → 逐条注入 Rust 会话 →
/// `requireLogin` 时确认实际活动域只能读到输入的唯一 `MUSIC_U`。
/// 不打印/记录 cookie 或账户信息。
@MainActor
final class AccountCookieProjector {
  private let store: WebCookieStore

  init(store: WebCookieStore) {
    self.store = store
  }

  var isAvailable: Bool { store.isAvailable }

  func project(
    activeCookie: String?,
    requireLogin: Bool,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    guard store.isAvailable else {
      completion(false)
      return
    }
    store.deleteCookies(
      names: WebCookiePolicy.loginKeys,
      domains: WebCookiePolicy.controlledDomains
    ) { [weak self] deleted in
      guard let self else { return }
      guard deleted else {
        self.finish(false, completion)
        return
      }
      let pairs = WebCookiePolicy.injectionPairs(activeCookie)
      self.write(pairs, index: 0) { [weak self] wrote in
        guard let self else { return }
        guard wrote else {
          self.finish(false, completion)
          return
        }
        guard requireLogin else {
          self.finish(true, completion)
          return
        }
        guard let expected = WebCookiePolicy.singleMusicUser(activeCookie) else {
          self.finish(false, completion)
          return
        }
        self.store.allCookies { [weak self] cookies in
          guard let self else { return }
          let visible = WebCookiePolicy.visibleMusicUsers(
            from: cookies, host: WebCookiePolicy.reportHost)
          self.finish(visible == [expected], completion)
        }
      }
    }
  }

  private func write(
    _ pairs: [(name: String, value: String)],
    index: Int,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    guard index < pairs.count else {
      completion(true)
      return
    }
    let pair = pairs[index]
    let record = WebCookiePolicy.projectedCookie(
      name: pair.name, value: pair.value)
    store.setCookie(record) { [weak self] ok in
      guard let self else { return }
      guard ok else {
        completion(false)
        return
      }
      self.write(pairs, index: index + 1, completion: completion)
    }
  }

  private func finish(
    _ value: Bool, _ completion: @escaping @MainActor (Bool) -> Void
  ) {
    completion(value)
  }
}

/// 生产实现：活动页专用非持久化 `WKWebsiteDataStore` 的 `WKHTTPCookieStore`。
/// 不落盘、不写日志；读取含 HttpOnly cookie（`document.cookie` 读不到）。
@MainActor
final class WKCookieStore: WebCookieStore {
  private let dataStore: WKWebsiteDataStore

  init(dataStore: WKWebsiteDataStore) {
    self.dataStore = dataStore
  }

  var isAvailable: Bool {
    NSClassFromString("WKWebView") != nil
      && NSClassFromString("WKWebsiteDataStore") != nil
  }

  func allCookies(
    completion: @escaping @MainActor ([WebCookieRecord]) -> Void
  ) {
    guard isAvailable else {
      Task { @MainActor in completion([]) }
      return
    }
    dataStore.httpCookieStore.getAllCookies { cookies in
      let now = Date()
      let records: [WebCookieRecord] = cookies.compactMap { cookie in
        if let expires = cookie.expiresDate, expires <= now { return nil }
        return WebCookieRecord(
          name: cookie.name, value: cookie.value, domain: cookie.domain,
          path: cookie.path, secure: cookie.isSecure,
          httpOnly: cookie.isHTTPOnly)
      }
      Task { @MainActor in completion(records) }
    }
  }

  func setCookie(
    _ cookie: WebCookieRecord,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    guard isAvailable, let httpCookie = Self.httpCookie(cookie) else {
      completion(false)
      return
    }
    dataStore.httpCookieStore.setCookie(httpCookie) {
      Task { @MainActor in completion(true) }
    }
  }

  func deleteCookies(
    names: Set<String>,
    domains: Set<String>,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    guard isAvailable else {
      completion(false)
      return
    }
    let cookieStore = dataStore.httpCookieStore
    cookieStore.getAllCookies { cookies in
      let targets = cookies.filter {
        names.contains($0.name)
          && domains.contains(WebCookiePolicy.normalizedDomain($0.domain))
      }
      guard !targets.isEmpty else {
        Task { @MainActor in completion(true) }
        return
      }
      let group = DispatchGroup()
      for cookie in targets {
        group.enter()
        cookieStore.delete(cookie) { group.leave() }
      }
      group.notify(queue: .main) {
        Task { @MainActor in completion(true) }
      }
    }
  }

  private static func httpCookie(_ record: WebCookieRecord) -> HTTPCookie? {
    var properties: [HTTPCookiePropertyKey: Any] = [
      .name: record.name,
      .value: record.value,
      .domain: record.domain,
      .path: record.path,
      .secure: record.secure ? "TRUE" : "FALSE",
      .expires: Date().addingTimeInterval(60 * 60 * 24 * 30),
    ]
    if record.httpOnly {
      properties[HTTPCookiePropertyKey(rawValue: "HttpOnly")] = "TRUE"
    }
    return HTTPCookie(properties: properties)
  }
}
