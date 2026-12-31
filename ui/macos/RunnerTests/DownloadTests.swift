import Foundation
import FlutterMacOS
import Testing
@testable import MiniNCM

private let sampleURL = "https://cdn.invalid/sample?q=1%2F2"
private let referer = "https://music.163.com/"
private let sampleArgs: [String: Any] = [
  "filename": "test.wav", "url": sampleURL,
  "headers": ["Referer": referer, "User-Agent": "Test/1"],
]

/// The transport is replaced before any call. Bytes are synthetic, not audio.
private final class DownloadFiles {
  let fm = FileManager.default
  let root: URL
  var temporary: URL { root.appendingPathComponent("session.tmp") }
  var selected: URL { root.appendingPathComponent("renamed.wav") }
  let bytes = Data([0, 1, 2, 3])
  var ended: [URL] = []

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
  }

  deinit { try? fm.removeItem(at: root) }

  func sample(status: Int = 200, url: String = sampleURL, size: Int = 4) throws -> (URL, URLResponse) {
    let location = try #require(URL(string: url))
    let response = try #require(HTTPURLResponse(url: location, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "\(size)"]))
    try bytes.write(to: temporary)
    return (temporary, response)
  }

  var service: Download {
    Download(fetch: { _ in try self.sample() }, endAccess: { self.ended.append($0) })
  }

  func expectClean() throws {
    let entries = try fm.contentsOfDirectory(atPath: root.path)
    #expect(entries.isEmpty)
    #expect(ended == [selected])
  }
}

@MainActor
struct DownloadTests {
  private func decode(_ value: Any?) -> String {
    #expect(Thread.isMainThread)
    if let error = value as? FlutterError {
      #expect(error.message == nil)
      #expect(error.details == nil)
      return error.code
    }
    return value as? String ?? "invalid"
  }

  private func save(_ service: Download, files: DownloadFiles) async -> String {
    let picker = DocumentPicker(store: FileAccessStore(), downloader: service) { panel, finish in
      #expect(panel == .download("test.wav"))
      finish(.success(files.selected))
      finish(.failure(.cancelled))
    }
    defer { withExtendedLifetime(picker) {} }
    return await withCheckedContinuation { reply in
      picker.handle("download", arguments: sampleArgs) { reply.resume(returning: self.decode($0)) }
    }
  }

  @Test func probeAndInvalidRequestsNeverOpenAPanelOrFetch() {
    let picker = DocumentPicker(store: FileAccessStore(), downloader: Download(fetch: { _ in
      Issue.record("Unexpected download")
      throw FileAccessError.failed
    })) { _, _ in Issue.record("Unexpected panel") }
    var probe: [String: Any]?
    picker.handle("probe", arguments: ["capability": "download"]) { probe = $0 as? [String: Any] }
    #expect(probe?["protocolVersion"] as? Int == 1)
    #expect(probe?["supported"] as? Bool == true)
    var bad: [[String: Any]] = [[:], ["directory": "/tmp"]]
    // Build the disallowed user-info case without embedding a credential-shaped URL.
    var userInfo = URLComponents(string: sampleURL)!
    userInfo.user = "fixture"
    userInfo.password = "synthetic"
    for url in ["http://cdn.invalid/sample", "file:///sample", "https:///sample", "https://@cdn.invalid/",
                userInfo.string!, "https://cdn.invalid:8443/", "https://cdn.invalid%2fx/",
                "https://cdn.invalid/\\path", "https://cdn.invalid/%0a", "https://cdn.invalid/a b"] {
      bad.append(["url": url])
    }
    for headers in [["Referer": "https://other.invalid/"], ["User-Agent": "Test"],
                    ["Referer": referer, "User-Agent": "Test\r\nX: bad"],
                    ["Referer": referer, "User-Agent": "bad\0value"],
                    ["Referer": referer, "Authorization": "not-allowed"],
                    ["Referer": referer, "cookie": "not-allowed"]] { bad.append(["headers": headers]) }
    for name in ["", "../x.wav", ".x.wav", "a:b.wav", "a\0b.wav"] { bad.append(["filename": name]) }
    var replies: [String] = []
    for change in bad {
      let args = change.isEmpty ? change : sampleArgs.merging(change) { _, value in value }
      picker.handle("download", arguments: args) { replies.append(self.decode($0)) }
    }
    #expect(replies == Array(repeating: "permission_denied", count: bad.count))
  }

