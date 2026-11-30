import AppKit
import PanoramaKit

/// Runs a panorama stitch in the background behind a progress sheet and saves the result
/// next to the source photos.
final class PanoramaStitchJob {
    private let urls: [URL]
    private let flag = CancellationFlag()
    private let sheet: NSWindow
    private let status = NSTextField(labelWithString: "Preparing…")
    private let bar = NSProgressIndicator()

    /// Ordered by capture time (then name), which is the order the frames should chain in.
    static func shootingOrder(_ urls: [URL]) -> [URL] {
        let dates = Dictionary(uniqueKeysWithValues: urls.map { ($0, PhotoInfo.read($0)?.captureDate) })
        return urls.sorted { a, b in
            if let da = dates[a] ?? nil, let db = dates[b] ?? nil, da != db { return da < db }
            return PhotoScanner.precedes(a, b)
        }
    }

    init(urls: [URL]) {
        self.urls = urls
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 110), styleMask: [.titled], backing: .buffered, defer: true)

        let title = NSTextField(labelWithString: "Stitching \(urls.count) photos into a panorama")
        title.font = .boldSystemFont(ofSize: 13)
        status.textColor = .secondaryLabelColor
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [title, bar, status, cancel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        sheet.contentView = NSView()
        sheet.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: sheet.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: sheet.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: sheet.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: sheet.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
        ])
        stack.setCustomSpacing(12, after: status)
        cancel.target = self
        cancel.action = #selector(cancelTapped)
    }

    @objc private func cancelTapped() {
        flag.cancel()
        status.stringValue = "Cancelling…"
    }

    /// Calls `completion` on the main thread with the saved file, or an error (nil error when cancelled).
    func run(in window: NSWindow, completion: @escaping (Result<URL, Error>?) -> Void) {
        window.beginSheet(sheet)
        let urls = urls, flag = flag
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<URL, Error>? = {
                do {
                    let result = try PanoramaStitcher().stitch(urls, progress: { fraction, text in
                        DispatchQueue.main.async {
                            self.bar.doubleValue = fraction
                            if !flag.isCancelled { self.status.stringValue = text }
                        }
                    }, isCancelled: { flag.isCancelled })
                    let first = urls[result.order.first!]
                    let target = Self.outputURL(for: first)
                    // Write under a hidden name so the folder watcher only sees the finished file.
                    let temp = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).jpg")
                    do {
                        try PanoramaStitcher.write(result.image, to: temp, metadataFrom: first)
                        try FileManager.default.moveItem(at: temp, to: target)
                    } catch {
                        try? FileManager.default.removeItem(at: temp)
                        throw error
                    }
                    return .success(target)
                } catch PanoramaError.cancelled {
                    return nil
                } catch {
                    return .failure(error)
                }
            }()
            DispatchQueue.main.async {
                window.endSheet(self.sheet)
                completion(outcome)
            }
        }
    }

    /// "<first frame> Panorama.jpg" in the same folder, numbered if it already exists.
    static func outputURL(for first: URL) -> URL {
        let folder = first.deletingLastPathComponent()
        let stem = first.deletingPathExtension().lastPathComponent
        var url = folder.appendingPathComponent("\(stem) Panorama.jpg")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem) Panorama \(n).jpg")
            n += 1
        }
        return url
    }
}
