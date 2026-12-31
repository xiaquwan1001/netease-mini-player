import CoreFoundation
import Flutter
import Foundation
import Testing
@testable import Runner

/// 与 RunnerTests/AuthWebViewTests 同形的进程内双通道，覆盖真实注册与标准编解码。
private final class ActivityLoopbackMessenger: NSObject, FlutterBinaryMessenger {
  private(set) var registrations: [String] = []
  private(set) var handlers: [String: FlutterBinaryMessageHandler] = [:]

  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    registrations.append(channel)
    handlers[channel] = handler
    return FlutterBinaryMessengerConnection(registrations.count)
  }

  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
    handlers.removeValue(forKey: registrations[Int(connection) - 1])
  }

  func send(onChannel channel: String, message: Data?) {
    Issue.record("Unexpected one-way message")
  }

  func send(onChannel channel: String, message: Data?, binaryReply reply: FlutterBinaryReply?) {
    guard let handler = handlers[channel], let reply else {
      Issue.record("Missing channel handler or reply")
      return
    }
    handler(message, reply)
  }
}

@MainActor
private final class Replies {
  var values: [Any?] = []

  func waitForCount(_ expected: Int = 1) async {
    for _ in 0..<200 {
      if values.count >= expected { return }
      await Task.yield()
    }
  }

  func single() throws -> Any {
    try #require(values.count == 1)
    return try #require(values[0])
  }

  func waitSingle() async throws -> Any {
    await waitForCount()
    return try single()
  }

  func checkError(_ code: String) throws {
    let value = try single()
    let error = try #require(value as? FlutterError)
    #expect(error.code == code)
    #expect(error.message == nil)
    #expect(error.details == nil)
  }

  func waitError(_ code: String) async throws {
    await waitForCount()
    try checkError(code)
  }
}

/// 合成受控 cookie store：不触碰 WKHTTPCookieStore、不联网、不接触账号。
@MainActor
private final class FakeCookieStore: WebCookieStoreHandle {
  var cookies: [WebCookieRecord]
  var dropNames: Set<String> = []
  private(set) var stored: [WebCookieRecord] = []

  init(cookies: [WebCookieRecord] = []) {
    self.cookies = cookies
  }

  func loadCookies() async -> [WebCookieRecord] {
    cookies
  }

  func storeCookie(_ cookie: WebCookieRecord) async {
    stored.append(cookie)
    if dropNames.contains(cookie.name) { return }
    cookies.removeAll {
      $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path
    }
    cookies.append(cookie)
  }

  func removeCookie(_ cookie: WebCookieRecord) async {
    cookies.removeAll { $0 == cookie }
  }
}

/// 合成活动页会话：不创建 WKWebView、不加载网络、不呈现 UI。
@MainActor
private final class FakeActivitySession: ActivityWebSessionHandle {
  var onReady: (() -> Void)?
  var onClosed: (() -> Void)?
  var onFailed: ((ActivityWebFailure) -> Void)?

  private(set) var startCount = 0
  private(set) var closeCount = 0

  func start() {
    startCount += 1
  }

  func close() {
    closeCount += 1
  }

  func ready() {
    onReady?()
  }

  func closeByUser() {
    onClosed?()
  }

  func fail(_ failure: ActivityWebFailure) {
    onFailed?(failure)
  }
}

@MainActor
private final class ActivityTimeoutBox {
  private(set) var delays: [TimeInterval] = []
  private(set) var cancellations = 0
  private var fires: [@MainActor () -> Void] = []

  func schedule(
    _ delay: TimeInterval,
    _ fire: @escaping @MainActor () -> Void
  ) -> ActivityWebTimeout {
    delays.append(delay)
    fires.append(fire)
    return ActivityWebTimeout { [weak self] in
      self?.cancellations += 1
    }
  }

  func fire(_ index: Int = 0) {
    fires[index]()
  }
}