  @Test func isolatedRequestsAndDelegateOnlyRebuildSameOriginHTTPS() throws {
    let config = DownloadPolicy.configuration()
    #expect(config.httpCookieStorage == nil)
    #expect(config.urlCredentialStorage == nil)
    #expect(config.urlCache == nil)
    #expect(!config.httpShouldSetCookies)
    #expect(config.httpCookieAcceptPolicy == .never)
    let request = try #require(DownloadRequest(sampleArgs))
    let first = try #require(request.request(to: request.url))
    #expect(first.url?.absoluteString == sampleURL)
    #expect(!first.httpShouldHandleCookies)
    let noAgent = try #require(DownloadRequest(["filename": "test.flac", "url": sampleURL,
                                               "headers": ["Referer": referer]]))
    #expect(noAgent.request(to: noAgent.url)?.value(forHTTPHeaderField: "User-Agent") == nil)
    // Exercise the delegate directly. This task is never resumed.
    let policy = DownloadPolicy(request)
    let session = URLSession(configuration: config)
    let task = session.dataTask(with: first)
    defer { session.invalidateAndCancel() }
    let redirect = try #require(HTTPURLResponse(url: request.url, statusCode: 302, httpVersion: nil, headerFields: nil))
    func follow(_ raw: String) throws -> URLRequest? {
      var proposed = URLRequest(url: try #require(URL(string: raw)))
      proposed.httpMethod = "POST"
      proposed.setValue("forbidden", forHTTPHeaderField: "Authorization")
      proposed.setValue("forbidden", forHTTPHeaderField: "Cookie")
      var results: [URLRequest?] = []
      policy.urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                        newRequest: proposed) { results.append($0) }
      #expect(results.count == 1)
      return results.first ?? nil
    }
    for raw in ["http://cdn.invalid/new", "https://other.invalid/new", "https://cdn.invalid:444/new",
                "https://user@cdn.invalid/new", "file:///tmp/new"] {
      let denied = try follow(raw)
      #expect(denied == nil)
    }
    let next = try #require(try follow("https://cdn.invalid:443/next"))
    #expect(next.httpMethod == "GET")
    #expect(!next.httpShouldHandleCookies)
    #expect(next.allHTTPHeaderFields?.count == 2)
    #expect(next.value(forHTTPHeaderField: "Referer") == referer)
    #expect(next.value(forHTTPHeaderField: "User-Agent") == "Test/1")
  }

  @Test func panelCancellationAndLateSelectionDoNotUnlockAnotherOperation() throws {
    let files = try DownloadFiles()
    var panels: [DocumentPicker.Completion] = []
    var replies: [String] = []
    let picker = DocumentPicker(store: FileAccessStore(), downloader: files.service) { _, finish in
      panels.append(finish)
    }
    @MainActor func start() {
      picker.handle("download", arguments: sampleArgs) { replies.append(self.decode($0)) }
    }
    start()
    start()
    try #require(panels.count == 1)
    panels[0](.failure(.cancelled))
    start()
    try #require(panels.count == 2)
    panels[0](.success(files.selected))
    start()
    panels[1](.failure(.denied))
    #expect(replies == ["not_ready", "cancelled", "not_ready", "permission_denied"])
    try files.expectClean()
  }

  @Test func receiptNamesTheClosedFileOnlyAfterCleanup() async throws {
    let files = try DownloadFiles()
    let receipt = await save(files.service, files: files)
    #expect(receipt == files.selected.path)
    #expect(files.ended == [files.selected])
    #expect(!files.fm.fileExists(atPath: files.temporary.path))
    let data = try Data(contentsOf: files.selected)
    #expect(data == files.bytes)
  }

  @Test func disconnectedAndTimedOutRequestsReleaseAccessAndReturnRedactedErrors() async throws {
    for (code, expected) in [(URLError.Code.notConnectedToInternet, "host_error"),
                             (.networkConnectionLost, "host_error"), (.timedOut, "timeout")] {
      let files = try DownloadFiles()
      var service = files.service
      service.fetch = { _ in throw URLError(code, userInfo: [NSLocalizedDescriptionKey: "private detail"]) }
      let reply = await save(service, files: files)
      #expect(reply == expected)
      try files.expectClean()
    }
  }

  @Test func nonSuccessWrongOriginOrTruncatedResponseLeavesNoFiles() async throws {
    for (status, url, size, expected) in [(302, sampleURL, 4, "permission_denied"),
        (200, "https://other.invalid/", 4, "permission_denied"), (206, sampleURL, 4, "host_error"),
        (503, sampleURL, 4, "host_error"), (200, sampleURL, 9, "host_error")] {
      let files = try DownloadFiles()
      var service = files.service
      service.fetch = { _ in try files.sample(status: status, url: url, size: size) }
      let reply = await save(service, files: files)
      #expect(reply == expected)
      try files.expectClean()
    }
  }

  @Test func expiredGrantAndShortWriteCleanUpWithoutFallback() async throws {
    let files = try DownloadFiles()
    let missing = files.root.appendingPathComponent("gone", isDirectory: true)
    try files.fm.createDirectory(at: missing, withIntermediateDirectories: false)
    let target = missing.appendingPathComponent("selected.wav")
    var service = files.service
    service.fetch = { _ in
      try files.fm.removeItem(at: missing)
      return try files.sample()
    }
    let picker = DocumentPicker(store: FileAccessStore(), downloader: service) { _, finish in
      finish(.success(target))
    }
    defer { withExtendedLifetime(picker) {} }
    let denied: String = await withCheckedContinuation { reply in
      picker.handle("download", arguments: sampleArgs) { reply.resume(returning: self.decode($0)) }
    }
    #expect(denied == "permission_denied")
    #expect(files.ended == [target])
    let entries = try files.fm.contentsOfDirectory(atPath: files.root.path)
    #expect(entries.isEmpty)
    let partial = try DownloadFiles()
    var short = partial.service
    short.copy = { _, _ in 0 }
    let failed = await save(short, files: partial)
    #expect(failed == "host_error")
    try partial.expectClean()
  }

  @Test func existingSymlinkAndMidCopyReplacementAreNeverOverwrittenOrDeleted() async throws {
    for scenario in ["existing", "symlink", "replacement"] {
      let files = try DownloadFiles()
      let saved = Data([42])
      var service = files.service
      if scenario == "replacement" {
        service.copy = { _, _ in
          do {
            try files.fm.removeItem(at: files.selected)
            try saved.write(to: files.selected)
          } catch { Issue.record("Cannot prepare replacement") }
          return -1
        }
      } else if scenario == "symlink" {
        let other = files.root.appendingPathComponent("other")
        try saved.write(to: other)
        try files.fm.createSymbolicLink(at: files.selected, withDestinationURL: other)
      } else {
        try saved.write(to: files.selected)
      }
      let reply = await save(service, files: files)
      #expect(["host_error", "permission_denied"].contains(reply))
      let data = try Data(contentsOf: files.selected)
      #expect(data == saved)
      #expect(!files.fm.fileExists(atPath: files.temporary.path))
      #expect(files.ended == [files.selected])
    }
  }

  @Test func cancelledOrDestroyedOwnerCleansEvenALateSuccessfulFetchOnce() async throws {
    for destroy in [false, true] {
      let files = try DownloadFiles()
      var readyContinuation: AsyncStream<Void>.Continuation!
      let ready = AsyncStream<Void> { readyContinuation = $0 }
      var releaseContinuation: AsyncStream<Void>.Continuation!
      let release = AsyncStream<Void> { releaseContinuation = $0 }
      var replies: [String] = []
      var service = files.service
      var closedContinuation: AsyncStream<Void>.Continuation!
      let closed = AsyncStream<Void> { closedContinuation = $0 }
      service.endAccess = { url in
        files.ended.append(url)
        closedContinuation.finish()
      }
      service.fetch = { _ in
        readyContinuation.yield(())
        var iterator = release.makeAsyncIterator()
        _ = await iterator.next()
        return try files.sample() // deliberately ignore task cancellation
      }
      var picker: DocumentPicker? = DocumentPicker(store: FileAccessStore(), downloader: service) { _, finish in
        finish(.success(files.selected))
      }
      picker?.handle("download", arguments: sampleArgs) { replies.append(self.decode($0)) }
      var readyIterator = ready.makeAsyncIterator()
      _ = await readyIterator.next()
      #expect(replies.isEmpty)
      weak var owner = picker
      if destroy {
        picker = nil
        #expect(owner == nil)
      } else {
        picker?.cancelDownload()
        picker?.cancelDownload()
      }
      defer { withExtendedLifetime(picker) {} }
      releaseContinuation.yield(())
      releaseContinuation.finish()
      // endAccess runs off the main actor. Wait for it before inspecting the fixture.
      for await _ in closed {}
      if destroy {
        #expect(replies.isEmpty)
      } else {
        for _ in 0..<100 {
          if !replies.isEmpty { break }
          try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(replies == ["cancelled"])
      }
      try files.expectClean()
    }
  }
}
