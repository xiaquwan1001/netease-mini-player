import Darwin
import Foundation

/// Only the URLSession temporary file and the exact one-off NSSavePanel URL
/// are touched. No directory grant, sibling staging file or persisted bookmark.
struct Download {
  var fetch: (DownloadRequest) async throws -> (URL, URLResponse) = DownloadPolicy.fetch
  var copy: (Int32, Int32) -> Int32 = { fcopyfile($0, $1, nil, copyfile_flags_t(COPYFILE_DATA)) }
  var endAccess: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }

  // Nonisolated async: network and potentially slow filesystem work stay off AppKit's thread.
  func save(_ request: DownloadRequest, to selection: URL) async throws -> String {
    // NSSavePanel already started the scope. Balance it before delivering any result.
    defer { endAccess(selection) }
    try Task.checkCancellation()
    guard selection.isFileURL, selection.host?.isEmpty != false, selection.path.hasPrefix("/"),
          !selection.hasDirectoryPath, selection.query == nil, selection.fragment == nil,
          !selection.path.utf8.contains(0), !selection.pathComponents.contains(".."),
          !selection.pathComponents.contains("."), DownloadRequest.validName(selection.lastPathComponent),
          selection.pathExtension.lowercased() == (request.filename as NSString).pathExtension.lowercased()
    else { throw FileAccessError.denied }

    let (temporary, response) = try await fetch(request)
    // The async URLSession API hands ownership of this file to the caller.
    defer { try? FileManager.default.removeItem(at: temporary) }
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse, let url = http.url, request.request(to: url) != nil,
          !(300...399).contains(http.statusCode) else { throw FileAccessError.denied }
    guard http.statusCode == 200, http.value(forHTTPHeaderField: "Content-Range") == nil else {
      throw FileAccessError.failed
    }
    let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
    let input = Darwin.open(FileAccessStore.path(temporary.path), flags)
    guard input >= 0 else { throw FileAccessError.failed }
    defer { Darwin.close(input) }
    var source = stat()
    guard fstat(input, &source) == 0, source.st_mode & S_IFMT == S_IFREG, source.st_size > 0,
          http.expectedContentLength < 0 || source.st_size == http.expectedContentLength else {
      throw FileAccessError.failed
    }
    try publish(input, size: source.st_size, to: FileAccessStore.path(selection.path))
    return selection.path
  }

  private func publish(_ input: Int32, size: off_t, to path: String) throws {
    try Task.checkCancellation()
    let output = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard output >= 0 else { throw FileAccessStore.fileError }
    var original = stat()
    let inspected = fstat(output, &original) == 0
    func sameFile(requireSize: Bool) -> Bool {
      // Neither follow a replacement symlink nor remove a different file on failure.
      let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
      guard fd >= 0 else { return false }
      defer { Darwin.close(fd) }
      var current = stat()
      return inspected && fstat(fd, &current) == 0 && current.st_dev == original.st_dev &&
        current.st_ino == original.st_ino && current.st_mode & S_IFMT == S_IFREG &&
        current.st_nlink == 1 && (!requireSize || current.st_size == size)
    }
    let written = inspected && copy(input, output) == 0 && fsync(output) == 0
    let failure = written ? FileAccessError.failed : FileAccessStore.fileError
    let verified = written && sameFile(requireSize: true)
    guard Darwin.close(output) == 0, verified, !Task.isCancelled else {
      if sameFile(requireSize: false) { Darwin.unlink(path) }
      try Task.checkCancellation()
      throw failure
    }
  }
}

/// Per-call lifetime, independent of the panel and of any subsequent call.
/// A selection transfers the single reply and grant to the task. A late panel
/// callback must still release its own grant, but can never start another task.
@MainActor
final class DownloadOperation {
  typealias Reply = @MainActor (Result<String, Error>) -> Void
  private var pending: Reply?
  private var task: Task<Void, Never>?

  init(reply: @escaping Reply) { pending = reply }

  deinit {
    task?.cancel()
    pending = nil
  }

  func cancel() {
    task?.cancel()
    let reply = pending
    pending = nil
    reply?(.failure(FileAccessError.cancelled))
  }

  func start(_ request: DownloadRequest, using download: Download, present: DocumentPicker.Present) {
    present(.download(request.filename)) { [weak self] selection in
      guard let self, let reply = self.pending else {
        if case .success(let url) = selection { download.endAccess(url) }
        return
      }
      self.pending = nil
      switch selection {
      case .failure(let error): reply(.failure(error))
      case .success(let url):
        self.task = Task {
          do { reply(.success(try await download.save(request, to: url))) }
          catch { reply(.failure(Task.isCancelled ? FileAccessError.cancelled : error)) }
        }
      }
    }
  }
}
