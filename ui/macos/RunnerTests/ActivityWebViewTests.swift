import Cocoa
import FlutterMacOS
import Testing
@testable import MiniNCM

/// 合成登录驱动：不创建 WKWebView、不发起登录/网络/账号请求。
@MainActor
private final class FakeLoginDriver: AuthWebViewDriver {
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

/// 合成活动页驱动：只记录请求与回执，不创建窗口/网络。
@MainActor
private final class FakeActivityDriver: ActivityWebPageDriver {
  var isAvailable = true
  var startSucceeds = true
  var urls: [URL] = []
  var starts = 0
  var closes = 0
  var completions: [@MainActor (ActivityWebOutcome) -> Void] = []

  func present(
    url: URL,
    completion: @escaping @MainActor (ActivityWebOutcome) -> Void
  ) -> Bool {
    starts += 1
    urls.append(url)
    if !startSucceeds { return false }
    completions.append(completion)
    return true
  }

  func close() {
    closes += 1
  }
}

/// 内存 cookie store：模拟 WKHTTPCookieStore 的同步回包与可控失败。
@MainActor
private final class FakeCookieStore: WebCookieStore {
  var isAvailable = true
  var cookies: [WebCookieRecord] = []
  var failDelete = false
  var failSet = false
  var dropWrites = false
  var deferDelete = false
  var setCalls = 0
  var deleteCalls = 0
  var pendingDeletes: [@MainActor (Bool) -> Void] = []
  private(set) var deletedNames: [Set<String>] = []
  private(set) var deletedDomains: [Set<String>] = []

  func allCookies(
    completion: @escaping @MainActor ([WebCookieRecord]) -> Void
  ) {
    completion(cookies)
  }

  func setCookie(
    _ cookie: WebCookieRecord,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    setCalls += 1
    if failSet {
      completion(false)
      return
    }
    if !dropWrites {
      cookies.removeAll {
        $0.name == cookie.name && $0.domain == cookie.domain
          && $0.path == cookie.path
      }
      cookies.append(cookie)
    }
    completion(true)
  }

  func deleteCookies(
    names: Set<String>,
    domains: Set<String>,
    completion: @escaping @MainActor (Bool) -> Void
  ) {
    deleteCalls += 1
    deletedNames.append(names)
    deletedDomains.append(domains)
    if deferDelete {
      pendingDeletes.append(completion)
      return
    }
    if failDelete {
      completion(false)
      return
    }
    cookies.removeAll {
      names.contains($0.name)
        && domains.contains(WebCookiePolicy.normalizedDomain($0.domain))
    }
    completion(true)
  }
}

/// 两端用真实 FlutterMethodChannel 编解码，消息只在测试内往返。
private final class ActivityLoopbackMessenger: NSObject, FlutterBinaryMessenger {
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

  func send(
    onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?
  ) {
    guard channel == registrations.last, let handler, let callback else {
      Issue.record("Missing method handler or reply")
      return
    }
    handler(message, callback)
  }
}

private final class ActivityReplies {
  var values: [Any?] = []

  var only: Any? {
    #expect(values.count == 1)
    return values.first ?? nil
  }

  func expectError(_ code: String) {
    let error = only as? FlutterError
    #expect(error?.code == code)
    #expect(values.count == 1)
  }
}

@MainActor
private final class AccountHost {
  let messenger = ActivityLoopbackMessenger()
  let login = FakeLoginDriver()
  let store = FakeCookieStore()
  let activity = FakeActivityDriver()
  lazy var bridge = AccountWebBridge(
    loginDriver: login, cookieStore: store, activityDriver: activity)

  init() {
    bridge.register(with: messenger)
  }

  func call(_ method: String, _ arguments: Any? = nil) -> ActivityReplies {
    let replies = ActivityReplies()
    let client = FlutterMethodChannel(name: "ncm/auth", binaryMessenger: messenger)
    client.invokeMethod(method, arguments: arguments) { value in
      #expect(Thread.isMainThread)
      replies.values.append(value)
    }
    return replies
  }

