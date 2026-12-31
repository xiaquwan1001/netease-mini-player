import Foundation
import FlutterMacOS
import Testing
@testable import MiniNCM

/// Synthetic bytes in a per-test directory. Never display an NSOpenPanel or
/// request access to any user data, account or remote service.
private final class PickerFiles {
  let fm = FileManager.default
  let root: URL
  var folder: URL { root.appendingPathComponent("cloud_upload", isDirectory: true) }
  var args: [String: String] { ["directory": folder.path] }
  let bytes = Data([1, 3, 5, 7])
  private(set) var ended: [URL] = []
  var store: FileAccessStore {
    FileAccessStore(temporaryDirectory: root, endAccess: { [weak self] url in self?.ended.append(url) })
  }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
  }

  deinit { try? fm.removeItem(at: root) }

  func source(_ name: String = "private name.WAV") throws -> URL {
    let file = root.appendingPathComponent(name)
    try bytes.write(to: file)
    return file
  }
}

@MainActor
struct DocumentPickerTests {
  private func expectError(_ value: Any?, _ code: String) {
    let error = value as? FlutterError
    #expect(error?.code == code)
    #expect(error?.message == nil)
    #expect(error?.details == nil)
  }

  @Test func advertisesOnlyImplementedFileOperationsAndNeverOpensOnProbe() throws {
    let files = try PickerFiles()
    let picker = DocumentPicker(store: files.store) { _, _ in Issue.record("Unexpected picker") }
    // No share presenter, clipboard writer or downloader is installed in this fixture.
    for capability in ["pickFile", "pickDirectory", "saveImage", "download", "share", "copyImage", ""] {
      var response: [String: Any]?
      picker.handle("probe", arguments: ["capability": capability]) { response = $0 as? [String: Any] }
      #expect(response?["protocolVersion"] as? Int == 1)
      let supported = ["pickFile", "pickDirectory", "saveImage"].contains(capability)
      #expect(response?["supported"] as? Bool == supported)
    }
    for method in ["share", "copyImage", "download"] {
      var reply: Any?
      picker.handle(method, arguments: [:] as [String: Any]) { reply = $0 }
      expectError(reply, "unsupported")
    }
    var other: NSObject?
    picker.handle("unknown", arguments: nil) { other = $0 as? NSObject }
    #expect(other === FlutterMethodNotImplemented)
    #expect(!files.fm.fileExists(atPath: files.folder.path))
  }

  @Test func rejectsEmptyOutsideAndExtraArgumentsBeforePresentation() throws {
    let files = try PickerFiles()
    let picker = DocumentPicker(store: files.store) { _, _ in Issue.record("Unexpected picker") }
    let bad: [Any?] = [nil, [:] as [String: String], ["directory": ""], ["directory": "/cloud_upload"],
      ["directory": files.root.path + "/../cloud_upload"], ["directory": files.folder.path + "/.."],
      ["directory": files.folder.path, "url": "file:///outside.wav"]]
    var replies = 0
    for args in bad {
      picker.handle("pickFile", arguments: args) { value in
        replies += 1
        self.expectError(value, "permission_denied")
      }
    }
    #expect(replies == bad.count)
    #expect(!files.fm.fileExists(atPath: files.folder.path))
  }

  @Test func cancellationAndDenialReplyOnceAndBusyDoesNotOpenAnotherSheet() throws {
    let files = try PickerFiles()
    var pending: [DocumentPicker.Completion] = []
    let picker = DocumentPicker(store: files.store) { _, finish in pending.append(finish) }
    var replies: [Any?] = []
    @MainActor func pick() { picker.handle("pickFile", arguments: files.args) { replies.append($0) } }
    pick()
    pick()
    try #require(pending.count == 1 && replies.count == 1)
    expectError(replies[0], "not_ready")
    pending[0](.failure(.cancelled))
    pick()
    pending[0](.failure(.denied))
    try #require(pending.count == 2 && replies.count == 2)
    expectError(replies[1], "cancelled")
    pending[1](.failure(.denied))
    try #require(replies.count == 3)
    expectError(replies[2], "permission_denied")
    #expect(files.ended.isEmpty)
  }

  @Test func successReleasesGrantBeforeReturningOnlyTheLocalName() async throws {
    let files = try PickerFiles()
    let source = try files.source()
    let picker = DocumentPicker(store: files.store) { panel, finish in
      #expect(panel == .audio)
      finish(.success(source))
      finish(.failure(.cancelled))
    }
    let reply: String? = await withCheckedContinuation { continuation in
      picker.handle("pickFile", arguments: files.args) { value in
        #expect(Thread.isMainThread)
        #expect(files.ended == [source])
        continuation.resume(returning: value as? String)
      }
    }
    let name = try #require(reply)
    #expect(name.hasPrefix("minincm-"))
    #expect(name.hasSuffix(".wav"))
    #expect(!name.contains("private"))
    #expect(!name.contains("/"))
    let copy = try Data(contentsOf: files.folder.appendingPathComponent(name))
    #expect(copy == files.bytes)
  }

