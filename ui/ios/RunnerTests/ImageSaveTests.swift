import Flutter
import Foundation
import UIKit
import XCTest
@testable import Runner

/// Synthetic bytes, private fixtures and explicit fake scopes. Never present UIKit.
final class ImageSaveTests: XCTestCase {
  private let fm = FileManager.default
  private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  private var chosen: URL { root.appendingPathComponent("chosen", isDirectory: true) }
  private var other: URL { root.appendingPathComponent("other", isDirectory: true) }
  private var destination: URL { chosen.appendingPathComponent(fixtureName) }
  private let fixtureName = "a #1.png"
  private let bytes = Data([1, 2, 3, 4])
  private let token = Data([8, 9])
  private var progress: Progress { Progress(totalUnitCount: 1) }
  private var image: ImageSave.Image { ImageSave.Image(bytes: bytes, filename: fixtureName)! }
  private var access: FileAccess { FileAccess(temporary: root, beginAccess: { _ in return {} }) }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try fm.createDirectory(at: chosen, withIntermediateDirectories: true)
    try fm.createDirectory(at: other, withIntermediateDirectories: false)
  }

  override func tearDownWithError() throws {
    try fm.removeItem(at: root)
    try super.tearDownWithError()
  }

  private func service(_ files: FileAccess? = nil) -> ImageSave {
    let url = chosen
    let support = root
    let data = token
    var save = ImageSave(access: files ?? access)
    save.support = { support }
    save.bookmark = { _ in data }
    save.resolve = { bookmark in
      guard bookmark == data else { throw FileAccess.Failure.denied }
      return (url, false)
    }
    return save
  }

  private func denied(_ operation: @autoclosure () throws -> String) {
    XCTAssertThrowsError(try operation()) { error in
      XCTAssertEqual(ImageSave.failure(error), .denied)
    }
  }

  func testSelectionSurvivesRecreationAndSaveUsesFreshScope() throws {
    // Exercise Foundation's actual iOS bookmark round trip on a local fixture.
    var scopes = 0
    var stops = 0
    let files = FileAccess(temporary: root, beginAccess: { url in
      XCTAssertEqual(scopes, stops)
      scopes += 1
      return { stops += 1 }
    })
    var picker = ImageSave(access: files)
    picker.support = { self.root }
    let path = try picker.remember(chosen, progress: progress)
    XCTAssertEqual(path, chosen.path)
    XCTAssertEqual(stops, 2)
    var restarted = ImageSave(access: files)
    restarted.support = picker.support
    let saved = try restarted.save(image, directory: path, progress: progress)
    XCTAssertEqual(saved, destination.path)
    XCTAssertEqual(try Data(contentsOf: destination), bytes)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: chosen.path), [fixtureName])
    XCTAssertEqual(stops, 3)
    XCTAssertEqual(scopes, stops)
  }

  func testNoGrantWrongPathStaleMovedAndRevokedAreDeniedWithoutFallback() throws {
    let path = chosen.path
    denied(try service().save(image, directory: path, progress: progress))
    _ = try service().remember(chosen, progress: progress)
    let noScope = FileAccess(temporary: root, beginAccess: { _ in nil })
    denied(try service(noScope).save(image, directory: path, progress: progress))
    denied(try service(noScope).remember(other, progress: progress))
    var save = service()
    save.resolve = { _ in XCTFail("lookup mismatch must precede resolution"); return (self.chosen, false) }
    for wrong in [other.path, path + "/..", path + "/", path + "\0"] {
      denied(try save.save(image, directory: wrong, progress: progress))
    }
    save.resolve = { _ in (self.chosen, true) }
    denied(try save.save(image, directory: path, progress: progress))
    save.resolve = { _ in (self.other, false) }
    denied(try save.save(image, directory: path, progress: progress))
    save.resolve = { _ in throw CocoaError(.fileReadCorruptFile) }
    denied(try save.save(image, directory: path, progress: progress))
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: path).isEmpty)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
  }

  func testResolvingToAReplacementDirectoryAtTheSamePathIsDenied() throws {
    let save = service()
    let path = try save.remember(chosen, progress: progress)
    let moved = root.appendingPathComponent("original", isDirectory: true)
    try fm.moveItem(at: chosen, to: moved)
    try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
    // The resolver still returns the old path and incorrectly marks it fresh.
    denied(try service().save(image, directory: path, progress: progress))
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: path).isEmpty)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: moved.path).isEmpty)
  }

  func testFailedReplacementKeepsPreviousGrant() throws {
    _ = try service().remember(chosen, progress: progress)
    var save = service()
    save.resolve = { _ in (self.other, true) }
    denied(try save.remember(other, progress: progress))
    save.bookmark = { _ in throw CocoaError(.fileReadNoPermission) }
    denied(try save.remember(other, progress: progress))
    let saved = try service().save(image, directory: chosen.path, progress: progress)
    XCTAssertEqual(saved, destination.path)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
  }

  func testExistingFileAndSymlinkAreNeverReplacedOrRenamed() throws {
    let prior = Data([7])
    let save = service()
    try prior.write(to: destination)
    XCTAssertThrowsError(try save.save(image, picked: chosen, progress: progress))
    XCTAssertEqual(try Data(contentsOf: destination), prior)
    try fm.removeItem(at: destination)
    let victim = other.appendingPathComponent("existing")
    try prior.write(to: victim)
    try fm.createSymbolicLink(at: destination, withDestinationURL: victim)
    XCTAssertThrowsError(try save.save(image, picked: chosen, progress: progress))
    XCTAssertNoThrow(try fm.destinationOfSymbolicLink(atPath: destination.path))
    XCTAssertEqual(try Data(contentsOf: victim), prior)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: chosen.path), [fixtureName])
  }

  func testBadDirectoryLinksAndProviderMoveDoNotRedirectWrites() throws {
    var save = service()
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: root)
    denied(try save.save(image, picked: alias.appendingPathComponent("chosen"), progress: progress))
    denied(try save.remember(alias, progress: progress))
    denied(try save.save(image, picked: URL(string: "https://example.invalid/")!, progress: progress))
    try bytes.write(to: destination)
    denied(try save.save(image, picked: destination, progress: progress))
    try fm.removeItem(at: destination)
    let moved = root.appendingPathComponent("moved")
    let original = save.write
    save.write = { data, fd in
      try original(data, fd)
      try self.fm.moveItem(at: self.chosen, to: moved)
      try self.fm.createDirectory(at: self.chosen, withIntermediateDirectories: false)
    }
    denied(try save.save(image, picked: chosen, progress: progress))
    for url in [chosen, other, moved] {
      XCTAssertTrue(try fm.contentsOfDirectory(atPath: url.path).isEmpty)
    }
  }

  func testShortWritesDeniedWritesAndMidWriteConflictCleanOnlyOurStage() throws {
    var stops = 0
    let files = FileAccess(temporary: root, beginAccess: { _ in return { stops += 1 } })
    var save = service(files)
    let write = save.write
    save.write = { _, fd in try write(Data([1]), fd) }
    XCTAssertThrowsError(try save.save(image, picked: chosen, progress: progress))
    save.write = { _, fd in
      try write(Data([1]), fd)
      throw CocoaError(.fileWriteNoPermission)
    }
    denied(try save.save(image, picked: chosen, progress: progress))
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: chosen.path).isEmpty)
    save.write = { data, fd in
      try write(data, fd)
      try Data([7]).write(to: self.destination)
    }
    XCTAssertThrowsError(try save.save(image, picked: chosen, progress: progress))
    XCTAssertEqual(try Data(contentsOf: destination), Data([7]))
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: chosen.path), [fixtureName])
    XCTAssertEqual(stops, 3)
  }

  private var pick: FlutterMethodCall {
    FlutterMethodCall(methodName: "pickDirectory", arguments: ["title": "Choose"])
  }

  private func request(_ path: String? = nil) -> FlutterMethodCall {
    var args: [String: Any] = ["bytes": FlutterStandardTypedData(bytes: bytes), "filename": fixtureName]
    if let path { args["directory"] = path }
    return FlutterMethodCall(methodName: "saveImage", arguments: args)
  }

  private func check(_ value: Any?, _ code: String) {
    let error = value as? FlutterError
    XCTAssertEqual(error?.code, code)
    XCTAssertNil(error?.message)
    XCTAssertNil(error?.details)
  }

  @MainActor
  func testInvalidCallsNeverOpenPicker() {
    let bridge = DocumentPickerBridge(access: access, images: service()) { _ in
      XCTFail("unexpected picker"); return false
    }
    let typed = FlutterStandardTypedData(bytes: bytes)
    var invalid: [[String: Any]] = [
      [:], ["bytes": bytes, "filename": fixtureName], ["bytes": typed, "filename": fixtureName, "directory": 0],
      ["bytes": FlutterStandardTypedData(bytes: Data()), "filename": fixtureName],
      ["bytes": typed, "filename": fixtureName, "path": chosen.path],
      ["bytes": typed, "filename": fixtureName, "directory": ""],
    ]
    for filename in ["", " ", ".", "..", "/a", "../x", "a/b", "a\\b", "a:b", "a\0b", "x\n",
                     ".hidden.png", "wrong.txt", "no-extension", String(repeating: "x", count: 256)] {
      invalid.append(["bytes": typed, "filename": filename])
    }
    var replies = 0
    let checkInvalid: FlutterResult = { value in
      replies += 1
      self.check(value, "invalid_arguments")
    }
    for args in invalid {
      bridge.handle(FlutterMethodCall(methodName: "saveImage", arguments: args), result: checkInvalid)
    }
    bridge.handle(FlutterMethodCall(methodName: "pickDirectory", arguments: ["title": 4]),
                  result: checkInvalid)
    XCTAssertEqual(replies, invalid.count + 1)
  }

  @MainActor
  func testCancellationBusyAndLateSelectionDoNotReplaceGrant() throws {
    _ = try service().remember(chosen, progress: progress)
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: access, images: service()) { shown = $0; return true }
    var replies: [Any?] = []
    let receive: FlutterResult = { replies.append($0) }
    bridge.handle(pick, result: receive)
    let first = try XCTUnwrap(shown)
    XCTAssertEqual(first.title, "Choose")
    XCTAssertFalse(first.allowsMultipleSelection)
    bridge.handle(request(chosen.path), result: receive)
    bridge.documentPickerWasCancelled(first)
    bridge.handle(request(), result: receive)
    let second = try XCTUnwrap(shown)
    bridge.documentPicker(first, didPickDocumentsAt: [other])
    bridge.presentationControllerDidDismiss(
      UIPresentationController(presentedViewController: second, presenting: UIViewController()))
    bridge.documentPicker(second, didPickDocumentsAt: [other])
    XCTAssertEqual(replies.count, 3)
    XCTAssertEqual(replies.compactMap { ($0 as? FlutterError)?.code },
                   ["not_ready", "cancelled", "cancelled"])
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
    XCTAssertNoThrow(try service().save(image, directory: chosen.path, progress: progress))
  }

  @MainActor
  func testBridgeRemembersSelectionAndOneOffDoesNotChangeIt() async throws {
    var shown: UIDocumentPickerViewController?
    var presentations = 0
    var operations = 0
    let files = FileAccess(temporary: root, beginAccess: { _ in
      XCTAssertFalse(Thread.isMainThread)
      return { operations += 1 }
    })
    let bridge = DocumentPickerBridge(access: files, images: service(files)) {
      shown = $0; presentations += 1; return true
    }
    let picked = expectation(description: "saved grant")
    bridge.handle(pick) { value in
      XCTAssertEqual(value as? String, self.chosen.path)
      XCTAssertEqual(operations, 2)
      picked.fulfill()
    }
    bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: [chosen])
    await fulfillment(of: [picked], timeout: 5)
    let once = expectation(description: "one-off save")
    bridge.handle(request()) { value in
      XCTAssertEqual(value as? String, self.other.appendingPathComponent(self.fixtureName).path)
      XCTAssertEqual(operations, 3)
      once.fulfill()
    }
    let oneOff = try XCTUnwrap(shown)
    bridge.documentPicker(oneOff, didPickDocumentsAt: [other])
    bridge.documentPickerWasCancelled(oneOff)
    await fulfillment(of: [once], timeout: 5)
    let configured = expectation(description: "configured save")
    bridge.handle(request(chosen.path)) { value in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual(value as? String, self.destination.path)
      XCTAssertEqual(operations, 4)
      configured.fulfill()
    }
    await fulfillment(of: [configured], timeout: 5)
    XCTAssertEqual(presentations, 2)
    XCTAssertEqual(try Data(contentsOf: destination), bytes)
    XCTAssertEqual(try Data(contentsOf: other.appendingPathComponent(fixtureName)), bytes)
  }

  @MainActor
  func testBridgeWriteFailureAndConflictAreNotCancellationOrSuccess() async throws {
    var save = service()
    let path = try save.remember(chosen, progress: progress)
    let write = save.write
    save.write = { _, fd in
      try write(Data([1]), fd)
      throw CocoaError(.fileWriteOutOfSpace)
    }
    let failing = DocumentPickerBridge(access: access, images: save) { _ in
      XCTFail("no fallback picker"); return false
    }
    let failed = expectation(description: "write error")
    failing.handle(request(path)) { value in
      self.check(value, "file_error")
      failed.fulfill()
    }
    await fulfillment(of: [failed], timeout: 5)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: path).isEmpty)
    try Data([7]).write(to: destination)
    let conflict = DocumentPickerBridge(access: access, images: service()) { _ in
      XCTFail("no fallback picker"); return false
    }
    let refused = expectation(description: "conflicting destination")
    conflict.handle(request(path)) { value in
      self.check(value, "file_error")
      refused.fulfill()
    }
    await fulfillment(of: [refused], timeout: 5)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath: path), [fixtureName])
    XCTAssertEqual(try Data(contentsOf: destination), Data([7]))
  }

  @MainActor
  func testTeardownDuringWriteDropsLateReplyAndDoesNotCommit() async throws {
    var save = service()
    let write = save.write
    let staged = expectation(description: "staged")
    let release = DispatchSemaphore(value: 0)
    save.write = { data, fd in
      try write(data, fd)
      staged.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
    }
    var shown: UIDocumentPickerViewController?
    let bridge = DocumentPickerBridge(access: access, images: save) { shown = $0; return true }
    var replies = 0
    bridge.handle(request()) { value in
      replies += 1
      self.check(value, "not_ready")
    }
    bridge.documentPicker(try XCTUnwrap(shown), didPickDocumentsAt: [chosen])
    await fulfillment(of: [staged], timeout: 5)
    bridge.cancelActive()
    release.signal()
    // Queue behind the suspended save. Unconfigured saves do not install grants.
    let done = expectation(description: "no path-only permission")
    bridge.handle(request(chosen.path)) { value in
      self.check(value, "permission_denied")
      done.fulfill()
    }
    await fulfillment(of: [done], timeout: 5)
    XCTAssertEqual(replies, 1)
    XCTAssertTrue(try fm.contentsOfDirectory(atPath: chosen.path).isEmpty)
  }
}
