import Flutter
import UIKit
import UniformTypeIdentifiers

/// ncm/files v1. The channel retains the delegate; UIKit's delegate references are weak.
@MainActor
final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private static let queue = DispatchQueue(label: "minincm.file-import", qos: .userInitiated)
  private enum Selection {
    case audio
    case directory
    case save(ImageSave.Image)
    case download(DownloadRequest, Download)
  }

  private let access: FileAccess
  private let images: ImageSave
  private let sharing: ImageShare
  private let downloader: Download?
  private var downloadTask: Task<Void, Never>?
  private var dismissShare: ImageShare.Dismiss?
  private var selection: Selection?
  private var progress: Progress?
  private let present: (UIDocumentPickerViewController) -> Bool
  private var picker: UIDocumentPickerViewController?
  private var reply: FlutterResult?
  private var generation = 0

  static func cleanUpAtLaunch() {
    queue.async { FileAccess().removeExpired() }
  }

  static func system() -> DocumentPickerBridge {
    DocumentPickerBridge(access: FileAccess(), downloader: Download(), present: presentSystemPanel)
  }

  private static func presentSystemPanel(_ panel: UIViewController) -> Bool {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }
    guard let presenter = windows.first(where: { $0.isKeyWindow })?.rootViewController,
          presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
          !presenter.isBeingDismissed, !presenter.isBeingPresented else { return false }
    if let sheet = panel as? UIActivityViewController {
      ImageShare.anchor(sheet.popoverPresentationController, in: presenter.view)
    }
    presenter.present(panel, animated: true)
    return panel.presentingViewController != nil
  }

  init(
    access: FileAccess, images: ImageSave? = nil, sharing: ImageShare? = nil, downloader: Download? = nil,
    present: @escaping (UIDocumentPickerViewController) -> Bool
  ) {
    self.access = access
    self.images = images ?? ImageSave(access: access)
    self.sharing = sharing ?? ImageShare.system(present: Self.presentSystemPanel)
    self.downloader = downloader
    self.present = present
    super.init()
  }

  deinit { downloadTask?.cancel() }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "probe":
      let capability = args?["capability"] as? String ?? ""
      let supported = args?.count == 1 &&
        (["pickFile", "pickDirectory", "saveImage"].contains(capability) || sharing.supports(capability) ||
         (capability == "download" && downloader != nil))
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
    case "download":
      guard let downloader else { result(FlutterMethodNotImplemented); return }
      guard let args, let request = DownloadRequest(args) else {
        result(Self.error("permission_denied"))
        return
      }
      guard start(result) else { return }
      show(.download(request, downloader), type: .folder, title: request.filename)
    case "share", "copyImage":
      guard start(result) else { return }
      let expected = generation
      let dismiss = sharing.run(call.method, arguments: args) { [weak self] value in
        guard let self, self.generation == expected, self.reply != nil else { return }
        self.finish(value)
      }
      // A synchronous completion may already have started a new request.
      if generation == expected, reply != nil { dismissShare = dismiss }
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
      guard start(result) else { return }
      show(.audio, type: .audio)
    case "pickDirectory":
      guard args?.count == 1, let title = args?["title"] as? String else {
        result(Self.error("invalid_arguments"))
        return
      }
      guard start(result) else { return }
      show(.directory, type: .folder, title: title)
    case "saveImage":
      // Uint8List is the codec's only one-byte typed data format. A present
      // but invalid directory must never be interpreted as a one-off save.
      guard let args, let data = args["bytes"] as? FlutterStandardTypedData, data.elementSize == 1,
            let filename = args["filename"] as? String,
            let image = ImageSave.Image(bytes: data.data, filename: filename) else {
        result(Self.error("invalid_arguments"))
        return
      }
      if args.count == 2 {
        guard start(result) else { return }
        // Pick a folder rather than exporting an unmanaged copy; this lets us
        // refuse conflicts and verify the actual file, including on providers.
        show(.save(image), type: .folder, title: filename)
      } else if args.count == 3, let path = args["directory"] as? String,
                path.hasPrefix("/"), !path.contains("\0") {
        guard start(result) else { return }
        runImage { try $0.save(image, directory: path, progress: $1) }
      } else {
        result(Self.error("invalid_arguments"))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(_ result: @escaping FlutterResult) -> Bool {
    guard reply == nil else {
      result(Self.error("not_ready"))
      return false
    }
    reply = result
    generation &+= 1
    return true
  }

  private func show(_ request: Selection, type: UTType, title: String? = nil) {
    let controller = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
    controller.title = title
    controller.allowsMultipleSelection = false
    controller.delegate = self
    picker = controller
    selection = request
    let presented = present(controller)
    guard picker === controller else { return }
    guard presented else {
      finish(Self.error("not_ready"))
      return
    }
    controller.presentationController?.delegate = self
  }

  private func runImage(_ operation: @escaping (ImageSave, Progress) throws -> String) {
    let expected = generation
    let images = self.images
    let token = Progress(totalUnitCount: 1)
    progress = token
    Self.queue.async { [self] in
      guard !token.isCancelled else { return }
      let outcome = Result { try operation(images, token) }.mapError(ImageSave.failure)
      DispatchQueue.main.async {
        guard self.generation == expected, self.reply != nil else { return }
        switch outcome {
        case .success(let location): self.finish(location)
        case .failure(let failure): self.finish(Self.error(failure.rawValue))
        }
      }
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
    guard picker === controller, let selection else { return }
    // Dismissal may race the provider callback. Consume the picker now, but
    // keep this request busy until the scope is closed on the import queue.
    detachPicker()
    guard urls.count == 1, let url = urls.first else {
      finish(Self.error("permission_denied"))
      return
    }
    switch selection {
    case .directory:
      runImage { try $0.remember(url, progress: $1) }
      return
    case .save(let image):
      runImage { try $0.save(image, picked: url, progress: $1) }
      return
    case .download(let request, let downloader):
      let expected = generation
      let files = access
      downloadTask = Task { [weak self] in
        let value: Any
        do { value = try await downloader.save(request, picked: url, access: files) }
        catch { value = Self.error(Download.errorCode(error)) }
        guard let self, self.generation == expected, self.reply != nil else { return }
        self.finish(value)
      }
      return
    case .audio: break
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

  /// Engine teardown is not a user cancellation. Stop pending publication;
  /// never delete a user file if the exclusive rename has already committed.
  func cancelActive() {
    generation &+= 1
    downloadTask?.cancel()
    progress?.cancel()
    dismissShare?()
    let controller = picker
    detachPicker()
    controller?.dismiss(animated: false)
    finish(Self.error("not_ready"))
  }

  private func detachPicker() {
    picker?.delegate = nil
    picker?.presentationController?.delegate = nil
    picker = nil
    selection = nil
  }

  private func finish(_ value: Any) {
    detachPicker()
    downloadTask = nil
    progress = nil
    dismissShare = nil
    let callback = reply
    reply = nil
    callback?(value)
  }

  private static func error(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }
}
