import Flutter
import Foundation
import Testing
import UIKit
@testable import Runner

private let endpoint = "https://cdn.invalid/sample?q=1%2F2"
private let origin = "https://music.163.com/"
private let arguments: [String: Any] = [
  "url": endpoint, "filename": "example.bin",
  "headers": ["Referer": origin, "User-Agent": "Test/1"],
]

/// No live requests, UI or provider access. Only synthetic bytes in a fresh sandbox directory.
private final class DownloadFixture {
  let fm = FileManager.default
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  var folder: URL { root.appendingPathComponent("picked", isDirectory: true) }
  var destination: URL { folder.appendingPathComponent("example.bin") }
  var temporary: URL { root.appendingPathComponent("response.tmp") }
  let bytes = Data([1, 2, 3, 4])
  var starts = 0
  var stops = 0
  var granted = true
  var onStop: () -> Void = {}

  init() throws { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
  deinit { try? fm.removeItem(at: root) }

  var access: FileAccess {
    FileAccess(temporary: root, beginAccess: { url in
      #expect(!Thread.isMainThread)
      #expect(url == self.folder)
      self.starts += 1
      guard self.granted else { return nil }
      return {
        self.stops += 1
        self.onStop()
      }
    })
  }

  func sample(_ status: Int = 200, url: String = endpoint, size: Int = 4) throws -> (URL, URLResponse) {
    let location = try #require(URL(string: url))
    let response = try #require(HTTPURLResponse(url: location, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "\(size)"]))
    try bytes.write(to: temporary)
    return (temporary, response)
  }

  var service: Download {
    Download(fetch: { session, request in
      #expect(session.delegate is DownloadPolicy)
      #expect(request.url?.absoluteString == endpoint)
      #expect(self.starts == 1 && self.stops == 0)
      return try self.sample()
    })
  }

  func check(_ contents: [String] = []) throws {
    #expect(starts == 1)
    #expect(stops == (granted ? 1 : 0))
    #expect(!fm.fileExists(atPath: temporary.path))
    let names = try fm.contentsOfDirectory(atPath: folder.path)
    #expect(names == contents)
  }
}

@MainActor
struct DownloadTests {
  private var call: FlutterMethodCall { FlutterMethodCall(methodName: "download", arguments: arguments) }

  private func decode(_ result: Any?) -> String {
    #expect(Thread.isMainThread)
    if let error = result as? FlutterError {
      #expect(error.message == nil)
      #expect(error.details == nil)
      return error.code
    }
    return result as? String ?? "invalid"
  }

  private func save(_ service: Download, _ files: DownloadFixture) async -> String {
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: files.access, downloader: service) { shown = $0; return true }
    defer { withExtendedLifetime(bridge) {} }
    return await withCheckedContinuation { reply in
      bridge.handle(call) { reply.resume(returning: self.decode($0)) }
      guard let shown else { Issue.record("No picker"); return }
      #expect(shown.title == "example.bin")
      #expect(!shown.allowsMultipleSelection)
      bridge.documentPicker(shown, didPickDocumentsAt: [files.folder])
      bridge.documentPickerWasCancelled(shown)
    }
  }

  @Test func probeAndInvalidRequestsDoNotPresentOrFetch() {
    var probe: [String: Any]?
    DocumentPickerBridge.system().handle(FlutterMethodCall(methodName: "probe", arguments: ["capability": "download"])) {
      probe = $0 as? [String: Any]
    }
    #expect(probe?["protocolVersion"] as? Int == 1)
    #expect(probe?["supported"] as? Bool == true)
    let service = Download(fetch: { _, _ in Issue.record("Unexpected request"); throw FileAccess.Failure.failed })
    let bridge = DocumentPickerBridge(access: FileAccess(), downloader: service) { _ in
      Issue.record("Unexpected panel"); return false
    }
    var bad: [[String: Any]] = [["directory": "/tmp"], ["headers": ["User-Agent": "Test"]],
      ["headers": ["Referer": origin, "X-Extra": "x"]], ["headers": ["Referer": "https://other.invalid/"]],
      ["headers": ["Referer": origin, "User-Agent": "Test\r\nX: bad"]]]
    for name in ["", "a/b", "..", ".hidden", "a:b", "a\0b"] { bad.append(["filename": name]) }
    for url in ["file:///sample", "http://cdn.invalid/", "https://cdn.invalid:8443/", "https://cdn.invalid/%0a"] {
      bad.append(["url": url])
    }
    var replies: [String] = []
    for change in bad {
      let args = arguments.merging(change) { _, new in new }
      bridge.handle(FlutterMethodCall(methodName: "download", arguments: args)) { replies.append(self.decode($0)) }
    }
    #expect(replies == Array(repeating: "permission_denied", count: bad.count))
  }

