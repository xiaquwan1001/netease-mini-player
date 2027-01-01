import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let channels = RunnerChannels()
  private let audioEvents = AudioEventObservers()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    DocumentPickerBridge.cleanUpAtLaunch()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // 只在引擎注册阶段把进程期回调交给 Rust 的会话激活槽（每进程一次）；
    // setCategory(.playback, mode: .default) 与 setActive(true) 由 Rust 控制线程
    // 在首次建流或重建输出前回调执行，不在启动/探测/空闲阶段抢占其他 App 音频。
    AudioSessionBootstrap.registerOnEngineSetup()
    // 进程共用一个 Rust Player；引擎重建时不能重复订阅系统事件。
    audioEvents.registerOnce()
    let authBridge = AuthWebViewBridge.system
    channels.register(
      on: engineBridge.applicationRegistrar.messenger(),
      openBridge: .system,
      authBridge: authBridge,
      activityBridge: ActivityWebBridge.system(authBridge: authBridge)
    ) {
      GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    }
  }
}

@MainActor
final class RunnerChannels {
  private weak var messenger: FlutterBinaryMessenger?
  private var applePathsChannel: FlutterMethodChannel?
  private var openChannel: FlutterMethodChannel?
  private var filesChannel: FlutterMethodChannel?
  private var pickerBridge: DocumentPickerBridge?
  private var authChannel: FlutterMethodChannel?
  private var authBridge: AuthWebViewBridge?
  private var activityBridge: ActivityWebBridge?

  func register(
    on messenger: FlutterBinaryMessenger,
    openBridge: OpenBridge,
    authBridge: AuthWebViewBridge,
    activityBridge: ActivityWebBridge? = nil,
    registerPlugins: () -> Void
  ) {
    // 同一引擎不重复注册插件或通道；重建时只解绑自己持有的旧连接。
    guard self.messenger !== messenger else { return }
    self.messenger = messenger
    applePathsChannel?.setMethodCallHandler(nil)
    openChannel?.setMethodCallHandler(nil)
    filesChannel?.setMethodCallHandler(nil)
    pickerBridge?.cancelActive()
    authChannel?.setMethodCallHandler(nil)
    self.activityBridge?.cancelActive()
    self.authBridge?.cancelActive()
    self.authBridge = authBridge
    let resolvedActivity = activityBridge ?? ActivityWebBridge.system(authBridge: authBridge)
    self.activityBridge = resolvedActivity
    registerPlugins()

    let channel = FlutterMethodChannel(name: "ncm/apple_paths", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "dataDir" else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        result(try RunnerChannels.applicationSupportDataDir())
      } catch {
        result(FlutterError(
          code: "data_dir_unavailable",
          message: nil,
          details: nil
        ))
      }
    }
    applePathsChannel = channel

    let open = FlutterMethodChannel(name: "ncm/open", binaryMessenger: messenger)
    open.setMethodCallHandler { call, result in
      openBridge.handle(call, result: result)
    }
    openChannel = open

    let picker = DocumentPickerBridge.system()
    let files = FlutterMethodChannel(name: "ncm/files", binaryMessenger: messenger)
    files.setMethodCallHandler { call, result in
      picker.handle(call, result: result)
    }
    pickerBridge = picker
    filesChannel = files

    let auth = FlutterMethodChannel(name: "ncm/auth", binaryMessenger: messenger)
    auth.setMethodCallHandler { call, result in
      resolvedActivity.handle(call, result: result)
    }
    authChannel = auth
  }

  /// iOS 沙盒的 Application Support 数据根目录.
  ///
  /// 只用于首帧读设置与 `rust.init` 共用的目录; 目录不可用/建不好/不可写一律报错,
  /// 绝不退回当前目录. 可重建缓存子目录排除 iCloud/iTunes 备份.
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
