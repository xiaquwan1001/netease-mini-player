import Cocoa
import FlutterMacOS
import Testing
@testable import MiniNCM

/// No NSSharingService, NSPasteboard or window is created by these tests.
@MainActor
private final class CardHost {
  let bytes: Data
  var canPresent = true
  var sessions: [ImageShare] = []
  var captions: [String] = []
  var copies: [Data] = []
  var write: () throws -> Bool = { true }
  var panels: [DocumentPicker.Completion] = []
  var responses: [String] = []

  init() throws {
    let rep = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 4, bitsPerPixel: 32))
    let pixel = try #require(rep.bitmapData)
    for component in 0..<4 { pixel[component] = 255 }
    bytes = try #require(rep.representation(using: .png, properties: [:]))
  }

  var copyArgs: [String: Any] { ["bytes": FlutterStandardTypedData(bytes: bytes)] }
  var shareArgs: [String: Any] {
    ["bytes": FlutterStandardTypedData(bytes: bytes), "filename": "card.png", "text": "caption"]
  }

  lazy var host = DocumentPicker(
    store: FileAccessStore(),
    clipboard: ClipboardImage { [unowned self] bytes in
      #expect(Thread.isMainThread)
      self.copies.append(bytes)
      return try self.write()
    },
    sharePresenter: { [unowned self] in
      guard self.canPresent else { return nil }
      return { [unowned self] session, image, text in
        #expect(Thread.isMainThread)
        #expect(image.size.width == 1 && image.size.height == 1)
        self.sessions.append(session)
        self.captions.append(text)
      }
    },
    present: { [unowned self] _, finish in self.panels.append(finish) }
  )

  func probe(_ capability: String, supported: Bool) {
    var replies = 0
    host.handle("probe", arguments: ["capability": capability]) { value in
      replies += 1
      let dict = value as? [String: Any]
      #expect(dict?.count == 2)
      #expect(dict?["protocolVersion"] as? Int == 1)
      #expect(dict?["supported"] as? Bool == supported)
    }
    #expect(replies == 1)
  }

  func call(_ method: String, _ args: [String: Any]) {
    host.handle(method, arguments: args) { [weak self] value in
      #expect(Thread.isMainThread)
      if let error = value as? FlutterError {
        #expect(error.message == nil)
        #expect(error.details == nil)
        self?.responses.append(error.code)
      } else {
        #expect(value as? Bool == true)
        self?.responses.append("true")
      }
    }
  }
}

@MainActor
struct ImageShareTests {
  @Test func probesDoNotPerformOperationsAndUnavailableShareNeverFallsBack() throws {
    let host = try CardHost()
    for capability in ["share", "copyImage", "pickFile", "pickDirectory", "saveImage"] {
      host.probe(capability, supported: true)
    }
    host.probe("download", supported: false)
    host.canPresent = false
    host.call("share", host.shareArgs) // presenter disappeared after probe
    host.probe("share", supported: false)
    host.probe("copyImage", supported: true)
    #expect(host.responses == ["unsupported"])
    #expect(host.sessions.isEmpty && host.panels.isEmpty && host.copies.isEmpty)
    host.canPresent = true
    host.call("share", host.shareArgs)
    let session = try #require(host.sessions.first)
    session.fail(.unsupported) // no services for these items
    session.chose(nil)
    host.call("share", host.shareArgs)
    let busy = try #require(host.sessions.last)
    busy.fail(.notReady) // e.g. another sheet on the window
    #expect(host.responses == ["unsupported", "unsupported", "not_ready"])
    #expect(host.copies.isEmpty)
  }

  @Test func pickerChoiceIsNotSuccessAndOnlyTheChosenServiceCanCompleteOnce() throws {
    let host = try CardHost()
    host.call("share", host.shareArgs)
    let session = try #require(host.sessions.first)
    let service = NSObject()
    session.completed(service, error: nil)
    session.chose(service)
    session.completed(NSObject(), error: nil)
    session.chose(nil)
    #expect(host.captions == ["caption"])
    #expect(host.responses.isEmpty)
    #expect(host.copies.isEmpty)
    session.completed(service, error: nil)
    var args = host.shareArgs
    args["text"] = ""
    host.call("share", args)
    session.completed(service, error: CocoaError(.fileWriteNoPermission))
    session.expired()
    try #require(host.sessions.count == 2)
    #expect(host.responses == ["true"])
    host.sessions[1].chose(nil)
    host.sessions[1].chose(service)
    host.sessions[1].completed(service, error: nil)
    #expect(host.captions == ["caption", ""])
    #expect(host.responses == ["true", "cancelled"])
    #expect(host.copies.isEmpty)
  }

