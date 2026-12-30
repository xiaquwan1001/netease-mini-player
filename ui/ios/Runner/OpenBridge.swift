import Flutter
import UIKit

/// ncm/open v1: 只响应显式外链请求。探测不查询系统，也不代替用户打开链接。
@MainActor
struct OpenBridge {
  typealias Completion = @MainActor (Bool) -> Void
  let canOpen: @MainActor (URL) -> Bool
  let open: @MainActor (URL, @escaping Completion) -> Void

  static let system = OpenBridge(
    canOpen: { UIApplication.shared.canOpenURL($0) },
    open: { url, completion in
      UIApplication.shared.open(url, options: [:]) { opened in completion(opened) }
    }
  )

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "probe":
      let capability = arguments?["capability"] as? String
      let supported = arguments?.count == 1 && capability == "openUrl"
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
    case "openUrl":
      guard arguments?.count == 1, let raw = arguments?["url"] as? String,
            let url = Self.webURL(raw) else {
        result(FlutterError(code: "denied", message: nil, details: nil))
        return
      }
      guard canOpen(url) else {
        result(FlutterError(code: "no_handler", message: nil, details: nil))
        return
      }
      // 每次调用独立持有一次性回执；系统拒绝不等于用户主动取消。
      var reply: FlutterResult? = result
      open(url) { opened in
        guard let finish = reply else { return }
        reply = nil
        if opened {
          finish(true)
        } else {
          finish(FlutterError(code: "permission_denied", message: nil, details: nil))
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func webURL(_ raw: String) -> URL? {
    // 在 Foundation 自动转义前校验；解码仅用于检查，不改写 MV 直链的查询串。
    let controls = CharacterSet.controlCharacters.union(.newlines)
    guard raw.rangeOfCharacter(from: controls.union(.whitespaces)) == nil,
          !raw.contains("\\"),
          let decoded = raw.removingPercentEncoding,
          decoded.rangeOfCharacter(from: controls) == nil,
          let parts = URLComponents(string: raw),
          let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
          parts.user == nil, parts.password == nil,
          let host = parts.host, !host.isEmpty,
          host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
          host.rangeOfCharacter(from: CharacterSet(charactersIn: "@/\\?#%")) == nil else {
      return nil
    }
    return parts.url
  }
}
