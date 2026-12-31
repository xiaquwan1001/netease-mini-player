import CoreFoundation
import Flutter
import Foundation
import Testing
@testable import Runner

/// 与 RunnerTests.swift 同形的进程内双通道，覆盖真实注册与标准编解码。
private final class AuthLoopbackMessenger: NSObject, FlutterBinaryMessenger {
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

  func single() throws -> Any {
    try #require(values.count == 1)
    return try #require(values[0])
  }

  func checkError(_ code: String) throws {
    let value = try single()
    let error = try #require(value as? FlutterError)
    #expect(error.code == code)
    #expect(error.message == nil)
    #expect(error.details == nil)
  }
}

/// 合成登录页会话：不创建 WKWebView、不联网、不接触账号。
@MainActor
private final class FakeSession: AuthWebSessionHandle {
  var onAuthorized: (([AuthCookie]) -> Void)?
  var onClosed: (() -> Void)?
  var onFailed: ((AuthWebFailure) -> Void)?

  private(set) var startCount = 0
  private(set) var closeCount = 0

  func start() {
    startCount += 1
  }

  func close() {
    closeCount += 1
  }

  func authorize(_ cookies: [AuthCookie]) {
    onAuthorized?(cookies)
  }

  func closeByUser() {
    onClosed?()
  }

  func fail(_ failure: AuthWebFailure) {
    onFailed?(failure)
  }
}

@MainActor
private final class TimeoutBox {
  private(set) var delays: [TimeInterval] = []
  private(set) var cancellations = 0
  private var fires: [@MainActor () -> Void] = []

  func schedule(
    _ delay: TimeInterval,
    _ fire: @escaping @MainActor () -> Void
  ) -> AuthWebTimeout {
    delays.append(delay)
    fires.append(fire)
    return AuthWebTimeout { [weak self] in
      self?.cancellations += 1
    }
  }

  func fire(_ index: Int = 0) {
    fires[index]()
  }
}

@MainActor
private final class Harness {
  let messenger = AuthLoopbackMessenger()
  let timeout = TimeoutBox()
  var available = true
  var constructionFails = false
  private(set) var makeSessionCalls = 0
  private(set) var requestedURLs: [URL] = []
  private(set) var created: [FakeSession] = []
  var channels: RunnerChannels?

  lazy var bridge: AuthWebViewBridge = AuthWebViewBridge(
    available: { [weak self] in self?.available ?? false },
    makeSession: { [weak self] url in
      guard let self else { return nil }
      self.makeSessionCalls += 1
      self.requestedURLs.append(url)
      if self.constructionFails { return nil }
      let session = FakeSession()
      self.created.append(session)
      return session
    },
    timeout: 180,
    scheduleTimeout: { [weak self] delay, fire in
      self?.timeout.schedule(delay, fire) ?? AuthWebTimeout {}
    }
  )
}

@MainActor
private final class DisabledCookieStore: WebCookieStoreHandle {
  func loadCookies() async -> [WebCookieRecord] { [] }
  func storeCookie(_ cookie: WebCookieRecord) async {}
  func removeCookie(_ cookie: WebCookieRecord) async {}
}

@MainActor
private func unavailableActivityBridge(for harness: Harness) -> ActivityWebBridge {
  ActivityWebBridge(
    authBridge: harness.bridge,
    cookieStore: DisabledCookieStore(),
    loginWebAvailable: { [weak harness] in harness?.available ?? false },
    cookieHostAvailable: { false },
    activityAvailable: { false },
    makeSession: { _ in nil },
    timeout: 30,
    scheduleTimeout: { _, _ in ActivityWebTimeout {} }
  )
}

