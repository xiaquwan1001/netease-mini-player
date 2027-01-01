import Darwin
import Foundation
import FlutterMacOS
import Testing
@testable import MiniNCM

/// Only the panel, bookmark service and scope calls are simulated. Persistence,
/// descriptor checks, file creation and cleanup use a fresh local fixture.
private final class ImageFiles {
  let fm = FileManager.default
  let root: URL
  let folder: URL
  let bytes = Data([1, 3, 5, 7])
  var grant: URL { root.appendingPathComponent("grant.plist") }
  var target: URL { folder.appendingPathComponent("card.png") }
  var selection: URL?
  var stale = false
  var allowed = true
  var resolutions = 0
  var starts: [URL] = []
  var stops: [URL] = []

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    folder = root.appendingPathComponent("chosen folder", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit { try? fm.removeItem(at: root) }

  var images: ImageSave {
    var service = ImageSave()
    service.grantFile = { self.grant }
    service.makeBookmark = { _ in Data([42]) }
    service.resolve = { data in
      self.resolutions += 1
      guard data == Data([42]) else { throw FileAccessError.denied }
      return (self.selection ?? self.folder, self.stale)
    }
    service.startAccess = { self.starts.append($0); return self.allowed }
    service.endAccess = { self.stops.append($0) }
    return service
  }

  var args: [String: Any] {
    ["filename": "card.png", "bytes": FlutterStandardTypedData(bytes: bytes)]
  }

  var configured: [String: Any] {
    var result = args
    result["directory"] = folder.path
    return result
  }
}

@MainActor
struct ImageSaveTests {
  private func call(_ picker: DocumentPicker, _ method: String, _ arguments: [String: Any]) async
    -> Result<String, FileAccessError> {
    await withCheckedContinuation { continuation in
      picker.handle(method, arguments: arguments) { value in
        #expect(Thread.isMainThread)
        if let path = value as? String {
          continuation.resume(returning: .success(path))
        } else if let error = value as? FlutterError, let code = FileAccessError(rawValue: error.code) {
          #expect(error.message == nil)
          #expect(error.details == nil)
          continuation.resume(returning: .failure(code))
        } else {
          Issue.record("Unexpected file reply")
          continuation.resume(returning: .failure(.failed))
        }
      }
    }
  }

  @Test func selectionPersistsAndEachSaveReopensAndClosesBeforeReply() async throws {
    let files = try ImageFiles()
    let picker = DocumentPicker(store: FileAccessStore(), images: files.images) { panel, finish in
      #expect(panel == .directory("choose"))
      finish(.success(files.folder))
      finish(.failure(.cancelled))
    }
    let result = await call(picker, "pickDirectory", ["title": "choose"])
    #expect(result == .success(files.folder.path))
    #expect(files.starts.isEmpty)
    #expect(files.stops == [files.folder])
    let reopened = DocumentPicker(store: FileAccessStore(), images: files.images) { _, finish in
      Issue.record("Unexpected fallback panel")
      finish(.failure(.cancelled))
    }
    let saved = await call(reopened, "saveImage", files.configured)
    #expect(saved == .success(files.target.path))
    #expect(files.starts == [files.folder])
    #expect(files.stops == [files.folder, files.folder])
    var conflict = files.configured
    conflict["bytes"] = FlutterStandardTypedData(bytes: Data([9]))
    let second = await call(reopened, "saveImage", conflict)
    #expect(second == .failure(.failed))
    #expect(files.resolutions == 2)
    #expect(files.starts.count == 2 && files.stops.count == 3)
    let contents = try Data(contentsOf: files.target)
    #expect(contents == files.bytes)
    let names = try files.fm.contentsOfDirectory(atPath: files.folder.path)
    #expect(names == ["card.png"])
  }

  @Test func noGrantWrongKeyCorruptionStaleMoveAndDeniedScopeNeverFallBack() async throws {
    let files = try ImageFiles()
    let picker = DocumentPicker(store: FileAccessStore(), images: files.images) { _, finish in
      Issue.record("Unexpected fallback panel")
      finish(.failure(.cancelled))
    }
    @MainActor func denied(_ args: [String: Any]) async {
      let result = await call(picker, "saveImage", args)
      #expect(result == .failure(.denied))
    }
    await denied(files.configured)
    try Data([0]).write(to: files.grant)
    await denied(files.configured)
    _ = try files.images.remember(files.folder).get()
    var other = files.configured
    other["directory"] = files.root.path
    await denied(other)
    #expect(files.resolutions == 0)
    files.stale = true
    await denied(files.configured)
    files.stale = false
    files.selection = files.root
    await denied(files.configured)
    #expect(files.starts.isEmpty)
    files.selection = nil
    var unresolvable = files.images
    unresolvable.resolve = { _ in throw FileAccessError.failed }
    let unresolved = unresolvable.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(unresolved == .failure(.denied))
    files.allowed = false
    await denied(files.configured)
    #expect(files.starts == [files.folder])
    #expect(files.stops == [files.folder]) // only the open-panel grant
    let names = try files.fm.contentsOfDirectory(atPath: files.folder.path)
    #expect(names.isEmpty)
    #expect(!files.fm.fileExists(atPath: files.root.appendingPathComponent("card.png").path))
  }

