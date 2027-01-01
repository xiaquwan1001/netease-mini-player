import CoreFoundation
import Flutter
import Foundation
import Testing
@testable import Runner

/// 让两个真实的 FlutterMethodChannel 在进程内互通，覆盖注册和标准编解码。
private final class LoopbackMessenger: NSObject, FlutterBinaryMessenger {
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

@MainActor
private final class StubApplication {
  var available = true
  var checks = 0
  var opened: [URL] = []
  var completions: [OpenBridge.Completion] = []

  var bridge: OpenBridge {
    OpenBridge(
      canOpen: { _ in
        #expect(Thread.isMainThread)
        self.checks += 1
        return self.available
      },
      open: { url, complete in
        #expect(Thread.isMainThread)
        self.opened.append(url)
        self.completions.append(complete)
      }
    )
  }
}

@MainActor
struct RunnerTests {
  private let channels = RunnerChannels()
  private let messenger = LoopbackMessenger()
  private let app = StubApplication()
  private let media = "https://media.invalid/mv%20sample.mp4?x=a%2Fb%3D&y=1+2"

  init() {
    channels.register(on: messenger, openBridge: app.bridge, authBridge: .system) {}
  }

  private func call(_ method: String, _ arguments: Any?, channel: String = "ncm/open") -> Replies {
    let replies = Replies()
    let client = FlutterMethodChannel(name: channel, binaryMessenger: messenger)
    client.invokeMethod(method, arguments: arguments) { replies.values.append($0) }
    return replies
  }

  @Test func registrationIsIdempotentAndKeepsPathsSeparate() throws {
    channels.register(on: messenger, openBridge: app.bridge, authBridge: .system) {
      Issue.record("Plugins registered twice for one engine")
    }
    #expect(messenger.registrations.sorted() == ["ncm/apple_paths", "ncm/auth", "ncm/files", "ncm/open"])
    let files = try call("probe", ["capability": "pickFile"], channel: "ncm/files").single()
    let probe = try #require(files as? [String: Any])
    #expect(probe["protocolVersion"] as? Int == 1)
    #expect(probe["supported"] as? Bool == true)
    let value = try call("openUrl", ["url": media], channel: "ncm/apple_paths").single()
    #expect(value as AnyObject === FlutterMethodNotImplemented)
    #expect(app.checks == 0)

    let replacement = LoopbackMessenger()
    channels.register(on: replacement, openBridge: app.bridge, authBridge: .system) {}
    #expect(messenger.handlers.isEmpty)
    #expect(replacement.registrations.sorted() == ["ncm/apple_paths", "ncm/auth", "ncm/files", "ncm/open"])
  }

  @Test func probeOnlyAdvertisesOpenUrlAndDoesNotQuerySystem() throws {
    app.available = false
    for capability in ["openUrl", "openWebPage", "embeddedMv", "download", "unknown"] {
      let value = try call("probe", ["capability": capability]).single()
      let probe = try #require(value as? [String: Any])
      let version = try #require(probe["protocolVersion"] as? NSNumber)
      let supported = try #require(probe["supported"] as? NSNumber)
      #expect(CFGetTypeID(version) == CFNumberGetTypeID())
      #expect(version.intValue == 1)
      #expect(CFGetTypeID(supported) == CFBooleanGetTypeID())
      #expect(supported.boolValue == (capability == "openUrl"))
    }
    for method in ["openWebPage", "play", "dataDir", "unknown"] {
      let value = try call(method, ["url": media]).single()
      #expect(value as AnyObject === FlutterMethodNotImplemented)
    }
    #expect(app.checks == 0)
    #expect(app.opened.isEmpty)
  }

  @Test func waitsForSystemAndRepliesOncePerRequest() throws {
    let first = call("openUrl", ["url": media])
    let second = call("openUrl", ["url": "http://example.invalid/"])
    #expect(first.values.isEmpty)
    #expect(second.values.isEmpty)
    try #require(app.completions.count == 2)
    #expect(app.opened.map(\.absoluteString) == [media, "http://example.invalid/"])
    app.completions[1](false)
    app.completions[1](true)
    #expect(first.values.isEmpty)
    app.completions[0](true)
    app.completions[0](false)
    let value = try first.single()
    let opened = try #require(value as? NSNumber)
    #expect(CFGetTypeID(opened) == CFBooleanGetTypeID())
    #expect(opened.boolValue)
    try second.checkError("permission_denied")
    #expect(app.checks == 2)
    #expect(app.opened.count == 2)
  }

  @Test func noHandlerDoesNotAttemptOpen() throws {
    app.available = false
    try call("openUrl", ["url": media]).checkError("no_handler")
    #expect(app.checks == 1)
    #expect(app.opened.isEmpty)
  }

  @Test func rejectsInvalidURLsAndExtraArgumentsBeforeQueryingSystem() throws {
    for url in [
      "", "relative", "//media.invalid", "https:///path", "https://:443/path",
      "file:///tmp/sample", "javascript:alert(1)", "data:text/plain,test", "tel:123",
      "https://user@media.invalid/", "https://:pass@media.invalid/", "https://@media.invalid/",
      "https://media.invalid\\@other.invalid/", "https://%20/", "https://user%40media.invalid/",
      "https://media.invalid/%00", "https://media.invalid/\t", "https://media.invalid/%0a",
      "https://media.invalid/\r\n", "https://media.invalid/\u{7f}", "https://media.invalid/%0D%0A",
    ] {
      try call("openUrl", ["url": url]).checkError("denied")
    }
    let invalidArguments: [Any?] = [
      nil, media, ["url": 1], ["url": media, "cookie": ""],
      ["url": media, "headers": ["X-Test": "test"]] as [String: Any],
    ]
    for arguments in invalidArguments {
      try call("openUrl", arguments).checkError("denied")
    }
    #expect(app.checks == 0)
    #expect(app.opened.isEmpty)
  }
}
