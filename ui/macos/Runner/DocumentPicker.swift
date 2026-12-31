import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

/// ncm/files v1. Use a sheet rather than a nested modal loop. Only the native
/// picker can supply the source; Dart never supplies or receives an external URL.
@MainActor
final class DocumentPicker {
  typealias Selection = Result<URL, FileAccessError>
  typealias Completion = @MainActor (Selection) -> Void
  typealias Present = (@escaping Completion) -> Void

  private let store: FileAccessStore
  private let present: Present
  private let queue = DispatchQueue(label: "minincm.cloud-import", qos: .userInitiated)
  private var busy = false
  private weak var messenger: FlutterBinaryMessenger?
  private var channel: FlutterMethodChannel?

  convenience init(window: NSWindow) {
    self.init(store: FileAccessStore()) { [weak window] finish in
      guard let window, window.isVisible, window.attachedSheet == nil else {
        finish(.failure(.notReady))
        return
      }
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.resolvesAliases = false
      panel.allowedContentTypes = [.audio]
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

  init(store: FileAccessStore, present: @escaping Present) {
    self.store = store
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
    let args = arguments as? [String: String]
    switch method {
    case "probe":
      let supported = args == ["capability": "pickFile"]
      result(["protocolVersion": 1, "supported": supported] as [String: Any])
    case "pickFile":
      guard let args, args.count == 1, let path = args["directory"], store.accepts(directory: path) else {
        result(Self.error(.denied))
        return
      }
      guard !busy else {
        result(Self.error(.notReady))
        return
      }
      busy = true
      var pending: FlutterResult? = result
      present { [self] selection in
        guard let reply = pending else { return }
        pending = nil
        switch selection {
        case .failure(let error):
          busy = false
          reply(Self.error(error))
        case .success(let url):
          queue.async { [store] in
            let imported = store.importSelection(url)
            DispatchQueue.main.async {
              self.busy = false
              switch imported {
              case .success(let name): reply(name)
              case .failure(let error): reply(Self.error(error))
              }
            }
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func error(_ error: FileAccessError) -> FlutterError {
    FlutterError(code: error.rawValue, message: nil, details: nil)
  }
}
