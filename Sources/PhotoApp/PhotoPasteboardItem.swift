import AppKit

/// Finder can use the original file without decoding it. Image editors can request full-size pixels.
final class PhotoPasteboardItem: NSObject, NSPasteboardItemDataProvider {
    private let url: URL

    init(_ url: URL) {
        self.url = url
    }

    func write(to pasteboard: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        guard FileManager.default.isReadableFile(atPath: url.path),
              item.setString(url.absoluteString, forType: .fileURL),
              PhotoScanner.isVideo(url) || item.setDataProvider(self, forTypes: [.tiff]) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let side = ImageLoader.originalLongSide(url),
              let image = ImageLoader.decodeFull(url, maxPixels: side),
              let data = NSBitmapImageRep(cgImage: image).tiffRepresentation,
              item.setData(data, forType: type) else {
            NSLog("Couldn't provide the copied photo as TIFF")
            return
        }
    }
}
