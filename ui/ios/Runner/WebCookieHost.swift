import Foundation
import WebKit

/// 活动页与 cookie 投影共用的受控 WebKit 数据仓。
///
/// 懒创建 `nonPersistent()`：不在注册通道/探测时初始化 WebKit，也不把活动页
/// 账号状态写进登录页或持久存储；进程内多次投影复用同一实例。
@MainActor
final class ActivityDataStoreProvider {
  private var dataStore: WKWebsiteDataStore?

  func resolve() -> WKWebsiteDataStore {
    if let dataStore { return dataStore }
    let created = WKWebsiteDataStore.nonPersistent()
    dataStore = created
    return created
  }
}

/// 真实 WKHTTPCookieStore 适配；只做最小读写，不打印任何 cookie。
@MainActor
final class WKWebCookieStore: WebCookieStoreHandle {
  private let provider: ActivityDataStoreProvider
  private var cookieStore: WKHTTPCookieStore?

  static func isAvailable() -> Bool {
    NSClassFromString("WKWebView") != nil
  }

  init(provider: ActivityDataStoreProvider) {
    self.provider = provider
  }

  func loadCookies() async -> [WebCookieRecord] {
    let store = resolveStore()
    return await withCheckedContinuation { continuation in
      store.getAllCookies { cookies in
        continuation.resume(returning: cookies.map(Self.record(from:)))
      }
    }
  }

  func storeCookie(_ cookie: WebCookieRecord) async {
    guard let httpCookie = Self.httpCookie(from: cookie) else { return }
    let store = resolveStore()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      store.setCookie(httpCookie) {
        continuation.resume(returning: ())
      }
    }
  }

  func removeCookie(_ cookie: WebCookieRecord) async {
    guard let httpCookie = Self.httpCookie(from: cookie) else { return }
    let store = resolveStore()
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      store.delete(httpCookie) {
        continuation.resume(returning: ())
      }
    }
  }

  private func resolveStore() -> WKHTTPCookieStore {
    if let cookieStore { return cookieStore }
    let store = provider.resolve().httpCookieStore
    cookieStore = store
    return store
  }

  private static func record(from cookie: HTTPCookie) -> WebCookieRecord {
    WebCookieRecord(
      name: cookie.name,
      value: cookie.value,
      domain: cookie.domain,
      path: cookie.path,
      isSecure: cookie.isSecure,
      isHTTPOnly: cookie.isHTTPOnly,
      expiresAt: cookie.expiresDate
    )
  }

  private static func httpCookie(from cookie: WebCookieRecord) -> HTTPCookie? {
    var properties: [HTTPCookiePropertyKey: Any] = [
      .name: cookie.name,
      .value: cookie.value,
      .domain: cookie.domain,
      .path: cookie.path.isEmpty ? "/" : cookie.path,
      .secure: cookie.isSecure ? "TRUE" : "FALSE",
    ]
    if let expiresAt = cookie.expiresAt {
      properties[.expires] = expiresAt
    }
    return HTTPCookie(properties: properties)
  }
}