  @Test func redirectsOnlyRebuildSameOriginHTTPS() throws {
    let source = try #require(DownloadRequest(arguments))
    let policy = DownloadPolicy(source)
    let session = URLSession(configuration: DownloadPolicy.configuration())
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: source.url) // deliberately never resumed
    let response = try #require(HTTPURLResponse(url: source.url, statusCode: 302, httpVersion: nil, headerFields: nil))
    func follow(_ raw: String) throws -> URLRequest? {
      var proposed = URLRequest(url: try #require(URL(string: raw)))
      proposed.httpMethod = "POST"
      proposed.setValue("x", forHTTPHeaderField: "X-Extra")
      var replies: [URLRequest?] = []
      policy.urlSession(session, task: task, willPerformHTTPRedirection: response,
                        newRequest: proposed) { replies.append($0) }
      #expect(replies.count == 1)
      return replies.first ?? nil
    }
    for url in ["http://cdn.invalid/x", "https://other.invalid/x", "https://cdn.invalid:444/x", "file:///x"] {
      let denied = try follow(url)
      #expect(denied == nil)
    }
    let next = try #require(try follow("https://cdn.invalid:443/next"))
    #expect(next.httpMethod == "GET")
    #expect(next.allHTTPHeaderFields?.count == 2)
    #expect(next.value(forHTTPHeaderField: "Referer") == origin)
    #expect(next.value(forHTTPHeaderField: "User-Agent") == "Test/1")
  }

  @Test func cancellationBusyAndStalePanelsCannotBeginAccess() throws {
    let files = try DownloadFixture()
    var panels: [UIDocumentPickerViewController] = []
    let bridge = DocumentPickerBridge(access: files.access, downloader: files.service) { panels.append($0); return true }
    var replies: [String] = []
    let receive: FlutterResult = { replies.append(self.decode($0)) }
    bridge.handle(call, result: receive)
    bridge.handle(call, result: receive)
    try #require(panels.count == 1)
    bridge.documentPickerWasCancelled(panels[0])
    bridge.handle(call, result: receive)
    try #require(panels.count == 2)
    bridge.documentPicker(panels[0], didPickDocumentsAt: [files.folder])
    bridge.documentPicker(panels[1], didPickDocumentsAt: [])
    #expect(replies == ["not_ready", "cancelled", "permission_denied"])
    #expect(files.starts == 0)
  }

  @Test func receiptAfterPublicationAndScopeCloseOnly() async throws {
    let files = try DownloadFixture()
    let result = await save(files.service, files)
    #expect(result == files.destination.path)
    try files.check(["example.bin"])
    let data = try Data(contentsOf: files.destination)
    #expect(data == files.bytes)
  }

  @Test func disconnectedAndTimeoutDoNotLeakErrors() async throws {
    for (code, expected) in [(URLError.Code.notConnectedToInternet, "host_error"),
                             (.networkConnectionLost, "host_error"), (.timedOut, "timeout")] {
      let files = try DownloadFixture()
      let service = Download(fetch: { _, _ in throw URLError(code, userInfo: [NSLocalizedDescriptionKey: "detail"]) })
      let result = await save(service, files)
      #expect(result == expected)
      try files.check()
    }
  }

