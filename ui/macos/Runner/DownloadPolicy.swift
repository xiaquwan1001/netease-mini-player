import Foundation

/// The channel supplies a suggestion, not a path or an arbitrary HTTP request.
struct DownloadRequest: Sendable {
  let filename: String
  let url: URL
  private let headers: [String: String]

  init?(_ args: [String: Any]) {
    guard args.count == 3, let name = args["filename"] as? String, Self.validName(name),
          let raw = args["url"] as? String, let url = Self.https(raw),
          let headers = args["headers"] as? [String: String],
          headers["Referer"] == "https://music.163.com/",
          headers.keys.allSatisfy({ $0 == "Referer" || $0 == "User-Agent" }) else { return nil }
    if let agent = headers["User-Agent"] {
      guard !agent.trimmingCharacters(in: .whitespaces).isEmpty, agent.utf8.count <= 1024,
            agent.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
    }
    filename = name
    self.url = url
    self.headers = headers
  }

  static func validName(_ name: String) -> Bool {
    let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
    return !name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 255 &&
      name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
      name.rangeOfCharacter(from: forbidden) == nil
  }

  private static func https(_ raw: String) -> URL? {
    guard raw.lowercased().hasPrefix("https://"), !raw.contains("\\"),
          raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          let decoded = raw.removingPercentEncoding,
          decoded.rangeOfCharacter(from: .controlCharacters) == nil,
          let parts = URLComponents(string: raw), parts.percentEncodedUser == nil,
          parts.percentEncodedPassword == nil, parts.fragment == nil,
          let host = parts.host, !host.isEmpty, host.utf8.count <= 253,
          host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
              label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) ||
                (48...57).contains($0) || $0 == 45 }
          }) else { return nil }
    // Reject ambiguous authority spellings (including escaped delimiters and empty ports).
    let authority = raw.dropFirst(8).prefix { !"/?#".contains($0) }
    guard authority == host || authority == host + ":443" else { return nil }
    return parts.url
  }

  /// Rebuild from the allowlist on every hop, never inherit a proposed request's
  /// headers, body, URL credentials or method. The final response is checked too.
  func request(to target: URL) -> URLRequest? {
    guard let checked = Self.https(target.absoluteString),
          checked.host?.lowercased() == url.host?.lowercased() else { return nil }
    var request = URLRequest(url: checked)
    request.httpShouldHandleCookies = false
    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    return request
  }
}

/// One delegate per task. Never answer HTTP, proxy or client-certificate
/// challenges; let the system enforce TLS trust without overriding it.
final class DownloadPolicy: NSObject, URLSessionTaskDelegate {
  let source: DownloadRequest

  init(_ source: DownloadRequest) { self.source = source }

  static func configuration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.httpCookieAcceptPolicy = .never
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 600
    config.waitsForConnectivity = false
    return config
  }

  static func fetch(_ source: DownloadRequest) async throws -> (URL, URLResponse) {
    guard let request = source.request(to: source.url) else { throw FileAccessError.denied }
    let policy = DownloadPolicy(source)
    let session = URLSession(configuration: configuration(), delegate: policy, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (temporary, response) = try await session.download(for: request)
    // The session's temporary file does not survive invalidation. Retain our
    // own copy for Download.save to verify and clean up on every exit path.
    let owned = FileManager.default.temporaryDirectory
      .appendingPathComponent("minincm-download-" + UUID().uuidString)
    try FileManager.default.moveItem(at: temporary, to: owned)
    return (owned, response)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    // nil yields the original 3xx, never a successful download. URLSession also limits loops.
    completionHandler(request.url.flatMap { source.request(to: $0) })
  }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
    completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    urlSession(session, didReceive: challenge, completionHandler: completionHandler)
  }
}
