import Darwin
import Foundation
import UniformTypeIdentifiers

enum FileAccessError: String, Error {
  case cancelled
  case denied = "permission_denied"
  case notReady = "not_ready"
  case failed = "host_error"
}

/// The only path Dart may request is its own systemTemp/cloud_upload. Never use
/// a channel argument, the panel's basename or a persisted bookmark as the target.
struct FileAccessStore {
  let temporaryDirectory: URL
  private let endAccess: (URL) -> Void
  private let transfer: (Int32, Int32) -> Int32
  private static let folder = "cloud_upload"
  private static let prefix = "minincm-"
  private static let maxAge: TimeInterval = 24 * 60 * 60

  init(
    temporaryDirectory: URL = FileManager.default.temporaryDirectory,
    transfer: @escaping (Int32, Int32) -> Int32 = {
      fcopyfile($0, $1, nil, copyfile_flags_t(COPYFILE_DATA))
    },
    endAccess: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
  ) {
    self.temporaryDirectory = temporaryDirectory
    self.transfer = transfer
    self.endAccess = endAccess
  }

  // Expand only known system aliases. Do not resolve caller-supplied symlinks
  // or dot components, even if they currently point into our temp directory.
  private static func path(_ value: String) -> String {
    value.hasPrefix("/var/") || value.hasPrefix("/tmp/") ? "/private" + value : value
  }

  func accepts(directory: String) -> Bool {
    Self.path(directory) == Self.path(temporaryDirectory.path) + "/" + Self.folder
  }

  private static func validExtension(_ ext: String) -> Bool {
    !ext.isEmpty && ext.utf8.count <= 12 && ext.utf8.allSatisfy {
      (97...122).contains($0) || (48...57).contains($0)
    } && UTType(filenameExtension: ext)?.conforms(to: .audio) == true
  }

  private static var fileError: FileAccessError {
    switch errno {
    case EACCES, EPERM, ENOENT, ELOOP, ENOTDIR: return .denied
    default: return .failed
    }
  }

  // Pin both directories. Exclusively create files and unlink failed copies
  // relative to the same descriptor, even if a directory entry is replaced.
  private func openFolder(create: Bool) -> Int32 {
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    let root = Darwin.open(Self.path(temporaryDirectory.path), flags)
    guard root >= 0 else { return -1 }
    defer { Darwin.close(root) }
    if create && mkdirat(root, Self.folder, 0o700) != 0 && errno != EEXIST { return -1 }
    let folder = openat(root, Self.folder, flags)
    guard folder >= 0 else { return -1 }
    var info = stat()
    guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
      Darwin.close(folder)
      return -1
    }
    return folder
  }

  /// NSOpenPanel starts scoped access on selection. Balance that grant once,
  /// including denial and all I/O failures, before the caller receives a name.
  func importSelection(_ selected: URL) -> Result<String, FileAccessError> {
    defer { endAccess(selected) }
    let ext = selected.pathExtension.lowercased()
    guard selected.isFileURL, selected.host?.isEmpty != false, !selected.path.utf8.contains(0),
          !selected.pathComponents.contains(".."), Self.validExtension(ext) else {
      return .failure(.denied)
    }
    let flags = O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK
    let input = Darwin.open(Self.path(selected.path), flags)
    guard input >= 0 else { return .failure(Self.fileError) }
    defer { Darwin.close(input) }
    var source = stat()
    guard fstat(input, &source) == 0, source.st_mode & S_IFMT == S_IFREG, source.st_size > 0 else {
      return .failure(.denied)
    }
    let folder = openFolder(create: true)
    guard folder >= 0 else { return .failure(.denied) }
    defer { Darwin.close(folder) }
    let name = Self.prefix + UUID().uuidString + "." + ext
    let output = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard output >= 0 else { return .failure(Self.fileError) }
    // Copy data only, not provider metadata, resource forks, or access bits.
    let copied = transfer(input, output)
    let failure = Self.fileError
    var file = stat()
    let inspected = fstat(output, &file) == 0
    func removePartial() {
      var entry = stat()
      if inspected, fstatat(folder, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
         entry.st_dev == file.st_dev, entry.st_ino == file.st_ino {
        unlinkat(folder, name, 0)
      }
    }
    guard Darwin.close(output) == 0, copied == 0, inspected, file.st_size == source.st_size else {
      removePartial()
      return .failure(copied == 0 ? .failed : failure)
    }
    // Check that the path Dart will construct still names the file we wrote.
    let current = openFolder(create: false)
    defer { if current >= 0 { Darwin.close(current) } }
    var published = stat()
    guard current >= 0, fstatat(current, name, &published, AT_SYMLINK_NOFOLLOW) == 0,
          published.st_dev == file.st_dev, published.st_ino == file.st_ino,
          published.st_nlink == 1, published.st_mode & S_IFMT == S_IFREG else {
      removePartial()
      return .failure(.denied)
    }
    return .success(name)
  }

  /// Best effort at startup. Do not traverse subdirectories or remove other
  /// temp files, links, recent imports or files with unrecognized names.
  func removeExpired(now: Date = Date()) {
    let folder = openFolder(create: false)
    guard folder >= 0 else { return }
    guard let stream = fdopendir(folder) else { Darwin.close(folder); return }
    defer { closedir(stream) } // also closes folder
    let cutoff = now.addingTimeInterval(-Self.maxAge).timeIntervalSince1970
    while let entry = readdir(stream) {
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: entry.pointee.d_name) {
        String(decoding: $0.prefix(length), as: UTF8.self)
      }
      guard name.hasPrefix(Self.prefix) else { continue }
      let parts = name.dropFirst(Self.prefix.count).split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
            id.uuidString == parts[0], Self.validExtension(String(parts[1])) else { continue }
      var file = stat()
      guard fstatat(folder, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
            file.st_mode & S_IFMT == S_IFREG, file.st_nlink == 1,
            Double(file.st_mtimespec.tv_sec) < cutoff else { continue }
      unlinkat(folder, name, 0)
    }
  }
}
