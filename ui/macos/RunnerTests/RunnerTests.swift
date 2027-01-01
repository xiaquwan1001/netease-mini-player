import Cocoa
import FlutterMacOS
import Testing
@testable import MiniNCM

/// 两端用真实的 FlutterMethodChannel 编解码，消息只在测试内往返。
private final class LoopbackMessenger: NSObject, FlutterBinaryMessenger {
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

private final class Replies {
  var values: [Any?] = []

  var only: Any? {
    #expect(values.count == 1)
    return values.first ?? nil
  }

  func expectError(_ code: String) {
    let error = only as? FlutterError
    #expect(error?.code == code)
    #expect(error?.message == nil)
    #expect(error?.details == nil)
  }
}

@MainActor
private final class OpenHost {
  let messenger = LoopbackMessenger()
  var available = true
  var checks: [URL] = []
  var attempts: [URL] = []
  var completions: [OpenBridge.Completion] = []

  lazy var bridge = OpenBridge(
    hasHandler: { [unowned self] url in
      #expect(Thread.isMainThread)
      self.checks.append(url)
      return self.available
    },
    open: { [unowned self] url, finish in
      #expect(Thread.isMainThread)
      self.attempts.append(url)
      self.completions.append(finish)
    }
  )

  init() {
    bridge.register(with: messenger)
  }

  func call(_ method: String, _ arguments: Any?) -> Replies {
    let replies = Replies()
    let client = FlutterMethodChannel(name: "ncm/open", binaryMessenger: messenger)
    client.invokeMethod(method, arguments: arguments) { value in
      #expect(Thread.isMainThread)
      replies.values.append(value)
    }
    return replies
  }
}

@MainActor
struct RunnerTests {
  @Test func registersOnceAndOnlyAdvertisesOpenURL() {
    let host = OpenHost()
    host.bridge.register(with: host.messenger)
    #expect(host.messenger.registrations == ["ncm/open"])

    for capability in ["openUrl", "embeddedMv", "openWebPage", "download", "unknown"] {
      let reply = host.call("probe", ["capability": capability]).only as? [String: Any]
      #expect(reply?.count == 2)
      #expect(reply?["protocolVersion"] as? Int == 1)
      #expect(reply?["supported"] as? Bool == (capability == "openUrl"))
    }
    for method in ["openWebPage", "play", "unknown"] {
      let reply = host.call(method, ["url": "https://media.invalid/"]).only as? NSObject
      #expect(reply === FlutterMethodNotImplemented)
    }
    #expect(host.checks.isEmpty)
    #expect(host.attempts.isEmpty)
  }

  @Test func waitsForConfirmationAndRepliesOncePerRequest() throws {
    let host = OpenHost()
    let video = "https://media.invalid/v.mp4?part=a%2Fb&offset=2"
    let link = "http://example.invalid:8080/"
    let first = host.call("openUrl", ["url": video])
    let second = host.call("openUrl", ["url": link])
    #expect(first.values.isEmpty)
    #expect(second.values.isEmpty)
    #expect(host.attempts.map(\.absoluteString) == [video, link])
    try #require(host.completions.count == 2)
    host.completions[1](false)
    host.completions[1](true)
    host.completions[0](true)
    host.completions[0](false)
    #expect(first.only as? Bool == true)
    second.expectError("denied")
    #expect(host.checks.count == 2)
    #expect(host.attempts.count == 2)
  }

  @Test func missingHandlerDoesNotLaunchOrRetry() {
    let host = OpenHost()
    host.available = false
    host.call("openUrl", ["url": "https://media.invalid/"]).expectError("no_handler")
    #expect(host.checks.count == 1)
    #expect(host.attempts.isEmpty)
  }

  @Test func rejectsUnsafeURLsAndExtraArgumentsBeforeSystemLookup() {
    let host = OpenHost()
    for url in [
      "", "relative", "//example.invalid/", "https:///empty", "http://:80/",
      "file:///tmp/test", "javascript:alert(1)", "data:text/plain,test", "custom://example.invalid",
      "https://user:pass@example.invalid/", "https://@example.invalid/", "https://:pw@example.invalid/",
      "https://user%40example.invalid/", "https://example.invalid\\@other.invalid/",
      "https://example.invalid/\r\n", "https://example.invalid/\u{0}测试", "https://example.invalid/\u{7f}",
      "https://example.invalid/%0D%0A", "https://example.invalid/?query=%00",
    ] {
      host.call("openUrl", ["url": url]).expectError("denied")
    }
    let link = "https://example.invalid/"
    let invalid: [Any?] = [
      nil, link, ["url": 123], ["url": link, "headers": [String: String]()] as [String: Any],
      ["url": link, "cookie": ""], ["url": link, "userAgent": ""],
    ]
    for arguments in invalid {
      host.call("openUrl", arguments).expectError("denied")
    }
    #expect(host.checks.isEmpty)
    #expect(host.attempts.isEmpty)
  }
}
