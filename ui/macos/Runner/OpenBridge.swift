import Cocoa
import FlutterMacOS

/// ncm/open v1 仅承接用户明确选择的外链（含 MV 直链），不承接登录或活动页。
@MainActor
final class OpenBridge {
  typealias Completion = @MainActor (Bool) -> Void
  typealias Opener = (URL, @escaping Completion) -> Void

  private let hasHandler: (URL) -> Bool
  private let open: Opener
  private weak var messenger: FlutterBinaryMessenger?
  private var channel: FlutterMethodChannel?

  convenience init() {
    self.init(
      hasHandler: { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil },
      open: { url, finish in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        NSWorkspace.shared.open(url, configuration: configuration) { app, error in
          let accepted = app != nil && error == nil
          DispatchQueue.main.async { finish(accepted) }
        }
      }
    )
  }

  init(hasHandler: @escaping (URL) -> Bool, open: @escaping Opener) {
    self.hasHandler = hasHandler
    self.open = open
  }

  func register(with messenger: FlutterBinaryMessenger) {
    guard self.messenger !== messenger else { return }
    channel?.setMethodCallHandler(nil)
    let channel = FlutterMethodChannel(name: "ncm/open", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    self.messenger = messenger
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: String]
    switch call.method {
    case "probe":
      let supported = arguments == ["capability": "openUrl"]
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
    case "openUrl":
      guard let arguments, arguments.count == 1, let raw = arguments["url"],
            let url = Self.webURL(raw) else {
        result(FlutterError(code: "denied", message: nil, details: nil))
        return
      }
      guard hasHandler(url) else {
        result(FlutterError(code: "no_handler", message: nil, details: nil))
        return
      }
      // 每次请求单独持有一次性回执。先清再回，迟到或重入的回调不能二次提交。
      var pending: FlutterResult? = result
      open(url) { accepted in
        guard let reply = pending else { return }
        pending = nil
        if accepted {
          reply(true)
        } else {
          reply(FlutterError(code: "denied", message: nil, details: nil))
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func webURL(_ raw: String) -> URL? {
    // 在 Foundation 自动转义前拒绝控制字符和有歧义的分隔符；不改写签名查询串。
    guard !raw.contains("\\"), raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          raw.rangeOfCharacter(from: .controlCharacters) == nil,
          let decoded = raw.removingPercentEncoding,
          decoded.rangeOfCharacter(from: .controlCharacters) == nil,
          let parts = URLComponents(string: raw),
          let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
          parts.percentEncodedUser == nil, parts.percentEncodedPassword == nil,
          let host = parts.host, !host.isEmpty,
          host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          host.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\@?#%")) == nil else {
      return nil
    }
    return parts.url
  }
}
