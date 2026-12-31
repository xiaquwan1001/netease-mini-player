import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// 仅目录用途的原生桥(见 ui/lib/src/playback.dart `applePathsChannelName`).
  private var applePathsChannel: FlutterMethodChannel?
  private let openBridge = OpenBridge()
  private lazy var documentPicker = DocumentPicker(window: self)
  // ncm/auth v1 完整宿主：loginWeb + webCookie/projectCookies + openWebPage。
  private let authBridge = AccountWebBridge()
  // 只监听系统事件；实际输出仍由 Rust/rodio/CPAL 首次播放时按需建立。
  private let audioEvents = AudioEvents()

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    // Flutter 3.50 的控制器根视图是包装层，实际接键的是其中的 FlutterView。
    if let root = contentView {
      initialFirstResponder = root.acceptsFirstResponder
        ? root : root.subviews.first(where: \.acceptsFirstResponder)
    }

    audioEvents.start()
    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "ncm/apple_paths",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "dataDir" else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        result(try MainFlutterWindow.applicationSupportDataDir())
      } catch {
        result(FlutterError(
          code: "data_dir_unavailable",
          message: nil,
          details: nil
        ))
      }
    }
    applePathsChannel = channel
    openBridge.register(with: flutterViewController.engine.binaryMessenger)
    documentPicker.register(with: flutterViewController.engine.binaryMessenger)
    authBridge.register(with: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  override func becomeKey() {
    super.becomeKey()
    restoreKeyboardFocusIfNeeded()
  }

  // 重开可能只剩窗口自身为响应者；勿顶掉原生 field editor 或 Flutter 的输入法视图。
  func restoreKeyboardFocusIfNeeded() {
    guard firstResponder == nil || firstResponder === self, attachedSheet == nil,
          let view = initialFirstResponder, view.window === self else { return }
    makeFirstResponder(view)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // 首击只走一次正常响应链：Flutter DesktopKeys 处理 ⌘F，未处理的键交给系统菜单。
    // 长按不应在焦点切换后再触发原生查找、关闭下一扇窗口或重复请求退出。
    if event.type == .keyDown, event.isARepeat,
       event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
       let key = event.charactersIgnoringModifiers, ["f", "w", "q"].contains(key.lowercased()) {
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  /// macOS(含 App Sandbox 容器)的 Application Support 数据根目录.
  ///
  /// 只用于首帧读设置与 `rust.init` 共用的目录; 目录不可用/建不好/不可写一律报错,
  /// 绝不退回当前目录. 可重建缓存子目录排除 Time Machine/iCloud 备份.
  private static func applicationSupportDataDir() throws -> String {
    let fm = FileManager.default
    let base = try fm.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    guard let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty else {
      throw CocoaError(.fileNoSuchFile)
    }
    let dataDir = base.appendingPathComponent(bundleId, isDirectory: true)
    try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
    guard fm.isWritableFile(atPath: dataDir.path) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    // 只排除可重建的缓存，保留 Application Support 中的用户设置。
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    for name in ["audio", "cache", "ttml"] {
      var cache = dataDir.appendingPathComponent(name, isDirectory: true)
      try fm.createDirectory(at: cache, withIntermediateDirectories: true)
      try cache.setResourceValues(values)
    }
    return dataDir.path
  }
}