  @Test func repeatedSelectionNeverOverwritesOrSharesTheSource() throws {
    let files = try PickerFiles()
    let source = try files.source()
    let a = try files.store.importSelection(source).get()
    try Data([9]).write(to: source)
    let b = try files.store.importSelection(source).get()
    #expect(a != b)
    try files.fm.removeItem(at: source)
    let first = try Data(contentsOf: files.folder.appendingPathComponent(a))
    let second = try Data(contentsOf: files.folder.appendingPathComponent(b))
    #expect(first == files.bytes)
    #expect(second == Data([9]))
    #expect(files.ended == [source, source])
  }

  @Test func inaccessibleSelectionDirectoriesLinksAndEmptyFilesNeverBecomeCopies() throws {
    let files = try PickerFiles()
    let source = try files.source()
    let link = files.root.appendingPathComponent("link.wav")
    try files.fm.createSymbolicLink(at: link, withDestinationURL: source)
    let directory = files.root.appendingPathComponent("folder.wav")
    try files.fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let empty = files.root.appendingPathComponent("empty.wav")
    try Data().write(to: empty)
    let removed = try files.source("expired.wav")
    try files.fm.removeItem(at: removed)
    let invalid = [link, directory, empty, removed, try files.source("text.txt")]
    for url in invalid {
      let outcome = files.store.importSelection(url)
      #expect(outcome == .failure(.denied))
    }
    #expect(files.ended == invalid)
    #expect(!files.fm.fileExists(atPath: files.folder.path))
  }

  @Test func shortCopyCleansUpAndReleasesScope() throws {
    let files = try PickerFiles()
    let source = try files.source()
    var ended = false
    let store = FileAccessStore(temporaryDirectory: files.root, transfer: { _, _ in 0 },
                                endAccess: { _ in ended = true })
    let result = store.importSelection(source)
    #expect(result == .failure(.failed))
    #expect(ended)
    let names = try files.fm.contentsOfDirectory(atPath: files.folder.path)
    #expect(names.isEmpty)
  }

  @Test func failedCopyDoesNotDeleteAReplacement() throws {
    let files = try PickerFiles()
    let source = try files.source()
    var replaced: URL?
    let store = FileAccessStore(temporaryDirectory: files.root, transfer: { _, _ in
      do {
        let entries = try files.fm.contentsOfDirectory(at: files.folder, includingPropertiesForKeys: nil)
        let url = try #require(entries.first)
        try files.fm.removeItem(at: url)
        try Data([42]).write(to: url)
        replaced = url
      } catch { Issue.record("Cannot prepare replacement") }
      return -1
    }, endAccess: { _ in })
    if case .success = store.importSelection(source) { Issue.record("Unexpected import") }
    let url = try #require(replaced)
    let contents = try Data(contentsOf: url)
    #expect(contents == Data([42]))
  }

  @Test func symlinkedDestinationCannotRedirectImportOrCleanup() throws {
    let files = try PickerFiles()
    let source = try files.source("minincm-" + UUID().uuidString + ".wav")
    try files.fm.createSymbolicLink(at: files.folder, withDestinationURL: files.root)
    let result = files.store.importSelection(source)
    #expect(result == .failure(.denied))
    #expect(files.ended == [source])
    files.store.removeExpired(now: Date().addingTimeInterval(172800))
    #expect(files.fm.fileExists(atPath: source.path))
    let names = try files.fm.contentsOfDirectory(atPath: files.root.path)
    #expect(names.count == 2)
  }

  @Test func startupCleanupRemovesOnlyOldOwnedRegularFiles() throws {
    let files = try PickerFiles()
    let source = try files.source()
    let old = try files.store.importSelection(source).get()
    let fresh = try files.store.importSelection(source).get()
    let unrelated = files.folder.appendingPathComponent("minincm-unrelated.wav")
    try files.bytes.write(to: unrelated)
    let link = files.folder.appendingPathComponent("minincm-" + UUID().uuidString + ".wav")
    try files.fm.createSymbolicLink(at: link, withDestinationURL: source)
    let directory = files.folder.appendingPathComponent("minincm-" + UUID().uuidString + ".wav")
    try files.fm.createDirectory(at: directory, withIntermediateDirectories: false)
    for url in [files.folder.appendingPathComponent(old), unrelated, directory] {
      try files.fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 123)], ofItemAtPath: url.path)
    }
    files.store.removeExpired()
    let remaining = try files.fm.contentsOfDirectory(atPath: files.folder.path)
    #expect(Set(remaining) == Set([fresh, unrelated.lastPathComponent, link.lastPathComponent, directory.lastPathComponent]))
    #expect(files.fm.fileExists(atPath: source.path))
  }
}
