import Cocoa
import FlutterMacOS
import Testing
@testable import MiniNCM

/// 合成状态替身：不创建 WKWebView、不发起登录/网络/账号请求。
@MainActor
private final class FakeAuthDriver: AuthWebViewDriver {
  var isAvailable = true
  var startSucceeds = true
  var titles: [String] = []
  var starts = 0
  var closes = 0
  var completions: [@MainActor (AuthWebLoginOutcome) -> Void] = []

  func startLogin(
    title: String,
    completion: @escaping @MainActor (AuthWebLoginOutcome) -> Void
  ) -> Bool {
    starts += 1
    titles.append(title)
    if !startSucceeds { return false }
    completions.append(completion)
    return true
  }

  func close() {
    closes += 1
  }
}

private final class AuthLoopbackMessenger: NSObject, FlutterBinaryMessenger {
  private(set) var registrations: [String] = []
  private var handler: FlutterBinaryMessageHandler?

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    registrations.append(channel)
    self.handler = handler
    return 1
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
    handler = nil
  }

  func send(onChannel channel: String, message: Data?) {
    Issue.record("Unexpected one-way message")
  }

  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    guard channel == registrations.last, let handler, let callback else {
      Issue.record("Missing method handler or reply")
      return
    }
    handler(message, callback)
  }
}

private final class AuthReplies {
  var values: [Any?] = []

  var only: Any? {
    #expect(values.count == 1)
    return values.first ?? nil
  }

  func expectError(_ code: String) {
    let error = only as? FlutterError
    #expect(error?.code == code)
  }
}

@MainActor
private final class AuthHost {
  let messenger = AuthLoopbackMessenger()
  let driver = FakeAuthDriver()
  lazy var bridge = AuthWebBridge(driver: driver)

  init() {
    bridge.register(with: messenger)
  }

  func call(_ method: String, _ arguments: Any? = nil) -> AuthReplies {
    let replies = AuthReplies()
    let client = FlutterMethodChannel(name: "ncm/auth", binaryMessenger: messenger)
    client.invokeMethod(method, arguments: arguments) { value in
      #expect(Thread.isMainThread)
      replies.values.append(value)
    }
    return replies
  }
}

@MainActor
struct AuthWebViewTests {
  @Test func policyAcceptsOnlyControlledOfficialHTTPS() {
    #expect(AuthWebPolicy.loginURL.absoluteString == "https://music.163.com/m/login")
    #expect(AuthWebPolicy.alternateLoginURL.absoluteString == "https://y.music.163.com/m/login")
    for url in [
      AuthWebPolicy.loginURL,
      AuthWebPolicy.alternateLoginURL,
      URL(string: "https://music.163.com/")!,
      URL(string: "https://st.music.163.com/path?q=1")!,
    ] {
      #expect(AuthWebPolicy.isAllowedNavigation(url), "should allow \(url.absoluteString)")
    }
    for raw in [
      "http://music.163.com/m/login",
      "https://example.invalid/",
      "https://music.163.com.evil.invalid/",
      "https://evilmusic.163.com/",
      "https://user:pass@music.163.com/",
      "https://music.163.com:8443/m/login",
      "https://163.com/",
      "file:///tmp/login.html",
      "javascript:alert(1)",
    ] {
      #expect(!AuthWebPolicy.isAllowedNavigation(URL(string: raw)), "should reject \(raw)")
    }
    #expect(!AuthWebPolicy.isAllowedNavigation(nil))
    #expect(AuthWebPolicy.mobileUserAgent.contains("Mobile"))
    #expect(AuthWebPolicy.mobileUserAgent.contains("Android 14"))
  }

  @Test func cookieCollectionFiltersDomainAndRequiresNonEmptyMusicU() {
    let collected = AuthWebPolicy.cookieString(from: [
      AuthWebCookie(name: "MUSIC_U", value: "synthetic", domain: ".music.163.com"),
      AuthWebCookie(name: "__csrf", value: "synthetic-csrf", domain: ".163.com"),
      AuthWebCookie(name: "MUSIC_U", value: "duplicate", domain: ".music.163.com"),
      AuthWebCookie(name: "MUSIC_U", value: "leak", domain: "example.invalid"),
      AuthWebCookie(name: "empty", value: " ", domain: ".music.163.com"),
      AuthWebCookie(name: "bad;name", value: "v", domain: ".music.163.com"),
    ])
    #expect(collected == "MUSIC_U=synthetic; __csrf=synthetic-csrf")
    #expect(AuthWebPolicy.hasMusicU(collected ?? ""))
    #expect(!AuthWebPolicy.hasMusicU("MUSIC_U=; __csrf=x"))
    #expect(!AuthWebPolicy.hasMusicU("X-MUSIC_U=x"))
    #expect(!AuthWebPolicy.hasMusicU("MUSIC_U"))
    #expect(AuthWebPolicy.cookieString(from: []) == nil)
    #expect(!AuthWebPolicy.isOfficialCookieDomain("example.invalid"))
    #expect(!AuthWebPolicy.isOfficialCookieDomain("evil.163.com"))
    #expect(AuthWebPolicy.isOfficialCookieDomain("music.163.com"))
    #expect(AuthWebPolicy.isOfficialCookieDomain(".163.com"))
  }

