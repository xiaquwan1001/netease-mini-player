import Darwin
import Foundation
import UniformTypeIdentifiers

/// Only the picker supplies the source. Dart's directory is an assertion, never a write target.
struct FileAccess {
  enum Failure: String, Error {
    case denied = "permission_denied"
    case failed = "file_error"
  }

  struct Copy {
    let name: String
    fileprivate let device: dev_t
    fileprivate let inode: ino_t
  }

  private static let folder = "cloud_upload"
  private static let prefix = "minincm-"
  private let temporary: URL
  private let beginAccess: (URL) -> (() -> Void)?
  private let newID: () -> UUID
  private let transfer: (Int32, Int32) throws -> Void

  init(
    temporary: URL = FileManager.default.temporaryDirectory,
    beginAccess: @escaping (URL) -> (() -> Void)? = { url in
      guard url.startAccessingSecurityScopedResource() else { return nil }
      return { url.stopAccessingSecurityScopedResource() }
    },
    newID: @escaping () -> UUID = { UUID() },
    transfer: @escaping (Int32, Int32) throws -> Void = { source, destination in
      guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
        throw FileAccess.systemFailure()
      }
    }
  ) {
    self.temporary = temporary
    self.beginAccess = beginAccess
    self.newID = newID
    self.transfer = transfer
  }

  // iOS may use either spelling of /private/var. Do not resolve arbitrary links,
  // normalize '..', or let a caller supply even a different child of tmp.
  private static func path(_ raw: String) -> String {
    if raw.hasPrefix("/var/") || raw.hasPrefix("/tmp/") { return "/private" + raw }
    return raw
  }

  func accepts(directory: String) -> Bool {
    let base = Self.path(temporary.path)
    let requested = Self.path(directory)
    return requested == base + "/" + Self.folder || requested == base + "//" + Self.folder
  }

  private static func audioExtension(_ raw: String) -> String? {
    let ext = raw.lowercased()
    guard (1...12).contains(ext.utf8.count),
          ext.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }),
          UTType(filenameExtension: ext)?.conforms(to: .audio) == true else { return nil }
    return ext
  }

  private static func systemFailure() -> Failure {
    switch errno {
    case EACCES, EPERM, ELOOP, ENOTDIR, ENOENT: return .denied
    default: return .failed
    }
  }

  /// The caller owns the descriptor. Pin the directory across copy and cleanup;
  /// O_NOFOLLOW_ANY rejects symlinks in ancestor components as well as the leaf.
  private func openFolder(create: Bool) throws -> Int32 {
    let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY
    let root = open(Self.path(temporary.path), flags)
    guard root >= 0 else { throw Self.systemFailure() }
    defer { close(root) }
    if create && mkdirat(root, Self.folder, 0o700) != 0 && errno != EEXIST {
      throw Self.systemFailure()
    }
    let folder = openat(root, Self.folder, flags)
    guard folder >= 0 else { throw Self.systemFailure() }
    return folder
  }

  /// Synchronous, on the import queue. Never fall back to unscoped access, even
  /// if the URL happens to be readable by the app. Coordinate iCloud/provider IO.
  func importAudio(_ url: URL) -> Result<Copy, Failure> {
    guard url.isFileURL, url.host?.isEmpty != false, !url.path.contains("\0"),
          !url.pathComponents.contains(".."), let ext = Self.audioExtension(url.pathExtension),
          let endAccess = beginAccess(url) else { return .failure(.denied) }
    defer { endAccess() }
    let path = Self.path(url.path)
    var source = stat()
    guard lstat(path, &source) == 0, Self.regular(source) else { return .failure(.denied) }

    var outcome: Result<Copy, Failure> = .failure(.denied)
    var error: NSError?
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: url, options: [], error: &error) { readable in
      guard readable.isFileURL, Self.path(readable.path) == path else { return }
      do {
        outcome = .success(try self.copyFile(path, ext: ext))
      } catch let failure as Failure {
        outcome = .failure(failure)
      } catch {
        outcome = .failure(.failed)
      }
    }
    if let error {
      if case .success(let file) = outcome { discard(file) }
      let denied = (error.domain == NSCocoaErrorDomain &&
        [NSFileReadNoPermissionError, NSFileReadNoSuchFileError].contains(error.code)) ||
        (error.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(error.code))
      return .failure(denied ? .denied : .failed)
    }
    return outcome
  }

  private func copyFile(_ path: String, ext: String) throws -> Copy {
    // Nonblocking so even a raced-in FIFO cannot hang this worker before fstat.
    let input = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
    guard input >= 0 else { throw Self.systemFailure() }
    defer { close(input) }
    var source = stat()
    guard fstat(input, &source) == 0, Self.regular(source) else { throw Failure.denied }
    guard source.st_size > 0 else { throw Failure.failed }
    let folder = try openFolder(create: true)
    defer { close(folder) }
    let name = Self.prefix + newID().uuidString + "." + ext
    let output = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard output >= 0 else { throw Self.systemFailure() }
    var written = stat()
    guard fstat(output, &written) == 0 else {
      close(output)
      unlinkat(folder, name, 0)
      throw Failure.failed
    }
    let file = Copy(name: name, device: written.st_dev, inode: written.st_ino)
    var keep = false
    var closed = false
    defer {
      if !keep && Self.matches(file, in: folder) { unlinkat(folder, name, 0) }
      if !closed { close(output) }
    }
    try transfer(input, output)
    guard fstat(output, &written) == 0, written.st_size == source.st_size else {
      throw Failure.failed
    }
    closed = true
    guard close(output) == 0 else { throw Self.systemFailure() }
    // Re-open through the trusted root before publishing the basename.
    let current = try openFolder(create: false)
    defer { close(current) }
    guard Self.matches(file, in: current) else { throw Failure.denied }
    keep = true
    return file
  }

  private static func regular(_ info: stat) -> Bool {
    (info.st_mode & mode_t(Darwin.S_IFMT)) == mode_t(Darwin.S_IFREG)
  }

  private static func matches(_ file: Copy, in folder: Int32) -> Bool {
    var info = stat()
    return fstatat(folder, file.name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
      regular(info) && info.st_nlink == 1 && info.st_dev == file.device && info.st_ino == file.inode
  }

  /// A result may outlive the Flutter engine that requested it.
  func discard(_ file: Copy) {
    guard let folder = try? openFolder(create: false) else { return }
    defer { close(folder) }
    if Self.matches(file, in: folder) { unlinkat(folder, file.name, 0) }
  }

  /// At launch only. No recursive deletion, no following links, no generic tmp purge.
  func removeExpired(now: Date = Date()) {
    guard let folder = try? openFolder(create: false) else { return }
    guard let stream = fdopendir(folder) else { close(folder); return }
    defer { closedir(stream) }
    let cutoff = now.timeIntervalSince1970 - 24 * 60 * 60
    while let entry = readdir(stream) {
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: entry.pointee.d_name) {
        String(decoding: $0.prefix(length), as: UTF8.self)
      }
      guard name.hasPrefix(Self.prefix), let dot = name.lastIndex(of: "."),
            let id = UUID(uuidString: String(name[..<dot].dropFirst(Self.prefix.count))),
            let ext = Self.audioExtension(String(name[name.index(after: dot)...])),
            name == Self.prefix + id.uuidString + "." + ext else { continue }
      var info = stat()
      guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
            Self.regular(info), info.st_nlink == 1,
            Double(info.st_mtimespec.tv_sec) < cutoff else { continue }
      unlinkat(folder, name, 0)
    }
  }
}
