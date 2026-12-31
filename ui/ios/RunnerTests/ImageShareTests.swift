import Flutter
import UIKit
import XCTest
@testable import Runner

/// Synthetic pixels and injected adapters only. No real activities or clipboard.
final class ImageShareTests: XCTestCase {
  @MainActor private func png() -> Data {
    UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { renderer in
      renderer.cgContext.setFillColor(UIColor.blue.cgColor)
      renderer.cgContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
    }
  }

  @MainActor private func request(_ method: String = "share", text: String = "caption") -> FlutterMethodCall {
    var args: [String: Any] = ["bytes": FlutterStandardTypedData(bytes: png())]
    if method == "share" {
      args["filename"] = "card.png"
      args["text"] = text
    }
    return FlutterMethodCall(methodName: method, arguments: args)
  }

  @MainActor private func bridge(_ sharing: ImageShare) -> DocumentPickerBridge {
    DocumentPickerBridge(access: FileAccess(), sharing: sharing) { _ in
      XCTFail("Unexpected document picker")
      return false
    }
  }

  private func code(_ value: Any?) -> String {
    XCTAssertTrue(Thread.isMainThread)
    if let error = value as? FlutterError {
      XCTAssertNil(error.message)
      XCTAssertNil(error.details)
      return error.code
    }
    XCTAssertEqual(value as? Bool, true)
    return "ok"
  }

  @MainActor func testProbesReflectInstalledAdaptersWithoutSideEffects() {
    let host = bridge(ImageShare(present: nil, copy: { _ in XCTFail("Unexpected write"); return false }))
    for capability in ["copyImage", "share", "download", "pickFile"] {
      let probe = FlutterMethodCall(methodName: "probe", arguments: ["capability": capability])
      var response: [String: Any]?
      host.handle(probe) { response = $0 as? [String: Any] }
      XCTAssertEqual(response?["protocolVersion"] as? Int, 1)
      XCTAssertEqual(response?["supported"] as? Bool, ["copyImage", "pickFile"].contains(capability))
    }
    var replies: [String] = []
    host.handle(request()) { replies.append(self.code($0)) }
    let unavailable = bridge(ImageShare(present: nil, copy: nil))
    unavailable.handle(request("copyImage")) { replies.append(self.code($0)) }
    XCTAssertEqual(replies, ["unsupported", "unsupported"])
  }

  @MainActor func testWaitsForExplicitCompletionAndIgnoresStaleReplies() throws {
    var callbacks: [ImageShare.Completion] = []
    var replies: [String] = []
    let host = bridge(ImageShare(present: { items, finish in
      XCTAssertEqual(items.count, callbacks.isEmpty ? 2 : 1)
      XCTAssertTrue(items.first is UIImage)
      if items.count == 2 { XCTAssertEqual(items.last as? String, "caption") }
      callbacks.append(finish)
      return { XCTFail("Already finished") }
    }, copy: { _ in XCTFail("Unexpected write"); return false }))
    let receive: FlutterResult = { replies.append(self.code($0)) }
    host.handle(request(), result: receive)
    XCTAssertTrue(replies.isEmpty)
    let first = try XCTUnwrap(callbacks.first)
    host.handle(request("copyImage"), result: receive)
    host.handle(FlutterMethodCall(methodName: "pickDirectory", arguments: ["title": ""]), result: receive)
    first(false, nil)
    host.handle(request(text: ""), result: receive)
    first(true, nil)
    XCTAssertEqual(replies, ["not_ready", "not_ready", "cancelled"])
    XCTAssertEqual(callbacks.count, 2)
    let second = try XCTUnwrap(callbacks.last)
    second(true, nil)
    second(false, nil)
    XCTAssertEqual(replies, ["not_ready", "not_ready", "cancelled", "ok"])
  }

