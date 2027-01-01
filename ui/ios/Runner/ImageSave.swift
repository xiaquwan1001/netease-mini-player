import Darwin
import Foundation
import UniformTypeIdentifiers

/// Runs on the file bridge's serial queue. Only the picker or a freshly
/// resolved bookmark can supply a destination URL, never the Dart path.
struct ImageSave {
  typealias Failure = FileAccess.Failure

  struct Image {
    let bytes: Data
    let filename: String

    init?(bytes: Data, filename: String) {
      let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
      let ext = (filename as NSString).pathExtension
      guard !bytes.isEmpty, (1...255).contains(filename.utf8.count), !filename.hasPrefix("."),
            filename == filename.trimmingCharacters(in: .whitespacesAndNewlines),
            filename.rangeOfCharacter(from: forbidden) == nil, !ext.isEmpty,
            UTType(filenameExtension: ext)?.conforms(to: .image) == true else { return nil }
      self.bytes = bytes
      self.filename = filename
    }
  }

  // The settings page has one configured directory. Replace its grant atomically
  // only after a successful selection; one-off saves never read or change it.
  private struct Grant: Codable {
    let path: String
    let bookmark: Data
    let identity: DirectoryID
  }

  // Even a non-stale provider bookmark may resolve by path after replacement.
  // An identity change (including a remount) requires an explicit new pick.
  private struct DirectoryID: Codable, Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ fd: Int32) throws {
      var info = stat()
      guard fstat(fd, &info) == 0 else { throw FileAccess.systemFailure() }
      device = info.st_dev
      inode = info.st_ino
    }
  }

  let access: FileAccess
  var support: () throws -> URL = {
    try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
  }
  // iOS carries the scope implicitly. The macOS .withSecurityScope option is unavailable.
  var bookmark: (URL) throws -> Data = {
    try $0.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
  }
  var resolve: (Data) throws -> (url: URL, stale: Bool) = { data in
    var stale = false
    let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                      bookmarkDataIsStale: &stale)
    return (url, stale)
  }
  var write: (Data, Int32) throws -> Void = { bytes, fd in
    try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes)
  }

  private func grantFile(create: Bool) throws -> URL {
    var folder = try support().appendingPathComponent("MiniNCMImageGrant", isDirectory: true)
    if create {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try folder.setResourceValues(values)
    }
    return folder.appendingPathComponent("directory.plist")
  }

  func remember(_ url: URL, progress: Progress) throws -> String {
    let grant = try withDirectory(url) { fd -> Grant in
      guard let data = try? bookmark(url), !data.isEmpty else { throw Failure.denied }
      return Grant(path: url.path, bookmark: data, identity: try DirectoryID(fd))
    }
    // A live picker scope must not mask an unusable bookmark.
    try withDirectory(try destination(grant)) { fd in
      guard try DirectoryID(fd) == grant.identity else { throw Failure.denied }
    }
    let encoded = try PropertyListEncoder().encode(grant)
    let file = try grantFile(create: true)
    guard !progress.isCancelled else { throw Failure.failed }
    try encoded.write(to: file, options: [.atomic, .completeFileProtection])
    return grant.path
  }

  func save(_ image: Image, directory: String, progress: Progress) throws -> String {
    guard let data = try? Data(contentsOf: grantFile(create: false)),
          let grant = try? PropertyListDecoder().decode(Grant.self, from: data),
          grant.path.utf8.elementsEqual(directory.utf8) else { throw Failure.denied }
    return try save(image, to: destination(grant), expected: grant.identity, progress: progress)
  }

  private func destination(_ grant: Grant) throws -> URL {
    guard let resolved = try? resolve(grant.bookmark), !resolved.stale,
          Self.samePath(resolved.url.path, grant.path) else { throw Failure.denied }
    return resolved.url
  }

  private static func samePath(_ lhs: String, _ rhs: String) -> Bool {
    FileAccess.path(lhs).utf8.elementsEqual(FileAccess.path(rhs).utf8)
  }

  private static func valid(_ url: URL) -> Bool {
    let path = url.path
    return url.isFileURL && url.host?.isEmpty != false && url.query == nil && url.fragment == nil &&
      path.hasPrefix("/") && path != "/" && !path.contains("\0") &&
      path == path.trimmingCharacters(in: .whitespacesAndNewlines) &&
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
  }

  private static func openDirectory(_ url: URL) throws -> Int32 {
    let fd = open(FileAccess.path(url.path), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
    guard fd >= 0 else { throw FileAccess.systemFailure() }
    return fd
  }

  private func withDirectory<T>(_ url: URL, _ body: (Int32) throws -> T) throws -> T {
    guard Self.valid(url), let stop = access.beginAccess(url) else { throw Failure.denied }
    defer { stop() }
    let fd = try Self.openDirectory(url)
    defer { close(fd) }
    guard faccessat(fd, ".", W_OK | X_OK, 0) == 0 else { throw Failure.denied }
    return try body(fd)
  }

  // Check the path again as well as the pinned descriptor: a provider can
  // relocate a directory before coordination starts or while bytes are staged.
  private static func verify(_ url: URL, directory: Int32) throws {
    let current = try openDirectory(url)
    defer { close(current) }
    guard try DirectoryID(directory) == DirectoryID(current) else { throw Failure.denied }
  }

  func save(_ image: Image, picked url: URL, progress: Progress) throws -> String {
    try save(image, to: url, expected: nil, progress: progress)
  }

  private func save(
    _ image: Image, to url: URL, expected: DirectoryID?, progress: Progress
  ) throws -> String {
    try withDirectory(url) { directory in
      if let expected, try DirectoryID(directory) != expected { throw Failure.denied }
      let coordinator = NSFileCoordinator(filePresenter: nil)
      var error: NSError?
      var outcome: Result<stat, Error> = .failure(Failure.denied)
      coordinator.coordinate(writingItemAt: url, options: [], error: &error) { writable in
        guard Self.valid(writable), Self.samePath(writable.path, url.path) else { return }
        outcome = Result {
          try Self.verify(url, directory: directory)
          return try self.publish(image, at: url, directory: directory, progress: progress)
        }
      }
      if let error { throw error }
      let created = try outcome.get()
      try Self.verify(url, directory: directory)
      guard Self.matches(image.filename, directory, created) else { throw Failure.denied }
      return url.appendingPathComponent(image.filename, isDirectory: false).path
    }
  }

  private static func matches(_ name: String, _ directory: Int32, _ file: stat) -> Bool {
    var info = stat()
    return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
      (info.st_mode & mode_t(Darwin.S_IFMT)) == mode_t(Darwin.S_IFREG) && info.st_nlink == 1 &&
      info.st_dev == file.st_dev && info.st_ino == file.st_ino && info.st_size == file.st_size
  }

  // Stage inside the coordinated directory. RENAME_EXCL is the conflict check,
  // not a fileExists + replace race. Never retry with a different basename.
  private func publish(_ image: Image, at url: URL, directory: Int32, progress: Progress) throws -> stat {
    guard !progress.isCancelled else { throw Failure.failed }
    let temp = ".minincm-\(UUID().uuidString).tmp"
    let fd = openat(directory, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw FileAccess.systemFailure() }
    var file = stat()
    var closed = false
    var published = false
    defer {
      if !closed {
        fstat(fd, &file)
        close(fd)
      }
      if !published && Self.matches(temp, directory, file) { unlinkat(directory, temp, 0) }
    }
    try write(image.bytes, fd)
    guard fsync(fd) == 0, fstat(fd, &file) == 0, file.st_size == image.bytes.count else {
      throw Failure.failed
    }
    closed = true
    guard close(fd) == 0 else { throw FileAccess.systemFailure() }
    try Self.verify(url, directory: directory)
    guard Self.matches(temp, directory, file), !progress.isCancelled else { throw Failure.denied }
    guard renameatx_np(directory, temp, directory, image.filename, UInt32(RENAME_EXCL)) == 0 else {
      throw FileAccess.systemFailure()
    }
    published = true
    return file
  }

  static func failure(_ error: Error) -> Failure {
    if let failure = error as? Failure { return failure }
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError,
       NSFileReadNoSuchFileError, NSFileNoSuchFileError, NSFileWriteVolumeReadOnlyError].contains(ns.code) {
      return .denied
    }
    if ns.domain == NSPOSIXErrorDomain &&
       [Int(EPERM), Int(EACCES), Int(ENOENT), Int(EROFS)].contains(ns.code) {
      return .denied
    }
    return .failed
  }
}