  @Test func rejectedAndIncompleteResponsesLeaveNothing() async throws {
    for (status, url, size, expected) in [(302, endpoint, 4, "permission_denied"),
        (200, "https://other.invalid/", 4, "permission_denied"), (206, endpoint, 4, "host_error"),
        (503, endpoint, 4, "host_error"), (200, endpoint, 9, "host_error")] {
      let files = try DownloadFixture()
      let service = Download(fetch: { _, _ in try files.sample(status, url: url, size: size) })
      let result = await save(service, files)
      #expect(result == expected)
      try files.check()
    }
  }

  @Test func expiredScopeAndDirectoryReplacementHaveNoFallback() async throws {
    for granted in [false, true] {
      let files = try DownloadFixture()
      files.granted = granted
      let old = files.root.appendingPathComponent("old")
      let service = Download(fetch: { _, _ in
        #expect(granted)
        try files.fm.moveItem(at: files.folder, to: old)
        try files.fm.createDirectory(at: files.folder, withIntermediateDirectories: false)
        return try files.sample()
      })
      let result = await save(service, files)
      #expect(result == "permission_denied")
      try files.check()
      if granted {
        let original = try files.fm.contentsOfDirectory(atPath: old.path)
        #expect(original.isEmpty)
      }
    }
  }

  @Test func shortOrFailedCopyCleansStaging() async throws {
    for fail in [false, true] {
      let files = try DownloadFixture()
      var service = files.service
      service.copy = { _, output in
        #expect(!files.fm.fileExists(atPath: files.destination.path))
        try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: Data([1]))
        if fail { throw FileAccess.Failure.failed }
      }
      let result = await save(service, files)
      #expect(result == "host_error")
      try files.check()
    }
  }

  @Test func conflictOrLinkNeverOverwritesUserFiles() async throws {
    for link in [false, true] {
      let files = try DownloadFixture()
      let other = files.root.appendingPathComponent("other")
      try Data([42]).write(to: link ? other : files.destination)
      if link { try files.fm.createSymbolicLink(at: files.destination, withDestinationURL: other) }
      let result = await save(files.service, files)
      #expect(["host_error", "permission_denied"].contains(result))
      try files.check(["example.bin"])
      let saved = try Data(contentsOf: files.destination)
      #expect(saved == Data([42]))
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func teardownOrOwnerLossDiscardsLateSuccessAndReleasesOnce() async throws {
    for destroy in [false, true] {
      let files = try DownloadFixture()
      var ready: AsyncStream<CheckedContinuation<Void, Never>>.Continuation!
      let paused = AsyncStream<CheckedContinuation<Void, Never>> { ready = $0 }
      var stopped: AsyncStream<Void>.Continuation!
      let closed = AsyncStream<Void> { stopped = $0 }
      files.onStop = { stopped.finish() }
      let service = Download(fetch: { _, _ in
        await withCheckedContinuation { (pause: CheckedContinuation<Void, Never>) in
          _ = ready.yield(pause)
        }
        return try files.sample() // ignore cancellation
      })
      var panels: [UIDocumentPickerViewController] = []
      var replies: [String] = []
      let receive: FlutterResult = { replies.append(self.decode($0)) }
      var bridge: DocumentPickerBridge? = DocumentPickerBridge(access: files.access, downloader: service) {
        panels.append($0); return true
      }
      bridge?.handle(call, result: receive)
      try #require(panels.count == 1)
      bridge?.documentPicker(panels[0], didPickDocumentsAt: [files.folder])
      var iterator = paused.makeAsyncIterator()
      let continuation = await iterator.next()
      #expect(replies.isEmpty)
      if destroy {
        weak var owner = bridge
        bridge = nil
        #expect(owner == nil)
      } else {
        bridge?.cancelActive()
        bridge?.handle(call, result: receive)
      }
      continuation?.resume()
      for await _ in closed {}
      if !destroy {
        try #require(panels.count == 2)
        bridge?.documentPickerWasCancelled(panels[1])
      }
      #expect(replies == (destroy ? [] : ["not_ready", "cancelled"]))
      try files.check()
    }
  }
}
