import Flutter
import Foundation
import UIKit
import XCTest
@testable import Runner

/// Synthetic bytes and a test-only security scope; never present an actual picker.
final class DocumentPickerTests: XCTestCase {
  private let fm = FileManager.default
  private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  private var directory: URL { root.appendingPathComponent("cloud_upload", isDirectory: true) }
  private var source: URL { root.appendingPathComponent("private-title.WAV") }
  private let bytes = Data([0x01, 0x02, 0x03, 0x04])

  override func setUpWithError() throws {
    try super.setUpWithError()
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    try bytes.write(to: source)
  }

  override func tearDownWithError() throws {
    try fm.removeItem(at: root)
    try super.tearDownWithError()
  }

  private var files: FileAccess {
    FileAccess(temporary: root, beginAccess: { _ in return {} })
  }

  private var pick: FlutterMethodCall {
    FlutterMethodCall(methodName: "pickFile", arguments: ["directory": directory.path])
  }

  private func checkError(_ value: Any?, _ expected: String) {
    let error = value as? FlutterError
    XCTAssertEqual(error?.code, expected)
    XCTAssertNil(error?.details)
    XCTAssertNil(error?.message)
  }

  private func checkFailure(
    _ result: Result<FileAccess.Copy, FileAccess.Failure>, _ expected: FileAccess.Failure
  ) {
    guard case .failure(let failure) = result else { return XCTFail("unexpected success") }
    XCTAssertEqual(failure, expected)
  }

  @MainActor
  func testProbeIsPureAndOtherOperationsAreUnimplemented() {
    let bridge = DocumentPickerBridge(access: files) { _ in XCTFail("unexpected UI"); return false }
    for capability in ["pickFile", "pickDirectory", "download", "share", "copyImage", "saveImage"] {
      let supported = ["pickFile", "pickDirectory", "saveImage", "share", "copyImage"].contains(capability)
      let probe = FlutterMethodCall(methodName: "probe", arguments: ["capability": capability])
      var responses = 0
      bridge.handle(probe) { value in
        responses += 1
        let map = value as? [String: Any]
        XCTAssertEqual(map?["protocolVersion"] as? Int, 1)
        XCTAssertEqual(map?["supported"] as? Bool, supported)
      }
      if !supported {
        bridge.handle(FlutterMethodCall(methodName: capability, arguments: nil)) { value in
          responses += 1
          XCTAssertTrue(value as AnyObject === FlutterMethodNotImplemented)
        }
      }
      XCTAssertEqual(responses, supported ? 1 : 2)
    }
    XCTAssertFalse(fm.fileExists(atPath: directory.path))
  }

  @MainActor
  func testRejectsBadArgumentsAndEscapesBeforePresentation() {
    let bridge = DocumentPickerBridge(access: files) { _ in XCTFail("unexpected UI"); return false }
    let invalid: [Any?] = [nil, [String: String](), ["directory": 3], ["directory": ""],
                          ["directory": directory.path, "url": source.path]]
    let paths = ["cloud_upload", root.path, directory.path + "/..", directory.path + "\0",
                 root.path + "/other/../cloud_upload", directory.path + "2", "/tmp/cloud_upload"]
    var responses = 0
    for args in invalid {
      bridge.handle(FlutterMethodCall(methodName: "pickFile", arguments: args)) { value in
        responses += 1
        self.checkError(value, "invalid_arguments")
      }
    }
    for path in paths {
      let call = FlutterMethodCall(methodName: "pickFile", arguments: ["directory": path])
      bridge.handle(call) { value in
        responses += 1
        self.checkError(value, "permission_denied")
      }
    }
    XCTAssertEqual(responses, invalid.count + paths.count)
    XCTAssertFalse(fm.fileExists(atPath: directory.path))
  }