  func projectLogin(_ cookie: String = "MUSIC_U=synthetic") -> ActivityReplies {
    call(
      "projectCookies",
      ["cookie": cookie, "requireLogin": true] as [String: Any])
  }
}

@MainActor
struct ActivityWebViewTests {
  @Test func policyAcceptsOnlyApprovedEntryAndDesktopBridge() {
    #expect(
      ActivityWebPolicy.annualReportUrl
        == "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt")
    let url = ActivityWebPolicy.allowedEntryURL(ActivityWebPolicy.annualReportUrl)
    #expect(url?.absoluteString == ActivityWebPolicy.annualReportUrl)

    for raw in [
      "http://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://sg.music.163.com.evil.invalid/ur/year2026?full_screen=true&nm_style=sbt",
      ActivityWebPolicy.annualReportUrl + "&extra=1",
      "https://user:pass@sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://sg.music.163.com/ur/year2026",
      "https://sg.music.163.com/ur/year2026?nm_style=sbt&full_screen=true",
      "",
    ] {
      #expect(
        ActivityWebPolicy.allowedEntryURL(raw) == nil, "should reject \(raw)")
    }
    #expect(ActivityWebPolicy.desktopUserAgent.contains("NeteaseMusicDesktop/3.1.45"))
    #expect(ActivityWebPolicy.desktopUserAgent.contains("Windows NT 10.0"))
    #expect(
      ActivityWebPolicy.desktopUserAgent
        == "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 "
        + "NeteaseMusicDesktop/3.1.45")
    for fragment in [
      "https://sg.music.163.com", "window.top", "user.isLogin",
      "annualReport.saveImage", "status: \"success\"", "seq", "isFromMnb",
      "postMessage",
    ] {
      #expect(
        ActivityWebPolicy.bridgeScript.contains(fragment),
        "bridge missing \(fragment)")
    }

    for raw in [
      "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://music.163.com/",
      "https://y.music.163.com/path",
      "https://163.com/",
    ] {
      #expect(
        ActivityWebPolicy.isAllowedTopLevelNavigation(URL(string: raw)),
        "should allow \(raw)")
    }
    for raw in [
      "http://sg.music.163.com/", "https://example.invalid/",
      "https://evil163.com/", "https://music.163.com.evil.invalid/",
      "https://user:pass@sg.music.163.com/", "https://sg.music.163.com:8443/",
      "about:blank", "javascript:alert(1)", "file:///tmp/page.html",
    ] {
      #expect(
        !ActivityWebPolicy.isAllowedTopLevelNavigation(URL(string: raw)),
        "should reject \(raw)")
    }
    #expect(!ActivityWebPolicy.isAllowedTopLevelNavigation(nil))
  }

  @Test func cookiePolicyClearsOnlyLoginKeysOnControlledDomains() {
    #expect(
      WebCookiePolicy.loginKeys
        == Set(["MUSIC_U", "MUSIC_A", "__csrf", "JSESSIONID-WYYY"]))
    #expect(
      WebCookiePolicy.controlledDomains
        == Set(["sg.music.163.com", "music.163.com", "163.com"]))
    #expect(WebCookiePolicy.isControlledDomain(".sg.music.163.com"))
    #expect(WebCookiePolicy.isControlledDomain("music.163.com"))
    #expect(WebCookiePolicy.isControlledDomain(".163.com"))
    #expect(!WebCookiePolicy.isControlledDomain("evil.163.com"))
    #expect(!WebCookiePolicy.isControlledDomain("example.invalid"))

    let records = [
      WebCookieRecord(
        name: "MUSIC_U", value: "a", domain: ".sg.music.163.com", path: "/",
        secure: true, httpOnly: true),
      WebCookieRecord(
        name: "MUSIC_U", value: "b", domain: "sg.music.163.com", path: "/",
        secure: true, httpOnly: true),
      WebCookieRecord(
        name: "MUSIC_U", value: "foreign", domain: ".example.invalid",
        path: "/", secure: true, httpOnly: true),
      WebCookieRecord(
        name: "_ntes_nuid", value: "device", domain: ".music.163.com",
        path: "/", secure: false, httpOnly: false),
    ]
    #expect(
      WebCookiePolicy.visibleMusicUsers(from: records, host: "sg.music.163.com")
        == Set(["a", "b"]))

    let pairs = WebCookiePolicy.injectionPairs(
      "MUSIC_U=a=b; __csrf=x; bad; =empty; k=; k2=v2")
    #expect(pairs.map { $0.name } == ["MUSIC_U", "__csrf", "k2"])
    #expect(pairs.first?.value == "a=b")
    #expect(WebCookiePolicy.injectionPairs(nil).isEmpty)
    #expect(WebCookiePolicy.injectionPairs("MUSIC_U=x\r\nInjected: 1").isEmpty)
    #expect(WebCookiePolicy.singleMusicUser("MUSIC_U=x; MUSIC_U=y") == nil)
    #expect(WebCookiePolicy.singleMusicUser("MUSIC_U=x; MUSIC_U=x") == "x")
    #expect(WebCookiePolicy.singleMusicUser("MUSIC_A=x") == nil)
    let projected = WebCookiePolicy.projectedCookie(
      name: "MUSIC_U", value: "x")
    #expect(projected.domain == ".music.163.com")
    #expect(projected.secure && projected.httpOnly)
    #expect(WebCookiePolicy.projectedCookie(name: "__csrf", value: "y").httpOnly == false)
  }

  @Test func probeReportsEachCapabilityAndToleratesMalformedInput() {
    let host = AccountHost()
    host.bridge.register(with: host.messenger)
    #expect(host.messenger.registrations == ["ncm/auth"])

    for capability in ["loginWeb", "webCookie", "openWebPage"] {
      let reply = host.call("probe", ["capability": capability]).only
        as? [String: Any]
      #expect(reply?.count == 2)
      #expect(reply?["protocolVersion"] as? Int == 1)
      #expect(reply?["supported"] as? Bool == true)
    }
    for capability in ["openUrl", "download", "unknown", ""] {
      let reply = host.call("probe", ["capability": capability]).only
        as? [String: Any]
      #expect(reply?["protocolVersion"] as? Int == 1)
      #expect(reply?["supported"] as? Bool == false)
    }
    let malformed: [Any?] = [
      nil, true, ["capability": 1], ["capability": "loginWeb", "extra": "x"],
      ["capability": NSNull()],
    ]
    for arguments in malformed {
      let reply = host.call("probe", arguments).only as? [String: Any]
      #expect(reply?["protocolVersion"] as? Int == 1)
      #expect(reply?["supported"] as? Bool == false)
    }

    host.login.isAvailable = false
    host.store.isAvailable = false
    host.activity.isAvailable = false
    for capability in ["loginWeb", "webCookie", "openWebPage"] {
      let reply = host.call("probe", ["capability": capability]).only
        as? [String: Any]
      #expect(reply?["supported"] as? Bool == false)
    }
    #expect(host.call("webViewAvailable").only as? Bool == false)
  }

  @Test func projectCookiesClearsLoginKeysKeepsDeviceAndInjectsSession() {
    let host = AccountHost()
    host.store.cookies = [
      WebCookieRecord(
        name: "MUSIC_U", value: "old", domain: ".sg.music.163.com", path: "/",
        secure: true, httpOnly: true),
      WebCookieRecord(
        name: "MUSIC_U", value: "old-host", domain: "sg.music.163.com",
        path: "/", secure: true, httpOnly: true),
      WebCookieRecord(
        name: "MUSIC_A", value: "anon", domain: ".music.163.com", path: "/",
        secure: true, httpOnly: false),
      WebCookieRecord(
        name: "__csrf", value: "old-csrf", domain: ".163.com", path: "/",
        secure: true, httpOnly: false),
      WebCookieRecord(
        name: "JSESSIONID-WYYY", value: "sess", domain: ".163.com", path: "/",
        secure: true, httpOnly: true),
      WebCookieRecord(
        name: "WNMCID", value: "w", domain: ".music.163.com", path: "/",
        secure: false, httpOnly: false),
      WebCookieRecord(
        name: "NMTID", value: "n", domain: ".music.163.com", path: "/",
        secure: false, httpOnly: false),
      WebCookieRecord(
        name: "remember", value: "keep", domain: ".music.163.com", path: "/",
        secure: false, httpOnly: false),
      WebCookieRecord(
        name: "MUSIC_U", value: "foreign", domain: ".example.invalid",
        path: "/", secure: true, httpOnly: true),
    ]
    let reply = host.call(
      "projectCookies",
      [
        "cookie": "MUSIC_U=new; __csrf=csrf-new; _ntes_nuid=device-new",
        "requireLogin": true,
      ] as [String: Any])
    #expect(reply.only as? Bool == true)
    #expect(host.store.deleteCalls == 1)
    #expect(host.store.deletedNames.first == WebCookiePolicy.loginKeys)
    #expect(host.store.deletedDomains.first == WebCookiePolicy.controlledDomains)

    let names = host.store.cookies.map { "\($0.name)@\($0.domain)" }
    #expect(!names.contains("MUSIC_U@.sg.music.163.com"))
    #expect(!names.contains("MUSIC_U@sg.music.163.com"))
    #expect(!names.contains("MUSIC_A@.music.163.com"))
    #expect(!names.contains("__csrf@.163.com"))
    #expect(!names.contains("JSESSIONID-WYYY@.163.com"))
    #expect(host.store.cookies.contains { $0.name == "WNMCID" && $0.value == "w" })
    #expect(host.store.cookies.contains { $0.name == "NMTID" && $0.value == "n" })
    #expect(host.store.cookies.contains { $0.name == "remember" && $0.value == "keep" })
    #expect(
      host.store.cookies.contains {
        $0.name == "MUSIC_U" && $0.domain == ".example.invalid"
          && $0.value == "foreign"
      })
    let injected = host.store.cookies.first {
      $0.name == "MUSIC_U" && $0.domain == ".music.163.com"
    }
    #expect(injected?.value == "new")
    #expect(injected?.path == "/")
    #expect(injected?.secure == true)
    #expect(injected?.httpOnly == true)
    #expect(
      WebCookiePolicy.visibleMusicUsers(
        from: host.store.cookies, host: "sg.music.163.com") == Set(["new"]))
  }

  @Test func projectCookiesNullLogoutPreservesDeviceAndRequireLoginFails() {
    let host = AccountHost()
    host.store.cookies = [
      WebCookieRecord(
        name: "MUSIC_U", value: "old", domain: ".sg.music.163.com", path: "/",
        secure: true, httpOnly: true),
      WebCookieRecord(
        name: "_ntes_nuid", value: "device", domain: ".music.163.com",
        path: "/", secure: false, httpOnly: false),
      WebCookieRecord(
        name: "remember", value: "keep", domain: ".music.163.com", path: "/",
        secure: false, httpOnly: false),
    ]
    // null/空且 requireLogin=false 是合法登出同步：只清登录态并保留设备身份。
    for cookie in [NSNull(), ""] as [Any] {
      let reply = host.call(
        "projectCookies",
        ["cookie": cookie, "requireLogin": false] as [String: Any])
      #expect(reply.only as? Bool == true)
    }
    #expect(!host.store.cookies.contains { $0.name == "MUSIC_U" })
    #expect(
      host.store.cookies.contains {
        $0.name == "_ntes_nuid" && $0.value == "device"
      })
    #expect(
      host.store.cookies.contains { $0.name == "remember" && $0.value == "keep" })
    #expect(host.store.setCalls == 0)

    for arguments in [
      ["cookie": NSNull(), "requireLogin": true],
      ["cookie": "", "requireLogin": true],
      ["cookie": "MUSIC_U=x; MUSIC_U=y", "requireLogin": true],
      ["cookie": "__csrf=only-csrf", "requireLogin": true],
    ] as [[String: Any]] {
      #expect(host.call("projectCookies", arguments).only as? Bool == false)
    }
    // 写入成功但 store 没真正保存（或旧同名 cookie 冲突）时不能伪绿。
    host.store.dropWrites = true
    #expect(host.projectLogin("MUSIC_U=silent").only as? Bool == false)
    host.store.dropWrites = false
    host.store.failDelete = true
    #expect(host.projectLogin("MUSIC_U=silent").only as? Bool == false)
    host.store.failDelete = false
    host.store.failSet = true
    #expect(host.projectLogin("MUSIC_U=silent").only as? Bool == false)
    host.store.failSet = false
    #expect(host.projectLogin("MUSIC_U=silent").only as? Bool == true)
  }

  @Test func projectCookiesRejectsInvalidArguments() {
    let host = AccountHost()
    let invalid: [Any?] = [
      nil, true,
      ["cookie": "MUSIC_U=x"] as [String: Any],
      ["cookie": "MUSIC_U=x", "requireLogin": true, "extra": 1] as [String: Any],
      ["cookie": 1, "requireLogin": true] as [String: Any],
      ["cookie": "MUSIC_U=x", "requireLogin": "true"] as [String: Any],
      ["cookie": "MUSIC_U=x", "requireLogin": 1] as [String: Any],
      ["requireLogin": true] as [String: Any],
    ]
    for arguments in invalid {
      host.call("projectCookies", arguments).expectError("protocol_mismatch")
    }
    #expect(host.store.deleteCalls == 0)
    #expect(host.store.setCalls == 0)
  }

  @Test func openWebPageRequiresApprovedURLAndFreshProjection() {
    let host = AccountHost()
    let allowed = ActivityWebPolicy.annualReportUrl

    // 没有紧邻的成功投影时显式返回 false，不伪造成功、不打开页面。
    #expect(host.call("openWebPage", ["url": allowed]).only as? Bool == false)
    #expect(host.activity.starts == 0)

    for raw in [
      "http://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://sg.music.163.com.evil.invalid/ur/year2026?full_screen=true&nm_style=sbt",
      allowed + "&tamper=1",
      "https://user:pass@sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://example.invalid/",
      "",
    ] {
      host.call("openWebPage", ["url": raw]).expectError("web_page_denied")
    }
    let malformed: [Any?] = [
      nil, true, ["url": 1],
      ["url": allowed, "cookie": "MUSIC_U=x"],
    ]
    for arguments in malformed {
      host.call("openWebPage", arguments).expectError("web_page_denied")
    }
    #expect(host.activity.starts == 0)

    // 其余方法不跨通道：ncm/open 从不参与。
    for method in ["openUrl", "download", "unknown"] {
      let reply = host.call(method, ["url": allowed]).only as? NSObject
      #expect(reply === FlutterMethodNotImplemented)
    }
    #expect(host.store.setCalls == 0)

    #expect(host.projectLogin().only as? Bool == true)
    let opened = host.call("openWebPage", ["url": allowed])
    #expect(opened.values.isEmpty)
    #expect(host.activity.starts == 1)
    #expect(host.activity.urls.map(\.absoluteString) == [allowed])
    host.activity.completions[0](.completed)
    #expect(opened.only as? Bool == true)

    // 每次打开都需要新的投影。
    #expect(host.call("openWebPage", ["url": allowed]).only as? Bool == false)
    #expect(host.activity.starts == 1)
    #expect(host.projectLogin("MUSIC_U=second").only as? Bool == true)
    _ = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.starts == 2)
    #expect(host.activity.urls.last?.absoluteString == allowed)
  }

  @Test func openWebPageMissingHostNeverFakesSuccess() {
    let host = AccountHost()
    host.activity.isAvailable = false
    let probe = host.call("probe", ["capability": "openWebPage"]).only
      as? [String: Any]
    #expect(probe?["supported"] as? Bool == false)
    #expect(host.projectLogin().only as? Bool == true)
    #expect(
      host.call("openWebPage", ["url": ActivityWebPolicy.annualReportUrl])
        .only as? Bool == false)
    #expect(host.activity.starts == 0)

    host.activity.isAvailable = true
    host.activity.startSucceeds = false
    #expect(host.projectLogin().only as? Bool == true)
    #expect(
      host.call("openWebPage", ["url": ActivityWebPolicy.annualReportUrl])
        .only as? Bool == false)
    #expect(host.activity.starts == 1)
    #expect(host.activity.completions.isEmpty)
  }

  @Test func closeCancelAndRepeatedCloseReplyExactlyOnce() {
    let host = AccountHost()
    let allowed = ActivityWebPolicy.annualReportUrl

    #expect(host.projectLogin().only as? Bool == true)
    let first = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.completions.count == 1)
    let firstFinish = host.activity.completions[0]
    firstFinish(.completed)
    firstFinish(.completed)
    firstFinish(.cancelled)
    firstFinish(.denied)
    #expect(first.only as? Bool == true)
    #expect(first.values.count == 1)

    #expect(host.projectLogin().only as? Bool == true)
    let second = host.call("openWebPage", ["url": allowed])
    let secondFinish = host.activity.completions[1]
    secondFinish(.cancelled)
    secondFinish(.completed)
    second.expectError("cancelled")

    let cases: [(ActivityWebOutcome, String)] = [
      (.denied, "web_page_denied"), (.timedOut, "timeout"),
      (.failed, "failed"), (.unavailable, "unsupported"),
    ]
    for (index, (outcome, code)) in cases.enumerated() {
      #expect(host.projectLogin().only as? Bool == true)
      let replies = host.call("openWebPage", ["url": allowed])
      let finish = host.activity.completions[2 + index]
      finish(outcome)
      finish(outcome)
      replies.expectError(code)
    }
  }

  @Test func newProjectionOrReopenClosesActivePageAndDropsLateCallbacks() {
    let host = AccountHost()
    let allowed = ActivityWebPolicy.annualReportUrl
    #expect(host.projectLogin("MUSIC_U=old").only as? Bool == true)
    let old = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.completions.count == 1)
    let oldFinish = host.activity.completions[0]

    // 新投影（换号/注销）关闭旧页并只完成一次旧回执；旧代次迟到回调丢弃。
    #expect(host.projectLogin("MUSIC_U=new").only as? Bool == true)
    old.expectError("cancelled")
    #expect(old.values.count == 1)
    #expect(host.activity.closes == 1)
    oldFinish(.completed)
    oldFinish(.denied)
    oldFinish(.cancelled)
    #expect(old.values.count == 1)
    #expect(host.activity.closes == 1)

    let fresh = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.completions.count == 2)
    #expect(host.activity.starts == 2)
    let freshFinish = host.activity.completions[1]
    // 旧代次回调不能完成新请求。
    oldFinish(.completed)
    #expect(fresh.values.isEmpty)

    // 新投影关闭仍打开的页面并只回一次取消。
    #expect(host.projectLogin("MUSIC_U=third").only as? Bool == true)
    fresh.expectError("cancelled")
    oldFinish(.completed)
    #expect(fresh.values.count == 1)

    let latest = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.completions.count == 3)
    host.activity.completions[2](.completed)
    host.activity.completions[2](.completed)
    #expect(latest.only as? Bool == true)
    #expect(latest.values.count == 1)
    // 再开一个页面时取消前一个仍挂起的请求（这里 latest 已完成，不会二次完成）。
    #expect(host.projectLogin("MUSIC_U=fourth").only as? Bool == true)
    let pendingOne = host.call("openWebPage", ["url": allowed])
    #expect(host.activity.completions.count == 4)
    #expect(host.projectLogin("MUSIC_U=fifth").only as? Bool == true)
    pendingOne.expectError("cancelled")
    freshFinish(.completed)
    #expect(pendingOne.values.count == 1)
  }

  @Test func supersededProjectionRepliesOldCallOnceAndKeepsNewResult() {
    let host = AccountHost()
    host.store.deferDelete = true
    let first = host.projectLogin("MUSIC_U=one")
    let second = host.projectLogin("MUSIC_U=two")
    #expect(first.only as? Bool == false)
    #expect(first.values.count == 1)
    #expect(second.values.isEmpty)
    #expect(host.store.pendingDeletes.count == 2)
    let pending = host.store.pendingDeletes
    host.store.pendingDeletes = []
    host.store.deferDelete = false
    for completion in pending { completion(true) }
    #expect(second.only as? Bool == true)
    #expect(second.values.count == 1)
    #expect(
      WebCookiePolicy.visibleMusicUsers(
        from: host.store.cookies, host: "sg.music.163.com") == Set(["two"]))
  }

  @Test func loginWebStillWorksAndRejectsUnexpectedArguments() {
    let host = AccountHost()
    let first = host.call("loginWeb")
    #expect(first.values.isEmpty)
    #expect(host.login.titles == ["MiniNCM"])
    host.login.completions[0](.authenticated("MUSIC_U=synthetic"))
    #expect(first.only as? String == "MUSIC_U=synthetic")

    let second = host.call("loginWeb", ["title": "登录网易云音乐"])
    #expect(host.login.titles.last == "登录网易云音乐")
    host.login.completions[1](.cancelled)
    second.expectError("cancelled")
    host.login.completions[1](.authenticated("MUSIC_U=late"))
    #expect(second.values.count == 1)

    for arguments in [
      ["url": "https://example.invalid/"], ["title": 1],
      ["cookie": "MUSIC_U=x"],
    ] as [Any?] {
      host.call("loginWeb", arguments).expectError("denied")
    }
    host.login.isAvailable = false
    host.call("loginWeb").expectError("unsupported")
    #expect(host.call("webViewAvailable").only as? Bool == false)
  }
}