  @MainActor func testDenialFailureAndCancellationDoNotCopyAndDoNotLeakDetails() {
    let errors: [Error] = [CocoaError(.fileWriteNoPermission), CocoaError(.userCancelled),
                           NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "detail"])]
    var replies: [String] = []
    for error in errors {
      let host = bridge(ImageShare(present: { _, finish in
        finish(true, error)
        finish(true, nil)
        return nil
      }, copy: { _ in XCTFail("Unexpected write"); return false }))
      host.handle(request()) { replies.append(self.code($0)) }
    }
    XCTAssertEqual(replies, ["permission_denied", "cancelled", "host_error"])
  }

  @MainActor func testTeardownDismissesOnlyActiveSheetAndAllowsRetry() throws {
    var callbacks: [ImageShare.Completion] = []
    var dismissed = 0
    var replies: [String] = []
    let host = bridge(ImageShare(present: { _, finish in
      callbacks.append(finish)
      return {
        dismissed += 1
        finish(false, nil)
      }
    }, copy: nil))
    let receive: FlutterResult = { replies.append(self.code($0)) }
    host.handle(request(), result: receive)
    let old = try XCTUnwrap(callbacks.first)
    host.cancelActive()
    host.cancelActive()
    host.handle(request(), result: receive)
    old(true, nil)
    XCTAssertEqual(replies, ["not_ready"])
    let current = try XCTUnwrap(callbacks.last)
    current(true, nil)
    host.cancelActive()
    XCTAssertEqual(dismissed, 1)
    XCTAssertEqual(replies, ["not_ready", "ok"])
  }

  @MainActor func testCopyIsExplicitAndChecksWriteResult() {
    var writes = 0
    var replies: [String] = []
    let host = bridge(ImageShare(present: { _, _ in nil }, copy: { data in
      XCTAssertNotNil(UIImage(data: data))
      writes += 1
      if writes == 2 { throw CocoaError(.fileWriteNoPermission) }
      return writes == 3
    }))
    let receive: FlutterResult = { replies.append(self.code($0)) }
    host.handle(request(), result: receive)
    XCTAssertEqual(writes, 0)
    for _ in 0..<3 { host.handle(request("copyImage"), result: receive) }
    XCTAssertEqual(writes, 3)
    XCTAssertEqual(replies, ["not_ready", "host_error", "permission_denied", "ok"])
  }

  @MainActor func testInvalidCallsNeverPresentOrWrite() {
    let host = bridge(ImageShare(present: { _, _ in XCTFail("Unexpected presentation"); return nil },
                                 copy: { _ in XCTFail("Unexpected write"); return false }))
    let bytes = FlutterStandardTypedData(bytes: png())
    let bad: [(String, [String: Any])] = [
      ("copyImage", ["bytes": FlutterStandardTypedData(bytes: Data())]),
      ("copyImage", ["bytes": FlutterStandardTypedData(bytes: Data([1, 2, 3]))]),
      ("copyImage", ["bytes": FlutterStandardTypedData(bytes: Data(bytes.data.prefix(33)))]),
      ("copyImage", ["bytes": bytes, "text": "extra"]),
      ("share", ["bytes": bytes, "text": 1, "filename": "card.png"]),
      ("share", ["bytes": bytes, "text": "a\0b", "filename": "card.png"]),
      ("share", ["bytes": bytes, "text": "", "filename": "../card.png"]),
      ("share", ["bytes": bytes, "text": "", "filename": "card.png", "directory": "/"]),
      ("share", ["bytes": png(), "text": "", "filename": "card.png"]),
    ]
    var replies: [String] = []
    for (method, args) in bad {
      host.handle(FlutterMethodCall(methodName: method, arguments: args)) { replies.append(self.code($0)) }
    }
    XCTAssertEqual(replies, Array(repeating: "invalid_arguments", count: bad.count))
  }

  @MainActor func testPopoverHasAnAnchorBeforePresentation() {
    final class Popover: ImageSharePopover {
      var sourceView: UIView?
      var sourceRect = CGRect.null
      var permittedArrowDirections: UIPopoverArrowDirection = .any
    }
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    let popover = Popover()
    ImageShare.anchor(popover, in: view)
    XCTAssertTrue(popover.sourceView === view)
    XCTAssertEqual(popover.sourceRect, CGRect(x: 160, y: 240, width: 1, height: 1))
    XCTAssertTrue(popover.permittedArrowDirections.isEmpty)
  }

  @MainActor func testSystemSheetDoesNotRequireAPopover() {
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    let sheet = UIActivityViewController(activityItems: ["fixture"], applicationActivities: nil)
    let style = sheet.modalPresentationStyle
    ImageShare.anchor(nil, in: view)
    let popover = sheet.popoverPresentationController
    ImageShare.anchor(popover, in: view)
    XCTAssertEqual(sheet.modalPresentationStyle, style)
    if let popover {
      XCTAssertTrue(popover.sourceView === view)
      XCTAssertTrue(view.bounds.contains(popover.sourceRect))
    }
  }
}
