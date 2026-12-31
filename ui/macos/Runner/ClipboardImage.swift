import Cocoa
import FlutterMacOS
import ImageIO
import UniformTypeIdentifiers

/// Song and feed cards are in-memory PNGs. Don't let NSImage interpret other
/// formats, or clear the pasteboard before proving the card can be decoded.
@MainActor
struct CardPNG {
  let bytes: Data
  let image: NSImage

  init?(_ value: Any?) {
    guard let typed = value as? FlutterStandardTypedData, typed.elementSize == 1,
          !typed.data.isEmpty, typed.data.count <= 32 * 1024 * 1024,
          let source = CGImageSourceCreateWithData(typed.data as CFData, nil),
          let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
          CGImageSourceGetCount(source) == 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= 32_000_000 / height,
          let bitmap = CGImageSourceCreateImageAtIndex(source, 0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
    bytes = typed.data
    let size = NSSize(width: CGFloat(bitmap.width), height: CGFloat(bitmap.height))
    image = NSImage(cgImage: bitmap, size: size)
  }
}

@MainActor
struct ClipboardImage {
  let write: (Data) throws -> Bool

  func copy(_ args: [String: Any]) -> Result<Void, ImageActionError> {
    guard args.count == 1, let png = CardPNG(args["bytes"]) else { return .failure(.failed) }
    do {
      return try write(png.bytes) ? .success(()) : .failure(.failed)
    } catch {
      return .failure(ImageActionError(error))
    }
  }

  // No access to .general until the explicit copyImage call. Stage the PNG
  // locally, then check the actual write result without reading anything back.
  static var system: ClipboardImage {
    ClipboardImage { bytes in
      let item = NSPasteboardItem()
      guard item.setData(bytes, forType: .png) else { return false }
      let board = NSPasteboard.general
      board.clearContents()
      return board.writeObjects([item])
    }
  }
}