@MainActor
private func attach(_ harness: Harness) -> FlutterMethodChannel {
  let channels = RunnerChannels()
  harness.channels = channels
  let open = OpenBridge(canOpen: { _ in false }, open: { _, _ in })
  channels.register(
    on: harness.messenger,
    openBridge: open,
    authBridge: harness.bridge,
    activityBridge: unavailableActivityBridge(for: harness)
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

private func musicCookie(_ value: String, httpOnly: Bool = true) -> AuthCookie {
  AuthCookie(
    name: "MUSIC_U",
    value: value,
    domain: ".music.163.com",
    isHTTPOnly: httpOnly,
    isSecure: true
  )
}

@MainActor
struct AuthWebViewTests {
  @Test func policyOnlyAllowsControlledHTTPSAndOfficialCookies() throws {
    for raw in [
      "https://music.163.com/m/login",
      "https://y.music.163.com/m/login",
      "https://music.163.com/login?x=1#/login",
    ] {
      let url = try #require(URL(string: raw))
      #expect(AuthWebViewPolicy.isAllowedNavigation(url))
    }
    for raw in [
      "http://music.163.com/m/login",
      "https://163.com/m/login",
      "https://sg.music.163.com/ur/year2026",
      "https://evil.example/m/login",
      "https://music.163.com.evil.example/m/login",
      "https://evilmusic.163.com/m/login",
      "https://user@music.163.com/m/login",
      "https://music.163.com@evil.example/m/login",
      "https://music.163.com:444/m/login",
      "javascript:alert(1)",
    ] {
      let url = try #require(URL(string: raw))
      #expect(!AuthWebViewPolicy.isAllowedNavigation(url), "\(raw)")
    }

    let cookies = [
      musicCookie("secret"),
      AuthCookie(
        name: "__csrf", value: "csrf", domain: ".163.com", isHTTPOnly: false, isSecure: true),
      AuthCookie(
        name: "MUSIC_U", value: "evil", domain: "evil.example", isHTTPOnly: false, isSecure: true),
      AuthCookie(
        name: "sid", value: "x", domain: ".not163.com", isHTTPOnly: false, isSecure: true),
      AuthCookie(
        name: "empty", value: " ", domain: ".music.163.com", isHTTPOnly: false, isSecure: true),
    ]
    let header = try #require(AuthWebViewPolicy.cookieHeader(from: cookies))
    #expect(header == "MUSIC_U=secret; __csrf=csrf")
    #expect(AuthWebViewPolicy.containsMusicU(header))

    let foreign = [AuthCookie(
      name: "MUSIC_U", value: "evil", domain: "evil.example", isHTTPOnly: false, isSecure: true)]
    #expect(AuthWebViewPolicy.cookieHeader(from: foreign) == nil)
    #expect(!AuthWebViewPolicy.containsMusicU("MUSIC_U=; __csrf=x"))
    #expect(!AuthWebViewPolicy.containsMusicU(nil))

    for name in ["MUSIC_U", "MUSIC_A", "__csrf", "JSESSIONID-WYYY"] {
      #expect(AuthWebViewPolicy.shouldClearLoginCookie(name: name))
    }
    for name in ["deviceId", "_ntes_nuid", "WNMCID", "NMTID", "__remember_me"] {
      #expect(!AuthWebViewPolicy.shouldClearLoginCookie(name: name))
    }
  }

  @Test func probeAdvertisesOnlyLoginWebAndReflectsAvailability() throws {
    let h = Harness()
    let client = attach(h)

    let reply = try invoke(client, "probe", ["capability": "loginWeb"]).single()
    let map = try #require(reply as? [String: Any])
    let version = try #require(map["protocolVersion"] as? NSNumber)
    let supported = try #require(map["supported"] as? NSNumber)
    #expect(CFGetTypeID(version) == CFNumberGetTypeID())
    #expect(CFGetTypeID(supported) == CFBooleanGetTypeID())
    #expect(version.intValue == 1)
    #expect(supported.boolValue)

    for capability in ["webCookie", "openWebPage", "openUrl", "unknown", ""] {
      let value = try invoke(client, "probe", ["capability": capability]).single()
      let probe = try #require(value as? [String: Any])
      let ok = try #require(probe["supported"] as? NSNumber)
      #expect(CFGetTypeID(ok) == CFBooleanGetTypeID())
      #expect(!ok.boolValue, "\(capability)")
    }
    let malformedProbeArguments: [Any?] = [
      nil, ["capability": "loginWeb", "extra": true], ["capability": 1],
    ]
    for arguments in malformedProbeArguments {
      let value = try invoke(client, "probe", arguments).single()
      let probe = try #require(value as? [String: Any])
      #expect((probe["supported"] as? NSNumber)?.boolValue == false)
    }
    try invoke(client, "projectCookies", ["cookie": "x"]).checkError("invalid_arguments")
    let unknown = try invoke(client, "missingMethod").single()
    #expect(unknown as AnyObject === FlutterMethodNotImplemented)

    h.available = false
    let unavailable = try invoke(client, "probe", ["capability": "loginWeb"]).single()
    let probe = try #require(unavailable as? [String: Any])
    #expect((probe["supported"] as? NSNumber)?.boolValue == false)
    let login = invoke(client, "loginWeb")
    try login.checkError("unsupported")
    #expect(h.makeSessionCalls == 0)
    #expect(h.created.isEmpty)
  }

  @Test func loginWaitsForHttpOnlyMusicUAndReturnsOnlyCookieString() throws {
    let h = Harness()
    let client = attach(h)
    let replies = invoke(client, "loginWeb")
    #expect(replies.values.isEmpty)
    #expect(h.makeSessionCalls == 1)
    #expect(h.requestedURLs == [AuthWebViewPolicy.loginURL])
    let session = try #require(h.created.first)
    #expect(session.startCount == 1)
    #expect(h.timeout.delays == [180])
    #expect(session.closeCount == 0)

    // 没拿到 MUSIC_U、只有非官方域 cookie 都不得成功。
    session.authorize([
      AuthCookie(
        name: "__csrf", value: "csrf", domain: ".163.com", isHTTPOnly: false, isSecure: true)
    ])
    session.authorize([AuthCookie(
      name: "MUSIC_U", value: "evil", domain: "evil.example", isHTTPOnly: false, isSecure: true)])
    session.authorize([AuthCookie(
      name: "MUSIC_U", value: "", domain: ".music.163.com", isHTTPOnly: true, isSecure: true)])
    #expect(replies.values.isEmpty)

    session.authorize([
      musicCookie("token"),
      AuthCookie(
        name: "__csrf", value: "csrf", domain: ".163.com", isHTTPOnly: false, isSecure: true),
      AuthCookie(
        name: "ignored", value: "x", domain: "evil.example", isHTTPOnly: false, isSecure: true),
    ])
    let value = try replies.single()
    #expect((value as? String) == "MUSIC_U=token; __csrf=csrf")
    #expect(session.closeCount == 1)
    #expect(h.timeout.cancellations == 1)

    // 收尾后的迟到回执和重复关闭均被丢弃。
    session.authorize([musicCookie("late")])
    session.closeByUser()
    session.fail(.hostError)
    #expect(replies.values.count == 1)
    #expect(session.closeCount == 1)
  }

  @Test func closeCancelTimeoutAndFailureReplyExactlyOnce() throws {
    // 用户关闭：明确取消。
    do {
      let h = Harness()
      let client = attach(h)
      let replies = invoke(client, "loginWeb")
      let session = try #require(h.created.first)
      session.closeByUser()
      try replies.checkError("cancelled")
      #expect(session.closeCount == 1)
      #expect(h.timeout.cancellations == 1)
      session.closeByUser()
      session.authorize([musicCookie("late")])
      #expect(replies.values.count == 1)
      #expect(session.closeCount == 1)
    }

    // 超时：只回 timeout 一次，关闭会话并忽略重复超时/迟到回执。
    do {
      let h = Harness()
      let client = attach(h)
      let replies = invoke(client, "loginWeb")
      let session = try #require(h.created.first)
      h.timeout.fire()
      try replies.checkError("timeout")
      #expect(session.closeCount == 1)
      h.timeout.fire()
      session.closeByUser()
      session.authorize([musicCookie("late")])
      #expect(replies.values.count == 1)
      #expect(session.closeCount == 1)
    }

    // 宿主失败：拒绝/不可用/内部错误分别映射，且只完成一次。
    let failures: [(AuthWebFailure, String)] = [
      (AuthWebFailure.denied, "denied"),
      (.unavailable, "unsupported"),
      (.hostError, "hostError"),
    ]
    for (failure, code) in failures {
      let h = Harness()
      let client = attach(h)
      let replies = invoke(client, "loginWeb")
      let session = try #require(h.created.first)
      session.fail(failure)
      try replies.checkError(code)
      #expect(session.closeCount == 1)
      session.fail(failure)
      session.closeByUser()
      #expect(replies.values.count == 1)
    }
  }

  @Test func constructionFailureIsUnsupportedNotFakeSuccess() throws {
    let h = Harness()
    h.constructionFails = true
    let client = attach(h)
    try invoke(client, "loginWeb").checkError("unsupported")
    #expect(h.makeSessionCalls == 1)
    #expect(h.created.isEmpty)
    #expect(h.timeout.delays.isEmpty)
  }

  @Test func rejectsMalformedLoginArgumentsAndBusySecondRequest() throws {
    let h = Harness()
    let client = attach(h)
    let malformedLoginArguments: [Any?] = [
      ["url": "https://evil.example/"],
      ["title": "x"],
      "https://evil.example/",
    ]
    for arguments in malformedLoginArguments {
      try invoke(client, "loginWeb", arguments).checkError("denied")
    }
    #expect(h.makeSessionCalls == 0)

    let first = invoke(client, "loginWeb")
    let firstSession = try #require(h.created.first)
    try invoke(client, "loginWeb").checkError("not_ready")
    #expect(h.makeSessionCalls == 1)

    firstSession.authorize([musicCookie("one")])
    let firstValue = try first.single()
    #expect((firstValue as? String) == "MUSIC_U=one")

    // 第二次登录是新代次：旧会话迟到回执不得完成新登录。
    let second = invoke(client, "loginWeb")
    #expect(second.values.isEmpty)
    let secondSession = try #require(h.created.last)
    #expect(h.created.count == 2)
    firstSession.authorize([musicCookie("late")])
    firstSession.closeByUser()
    firstSession.fail(.denied)
    #expect(second.values.isEmpty)
    secondSession.authorize([musicCookie("two")])
    let secondValue = try second.single()
    #expect((secondValue as? String) == "MUSIC_U=two")
  }

  @Test func channelRebuildCancelsActiveLoginOnce() throws {
    let h = Harness()
    let client = attach(h)
    let active = invoke(client, "loginWeb")
    let session = try #require(h.created.first)
    let channels = try #require(h.channels)
    let replacement = AuthLoopbackMessenger()
    let open = OpenBridge(canOpen: { _ in false }, open: { _, _ in })
    channels.register(
      on: replacement,
      openBridge: open,
      authBridge: h.bridge,
      activityBridge: unavailableActivityBridge(for: h)
    ) {}

    try active.checkError("cancelled")
    #expect(session.closeCount == 1)
    #expect(h.timeout.cancellations == 1)
    #expect(h.messenger.handlers.isEmpty)
    #expect(
      replacement.registrations.sorted() == ["ncm/apple_paths", "ncm/auth", "ncm/files", "ncm/open"])
    session.closeByUser()
    session.authorize([musicCookie("late")])
    #expect(active.values.count == 1)
    #expect(session.closeCount == 1)
  }
}
