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
          message: error.localizedDescription,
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
    guard let base = fm.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first else {
      throw NSError(
        domain: "ncm.apple_paths",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Application Support 目录不可用"]
      )
    }
    let bundleId = Bundle.main.bundleIdentifier ?? "io.github.xiaquwan1001.minincm"
    let dataDir = base.appendingPathComponent(bundleId, isDirectory: true)
    do {
      try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
      // 状态根与可重建缓存都排除备份(对齐 Android allowBackup=false / 缓存可重建).
      try excludeFromBackup(dataDir)
      for name in ["audio", "cache", "ttml"] {
        let cacheDir = dataDir.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try excludeFromBackup(cacheDir)
      }
    } catch {
      throw NSError(
        domain: "ncm.apple_paths",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "无法创建数据目录: \(error.localizedDescription)"]
      )
    }
    guard fm.isWritableFile(atPath: dataDir.path) else {
      throw NSError(
        domain: "ncm.apple_paths",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "数据目录不可写"]
      )
    }
    return dataDir.path
  }

  private static func excludeFromBackup(_ url: URL) throws {
    var mutable = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try mutable.setResourceValues(values)
  }
}