  @Test func registersOnceAndOnlyAdvertisesLoginWeb() {
    let host = AuthHost()
    host.bridge.register(with: host.messenger)
    #expect(host.messenger.registrations == ["ncm/auth"])

    let login = host.call("probe", ["capability": "loginWeb"]).only as? [String: Any]
    #expect(login?.count == 2)
    #expect(login?["protocolVersion"] as? Int == 1)
    #expect(login?["supported"] as? Bool == true)
    for capability in ["webCookie", "openWebPage", "openUrl", "unknown"] {
      let reply = host.call("probe", ["capability": capability]).only as? [String: Any]
      #expect(reply?["protocolVersion"] as? Int == 1)
      #expect(reply?["supported"] as? Bool == false)
    }
    for arguments in [
      nil, true, ["capability": 1], ["capability": "loginWeb", "extra": "x"],
    ] as [Any?] {
      host.call("probe", arguments).expectError("protocol_mismatch")
    }
    #expect(host.call("webViewAvailable").only as? Bool == true)
    for method in ["projectCookies", "openWebPage", "unknown"] {
      let reply = host.call(method, ["url": "https://media.invalid/"]).only as? NSObject
      #expect(reply === FlutterMethodNotImplemented)
    }
    #expect(host.driver.starts == 0)
  }

  @Test func unavailableHostKeepsFallbackAndNeverFakesSuccess() {
    let host = AuthHost()
    host.driver.isAvailable = false
    let reply = host.call("probe", ["capability": "loginWeb"]).only as? [String: Any]
    #expect(reply?["supported"] as? Bool == false)
    #expect(host.call("webViewAvailable").only as? Bool == false)
    host.call("loginWeb").expectError("unsupported")
    #expect(host.driver.starts == 0)

    host.driver.isAvailable = true
    host.driver.startSucceeds = false
    host.call("loginWeb").expectError("unsupported")
    #expect(host.driver.starts == 1)
    #expect(host.driver.completions.isEmpty)
  }

  @Test func loginReturnsOnlyCookieStringAndRejectsUnexpectedArguments() {
    let host = AuthHost()
    let first = host.call("loginWeb")
    #expect(first.values.isEmpty)
    #expect(host.driver.titles == ["MiniNCM"])
    host.driver.completions[0](.authenticated("MUSIC_U=synthetic; __csrf=x"))
    #expect(first.only as? String == "MUSIC_U=synthetic; __csrf=x")
    host.driver.completions[0](.cancelled)
    #expect(first.values.count == 1)

    let second = host.call("loginWeb", ["title": "登录网易云音乐"])
    #expect(host.driver.titles.last == "登录网易云音乐")
    host.driver.completions[1](.authenticated("MUSIC_U=second"))
    #expect(second.only as? String == "MUSIC_U=second")

    for arguments in [
      ["url": "https://example.invalid/"], ["title": 1], ["cookie": "a=b"],
    ] as [Any?] {
      host.call("loginWeb", arguments).expectError("denied")
    }
    #expect(host.driver.starts == 2)
  }

  @Test func terminalOutcomesAndRepeatedCloseReplyExactlyOnce() {
    let host = AuthHost()
    let cases: [(AuthWebLoginOutcome, String)] = [
      (.cancelled, "cancelled"), (.timedOut, "timeout"), (.unavailable, "unsupported"),
      (.denied, "denied"),
    ]
    for (index, (outcome, code)) in cases.enumerated() {
      let replies = host.call("loginWeb")
      #expect(host.driver.completions.count == index + 1)
      let finish = host.driver.completions[index]
      finish(outcome)
      finish(outcome)
      finish(.authenticated("MUSIC_U=late"))
      replies.expectError(code)
      #expect(replies.values.count == 1)
    }
    #expect(host.driver.closes >= cases.count)
  }

  @Test func newLoginDiscardsStaleSessionAndLateReceipt() {
    let host = AuthHost()
    let old = host.call("loginWeb")
    #expect(host.driver.completions.count == 1)
    let oldFinish = host.driver.completions[0]
    let current = host.call("loginWeb")
    old.expectError("cancelled")
    #expect(old.values.count == 1)
    #expect(current.values.isEmpty)
    #expect(host.driver.completions.count == 2)
    let currentFinish = host.driver.completions[1]

    // 旧账号/旧会话的迟到回执不能完成新请求，也不能二次完成旧请求。
    oldFinish(.authenticated("MUSIC_U=stale"))
    oldFinish(.cancelled)
    #expect(old.values.count == 1)
    #expect(current.values.isEmpty)

    currentFinish(.authenticated("MUSIC_U=fresh"))
    #expect(current.only as? String == "MUSIC_U=fresh")
    currentFinish(.authenticated("MUSIC_U=after"))
    #expect(current.values.count == 1)
  }
}
