import Cocoa
import FlutterMacOS

enum ImageActionError: String, Error {
  case cancelled
  case denied = "permission_denied"
  case notReady = "not_ready"
  case unsupported
  case timeout
  case failed = "host_error"

  var reply: FlutterError { FlutterError(code: rawValue, message: nil, details: nil) }

  init(_ error: Error) {
    let value = error as NSError
    switch (value.domain, value.code) {
    case (NSCocoaErrorDomain, CocoaError.Code.userCancelled.rawValue),
         (NSOSStatusErrorDomain, -128): // userCanceledErr
      self = .cancelled
    case (NSCocoaErrorDomain, CocoaError.Code.fileReadNoPermission.rawValue),
         (NSCocoaErrorDomain, CocoaError.Code.fileWriteNoPermission.rawValue),
         (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)),
         (NSOSStatusErrorDomain, -54), (NSOSStatusErrorDomain, -1743): // permErr / errAEEventNotPermitted
      self = .denied
    default:
      self = .failed
    }
  }
}

/// A fresh delegate per request. AppKit holds the delegate weakly; the files
/// channel holds this session through service completion, not just menu choice.
@MainActor
final class ImageShare: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
  typealias Present = @MainActor (ImageShare, NSImage, String) -> Void
  typealias Completion = @MainActor (Result<Void, ImageActionError>) -> Void

  private var completion: Completion?
  private var picker: NSSharingServicePicker?
  private var selected: AnyObject?
  private var timer: Timer?

  init(completion: @escaping Completion) {
    self.completion = completion
  }

  /// The probe only checks whether a presenter exists. Service availability
  /// depends on the actual items; query it only on an explicit share request.
  static func presenter(for window: NSWindow) -> Present {
    { [weak window] session, image, text in
      guard let window, window.isVisible, !window.isMiniaturized,
            window.attachedSheet == nil, let view = window.contentView,
            view.window === window, !view.bounds.isEmpty else {
        session.fail(.notReady)
        return
      }
      var items: [Any] = [image]
      if !text.isEmpty { items.append(text) }
      guard !NSSharingService.sharingServices(forItems: items).isEmpty else {
        session.fail(.unsupported)
        return
      }
      let picker = NSSharingServicePicker(items: items)
      session.picker = picker
      picker.delegate = session
      NotificationCenter.default.addObserver(
        session, selector: #selector(ImageShare.windowClosing(_:)),
        name: NSWindow.willCloseNotification, object: window)
      let anchor = NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
    }
  }

  func start(_ present: Present, arguments args: [String: Any]) {
    // Validate the channel shape, but never turn the supplied filename into
    // a path. Only the in-memory image and optional caption leave the app.
    guard args.count == 3, let name = args["filename"] as? String, ImageSave.validName(name),
          (name as NSString).pathExtension.lowercased() == "png",
          let text = args["text"] as? String, !text.utf8.contains(0),
          let png = CardPNG(args["bytes"]) else {
      finish(.failure(.failed))
      return
    }
    // A misbehaving extension must not permanently lock ncm/files.
    let limit = Timer(timeInterval: 600, target: self, selector: #selector(expired(_:)),
                      userInfo: nil, repeats: false)
    timer = limit
    RunLoop.main.add(limit, forMode: .common)
    present(self, png.image, text)
  }

  @objc private func windowClosing(_ note: Notification) {
    // Once handed off, the service (not the parent window) owns the outcome.
    if selected == nil { finish(.failure(.cancelled)) }
  }

  @objc func expired(_ timer: Timer? = nil) { finish(.failure(.timeout)) }

  func fail(_ error: ImageActionError) { finish(.failure(error)) }

  private func finish(_ outcome: Result<Void, ImageActionError>) {
    guard let reply = completion else { return }
    completion = nil
    timer?.invalidate()
    timer = nil
    NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
    picker?.delegate = nil
    if #available(macOS 13.0, *), selected == nil, case .failure(.timeout) = outcome {
      picker?.close()
    }
    picker = nil
    selected = nil
    reply(outcome)
  }

  func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                            delegateFor sharingService: NSSharingService) -> NSSharingServiceDelegate? {
    guard sharingServicePicker === picker, completion != nil else { return nil }
    return self
  }

  func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker,
                            didChoose service: NSSharingService?) {
    guard sharingServicePicker === picker else { return }
    chose(service)
  }

  func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
    completed(sharingService, error: nil)
  }

  func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any],
                      error: Error) {
    completed(sharingService, error: error)
  }

  func chose(_ service: AnyObject?) {
    guard completion != nil, selected == nil else { return }
    guard let service else { finish(.failure(.cancelled)); return }
    selected = service
  }

  func completed(_ service: AnyObject, error: Error?) {
    guard service === selected else { return }
    if let error { finish(.failure(ImageActionError(error))) }
    else { finish(.success(())) }
  }
}
