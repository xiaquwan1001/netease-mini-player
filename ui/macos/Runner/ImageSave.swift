import Darwin
import Foundation
import UniformTypeIdentifiers

/// One setting, one app-scoped bookmark. The channel's directory string is a
/// lookup key only; no file operation below uses it as a filesystem path.
struct ImageSave {
  private struct Grant: Codable {
    let path: String
    let device: dev_t
    let inode: ino_t
    let bookmark: Data
  }

  var grantFile: () throws -> URL = {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return support.appendingPathComponent("MiniNCM.ImageDirectory.plist")
  }
  var makeBookmark: (URL) throws -> Data = {
    try $0.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
  }
  var resolve: (Data) throws -> (url: URL, stale: Bool) = { data in
    var stale = false
    let url = try URL(resolvingBookmarkData: data,
                      options: [.withSecurityScope, .withoutUI, .withoutMounting],
                      relativeTo: nil, bookmarkDataIsStale: &stale)
    return (url, stale)
  }
  var startAccess: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
  var endAccess: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
  var writeBytes: (Int32, Data) -> Bool = { fd, data in
    data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
      guard let base = buffer.baseAddress else { return false }
      var offset = 0
      while offset < buffer.count {
        let count = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
        if count == -1 && errno == EINTR { continue }
        guard count > 0 else { return false }
        offset += count
      }
      return true
    }
  }

  static func validName(_ name: String) -> Bool {
    let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
    guard !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."),
          name == name.trimmingCharacters(in: .whitespacesAndNewlines),
          name.rangeOfCharacter(from: forbidden) == nil else { return false }
    let ext = (name as NSString).pathExtension
    return !ext.isEmpty && UTType(filenameExtension: ext)?.conforms(to: .image) == true
  }

  private static func local(_ url: URL) -> Bool {
    url.isFileURL && url.host?.isEmpty != false && url.path.hasPrefix("/") &&
      !url.path.utf8.contains(0) && !url.pathComponents.contains("..") &&
      !url.pathComponents.contains(".") && url.query == nil && url.fragment == nil
  }

  private static func openFolder(_ url: URL) -> Int32 {
    Darwin.open(FileAccessStore.path(url.path), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
  }

  /// NSOpenPanel has already started access. Replace the previous grant only
  /// after validating the selection and creating the new bookmark successfully.
  func remember(_ selected: URL) -> Result<String, FileAccessError> {
    defer { endAccess(selected) }
    // AppSettings trims the stored string. Don't publish a key it would change.
    guard Self.local(selected), selected.path != "/",
          selected.path == selected.path.trimmingCharacters(in: .whitespacesAndNewlines) else {
      return .failure(.denied)
    }
    let folder = Self.openFolder(selected)
    guard folder >= 0 else { return .failure(.denied) }
    defer { Darwin.close(folder) }
    var info = stat()
    guard fstat(folder, &info) == 0, faccessat(folder, ".", W_OK | X_OK, 0) == 0,
          let data = try? makeBookmark(selected), !data.isEmpty else { return .failure(.denied) }
    let grant = Grant(path: selected.path, device: info.st_dev, inode: info.st_ino, bookmark: data)
    do {
      let encoded = try PropertyListEncoder().encode(grant)
      try encoded.write(to: grantFile(), options: .atomic)
      return .success(grant.path)
    } catch {
      return .failure(.failed)
    }
  }

  /// Re-resolve even within the same process. A moved, stale or replaced
  /// directory needs explicit re-selection, never a fallback save panel.
  func save(_ bytes: Data, named name: String, in directory: String) -> Result<String, FileAccessError> {
    guard !bytes.isEmpty, Self.validName(name),
          let data = try? Data(contentsOf: grantFile()),
          let grant = try? PropertyListDecoder().decode(Grant.self, from: data),
          grant.path.utf8.elementsEqual(directory.utf8), !grant.bookmark.isEmpty,
          let resolved = try? resolve(grant.bookmark), !resolved.stale,
          Self.local(resolved.url),
          FileAccessStore.path(resolved.url.path) == FileAccessStore.path(grant.path),
          startAccess(resolved.url) else { return .failure(.denied) }
    defer { endAccess(resolved.url) }
    let folder = Self.openFolder(resolved.url)
    guard folder >= 0 else { return .failure(.denied) }
    defer { Darwin.close(folder) }
    var info = stat()
    guard fstat(folder, &info) == 0, info.st_dev == grant.device,
          info.st_ino == grant.inode else { return .failure(.denied) }
    return create(bytes, folder: folder, entry: name, path: resolved.url.path + "/" + name)
  }

  /// NSSavePanel grants just this URL, not its parent. Do not request parent
  /// access, create siblings, or persist the one-off grant.
  func save(_ bytes: Data, selection: URL) -> Result<String, FileAccessError> {
    defer { endAccess(selection) }
    guard !bytes.isEmpty, Self.local(selection), !selection.hasDirectoryPath,
          Self.validName(selection.lastPathComponent) else { return .failure(.denied) }
    return create(bytes, folder: AT_FDCWD, entry: FileAccessStore.path(selection.path), path: selection.path)
  }

  private func create(_ bytes: Data, folder: Int32, entry: String, path: String) -> Result<String, FileAccessError> {
    let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC
    let fd = openat(folder, entry, flags, 0o600)
    guard fd >= 0 else { return .failure(FileAccessStore.fileError) }
    var file = stat()
    let inspected = fstat(fd, &file) == 0
    let written = inspected && writeBytes(fd, bytes) && fsync(fd) == 0
    let failure = FileAccessStore.fileError

    func matches(_ info: stat) -> Bool {
      inspected && info.st_dev == file.st_dev && info.st_ino == file.st_ino &&
        info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
    }
    // Reopen the displayed path while the original inode is still pinned.
    // A renamed parent or a new symlink anywhere in that path must fail.
    func published() -> Bool {
      let check = Darwin.open(FileAccessStore.path(path), O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
      guard check >= 0 else { return false }
      defer { Darwin.close(check) }
      var info = stat()
      return fstat(check, &info) == 0 && matches(info) && info.st_size == bytes.count
    }
    let verified = written && published()
    guard Darwin.close(fd) == 0, verified else {
      var current = stat()
      if fstatat(folder, entry, &current, AT_SYMLINK_NOFOLLOW) == 0, matches(current) {
        unlinkat(folder, entry, 0)
      }
      return .failure(written ? .failed : failure)
    }
    return .success(path)
  }
}