  @Test func invalidSelectionOrPersistenceFailureLeavesPreviousGrantAlone() throws {
    let files = try ImageFiles()
    _ = try files.images.remember(files.folder).get()
    let first = try Data(contentsOf: files.grant)
    let link = files.root.appendingPathComponent("link", isDirectory: true)
    try files.fm.createSymbolicLink(at: link, withDestinationURL: files.folder)
    var service = files.images
    #expect(service.remember(link) == .failure(.denied))
    #expect(service.remember(files.grant) == .failure(.denied))
    service.grantFile = { files.root.appendingPathComponent("absent/grant") }
    #expect(service.remember(files.root) == .failure(.failed))
    service = files.images
    service.makeBookmark = { _ in throw FileAccessError.denied }
    #expect(service.remember(files.root) == .failure(.denied))
    let last = try Data(contentsOf: files.grant)
    #expect(first == last)
    #expect(files.stops == [files.folder, link, files.grant, files.root, files.root])
  }

  @Test func matchingInodeOnAnotherVolumeIsNotTheSameGrant() throws {
    let files = try ImageFiles()
    let service = files.images
    _ = try service.remember(files.folder).get()
    // Simulate a remount without accessing a real external volume.
    let plist = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: files.grant), options: [], format: nil)
    var grant = try #require(plist as? [String: Any])
    let device = try #require(grant["device"] as? NSNumber)
    grant["device"] = device.int32Value ^ 1
    let data = try PropertyListSerialization.data(fromPropertyList: grant, format: .binary, options: 0)
    try data.write(to: files.grant)
    let result = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(result == .failure(.denied))
    #expect(files.starts == [files.folder])
    #expect(files.stops == [files.folder, files.folder])
    #expect(!files.fm.fileExists(atPath: files.target.path))
  }

  @Test func replacedOrSymlinkedDirectoryCannotReceiveWrites() throws {
    let files = try ImageFiles()
    let service = files.images
    _ = try service.remember(files.folder).get()
    let moved = files.root.appendingPathComponent("moved", isDirectory: true)
    try files.fm.moveItem(at: files.folder, to: moved)
    try files.fm.createDirectory(at: files.folder, withIntermediateDirectories: false)
    let replaced = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(replaced == .failure(.denied))
    #expect(!files.fm.fileExists(atPath: files.target.path))
    try files.fm.removeItem(at: files.folder)
    try files.fm.createSymbolicLink(at: files.folder, withDestinationURL: moved)
    let linked = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(linked == .failure(.denied))
    #expect(files.starts.count == 2 && files.stops.count == 3)
    let names = try files.fm.contentsOfDirectory(atPath: moved.path)
    #expect(names.isEmpty)
  }

  @Test func oneOffSaveUsesOnlyChosenURLAndNeverOverwrites() async throws {
    let files = try ImageFiles()
    let renamed = files.folder.appendingPathComponent("chosen #1.png")
    let picker = DocumentPicker(store: FileAccessStore(), images: files.images) { panel, finish in
      #expect(panel == .image("card.png"))
      finish(.success(renamed))
    }
    let saved = await call(picker, "saveImage", files.args)
    #expect(saved == .success(renamed.path))
    #expect(files.stops == [renamed])
    let contents = try Data(contentsOf: renamed)
    #expect(contents == files.bytes)
    let conflict = await call(picker, "saveImage", files.args)
    #expect(conflict == .failure(.failed))
    try files.fm.createSymbolicLink(at: files.target, withDestinationURL: renamed)
    let linked = files.images.save(Data([8]), selection: files.target)
    if case .success = linked { Issue.record("Unexpected symlink write") }
    let after = try Data(contentsOf: renamed)
    #expect(after == contents)
    #expect(files.stops == [renamed, renamed, files.target])
    #expect(files.starts.isEmpty && files.resolutions == 0)
    #expect(!files.fm.fileExists(atPath: files.grant.path))
  }

  @Test func shortOrFailedWriteCleansOnlyOurOwnFileAndClosesScope() throws {
    let files = try ImageFiles()
    var service = files.images
    _ = try service.remember(files.folder).get()
    service.writeBytes = { fd, _ in
      var byte: UInt8 = 1
      return Darwin.write(fd, &byte, 1) == 1
    }
    let short = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(short == .failure(.failed))
    #expect(!files.fm.fileExists(atPath: files.target.path))
    service.writeBytes = { _, _ in errno = ENOSPC; return false }
    #expect(service.save(files.bytes, selection: files.target) == .failure(.failed))
    #expect(!files.fm.fileExists(atPath: files.target.path))
    service.writeBytes = { _, _ in
      do {
        try files.fm.removeItem(at: files.target)
        try files.bytes.write(to: files.target)
      } catch { Issue.record("Fixture replacement failed") }
      return true
    }
    let replaced = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(replaced == .failure(.failed))
    let contents = try Data(contentsOf: files.target)
    #expect(contents == files.bytes)
    #expect(files.stops == [files.folder, files.folder, files.target, files.folder])
  }

  @Test func changingParentToALinkDuringWriteInvalidatesDisplayedPath() throws {
    let files = try ImageFiles()
    let moved = files.root.appendingPathComponent("moved", isDirectory: true)
    var service = files.images
    _ = try service.remember(files.folder).get()
    let write = service.writeBytes
    service.writeBytes = { fd, data in
      do {
        try files.fm.moveItem(at: files.folder, to: moved)
        try files.fm.createSymbolicLink(at: files.folder, withDestinationURL: moved)
      } catch { Issue.record("Fixture rename failed") }
      return write(fd, data)
    }
    let result = service.save(files.bytes, named: "card.png", in: files.folder.path)
    #expect(result == .failure(.failed))
    let names = try files.fm.contentsOfDirectory(atPath: moved.path)
    #expect(names.isEmpty)
    #expect(files.stops == [files.folder, files.folder])
  }

  @Test func invalidArgumentsDoNotBecomePanelRequestsOrWrites() async throws {
    let files = try ImageFiles()
    let picker = DocumentPicker(store: FileAccessStore(), images: files.images) { _, finish in
      Issue.record("Unexpected panel")
      finish(.failure(.cancelled))
    }
    var bad: [[String: Any]] = [[:], ["filename": "a.png", "bytes": "invalid"],
                                ["filename": "a.png", "bytes": FlutterStandardTypedData(bytes: Data())]]
    for name in ["", ".", "..", "../x.png", "x/y.png", "x\\y.png", "x:y.png", "x\0.png",
                 "x\n.png", ".hidden.png", "file.txt", String(repeating: "x", count: 255) + ".png"] {
      var args = files.args
      args["filename"] = name
      bad.append(args)
    }
    let invalidDirectories: [Any] = [NSNull(), 1, "", "relative", "/tmp\0suffix"]
    for directory in invalidDirectories {
      var args = files.args
      args["directory"] = directory
      bad.append(args)
    }
    var extra = files.args
    extra["url"] = files.target.path
    bad.append(extra)
    for args in bad {
      let result = await call(picker, "saveImage", args)
      #expect(result == .failure(.denied))
    }
    let result = await call(picker, "pickDirectory", ["title": "pick", "directory": files.folder.path])
    #expect(result == .failure(.denied))
    #expect(files.starts.isEmpty && files.stops.isEmpty)
  }

  @Test func sheetsSerializeAcrossMethodsIgnoreLateRepliesAndDistinguishCancelFromDenial() throws {
    let files = try ImageFiles()
    var pending: [DocumentPicker.Completion] = []
    defer { pending.removeAll() }
    let picker = DocumentPicker(store: FileAccessStore(), images: files.images) { _, finish in pending.append(finish) }
    var replies: [String] = []
    func reply(_ value: Any?) { replies.append((value as? FlutterError)?.code ?? "unexpected") }
    picker.handle("pickDirectory", arguments: ["title": ""], result: reply)
    picker.handle("saveImage", arguments: files.configured, result: reply)
    try #require(pending.count == 1)
    pending[0](.failure(.cancelled))
    picker.handle("saveImage", arguments: files.args, result: reply)
    picker.handle("pickFile", arguments: nil, result: reply)
    pending[0](.failure(.denied))
    try #require(pending.count == 2)
    pending[1](.failure(.denied))
    picker.handle("saveImage", arguments: files.args, result: reply)
    pending[1](.failure(.cancelled))
    try #require(pending.count == 3)
    pending[2](.failure(.cancelled))
    #expect(replies == ["not_ready", "cancelled", "not_ready", "permission_denied", "cancelled"])
    #expect(!files.fm.fileExists(atPath: files.grant.path))
    #expect(files.stops.isEmpty)
  }
}
