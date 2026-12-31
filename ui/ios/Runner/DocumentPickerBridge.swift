import Flutter
import UIKit
import UniformTypeIdentifiers

/// ncm/files v1. The channel retains the delegate; UIKit's delegate references are weak.
@MainActor
final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private static let queue = DispatchQueue(label: "minincm.file-import", qos: .userInitiated)
  private let access: FileAccess
  private let present: (UIDocumentPickerViewController) -> Bool
  private var picker: UIDocumentPickerViewController?
  private var reply: FlutterResult?
  private var generation = 0

  static func cleanUpAtLaunch() {
    queue.async { FileAccess().removeExpired() }
  }

  static func system() -> DocumentPickerBridge {
    DocumentPickerBridge(access: FileAccess()) { picker in
      let windows = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .flatMap { $0.windows }
      guard let presenter = windows.first(where: { $0.isKeyWindow })?.rootViewController,
            presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented else { return false }
      presenter.present(picker, animated: true)
      return picker.presentingViewController != nil
    }
  }

  init(access: FileAccess, present: @escaping (UIDocumentPickerViewController) -> Bool) {
    self.access = access
    self.present = present
    super.init()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "probe":
      let supported = args?.count == 1 && (args?["capability"] as? String) == "pickFile"
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
    case "pickFile":
      guard args?.count == 1, let directory = args?["directory"] as? String,
            !directory.isEmpty else {
        result(Self.error("invalid_arguments"))
        return
      }
      guard access.accepts(directory: directory) else {
        result(Self.error("permission_denied"))
        return
      }
      guard reply == nil else {
        result(Self.error("not_ready"))
        return
      }
      // Open rather than ask UIKit for an unmanaged extra copy. FileAccess owns
      // the bounded security scope, coordination and the only local copy.
      let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: false)
      controller.allowsMultipleSelection = false
      controller.delegate = self
      picker = controller
      reply = result
      generation &+= 1
      guard present(controller) else {
        finish(Self.error("not_ready"))
        return
      }
      controller.presentationController?.delegate = self
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard picker === controller else { return }
    finish(Self.error("cancelled"))
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard picker === presentationController.presentedViewController else { return }
    finish(Self.error("cancelled"))
  }

  func documentPicker(
    _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
  ) {
    guard picker === controller else { return }
    // Dismissal may race the provider callback. Consume the picker now, but
    // keep this request busy until the scope is closed on the import queue.
    detachPicker()
    guard urls.count == 1, let url = urls.first else {
      finish(Self.error("permission_denied"))
      return
    }
    let expected = generation
    let files = access
    let queue = Self.queue
    queue.async { [self] in
      let outcome = files.importAudio(url)
      DispatchQueue.main.async {
        guard self.generation == expected, self.reply != nil else {
          if case .success(let file) = outcome { queue.async { files.discard(file) } }
          return
        }
        switch outcome {
        case .success(let file): self.finish(file.name)
        case .failure(let failure): self.finish(Self.error(failure.rawValue))
        }
      }
    }
  }

  /// Engine teardown is not a user cancellation. In-flight IO will discard its copy.
  func cancelActive() {
    let controller = picker
    detachPicker()
    controller?.dismiss(animated: false)
    finish(Self.error("not_ready"))
  }

  private func detachPicker() {
    picker?.delegate = nil
    picker?.presentationController?.delegate = nil
    picker = nil
  }

  private func finish(_ value: Any) {
    detachPicker()
    let callback = reply
    reply = nil
    callback?(value)
  }

  private static func error(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }
}