  @Test func serviceErrorsAreRedactedDistinctAndNeverCopied() throws {
    let host = try CardHost()
    let errors: [(Error, String)] = [
      (CocoaError(.userCancelled), "cancelled"),
      (CocoaError(.fileReadNoPermission), "permission_denied"),
      (NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)), "permission_denied"),
      (NSError(domain: "synthetic", code: CocoaError.Code.userCancelled.rawValue,
               userInfo: [NSLocalizedDescriptionKey: "not for the channel"]), "host_error")
    ]
    for (error, _) in errors {
      host.call("share", host.shareArgs)
      let session = try #require(host.sessions.last)
      let service = NSObject()
      session.chose(service)
      session.completed(service, error: error)
      session.completed(service, error: nil)
    }
    #expect(host.responses == errors.map { $0.1 })
    #expect(host.copies.isEmpty && host.panels.isEmpty)
  }

  @Test func oneSlotAcrossSheetsShareAndCopyIsReleasedEvenAfterTimeout() throws {
    let host = try CardHost()
    host.call("pickDirectory", ["title": "pick"])
    host.call("share", host.shareArgs)
    host.call("copyImage", host.copyArgs)
    #expect(host.sessions.isEmpty && host.copies.isEmpty)
    let close = try #require(host.panels.first)
    close(.failure(.cancelled))
    host.call("share", host.shareArgs)
    let session = try #require(host.sessions.first)
    let service = NSObject()
    session.chose(service)
    host.call("share", host.shareArgs)
    host.call("copyImage", host.copyArgs)
    host.call("saveImage", host.copyArgs)
    #expect(host.panels.count == 1 && host.sessions.count == 1 && host.copies.isEmpty)
    session.expired()
    session.completed(service, error: nil)
    host.call("copyImage", host.copyArgs)
    #expect(host.responses == ["not_ready", "not_ready", "cancelled", "not_ready", "not_ready",
                               "not_ready", "timeout", "true"])
    #expect(host.copies == [host.bytes])
  }

  @Test func explicitCopyOnlyReportsSuccessfulWritesAndNeverShares() throws {
    let host = try CardHost()
    host.write = { false }
    host.call("copyImage", host.copyArgs)
    host.write = { throw CocoaError(.fileWriteNoPermission) }
    host.call("copyImage", host.copyArgs)
    host.write = { true }
    host.call("copyImage", host.copyArgs)
    #expect(host.responses == ["host_error", "permission_denied", "true"])
    #expect(host.copies == Array(repeating: host.bytes, count: 3))
    #expect(host.sessions.isEmpty && host.panels.isEmpty)
  }

  @Test func malformedArgumentsAndUndecodableDataNeverReachEitherAdapter() throws {
    let host = try CardHost()
    let invalid: [Any] = [NSNull(), "bytes", host.bytes, FlutterStandardTypedData(bytes: Data()),
                          FlutterStandardTypedData(bytes: Data(host.bytes.prefix(8)))]
    for bytes in invalid {
      var args = host.shareArgs
      args["bytes"] = bytes
      host.call("share", args)
      host.call("copyImage", ["bytes": bytes])
    }
    host.call("copyImage", host.shareArgs)
    host.call("share", host.copyArgs)
    for (key, value) in [("filename", "../file.png"), ("filename", "file.jpg"),
                         ("text", "a\0b"), ("extra", "unexpected")] {
      var args = host.shareArgs
      args[key] = value
      host.call("share", args)
    }
    #expect(host.responses == Array(repeating: "host_error", count: invalid.count * 2 + 6))
    #expect(host.sessions.isEmpty && host.panels.isEmpty && host.copies.isEmpty)
  }
}
