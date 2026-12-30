import Foundation
import UIKit
import WebKit

/// iOS 的真实 WKWebView 登录宿主。
///
/// - 只加载受控官方 HTTPS 登录页；导航到其他域一律取消并结束本次登录；
/// - 使用 WKHTTPCookieStore 读取 MUSIC_U（含 HttpOnly），只把官方域 cookie 交给桥；
/// - 打开前只清登录键，保留设备指纹与 remember-me（与 Android 口径一致）；
/// - 不打印/持久化 cookie 或账户信息，也不接受自签名证书。
@MainActor
final class WKAuthWebSession: NSObject, AuthWebSessionHandle, WKNavigationDelegate,
  UIAdaptivePresentationControllerDelegate
{
  var onAuthorized: (([AuthCookie]) -> Void)?
  var onClosed: (() -> Void)?
  var onFailed: ((AuthWebFailure) -> Void)?

  private let url: URL
  private weak var presenter: UIViewController?
  private var webView: WKWebView?
  private var presentedController: UIViewController?
  private var pollTimer: Timer?
  private var finished = false
  private var checkInFlight = false

  /// 探测不创建 WebView，只确认 WebKit 与当前窗口宿主都存在。
  static func isAvailable() -> Bool {
    NSClassFromString("WKWebView") != nil && topPresenter() != nil
  }

  /// WebView/窗口宿主不可构造时返回 nil，由桥回 unsupported，保留扫码/导入降级。
  static func make(url: URL) -> WKAuthWebSession? {
    guard AuthWebViewPolicy.isAllowedNavigation(url),
          let presenter = topPresenter() else {
      return nil
    }
    return WKAuthWebSession(url: url, presenter: presenter)
  }

  private static func topPresenter() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
    guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
      return nil
    }
    var controller = window.rootViewController
    while let next = controller?.presentedViewController {
      controller = next
    }
    return controller
  }

  private static func makeConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    if #available(iOS 17.0, *) {
      // 尽量不把登录态留在 WebKit 持久存储；iOS 15/16 退化为 default 并在收尾时清理。
      configuration.websiteDataStore = .nonPersistent()
    } else {
      configuration.websiteDataStore = .default()
    }
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    return configuration
  }

  private init(url: URL, presenter: UIViewController) {
    self.url = url
    self.presenter = presenter
    self.webView = WKWebView(frame: .zero, configuration: Self.makeConfiguration())
    super.init()
    self.webView?.navigationDelegate = self
  }

  func start() {
    guard !finished, let webView else { return }
    let store = webView.configuration.websiteDataStore.httpCookieStore
    store.getAllCookies { [weak self] cookies in
      Task { @MainActor in
        guard let self, !self.finished else { return }
        let loginCookies = cookies.filter {
          AuthWebViewPolicy.shouldClearLoginCookie(name: $0.name)
            && AuthWebViewPolicy.isAllowedCookieDomain($0.domain)
        }
        self.delete(loginCookies, at: 0, store: store) { [weak self] in
          self?.beginLoading()
        }
      }
    }
  }

  func close() {
    guard !finished else { return }
    finished = true
    cleanup()
  }

  private func delete(
    _ cookies: [HTTPCookie],
    at index: Int,
    store: WKHTTPCookieStore,
    done: @escaping @MainActor () -> Void
  ) {
    guard index < cookies.count else {
      done()
      return
    }
    store.delete(cookies[index]) { [weak self] in
      Task { @MainActor in
        guard let self, !self.finished else { return }
        self.delete(cookies, at: index + 1, store: store, done: done)
      }
    }
  }

  private func beginLoading() {
    guard !finished, let webView else { return }
    presentWebView()
    _ = webView.load(URLRequest(url: url))
    startPolling()
  }

  private func presentWebView() {
    guard presentedController == nil, let presenter, let webView else { return }
    let controller = UIViewController()
    controller.view.backgroundColor = .systemBackground
    webView.translatesAutoresizingMaskIntoConstraints = false
    controller.view.addSubview(webView)
    NSLayoutConstraint.activate([
      webView.leadingAnchor.constraint(
        equalTo: controller.view.safeAreaLayoutGuide.leadingAnchor),
      webView.trailingAnchor.constraint(
        equalTo: controller.view.safeAreaLayoutGuide.trailingAnchor),
      webView.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
      webView.bottomAnchor.constraint(
        equalTo: controller.view.safeAreaLayoutGuide.bottomAnchor),
    ])
    controller.navigationItem.title = "登录网易云音乐"
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
    let nav = UINavigationController(rootViewController: controller)
    nav.modalPresentationStyle = .pageSheet
    presentedController = nav
    presenter.present(nav, animated: true)
    nav.presentationController?.delegate = self
  }

  private func cleanup() {
    stopPolling()
    webView?.stopLoading()
    webView?.navigationDelegate = nil
    clearLoginCookiesOnExit()
    guard let controller = presentedController else { return }
    presentedController = nil
    controller.presentationController?.delegate = nil
    controller.dismiss(animated: true)
  }

  /// iOS 15/16 没有 nonPersistent store：收尾时再把登录键清掉，不留下账号状态。
  private func clearLoginCookiesOnExit() {
    guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
    store.getAllCookies { cookies in
      for cookie in cookies where
        AuthWebViewPolicy.shouldClearLoginCookie(name: cookie.name)
          && AuthWebViewPolicy.isAllowedCookieDomain(cookie.domain)
      {
        store.delete(cookie, completionHandler: nil)
      }
    }
  }

  @objc private func closeTapped() {
    userCancelled()
  }

  private func userCancelled() {
    guard !finished else { return }
    finished = true
    cleanup()
    onClosed?()
  }

  private func fail(_ failure: AuthWebFailure) {
    guard !finished else { return }
    finished = true
    cleanup()
    onFailed?(failure)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    userCancelled()
  }

  private func startPolling() {
    stopPolling()
    let timer = Timer(
      timeInterval: 1.5,
      target: self,
      selector: #selector(pollFired),
      userInfo: nil,
      repeats: true
    )
    RunLoop.main.add(timer, forMode: .common)
    pollTimer = timer
  }

  private func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  @objc private func pollFired() {
    checkCookies()
  }

  private func checkCookies() {
    guard !finished, !checkInFlight, let webView else { return }
    checkInFlight = true
    let store = webView.configuration.websiteDataStore.httpCookieStore
    store.getAllCookies { [weak self] cookies in
      Task { @MainActor in
        guard let self, !self.finished else { return }
        self.checkInFlight = false
        let mapped = cookies.map {
          AuthCookie(
            name: $0.name,
            value: $0.value,
            domain: $0.domain,
            isHTTPOnly: $0.isHTTPOnly,
            isSecure: $0.isSecure
          )
        }
        let header = AuthWebViewPolicy.cookieHeader(from: mapped)
        guard AuthWebViewPolicy.containsMusicU(header) else { return }
        self.finished = true
        self.cleanup()
        self.onAuthorized?(mapped)
      }
    }
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard !finished else {
      decisionHandler(.cancel)
      return
    }
    let allowed = navigationAction.request.url.map(AuthWebViewPolicy.isAllowedNavigation) ?? false
    if allowed, navigationAction.targetFrame != nil {
      decisionHandler(.allow)
      return
    }
    decisionHandler(.cancel)
    if navigationAction.targetFrame?.isMainFrame ?? true {
      fail(.denied)
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    checkCookies()
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    handleNavigationError(error)
  }

  func webView(
    _ webView: WKWebView,
    didFail navigation: WKNavigation!,
    withError error: Error
  ) {
    handleNavigationError(error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    fail(.hostError)
  }

  private func handleNavigationError(_ error: Error) {
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      return
    }
    fail(.hostError)
  }
}
