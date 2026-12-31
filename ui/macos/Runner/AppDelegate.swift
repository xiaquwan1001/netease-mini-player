import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  // FlutterAppDelegate.mainFlutterWindow 是弱 outlet。关闭后仍保留同一窗口、引擎和播放状态。
  private var playerWindow: NSWindow?

  override func awakeFromNib() {
    super.awakeFromNib()
    playerWindow = mainFlutterWindow
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // 只有显式退出才走 FlutterAppDelegate 的终止协商。
    return false
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    // 关于面板等也计入 flag；Dock 重开要看播放器本身。不要从模态窗口抢焦点。
    guard sender.modalWindow == nil else { return true }
    return handleReopen(isHidden: sender.isHidden) { sender.unhide(nil) }
  }

  // 返回值沿用 NSApplicationDelegate 语义：本次已重开则不再让 AppKit 重做。
  func handleReopen(isHidden: Bool, unhide: () -> Void) -> Bool {
    guard let window = playerWindow, window.attachedSheet == nil,
          !window.isVisible || window.isMiniaturized || isHidden else {
      return true
    }
    if isHidden { unhide() }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
