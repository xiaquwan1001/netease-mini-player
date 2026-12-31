import Darwin
import Flutter
import ImageIO
import UIKit
import UniformTypeIdentifiers

// UIKit may adapt the activity controller to a sheet with no popover on iPhone.
@MainActor
protocol ImageSharePopover: AnyObject {
  var sourceView: UIView? { get set }
  var sourceRect: CGRect { get set }
  var permittedArrowDirections: UIPopoverArrowDirection { get set }
}

extension UIPopoverPresentationController: ImageSharePopover {}

/// ncm/files v1. The only share payload is an in-memory PNG and optional text.
/// Neither capability probing nor the share path touches the pasteboard.
@MainActor
struct ImageShare {
  typealias Completion = @MainActor (Bool, Error?) -> Void
  typealias Dismiss = () -> Void
  typealias Present = ([Any], @escaping Completion) -> Dismiss?
  typealias Copy = (Data) throws -> Bool
  let present: Present?
  let copy: Copy?

  static func system(present: @escaping (UIViewController) -> Bool) -> ImageShare {
    ImageShare(present: { items, finish in
      let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
      // Photo-library writes are not a capability of this host.
      sheet.excludedActivityTypes = [.saveToCameraRoll]
      sheet.completionWithItemsHandler = { _, completed, _, error in
        DispatchQueue.main.async { finish(completed, error) }
      }
      guard present(sheet) else { return nil }
      return { [weak sheet] in
        sheet?.completionWithItemsHandler = nil
        sheet?.dismiss(animated: false)
      }
    }, copy: { png in
      // setItems has no success result. Check ownership changed, not the old
      // or new contents. Do not propagate this write to other devices.
      let board = UIPasteboard.general
      let previous = board.changeCount
      board.setItems([[UTType.png.identifier: png]], options: [.localOnly: true])
      return board.changeCount != previous
    })
  }

  static func anchor(_ popover: ImageSharePopover?, in view: UIView) {
    guard let popover else { return }
    popover.sourceView = view
    popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
    popover.permittedArrowDirections = []
  }

  func supports(_ capability: String) -> Bool {
    switch capability {
    case "share": return present != nil
    case "copyImage": return copy != nil
    default: return false
    }
  }

  private static func png(_ args: [String: Any]) -> (Data, UIImage)? {
    guard let bytes = args["bytes"] as? FlutterStandardTypedData, bytes.elementSize == 1,
          !bytes.data.isEmpty, bytes.data.count <= 32 * 1024 * 1024,
          let source = CGImageSourceCreateWithData(bytes.data as CFData, nil),
          let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
          CGImageSourceGetCount(source) == 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= 16_777_216 / height,
          // Force decoding before publishing bytes: the container header alone
          // does not prove that the image data is complete.
          let image = CGImageSourceCreateImageAtIndex(source, 0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
    return (bytes.data, UIImage(cgImage: image))
  }

  private static func failure(_ error: Error) -> FlutterError {
    let ns = error as NSError
    if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError {
      return channelError("cancelled")
    }
    if (ns.domain == NSCocoaErrorDomain &&
          [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code)) ||
       (ns.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(ns.code)) {
      return channelError("permission_denied")
    }
    return channelError("host_error")
  }

  private static func channelError(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }

  /// The bridge owns request identity and consumes each result at most once.
  func run(_ method: String, arguments: [String: Any]?, reply: @escaping FlutterResult) -> Dismiss? {
    guard supports(method) else {
      reply(Self.channelError("unsupported"))
      return nil
    }
    guard let args = arguments, let (data, image) = Self.png(args) else {
      reply(Self.channelError("invalid_arguments"))
      return nil
    }
    if method == "copyImage", let copy {
      guard args.count == 1 else {
        reply(Self.channelError("invalid_arguments"))
        return nil
      }
      do {
        if try copy(data) { reply(true) } else { reply(Self.channelError("host_error")) }
      } catch { reply(Self.failure(error)) }
      return nil
    }
    // Never interpret a suggested name or text as a URL or a file to read.
    guard let present, args.count == 3, let text = args["text"] as? String, !text.utf8.contains(0),
          let filename = args["filename"] as? String, !filename.isEmpty,
          filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil,
          (filename as NSString).pathExtension.lowercased() == "png" else {
      reply(Self.channelError("invalid_arguments"))
      return nil
    }
    var items: [Any] = [image]
    if !text.isEmpty { items.append(text) }
    let dismiss = present(items) { completed, error in
      if let error { reply(Self.failure(error)) }
      else if completed { reply(true) }
      else { reply(Self.channelError("cancelled")) }
    }
    if dismiss == nil { reply(Self.channelError("not_ready")) }
    return dismiss
  }
}
