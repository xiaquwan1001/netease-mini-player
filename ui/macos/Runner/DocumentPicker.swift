import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// ncm/files v1. All three operations share a single sheet / I/O slot. The
/// import source and both kinds of write grant come only from AppKit.
@MainActor
final class DocumentPicker {
  private enum Operation: String { case pickFile, pickDirectory, saveImage }
  enum Panel: Equatable {
    case audio
    case directory(String)
    case image(String)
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
    self.init(store: FileAccessStore()) { [weak window] request, finish in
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
      case .image(let name):
        panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: (name as NSString).pathExtension) ?? .image]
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
  }

  init(store: FileAccessStore, images: ImageSave = ImageSave(), present: @escaping Present) {
    self.store = store
    self.images = images
    self.present = present
  }

  func register(with messenger: FlutterBinaryMessenger) {
    guard self.messenger !== messenger else { return }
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
      let supported = args?.count == 1 && Operation(rawValue: capability) != nil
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

  private static func error(_ error: FileAccessError) -> FlutterError {
    FlutterError(code: error.rawValue, message: nil, details: nil)
  }
}
