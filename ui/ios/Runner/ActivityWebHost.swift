import Foundation
import UIKit
import WebKit

/// iOS 的真实 WKWebView 活动页宿主（只承载官方年度报告入口）。
///
/// - 模态呈现 + 关闭按钮；桌面客户端 UA + 文档起点注入隐藏 iframe jsbridge；
/// - 只允许受控官方 HTTPS 顶层导航，跨域/非 HTTPS/弹窗一律取消，绝不外跳；
/// - 不接受自签名证书（系统默认信任评估），不记录 cookie/账户信息；
/// - 页面 cookie 来自与 projectCookies 共用的受控数据仓。
@MainActor
final class WKActivityWebSession: NSObject, ActivityWebSessionHandle, WKNavigationDelegate,
  WKUIDelegate, UIAdaptivePresentationControllerDelegate
{
  var onReady: (() -> Void)?
  var onClosed: (() -> Void)?
  var onFailed: ((ActivityWebFailure) -> Void)?

  private let url: URL
  private weak var presenter: UIViewController?
  private var webView: WKWebView?
  private var presentedController: UIViewController?
  private var finished = false
  private var readySent = false

  static func isAvailable() -> Bool {
    NSClassFromString("WKWebView") != nil && topPresenter() != nil
  }

  static func make(url: URL, dataStore: WKWebsiteDataStore) -> WKActivityWebSession? {
    guard ActivityWebPolicy.isAllowedTopLevelNavigation(url),
          let presenter = topPresenter() else {
      return nil
    }
    return WKActivityWebSession(url: url, presenter: presenter, dataStore: dataStore)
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

  private static func makeConfiguration(dataStore: WKWebsiteDataStore) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let script = WKUserScript(
      source: ActivityWebPolicy.reportBridgeScript,
      injectionTime: .atDocumentStart,
      forMainFrameOnly: true
    )
    configuration.userContentController.addUserScript(script)
    return configuration
  }

  private init(url: URL, presenter: UIViewController, dataStore: WKWebsiteDataStore) {
    self.url = url
    self.presenter = presenter
    let configuration = Self.makeConfiguration(dataStore: dataStore)
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.customUserAgent = ActivityWebPolicy.desktopUserAgent
    self.webView = view
    super.init()
    view.navigationDelegate = self
    view.uiDelegate = self
  }

  func start() {
    guard !finished, let webView else { return }
    presentWebView()
    _ = webView.load(URLRequest(url: url))
  }

  func close() {
    guard !finished else { return }
    finished = true
    cleanup()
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
    controller.navigationItem.title = "年度听歌报告"
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: "关闭", style: .plain, target: self, action: #selector(closeTapped))
    let nav = UINavigationController(rootViewController: controller)
    nav.modalPresentationStyle = .pageSheet
    presentedController = nav
    presenter.present(nav, animated: true)
    nav.presentationController?.delegate = self
  }

  private func cleanup() {
    webView?.stopLoading()
    webView?.navigationDelegate = nil
    webView?.uiDelegate = nil
    guard let controller = presentedController else { return }
    presentedController = nil
    controller.presentationController?.delegate = nil
    controller.dismiss(animated: true)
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

  private func fail(_ failure: ActivityWebFailure) {
    guard !finished else { return }
    finished = true
    cleanup()
    onFailed?(failure)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    userCancelled()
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
    guard let targetFrame = navigationAction.targetFrame else {
      // window.open / target=_blank 等弹窗一律拒绝，不交系统浏览器。
      decisionHandler(.cancel)
      return
    }
    if targetFrame.isMainFrame {
      guard let url = navigationAction.request.url,
            ActivityWebPolicy.isAllowedTopLevelNavigation(url) else {
        decisionHandler(.cancel)
        fail(.denied)
        return
      }
      decisionHandler(.allow)
      return
    }
    guard let url = navigationAction.request.url,
          ActivityWebPolicy.isAllowedSubframeNavigation(url) else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !finished, !readySent else { return }
    guard let current = webView.url,
          ActivityWebPolicy.isAllowedTopLevelNavigation(current) else {
      fail(.denied)
      return
    }
    readySent = true
    onReady?()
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

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    // 弹窗一律拒绝。
    return nil
  }

  func webView(
    _ webView: WKWebView,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod
      == NSURLAuthenticationMethodServerTrust else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    // 系统默认信任评估：只接受受信链，自签名证书会被拒绝。
    completionHandler(.performDefaultHandling, nil)
  }

  private func handleNavigationError(_ error: Error) {
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      return
    }
    fail(.hostError)
  }
}
