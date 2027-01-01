import Darwin
import Foundation

// Both Runner targets compile the same Foundation-only DownloadPolicy.swift.
// Its invalid-request error is the iOS file bridge's existing denial.
typealias FileAccessError = FileAccess.Failure

/// One picker grant per transfer. No stored grant, Dart path or alternate
/// destination. This nonisolated async operation runs off the main actor.
struct Download {
  var fetch: (URLSession, URLRequest) async throws -> (URL, URLResponse) = {
    try await $0.download(for: $1)
  }
  var copy: (Int32, Int32) throws -> Void = { source, output in
    guard fcopyfile(source, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
      throw FileAccess.systemFailure()
    }
  }

  static func errorCode(_ error: Error) -> String {
    if (error as? URLError)?.code == .timedOut { return "timeout" }
    return ImageSave.failure(error) == .denied ? "permission_denied" : "host_error"
  }

  func save(_ request: DownloadRequest, picked url: URL, access: FileAccess) async throws -> String {
    try Task.checkCancellation()
    guard let initial = request.request(to: request.url), Self.valid(url),
          let stop = access.beginAccess(url) else { throw FileAccessError.denied }
    defer { stop() }
    let directory = try Self.openDirectory(url)
    defer { close(directory) }
    try Self.verify(url, directory)

    // Keep the session alive until its download has been consumed. Pin the
    // input and unlink the temporary name before coordinating provider I/O.
    let session = URLSession(configuration: DownloadPolicy.configuration(),
                             delegate: DownloadPolicy(request), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (temporary, response) = try await fetch(session, initial)
    let input = try Self.takeTemporary(temporary)
    defer { close(input) }
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, let final = http.url,
          request.request(to: final) != nil, !(300...399).contains(http.statusCode) else {
      throw FileAccessError.denied
    }
    var source = stat()
    guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil,
          fstat(input, &source) == 0, source.st_size > 0,
          http.expectedContentLength < 0 || http.expectedContentLength == source.st_size else {
      throw FileAccessError.failed
    }
    try Self.verify(url, directory)
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var error: NSError?
    var outcome: Result<stat, Error> = .failure(FileAccessError.denied)
    coordinator.coordinate(writingItemAt: url, options: [], error: &error) { writable in
      guard Self.valid(writable),
            FileAccess.path(writable.path).utf8.elementsEqual(FileAccess.path(url.path).utf8) else { return }
      outcome = Result {
        try Self.verify(url, directory)
        return try self.publish(input, size: source.st_size, name: request.filename,
                                url: url, directory: directory)
      }
    }
    if let error { throw error }
    let file = try outcome.get()
    try Self.verify(url, directory)
    guard Self.matches(directory, request.filename, file) else { throw FileAccessError.denied }
    return url.appendingPathComponent(request.filename, isDirectory: false).path
  }

  private static func valid(_ url: URL) -> Bool {
    url.isFileURL && url.host?.isEmpty != false && url.query == nil && url.fragment == nil &&
      url.path.hasPrefix("/") && url.path != "/" && !url.path.utf8.contains(0) &&
      !url.pathComponents.contains("..") && !url.pathComponents.contains(".")
  }

  private static func openDirectory(_ url: URL) throws -> Int32 {
    let fd = open(FileAccess.path(url.path), O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
    guard fd >= 0 else { throw FileAccess.systemFailure() }
    return fd
  }

  private static func verify(_ url: URL, _ directory: Int32) throws {
    let current = try openDirectory(url)
    defer { close(current) }
    var expected = stat(), actual = stat()
    guard fstat(directory, &expected) == 0, fstat(current, &actual) == 0,
          expected.st_dev == actual.st_dev, expected.st_ino == actual.st_ino,
          faccessat(current, ".", W_OK | X_OK, 0) == 0 else { throw FileAccessError.denied }
  }

  private static func matches(_ directory: Int32, _ name: String, _ file: stat) -> Bool {
    var info = stat()
    return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
      (info.st_mode & mode_t(Darwin.S_IFMT)) == mode_t(Darwin.S_IFREG) && info.st_nlink == 1 &&
      info.st_dev == file.st_dev && info.st_ino == file.st_ino && info.st_size == file.st_size
  }

  private static func takeTemporary(_ url: URL) throws -> Int32 {
    guard valid(url) else { throw FileAccessError.failed }
    let directory = try openDirectory(url.deletingLastPathComponent())
    defer { close(directory) }
    let name = url.lastPathComponent
    let input = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard input >= 0 else { throw FileAccessError.failed }
    var file = stat()
    guard fstat(input, &file) == 0, matches(directory, name, file), unlinkat(directory, name, 0) == 0 else {
      close(input)
      throw FileAccessError.failed
    }
    return input
  }

  // Only the exclusive rename commits. On failure or cancellation remove
  // just the file we created, never a provider replacement or a user file.
  private func publish(_ input: Int32, size: off_t, name: String, url: URL, directory: Int32) throws -> stat {
    try Task.checkCancellation()
    let temp = ".minincm-\(UUID().uuidString).tmp"
    let output = openat(directory, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard output >= 0 else { throw FileAccess.systemFailure() }
    var file = stat()
    var closed = false, published = false
    defer {
      if !closed {
        fstat(output, &file)
        close(output)
      }
      if !published && Self.matches(directory, temp, file) { unlinkat(directory, temp, 0) }
    }
    try copy(input, output)
    guard fsync(output) == 0, fstat(output, &file) == 0, file.st_size == size else {
      throw FileAccessError.failed
    }
    closed = true
    guard close(output) == 0 else { throw FileAccess.systemFailure() }
    try Self.verify(url, directory)
    guard Self.matches(directory, temp, file) else { throw FileAccessError.denied }
    try Task.checkCancellation()
    guard renameatx_np(directory, temp, directory, name, UInt32(RENAME_EXCL)) == 0 else {
      throw FileAccess.systemFailure()
    }
    published = true
    return file
  }
}