@MainActor
private final class ActivityHarness {
  let messenger = ActivityLoopbackMessenger()
  let store = FakeCookieStore()
  let timeout = ActivityTimeoutBox()
  var loginAvailable = true
  var cookieAvailable = true
  var activityAvailable = true
  var constructionFails = false
  private(set) var makeSessionCalls = 0
  private(set) var requestedURLs: [URL] = []
  private(set) var created: [FakeActivitySession] = []
  private(set) var openChecks = 0
  private(set) var openCalls: [URL] = []
  var channels: RunnerChannels?

  lazy var authBridge: AuthWebViewBridge = AuthWebViewBridge(
    available: { [weak self] in self?.loginAvailable ?? false },
    makeSession: { _ in nil },
    timeout: 180,
    scheduleTimeout: { _, _ in AuthWebTimeout {} }
  )

  lazy var bridge: ActivityWebBridge = ActivityWebBridge(
    authBridge: authBridge,
    cookieStore: store,
    loginWebAvailable: { [weak self] in self?.loginAvailable ?? false },
    cookieHostAvailable: { [weak self] in self?.cookieAvailable ?? false },
    activityAvailable: { [weak self] in self?.activityAvailable ?? false },
    makeSession: { [weak self] url in
      guard let self else { return nil }
      self.makeSessionCalls += 1
      self.requestedURLs.append(url)
      if self.constructionFails { return nil }
      let session = FakeActivitySession()
      self.created.append(session)
      return session
    },
    timeout: 30,
    scheduleTimeout: { [weak self] delay, fire in
      self?.timeout.schedule(delay, fire) ?? ActivityWebTimeout {}
    }
  )

  var openBridge: OpenBridge {
    OpenBridge(
      canOpen: { [weak self] _ in
        guard let self else { return false }
        self.openChecks += 1
        return false
      },
      open: { [weak self] url, completion in
        self?.openCalls.append(url)
        completion(false)
      }
    )
  }
}

@MainActor
private func attach(_ harness: ActivityHarness) -> FlutterMethodChannel {
  let channels = RunnerChannels()
  harness.channels = channels
  channels.register(
    on: harness.messenger,
    openBridge: harness.openBridge,
    authBridge: harness.authBridge,
    activityBridge: harness.bridge
  ) {}
  return FlutterMethodChannel(name: "ncm/auth", binaryMessenger: harness.messenger)
}

@MainActor
private func invoke(
  _ client: FlutterMethodChannel,
  _ method: String,
  _ arguments: Any? = nil
) -> Replies {
  let replies = Replies()
  client.invokeMethod(method, arguments: arguments) { replies.values.append($0) }
  return replies
}

private func cookie(
  _ name: String,
  _ value: String,
  domain: String = ".music.163.com",
  path: String = "/",
  httpOnly: Bool = false
) -> WebCookieRecord {
  WebCookieRecord(
    name: name,
    value: value,
    domain: domain,
    path: path,
    isSecure: true,
    isHTTPOnly: httpOnly,
    expiresAt: nil
  )
}

@MainActor
private func boolReply(_ replies: Replies) throws -> Bool {
  let value = try replies.single()
  let number = try #require(value as? NSNumber)
  #expect(CFGetTypeID(number) == CFBooleanGetTypeID())
  return number.boolValue
}

@MainActor
private func awaitBoolReply(_ replies: Replies) async throws -> Bool {
  await replies.waitForCount()
  return try boolReply(replies)
}

