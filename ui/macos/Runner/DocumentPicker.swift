import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// ncm/files v1. All operations share a single sheet / I/O slot. The
/// import source and both kinds of write grant come only from AppKit.
@MainActor
final class DocumentPicker {
  private enum Operation: String { case pickFile, pickDirectory, saveImage, share, copyImage, download }
  private let downloader: Download?
  private var activeDownload: DownloadOperation?
  private var closeObserver: NSObjectProtocol?
  private let sharePresenter: () -> ImageShare.Present?
  private let clipboard: ClipboardImage?
  private var activeShare: ImageShare?
  enum Panel: Equatable {
    case audio
    case directory(String)
    case image(String)
    case download(String)
  }
  typealias Selection = Result<URL, FileAccessError>
  typealias Completion = @MainActor (Selection) -> Void
  typealias Present = (Panel, @escaping Completion) -> Void

  private let store: FileAccessStore
  private let images: ImageSave
  private let present: Present
  private let queue = DispatchQueue(label: "minincm.files", qos: .userInitiated)
  private var busy = false
  private weak var messenger: FlutterBinaryMessenger?
  private var channel: FlutterMethodChannel?

  convenience init(window: NSWindow) {
    self.init(store: FileAccessStore(), downloader: Download(), clipboard: .system, sharePresenter: { [weak window] in
      guard let window, window.contentView != nil else { return nil }
      return ImageShare.presenter(for: window)
    }) { [weak window] request, finish in
      guard let window, window.isVisible, window.attachedSheet == nil else {
        finish(.failure(.notReady))
        return
      }
      let panel: NSSavePanel
      switch request {
      case .audio, .directory:
        let open = NSOpenPanel()
        open.canChooseFiles = request == .audio
        open.canChooseDirectories = request != .audio
        open.allowsMultipleSelection = false
        open.resolvesAliases = false
        if case .directory(let title) = request {
          open.message = title
          open.canCreateDirectories = true
        } else {
          open.allowedContentTypes = [.audio]
        }
        panel = open
      case .image(let name), .download(let name):
        panel = NSSavePanel()
        panel.nameFieldStringValue = name
        let fallback: UTType = request == .image(name) ? .image : .data
        panel.allowedContentTypes = [UTType(filenameExtension: (name as NSString).pathExtension) ?? fallback]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
      }
      panel.beginSheetModal(for: window) { response in
        if response == .cancel {
          finish(.failure(.cancelled))
        } else if response == .OK, let url = panel.url {
          finish(.success(url))
        } else {
          finish(.failure(.denied))
        }
      }
    }
    closeObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self] _ in
      DispatchQueue.main.async { self?.cancelDownload() }
    }
  }

  deinit {
    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
  }

  func cancelDownload() { activeDownload?.cancel() }

  init(store: FileAccessStore, images: ImageSave = ImageSave(), downloader: Download? = nil,
       clipboard: ClipboardImage? = nil,
       sharePresenter: @escaping () -> ImageShare.Present? = { nil }, present: @escaping Present) {
    self.downloader = downloader
    self.clipboard = clipboard
    self.sharePresenter = sharePresenter
    self.store = store
    self.images = images
    self.present = present
  }

  func register(with messenger: FlutterBinaryMessenger) {
    guard self.messenger !== messenger else { return }
    cancelDownload()
    channel?.setMethodCallHandler(nil)
    let channel = FlutterMethodChannel(name: "ncm/files", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call.method, arguments: call.arguments, result: result)
    }
    self.messenger = messenger
    self.channel = channel
    queue.async { [store] in store.removeExpired() }
  }

  func handle(_ method: String, arguments: Any?, result: @escaping FlutterResult) {
    let args = arguments as? [String: Any]
    if method == "probe" {
      let capability = args?["capability"] as? String ?? ""
      let supported: Bool
      switch Operation(rawValue: capability) {
      case .download: supported = args?.count == 1 && downloader != nil
      case .share: supported = args?.count == 1 && sharePresenter() != nil
      case .copyImage: supported = args?.count == 1 && clipboard != nil
      case .pickFile, .pickDirectory, .saveImage: supported = args?.count == 1
      case nil: supported = false
      }
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
      return
    }
    guard let operation = Operation(rawValue: method) else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard !busy else { result(Self.error(.notReady)); return }
    guard let args else { result(Self.error(.denied)); return }
    switch operation {
    case .pickFile:
      guard args.count == 1, let path = args["directory"] as? String, store.accepts(directory: path) else {
        result(Self.error(.denied))
        return
      }
      select(.audio, result, store.importSelection)
    case .pickDirectory:
      guard args.count == 1, let title = args["title"] as? String, !title.utf8.contains(0) else {
        result(Self.error(.denied))
        return
      }
      select(.directory(title), result, images.remember)
    case .copyImage:
      guard let clipboard else { result(ImageActionError.unsupported.reply); return }
      busy = true
      let outcome = clipboard.copy(args)
      busy = false
      Self.reply(outcome, to: result)
    case .share:
      guard let present = sharePresenter() else { result(ImageActionError.unsupported.reply); return }
      busy = true
      let session = ImageShare { [weak self] outcome in
        self?.activeShare = nil
        self?.busy = false
        Self.reply(outcome, to: result)
      }
      activeShare = session
      session.start(present, arguments: args)
    case .download:
      guard let downloader else { result(ImageActionError.unsupported.reply); return }
      guard let request = DownloadRequest(args) else { result(Self.error(.denied)); return }
      busy = true
      let operation = DownloadOperation { [weak self] outcome in
        guard let self else { return }
        self.activeDownload = nil
        self.busy = false
        switch outcome {
        case .success(let path): result(path)
        case .failure(let error):
          if (error as? URLError)?.code == .timedOut { result(ImageActionError.timeout.reply) }
          else { result(Self.error(error as? FileAccessError ?? .failed)) }
        }
      }
      activeDownload = operation
      operation.start(request, using: downloader, present: present)
    case .saveImage:
      guard let typed = args["bytes"] as? FlutterStandardTypedData, typed.elementSize == 1,
            !typed.data.isEmpty, let name = args["filename"] as? String, ImageSave.validName(name) else {
        result(Self.error(.denied))
        return
      }
      let bytes = typed.data
      if args.count == 2 {
        select(.image(name), result) { [images] in images.save(bytes, selection: $0) }
      } else if args.count == 3, let directory = args["directory"] as? String,
                directory.hasPrefix("/"), !directory.utf8.contains(0) {
        run(result) { [images] in images.save(bytes, named: name, in: directory) }
      } else {
        result(Self.error(.denied))
      }
    }
  }

  private func select(_ panel: Panel, _ result: @escaping FlutterResult,
                      _ use: @escaping (URL) -> Result<String, FileAccessError>) {
    busy = true
    var pending: FlutterResult? = result
    present(panel) { [self] selection in
      guard let reply = pending else { return }
      pending = nil
      switch selection {
      case .failure(let error):
        busy = false
        reply(Self.error(error))
      case .success(let url):
        run(reply) { use(url) }
      }
    }
  }

  private func run(_ reply: @escaping FlutterResult,
                   _ operation: @escaping () -> Result<String, FileAccessError>) {
    busy = true
    queue.async {
      let outcome = operation()
      DispatchQueue.main.async {
        self.busy = false
        switch outcome {
        case .success(let value): reply(value)
        case .failure(let error): reply(Self.error(error))
        }
      }
    }
  }

  private static func reply(_ outcome: Result<Void, ImageActionError>, to result: FlutterResult) {
    switch outcome {
    case .success: result(true)
    case .failure(let error): result(error.reply)
    }
  }

  private static func error(_ error: FileAccessError) -> FlutterError {
    FlutterError(code: error.rawValue, message: nil, details: nil)
  }
}
