import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// 仅目录用途的原生桥(见 ui/lib/src/playback.dart `applePathsChannelName`).
  private var applePathsChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "ncm/apple_paths",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "dataDir" else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        result(try AppDelegate.applicationSupportDataDir())
      } catch {
        result(FlutterError(
          code: "data_dir_unavailable",
          message: nil,
          details: nil
        ))
      }
    }
    applePathsChannel = channel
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