@MainActor
struct ActivityWebTests {
  @Test func policyOnlyAllowsApprovedEntryAndUsesDesktopBridge() throws {
    #expect(
      ActivityWebPolicy.annualReportURLString
        == "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt")
    let approved = ActivityWebPolicy.annualReportURLString
    let url = try #require(URL(string: approved))
    #expect(ActivityWebPolicy.isAllowedOpenURLString(approved))
    #expect(ActivityWebPolicy.isAllowedTopLevelNavigation(url))
    #expect(ActivityWebPolicy.isAllowedSubframeNavigation(URL(string: "about:blank")!))
    for raw in [
      nil,
      "",
      "http://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://127.0.0.1/ur/year2026?full_screen=true&nm_style=sbt",
      "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt&extra=1",
      "https://sg.music.163.com/ur/year2026?full_screen=true",
      "https://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt#frag",
      "https://user@sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://user:pass@sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt",
      "https://sg.music.163.com:444/ur/year2026?full_screen=true&nm_style=sbt",
      "javascript:alert(1)",
    ] as [String?] {
      #expect(!ActivityWebPolicy.isAllowedOpenURLString(raw), "\(raw ?? "nil")")
    }
    for raw in [
      "http://sg.music.163.com/ur/year2026",
      "https://music.163.com/ur/year2026",
      "https://evil.example/ur/year2026",
      "https://user@sg.music.163.com/ur/year2026",
      "https://sg.music.163.com:444/ur/year2026",
      "javascript:alert(1)",
    ] {
      let target = try #require(URL(string: raw))
      #expect(!ActivityWebPolicy.isAllowedTopLevelNavigation(target), "\(raw)")
    }
    #expect(
      ActivityWebPolicy.desktopUserAgent
        == "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 " +
        "NeteaseMusicDesktop/3.1.45")
    let script = ActivityWebPolicy.reportBridgeScript
    #expect(script.contains("window !== window.top"))
    #expect(script.contains("location.origin !== 'https://sg.music.163.com'"))
    #expect(script.contains("createElement('iframe')"))
    #expect(script.contains("user.isLogin"))
    #expect(script.contains("{code: 200, login: true}"))
    #expect(script.contains("annualReport.saveImage"))
    #expect(script.contains("status: \"success\""))
    #expect(script.contains("isFromMnb: false, seq: d.seq"))
  }

  @Test func probeSupportsEachCapabilityOnlyWhenHostAvailable() throws {
    let h = ActivityHarness()
    let client = attach(h)
    #expect(h.messenger.registrations.sorted() == ["ncm/apple_paths", "ncm/auth", "ncm/files", "ncm/open"])

    for capability in ["loginWeb", "webCookie", "openWebPage"] {
      let value = try invoke(client, "probe", ["capability": capability]).single()
      let map = try #require(value as? [String: Any])
      let version = try #require(map["protocolVersion"] as? NSNumber)
      let supported = try #require(map["supported"] as? NSNumber)
      #expect(CFGetTypeID(version) == CFNumberGetTypeID())
      #expect(CFGetTypeID(supported) == CFBooleanGetTypeID())
      #expect(version.intValue == 1)
      #expect(supported.boolValue, "\(capability)")
    }
    for capability in ["openUrl", "unknown", ""] {
      let value = try invoke(client, "probe", ["capability": capability]).single()
      let map = try #require(value as? [String: Any])
      #expect((map["supported"] as? NSNumber)?.boolValue == false, "\(capability)")
    }
    let malformed: [Any?] = [
      nil,
      "loginWeb",
      ["capability": "loginWeb", "extra": true],
      ["capability": 1],
      ["capability": "webCookie", "cookie": "x"],
    ]
    for arguments in malformed {
      let value = try invoke(client, "probe", arguments).single()
      let map = try #require(value as? [String: Any])
      #expect((map["protocolVersion"] as? NSNumber)?.intValue == 1)
      #expect((map["supported"] as? NSNumber)?.boolValue == false)
    }

    h.loginAvailable = false
    let noLogin = try invoke(client, "probe", ["capability": "loginWeb"]).single()
    #expect(((noLogin as? [String: Any])?["supported"] as? NSNumber)?.boolValue == false)
    let cookieStill = try invoke(client, "probe", ["capability": "webCookie"]).single()
    #expect(((cookieStill as? [String: Any])?["supported"] as? NSNumber)?.boolValue == true)
    let pageStill = try invoke(client, "probe", ["capability": "openWebPage"]).single()
    #expect(((pageStill as? [String: Any])?["supported"] as? NSNumber)?.boolValue == true)

    h.cookieAvailable = false
    h.activityAvailable = false
    let noCookie = try invoke(client, "probe", ["capability": "webCookie"]).single()
    #expect(((noCookie as? [String: Any])?["supported"] as? NSNumber)?.boolValue == false)
    let noPage = try invoke(client, "probe", ["capability": "openWebPage"]).single()
    #expect(((noPage as? [String: Any])?["supported"] as? NSNumber)?.boolValue == false)
  }

  @Test func projectCookiesClearsLoginKeysKeepsDeviceAndInjectsSession() async throws {
    let h = ActivityHarness()
    h.store.cookies = [
      cookie("MUSIC_U", "old", domain: ".music.163.com", httpOnly: true),
      cookie("MUSIC_U", "old-host", domain: "sg.music.163.com", httpOnly: true),
      cookie("MUSIC_A", "old-a", domain: "music.163.com"),
      cookie("__csrf", "old-csrf", domain: ".163.com"),
      cookie("JSESSIONID-WYYY", "old-session", domain: ".music.163.com"),
      cookie("_ntes_nuid", "nuid-keep", domain: ".music.163.com"),
      cookie("WNMCID", "cookie-keep", domain: ".music.163.com"),
      cookie("__remember_me", "true", domain: ".music.163.com"),
      cookie("MUSIC_U", "foreign", domain: "evil.example"),
    ]
    let client = attach(h)
    let replies = invoke(
      client, "projectCookies",
      ["cookie": "MUSIC_U=new-token; deviceId=dev-new; __csrf=csrf-new", "requireLogin": true])
    let projected = try await awaitBoolReply(replies)
    #expect(projected)

    let official = h.store.cookies.filter {
      WebCookiePolicy.isControlledOfficialDomain($0.domain)
    }
    let officialLogin = official.filter {
      AuthWebViewPolicy.shouldClearLoginCookie(name: $0.name)
    }
    #expect(
      officialLogin.map { "\($0.name)=\($0.value)" }.sorted()
        == ["MUSIC_U=new-token", "__csrf=csrf-new"])
    #expect(!official.contains { $0.value == "old" || $0.value == "old-host" })
    #expect(!official.contains { $0.value == "old-a" || $0.value == "old-session" })
    #expect(official.contains { $0.name == "_ntes_nuid" && $0.value == "nuid-keep" })
    #expect(official.contains { $0.name == "WNMCID" && $0.value == "cookie-keep" })
    #expect(official.contains { $0.name == "__remember_me" && $0.value == "true" })
    let foreignKept = h.store.cookies.contains {
      $0.name == "MUSIC_U" && $0.value == "foreign" && $0.domain == "evil.example"
    }
    #expect(foreignKept)
    #expect(h.store.stored.count == 3)
    let injectedShape = h.store.stored.allSatisfy {
      $0.domain == ".music.163.com" && $0.path == "/" && $0.isSecure
    }
    #expect(injectedShape)
    // 注入的 HttpOnly 会话键必须能被活动域实际读到。
    #expect(
      WebCookiePolicy.readableMusicU(
        from: h.store.cookies, for: WebCookiePolicy.activityURL) == ["new-token"])
  }

  @Test func projectCookiesRequireLoginFailsUnlessUniqueMusicUIsReadable() async throws {
    // 注入被丢弃（模拟写入失败）：必须返回 false，不能把匿名页当成功。
    do {
      let h = ActivityHarness()
      h.store.cookies = [cookie("MUSIC_U", "old", domain: "sg.music.163.com")]
      h.store.dropNames = ["MUSIC_U"]
      let client = attach(h)
      let replies = invoke(
        client, "projectCookies",
        ["cookie": "deviceId=dev; MUSIC_U=new", "requireLogin": true])
      let rejected = try await awaitBoolReply(replies)
      #expect(!rejected)
      let oldMusicU = h.store.cookies.contains {
        $0.name == "MUSIC_U" && WebCookiePolicy.isControlledOfficialDomain($0.domain)
      }
      #expect(!oldMusicU)
    }

    // 输入没有 MUSIC_U：requireLogin=true 不可打开匿名页。
    do {
      let h = ActivityHarness()
      let client = attach(h)
      let replies = invoke(
        client, "projectCookies", ["cookie": "deviceId=dev", "requireLogin": true])
      let rejected = try await awaitBoolReply(replies)
      #expect(!rejected)
    }

    // 输入含多个不同 MUSIC_U：不是唯一值，必须失败。
    do {
      let h = ActivityHarness()
      let client = attach(h)
      let replies = invoke(
        client, "projectCookies",
        ["cookie": "MUSIC_U=one; MUSIC_U=two", "requireLogin": true])
      let rejected = try await awaitBoolReply(replies)
      #expect(!rejected)
    }
  }

  @Test func projectCookiesNullLogoutClearsLoginStateAndKeepsFingerprint() async throws {
    let h = ActivityHarness()
    h.store.cookies = [
      cookie("MUSIC_U", "old", domain: ".music.163.com", httpOnly: true),
      cookie("MUSIC_A", "old-a", domain: "music.163.com"),
      cookie("__csrf", "old-csrf", domain: ".163.com"),
      cookie("JSESSIONID-WYYY", "old-session", domain: "sg.music.163.com"),
      cookie("deviceId", "dev-keep", domain: ".music.163.com"),
      cookie("_ntes_nuid", "nuid-keep", domain: ".music.163.com"),
      cookie("__remember_me", "true", domain: ".music.163.com"),
    ]
    let client = attach(h)
    let replies = invoke(
      client, "projectCookies", ["cookie": NSNull(), "requireLogin": false])
    let loggedOut = try await awaitBoolReply(replies)
    #expect(loggedOut)
    let remainingLogin = h.store.cookies.contains {
      AuthWebViewPolicy.shouldClearLoginCookie(name: $0.name)
        && WebCookiePolicy.isControlledOfficialDomain($0.domain)
    }
    #expect(!remainingLogin)
    #expect(h.store.cookies.contains { $0.name == "deviceId" && $0.value == "dev-keep" })
    #expect(h.store.cookies.contains { $0.name == "_ntes_nuid" && $0.value == "nuid-keep" })
    #expect(h.store.cookies.contains { $0.name == "__remember_me" && $0.value == "true" })
    #expect(h.store.stored.isEmpty)

    // 空字符串同样是合法登出同步。
    let empty = invoke(
      client, "projectCookies", ["cookie": "", "requireLogin": false])
    let emptyProjection = try await awaitBoolReply(empty)
    #expect(emptyProjection)
  }

  @Test func projectCookiesRejectsMalformedArgumentsWithoutTouchingStore() throws {
    let h = ActivityHarness()
    h.store.cookies = [cookie("MUSIC_U", "keep", domain: ".music.163.com")]
    let client = attach(h)
    let malformed: [Any?] = [
      nil,
      "cookie",
      ["cookie": "MUSIC_U=x"],
      ["requireLogin": false],
      ["cookie": "MUSIC_U=x", "requireLogin": true, "extra": true],
      ["cookie": 1, "requireLogin": false],
      ["cookie": "MUSIC_U=x", "requireLogin": 1],
      ["cookie": "MUSIC_U=x", "requireLogin": "false"],
      ["cookie": "MUSIC_U=x", "requireLogin": NSNumber(value: 1)],
    ]
    for arguments in malformed {
      try invoke(client, "projectCookies", arguments).checkError("invalid_arguments")
    }
    #expect(h.store.stored.isEmpty)
    #expect(h.store.cookies == [cookie("MUSIC_U", "keep", domain: ".music.163.com")])
  }

  @Test func openWebPageAllowsApprovedEntryAndNeverUsesOpenChannel() throws {
    let h = ActivityHarness()
    let client = attach(h)
    let deniedArguments: [Any?] = [
      nil,
      ["url": 1],
      ["url": "https://sg.music.163.com/ur/year2026"],
      ["url": "https://music.163.com/ur/year2026?full_screen=true&nm_style=sbt"],
      ["url": "http://sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt"],
      ["url": ActivityWebPolicy.annualReportURLString + "&extra=1"],
      ["url": "https://user@sg.music.163.com/ur/year2026?full_screen=true&nm_style=sbt"],
      [
        "url": ActivityWebPolicy.annualReportURLString,
        "cookie": "MUSIC_U=should-not-be-accepted",
      ] as [String: Any],
      ["url": "javascript:alert(1)"],
    ]
    for arguments in deniedArguments {
      try invoke(client, "openWebPage", arguments).checkError("web_page_denied")
    }
    #expect(h.makeSessionCalls == 0)
    #expect(h.openChecks == 0)
    #expect(h.openCalls.isEmpty)

    // ncm/open 仍只处理 openUrl，不接收活动页请求。
    let openClient = FlutterMethodChannel(name: "ncm/open", binaryMessenger: h.messenger)
    let openReplies = Replies()
    openClient.invokeMethod(
      "openWebPage", arguments: ["url": ActivityWebPolicy.annualReportURLString]
    ) { openReplies.values.append($0) }
    let openValue = try openReplies.single()
    #expect(openValue as AnyObject === FlutterMethodNotImplemented)
    #expect(h.openChecks == 0)
    #expect(h.openCalls.isEmpty)

    let replies = invoke(
      client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
    #expect(replies.values.isEmpty)
    #expect(h.makeSessionCalls == 1)
    #expect(h.requestedURLs == [ActivityWebPolicy.annualReportURL])
    let session = try #require(h.created.first)
    #expect(session.startCount == 1)
    #expect(h.timeout.delays == [30])
    session.ready()
    let opened = try boolReply(replies)
    #expect(opened)
    #expect(h.timeout.cancellations == 1)
    #expect(h.openChecks == 0)

    // 已打开后用户关闭：只清理，不再回第二次。
    session.closeByUser()
    #expect(replies.values.count == 1)
    #expect(session.closeCount == 1)
    session.closeByUser()
    session.fail(.denied)
    session.ready()
    #expect(replies.values.count == 1)
    #expect(session.closeCount == 1)
    #expect(h.openChecks == 0)
    #expect(h.openCalls.isEmpty)
  }

  @Test func openWebPageCloseTimeoutAndFailureReplyExactlyOnce() throws {
    // 打开完成前用户关闭：cancelled 一次。
    do {
      let h = ActivityHarness()
      let client = attach(h)
      let replies = invoke(
        client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
      let session = try #require(h.created.first)
      session.closeByUser()
      try replies.checkError("cancelled")
      #expect(session.closeCount == 1)
      #expect(h.timeout.cancellations == 1)
      session.closeByUser()
      session.ready()
      session.fail(.denied)
      #expect(replies.values.count == 1)
      #expect(session.closeCount == 1)
    }

    // 超时：timeout 一次，关闭会话并忽略迟到回调。
    do {
      let h = ActivityHarness()
      let client = attach(h)
      let replies = invoke(
        client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
      let session = try #require(h.created.first)
      h.timeout.fire()
      try replies.checkError("timeout")
      #expect(session.closeCount == 1)
      h.timeout.fire()
      session.ready()
      session.closeByUser()
      session.fail(.hostError)
      #expect(replies.values.count == 1)
      #expect(session.closeCount == 1)
    }

    // 导航拒绝/宿主不可用/内部失败分别映射，且只完成一次。
    let failures: [(ActivityWebFailure, String)] = [
      (ActivityWebFailure.denied, "denied"),
      (.unavailable, "unsupported"),
      (.hostError, "hostError"),
    ]
    for (failure, code) in failures {
      let h = ActivityHarness()
      let client = attach(h)
      let replies = invoke(
        client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
      let session = try #require(h.created.first)
      session.fail(failure)
      try replies.checkError(code)
      #expect(session.closeCount == 1)
      session.fail(failure)
      session.closeByUser()
      session.ready()
      #expect(replies.values.count == 1)
      #expect(session.closeCount == 1)
    }
  }

  @Test func missingHostAndConstructionFailureNeverFakeSuccess() async throws {
    // 探测可用性逐项反映宿主缺失，操作不伪造成功。
    let h = ActivityHarness()
    h.cookieAvailable = false
    h.activityAvailable = false
    let client = attach(h)

    let projection = invoke(
      client, "projectCookies", ["cookie": "MUSIC_U=x", "requireLogin": true])
    let noHost = try await awaitBoolReply(projection)
    #expect(!noHost)
    #expect(h.store.stored.isEmpty)

    try invoke(
      client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString]
    ).checkError("unsupported")
    #expect(h.makeSessionCalls == 0)

    h.activityAvailable = true
    h.constructionFails = true
    try invoke(
      client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString]
    ).checkError("unsupported")
    #expect(h.makeSessionCalls == 1)
    #expect(h.created.isEmpty)
    #expect(h.timeout.delays.isEmpty)
    #expect(h.openChecks == 0)
    #expect(h.openCalls.isEmpty)
  }

  @Test func newProjectionClosesOldPageAndDropsLateCallbacks() async throws {
    let h = ActivityHarness()
    h.store.cookies = [cookie("deviceId", "dev")]
    let client = attach(h)

    // 已就绪的旧页：新投影立即关闭旧页；旧回调不得再影响新代次。
    let open = invoke(client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
    let old = try #require(h.created.first)
    old.ready()
    let firstOpened = try boolReply(open)
    #expect(firstOpened)

    let projection = invoke(
      client, "projectCookies", ["cookie": "MUSIC_U=new", "requireLogin": true])
    #expect(old.closeCount == 1)
    old.closeByUser()
    old.ready()
    old.fail(.denied)
    let reprojected = try await awaitBoolReply(projection)
    #expect(reprojected)
    #expect(open.values.count == 1)
    #expect(old.closeCount == 1)

    // 新投影后新代次页面可正常打开，旧代次仍被丢弃。
    let next = invoke(
      client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
    #expect(h.created.count == 2)
    let current = try #require(h.created.last)
    current.ready()
    let nextOpened = try boolReply(next)
    #expect(nextOpened)
    old.closeByUser()
    old.fail(.hostError)
    old.ready()
    #expect(next.values.count == 1)
    #expect(old.closeCount == 1)
  }

  @Test func projectionWhilePagePendingClosesOnceAndDropsLateReady() async throws {
    let h = ActivityHarness()
    h.store.cookies = [cookie("deviceId", "dev")]
    let client = attach(h)

    let open = invoke(client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
    let old = try #require(h.created.first)
    #expect(open.values.isEmpty)

    // 换号/注销/切号触发新投影：旧页关闭，未完成的活动页回执只取消一次。
    let projection = invoke(
      client, "projectCookies", ["cookie": NSNull(), "requireLogin": false])
    try open.checkError("cancelled")
    #expect(old.closeCount == 1)
    #expect(h.timeout.cancellations == 1)

    old.ready()
    old.closeByUser()
    old.fail(.denied)
    #expect(open.values.count == 1)
    #expect(old.closeCount == 1)
    let logoutProjected = try await awaitBoolReply(projection)
    #expect(logoutProjected)
    #expect(h.store.cookies.contains { $0.name == "deviceId" && $0.value == "dev" })
  }

  @Test func channelRebuildClosesActivePageOnceAndDropsLateCallbacks() throws {
    let h = ActivityHarness()
    let client = attach(h)
    let open = invoke(client, "openWebPage", ["url": ActivityWebPolicy.annualReportURLString])
    let session = try #require(h.created.first)

    let replacement = ActivityLoopbackMessenger()
    let channels = try #require(h.channels)
    channels.register(
      on: replacement,
      openBridge: h.openBridge,
      authBridge: h.authBridge,
      activityBridge: h.bridge
    ) {}

    try open.checkError("cancelled")
    #expect(session.closeCount == 1)
    #expect(h.timeout.cancellations == 1)
    #expect(h.messenger.handlers.isEmpty)
    #expect(
      replacement.registrations.sorted() == ["ncm/apple_paths", "ncm/auth", "ncm/files", "ncm/open"])
    session.ready()
    session.closeByUser()
    #expect(open.values.count == 1)
    #expect(session.closeCount == 1)
  }
}
