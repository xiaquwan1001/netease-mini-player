import Cocoa
import FlutterMacOS
import Testing
@testable import MiniNCM

/// 不隐藏、关闭或退出测试宿主。只对离屏窗口记录 Dock 重开的副作用。
@MainActor
private final class ReopenWindow: NSWindow {
  var visible = false
  var minimized = false
  var actions: [String] = []

  override var isVisible: Bool { visible }
  override var isMiniaturized: Bool { minimized }

  override func deminiaturize(_ sender: Any?) {
    actions.append("restore")
    minimized = false
  }

  override func makeKeyAndOrderFront(_ sender: Any?) {
    actions.append("front")
    visible = true
  }
}

@MainActor
private final class KeyView: NSView {
  var keys: [String] = []
  override var acceptsFirstResponder: Bool { true }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard window?.firstResponder === self else { return false }
    keys.append(event.charactersIgnoringModifiers ?? "")
    return true
  }
}

@MainActor
struct WindowMenuTests {
  private let frame = NSRect(x: 0, y: 0, width: 320, height: 240)

  private func items(in menu: NSMenu) -> [NSMenuItem] {
    var result: [NSMenuItem] = []
    for item in menu.items {
      if let submenu = item.submenu {
        result += items(in: submenu)
      } else {
        result.append(item)
      }
    }
    return result
  }

  @Test func loadedMenuUsesStandardActionsOnce() throws {
    let menu = try #require(NSApp.mainMenu)
    let all = items(in: menu)
    // 只读真实 nib；尤其不能在测试进程执行 terminate:。
    for (key, action) in ["f": "performFindPanelAction:", "w": "performClose:",
                          "q": "terminate:", "h": "hide:"] {
      let matches = all.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }
      try #require(matches.count == 1)
      #expect(matches[0].action == NSSelectorFromString(action))
      #expect(matches[0].target == nil)
    }
    #expect(all.contains { $0.keyEquivalent == "f" && $0.keyEquivalentModifierMask == [.control, .command]
      && $0.action == #selector(NSWindow.toggleFullScreen(_:)) })
  }

  @Test func lastCloseKeepsFlutterHostAlive() throws {
    let delegate = try #require(NSApp.delegate as? AppDelegate)
    let window = try #require(delegate.mainFlutterWindow as? MainFlutterWindow)
    #expect(!window.isReleasedWhenClosed)
    #expect(window.styleMask.contains(.closable))
    #expect(window.contentViewController is FlutterViewController)
    #expect(window.initialFirstResponder?.window === window)
    #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
  }

  private func reopenFixture() -> (AppDelegate, ReopenWindow) {
    let delegate = AppDelegate()
    let window = ReopenWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    delegate.mainFlutterWindow = window
    delegate.awakeFromNib()
    return (delegate, window)
  }

  @Test func dockReopensSameClosedWindowOnlyOnce() {
    let (delegate, window) = reopenFixture()
    let content = window.contentView
    window.close()
    let useDefault = delegate.handleReopen(isHidden: false) { Issue.record("Unexpected unhide") }
    #expect(!useDefault)
    #expect(window.actions == ["front"])
    #expect(window.contentView === content)
    let again = delegate.handleReopen(isHidden: false) { Issue.record("Unexpected unhide") }
    #expect(again)
    #expect(window.actions == ["front"])
  }

  @Test func unhideAndRestoreBeforeOrderingFront() {
    let (delegate, window) = reopenFixture()
    window.minimized = true
    window.visible = true
    let useDefault = delegate.handleReopen(isHidden: true) { window.actions.append("unhide") }
    #expect(!useDefault)
    #expect(window.actions == ["unhide", "restore", "front"])
    #expect(AppDelegate().applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
  }

  private func keyboardFixture() -> (MainFlutterWindow, KeyView) {
    let window = MainFlutterWindow(contentRect: frame, styleMask: [.titled, .closable],
                                   backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let view = KeyView(frame: frame)
    window.contentView = view
    window.initialFirstResponder = view
    window.restoreKeyboardFocusIfNeeded()
    return (window, view)
  }

  @Test func restoresOnlyMissingFocusAndPreservesNativeEditing() throws {
    let (window, view) = keyboardFixture()
    #expect(window.firstResponder === view)
    let editor = NSTextView(frame: frame)
    view.addSubview(editor)
    try #require(window.makeFirstResponder(editor))
    window.restoreKeyboardFocusIfNeeded()
    #expect(window.firstResponder === editor)
    try #require(window.makeFirstResponder(nil))
    window.restoreKeyboardFocusIfNeeded()
    #expect(window.firstResponder === view)
  }

  private func key(_ value: String, flags: NSEvent.ModifierFlags = .command,
                   repeated: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 1, windowNumber: 0, context: nil, characters: value,
      charactersIgnoringModifiers: value, isARepeat: repeated, keyCode: 0))
  }

  @Test func findReachesFocusedViewOnceAndCommandRepeatsDoNotEscapeToMenu() throws {
    let (window, view) = keyboardFixture()
    let find = try key("f")
    #expect(window.performKeyEquivalent(with: find))
    for value in ["f", "w", "q"] {
      let held = try key(value, repeated: true)
      #expect(window.performKeyEquivalent(with: held))
    }
    #expect(view.keys == ["f"])
  }

  @Test func typingAndOtherModifierCombinationsStillReachResponder() throws {
    let (window, view) = keyboardFixture()
    let events = try [key("f", flags: [], repeated: true), key("/", flags: [], repeated: true),
                      key(" ", flags: [], repeated: true), key("f", flags: [.control, .command], repeated: true),
                      key("w", flags: [.option, .command], repeated: true), key("q", flags: [.shift, .command])]
    for event in events {
      #expect(window.performKeyEquivalent(with: event))
    }
    #expect(view.keys == ["f", "/", " ", "f", "w", "q"])
  }
}