  @MainActor
  func testDismissalBusyAndStaleDelegatesReplyOnlyOnce() throws {
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: files) { shown = $0; return true }
    var replies: [Any?] = []
    let receive: FlutterResult = { replies.append($0) }
    bridge.handle(pick, result: receive)
    let first = try XCTUnwrap(shown)
    XCTAssertFalse(first.allowsMultipleSelection)
    XCTAssertTrue(first.delegate === bridge)
    bridge.handle(pick, result: receive)
    bridge.documentPickerWasCancelled(first)
    bridge.documentPickerWasCancelled(first)
    XCTAssertNil(first.delegate)
    bridge.handle(pick, result: receive)
    let second = try XCTUnwrap(shown)
    bridge.documentPicker(first, didPickDocumentsAt: [source])
    bridge.presentationControllerDidDismiss(
      UIPresentationController(presentedViewController: second, presenting: UIViewController()))
    bridge.documentPickerWasCancelled(second)
    bridge.handle(pick, result: receive)
    bridge.cancelActive()
    bridge.cancelActive()
    let codes = replies.compactMap { ($0 as? FlutterError)?.code }
    XCTAssertEqual(replies.count, 4)
    XCTAssertEqual(codes, ["not_ready", "cancelled", "cancelled", "not_ready"])
  }

  @MainActor
  func testUnavailablePresenterAndInvalidSelectionsAreNotCancellation() throws {
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: files) { shown = $0; return true }
    var replies: [Any?] = []
    for urls in [[], [source, source]] {
      bridge.handle(pick) { replies.append($0) }
      bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: urls)
    }
    DocumentPickerBridge(access: files) { _ in false }.handle(pick) { replies.append($0) }
    XCTAssertEqual(replies.compactMap { ($0 as? FlutterError)?.code },
                   ["permission_denied", "permission_denied", "not_ready"])
  }

  @MainActor
  func testCopyClosesScopeBeforeReplyAndNeverReturnsExternalPath() async throws {
    let closed = expectation(description: "access closed once")
    let replied = expectation(description: "reply once")
    let access = FileAccess(temporary: root, beginAccess: { _ in
      XCTAssertFalse(Thread.isMainThread)
      return { closed.fulfill() }
    })
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: access) { shown = $0; return true }
    var basename: String?
    bridge.handle(pick) { value in
      XCTAssertTrue(Thread.isMainThread)
      basename = value as? String
      replied.fulfill()
    }
    let controller = try XCTUnwrap(shown)
    bridge.documentPicker(controller, didPickDocumentsAt: [source])
    bridge.documentPickerWasCancelled(controller)
    bridge.documentPicker(controller, didPickDocumentsAt: [source])
    await fulfillment(of: [closed, replied], timeout: 5, enforceOrder: true)
    let name = try XCTUnwrap(basename)
    XCTAssertTrue(name.range(of: #"^minincm-[A-F0-9-]{36}\.wav$"#, options: .regularExpression) != nil)
    XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), bytes)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 1)
  }

  @MainActor
  func testDeniedScopeNeverFallsBackToReadableFile() async throws {
    var shown: UIDocumentPickerViewController?
    let access = FileAccess(temporary: root, beginAccess: { _ in nil })
    let bridge = DocumentPickerBridge(access: access) { shown = $0; return true }
    let replied = expectation(description: "denied")
    bridge.handle(pick) { value in
      self.checkError(value, "permission_denied")
      replied.fulfill()
    }
    bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: [source])
    await fulfillment(of: [replied], timeout: 5)
    XCTAssertFalse(fm.fileExists(atPath: directory.path))
  }

  @MainActor
  func testEngineReplacementIgnoresLateSuccess() async throws {
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: files) { shown = $0; return true }
    var oldReplies: [Any?] = []
    bridge.handle(pick) { oldReplies.append($0) }
    bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: [source])
    // No main-actor yield before detach and reuse: the first result is still pending.
    bridge.cancelActive()
    let completed = expectation(description: "new request completed")
    var newReplies: [Any?] = []
    bridge.handle(pick) { value in
      newReplies.append(value)
      completed.fulfill()
    }
    bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: [source])
    await fulfillment(of: [completed], timeout: 5)
    XCTAssertEqual(oldReplies.count, 1)
    checkError(oldReplies.first ?? nil, "not_ready")
    XCTAssertEqual(newReplies.count, 1)
    let name = try XCTUnwrap(newReplies.first as? String)
    // Stale cleanup is enqueued from the main actor before the new reply.
    for _ in 0..<100 {
      if try fm.contentsOfDirectory(atPath: directory.path).count == 1 { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path), [name])
  }

  func testRevokedAccessCleansPartialCopyAndClosesScope() throws {
    var stops = 0
    let access = FileAccess(
      temporary: root, beginAccess: { _ in return { stops += 1 } },
      transfer: { _, output in
        try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: Data([1]))
        throw FileAccess.Failure.denied
      })
    checkFailure(access.importAudio(source), .denied)
    XCTAssertEqual(stops, 1)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
  }

  func testSwappedOutputIsNotPublishedOrRemoved() throws {
    let id = UUID()
    let destination = directory.appendingPathComponent("minincm-\(id.uuidString).wav")
    let access = FileAccess(
      temporary: root, beginAccess: { _ in return {} }, newID: { id },
      transfer: { _, output in
        try FileHandle(fileDescriptor: output, closeOnDealloc: false).write(contentsOf: self.bytes)
        try self.fm.removeItem(at: destination)
        try Data([9]).write(to: destination)
      })
    checkFailure(access.importAudio(source), .denied)
    XCTAssertEqual(try Data(contentsOf: destination), Data([9]))
  }

  func testRepeatedSourceIsUniqueAndCreationNeverOverwrites() throws {
    let first = try files.importAudio(source).get()
    let second = try files.importAudio(source).get()
    XCTAssertNotEqual(first.name, second.name)
    let id = UUID()
    let existing = directory.appendingPathComponent("minincm-\(id.uuidString).wav")
    let fixed = FileAccess(temporary: root, beginAccess: { _ in return {} }, newID: { id })
    try Data([9]).write(to: existing)
    checkFailure(fixed.importAudio(source), .failed)
    XCTAssertEqual(try Data(contentsOf: existing), Data([9]))
    try fm.removeItem(at: existing)
    try fm.createSymbolicLink(at: existing, withDestinationURL: source)
    XCTAssertThrowsError(try fixed.importAudio(source).get())
    XCTAssertEqual(try Data(contentsOf: source), bytes)
    XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: existing.path))
  }

  func testRefusesLinksDirectoriesEmptyOrNonAudioSources() throws {
    let link = root.appendingPathComponent("link.wav")
    try fm.createSymbolicLink(at: link, withDestinationURL: source)
    checkFailure(files.importAudio(link), .denied)
    let ancestor = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: ancestor, withDestinationURL: root)
    let indirect = ancestor.appendingPathComponent(source.lastPathComponent)
    XCTAssertThrowsError(try files.importAudio(indirect).get())
    let folder = root.appendingPathComponent("folder.wav", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    checkFailure(files.importAudio(folder), .denied)
    let other = root.appendingPathComponent("other.txt")
    try bytes.write(to: other)
    checkFailure(files.importAudio(other), .denied)
    try Data().write(to: source)
    checkFailure(files.importAudio(source), .failed)
    try fm.removeItem(at: source)
    checkFailure(files.importAudio(source), .denied)
    XCTAssertFalse(fm.fileExists(atPath: directory.path))
  }

  func testSymlinkedDestinationCannotRedirectCopyOrCleanup() throws {
    let foreign = root.appendingPathComponent("elsewhere", isDirectory: true)
    try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
    let victim = foreign.appendingPathComponent("minincm-\(UUID().uuidString).wav")
    try bytes.write(to: victim)
    try fm.createSymbolicLink(at: directory, withDestinationURL: foreign)
    XCTAssertThrowsError(try files.importAudio(source).get())
    files.removeExpired(now: Date().addingTimeInterval(3 * 86400))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: foreign.path), [victim.lastPathComponent])
  }

  func testCleanupOnlyExpiresRegularOwnedCopies() throws {
    let expired = try files.importAudio(source).get()
    let fresh = try files.importAudio(source).get()
    let old = Date().addingTimeInterval(-2 * 86400)
    let foreign = directory.appendingPathComponent("minincm-other.wav")
    try bytes.write(to: foreign)
    let folder = directory.appendingPathComponent("minincm-\(UUID().uuidString).wav")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    for url in [foreign, folder, directory.appendingPathComponent(expired.name)] {
      try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
    }
    let link = directory.appendingPathComponent("minincm-\(UUID().uuidString).wav")
    try fm.createSymbolicLink(at: link, withDestinationURL: foreign)
    files.removeExpired()
    let kept = Set(try fm.contentsOfDirectory(atPath: directory.path))
    XCTAssertEqual(kept, [fresh.name, folder.lastPathComponent, foreign.lastPathComponent,
                          link.lastPathComponent])
    files.discard(fresh)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 3)
  }
}
