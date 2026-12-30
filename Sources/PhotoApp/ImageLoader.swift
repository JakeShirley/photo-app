import AppKit
import AVFoundation
import ImageIO

/// Hardware-accelerated image decoding via ImageIO, with caches, de-duplicated in-flight
/// requests and prioritized prefetch. Public API is main-thread only; decoding happens on
/// background operation queues.
final class ImageLoader {
    static let shared = ImageLoader()

    static let thumbnailPixels = 480

    private let thumbCache = NSCache<NSURL, CGImage>()
    private let displayCache = NSCache<NSURL, CGImage>()
    private let thumbQueue = OperationQueue()
    private let videoThumbQueue = OperationQueue()
    private let displayQueue = OperationQueue()

    private var displayOps: [URL: Operation] = [:]
    private var displayWaiters: [URL: [(CGImage, Bool) -> Void]] = [:]
    private var displayPixels = 0

    private init() {
        thumbCache.totalCostLimit = 512 * 1024 * 1024
        displayCache.countLimit = 12
        thumbQueue.name = "thumbnails"
        thumbQueue.qualityOfService = .userInitiated
        thumbQueue.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount)
        videoThumbQueue.name = "video thumbnails"
        videoThumbQueue.qualityOfService = .userInitiated
        videoThumbQueue.maxConcurrentOperationCount = 2
        displayQueue.name = "display"
        displayQueue.qualityOfService = .userInteractive
        displayQueue.maxConcurrentOperationCount = 4
    }

    // MARK: Thumbnails

    func cachedThumbnail(_ url: URL) -> CGImage? { thumbCache.object(forKey: url as NSURL) }

    /// Returns an operation that can be cancelled (e.g. on cell reuse), or nil if served from cache.
    func thumbnail(_ url: URL, completion: @escaping (CGImage?) -> Void) -> Operation? {
        if let img = cachedThumbnail(url) {
            completion(img)
            return nil
        }
        let op = BlockOperation()
        op.addExecutionBlock { [weak op] in
            guard let op, !op.isCancelled else { return }
            let img = Self.decodeThumbnail(url, maxPixels: Self.thumbnailPixels)
            DispatchQueue.main.async {
                if let img { self.thumbCache.setObject(img, forKey: url as NSURL, cost: img.bytesPerRow * img.height) }
                if !op.isCancelled { completion(img) }
            }
        }
        let queue = PhotoScanner.isVideo(url) ? videoThumbQueue : thumbQueue
        queue.addOperation(op)
        return op
    }

    // MARK: Display (screen-sized) images

    func cachedDisplay(_ url: URL, maxPixels: Int) -> CGImage? {
        resetIfNeeded(maxPixels)
        return displayCache.object(forKey: url as NSURL)
    }

    /// Loads a screen-sized image. `completion` may be called first with an interim preview
    /// (isFinal == false, e.g. the embedded JPEG of a RAW file) and then with the final image.
    func display(_ url: URL, maxPixels: Int, urgent: Bool, completion: ((CGImage, Bool) -> Void)? = nil) {
        resetIfNeeded(maxPixels)
        if let img = displayCache.object(forKey: url as NSURL) {
            completion?(img, true)
            return
        }
        if let completion { displayWaiters[url, default: []].append(completion) }
        if let existing = displayOps[url] {
            if urgent { existing.queuePriority = .veryHigh }
            return
        }
        let px = maxPixels
        let op = BlockOperation()
        op.queuePriority = urgent ? .veryHigh : .normal
        op.addExecutionBlock { [weak op] in
            guard let op, !op.isCancelled else { return }
            if let preview = Self.decodeEmbeddedPreview(url, maxPixels: px) {
                DispatchQueue.main.async {
                    self.displayWaiters[url]?.forEach { $0(preview, false) }
                }
            }
            guard !op.isCancelled else { return }
            let img = Self.decodeFull(url, maxPixels: px)
            DispatchQueue.main.async {
                if self.displayOps[url] === op { self.displayOps[url] = nil }
                guard let img else {
                    self.displayWaiters[url] = nil
                    return
                }
                if px == self.displayPixels { self.displayCache.setObject(img, forKey: url as NSURL) }
                let waiters = self.displayWaiters.removeValue(forKey: url) ?? []
                waiters.forEach { $0(img, true) }
            }
        }
        displayOps[url] = op
        displayQueue.addOperation(op)
    }

    /// Cancels pending display loads that aren't in `keep` and drops their callbacks.
    func cancelDisplayLoads(except keep: Set<URL>) {
        for (url, op) in displayOps where !keep.contains(url) {
            op.cancel()
            displayOps[url] = nil
            displayWaiters[url] = nil
        }
        for url in displayWaiters.keys where !keep.contains(url) { displayWaiters[url] = nil }
    }

    /// Drops callbacks for `url` without cancelling its decode (so it still lands in cache).
    func dropCallbacks(for url: URL) { displayWaiters[url] = nil }

    // MARK: Full resolution (for zooming)

    private var fullOp: Operation?
    private var fullCache: (url: URL, image: CGImage)?

    /// Decodes the image at its native resolution. Only one is kept/in flight at a time.
    func fullResolution(_ url: URL, completion: @escaping (CGImage) -> Void) {
        if let c = fullCache, c.url == url { completion(c.image); return }
        fullOp?.cancel()
        let op = BlockOperation()
        op.queuePriority = .veryHigh
        op.addExecutionBlock { [weak op] in
            guard let op, !op.isCancelled, let side = Self.originalLongSide(url),
                  let img = Self.decodeFull(url, maxPixels: side) else { return }
            DispatchQueue.main.async {
                guard !op.isCancelled else { return }
                self.fullCache = (url, img)
                completion(img)
            }
        }
        fullOp = op
        displayQueue.addOperation(op)
    }

    func cancelFullResolution() {
        fullOp?.cancel()
        fullOp = nil
    }

    func evict(_ url: URL) {
        if fullCache?.url == url { fullCache = nil }
        thumbCache.removeObject(forKey: url as NSURL)
        displayCache.removeObject(forKey: url as NSURL)
        displayOps.removeValue(forKey: url)?.cancel()
        displayWaiters[url] = nil
    }

    private func resetIfNeeded(_ maxPixels: Int) {
        if maxPixels != displayPixels {
            displayPixels = maxPixels
            displayCache.removeAllObjects()
        }
    }

    // MARK: Decoding

    private static func source(_ url: URL) -> CGImageSource? {
        CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func thumbOptions(_ maxPixels: Int, always: Bool) -> CFDictionary {
        [
            (always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent): true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary
    }

    static func originalLongSide(_ url: URL) -> Int? {
        source(url).flatMap(longSide)
    }

    private static func longSide(_ src: CGImageSource) -> Int? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return max(w, h)
    }

    /// Uses the embedded thumbnail/preview when it is big enough (fast for RAW), otherwise decodes.
    static func decodeThumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        if PhotoScanner.isVideo(url) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
            do {
                return try generator.copyCGImage(at: .zero, actualTime: nil)
            } catch {
                NSLog("Couldn't load video thumbnail for %@: %@", url.lastPathComponent, error.localizedDescription)
                return nil
            }
        }
        guard let src = source(url) else { return nil }
        let wanted = min(maxPixels, longSide(src) ?? maxPixels)
        if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions(maxPixels, always: false)),
           max(t.width, t.height) * 4 >= wanted * 3 {
            return t
        }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions(maxPixels, always: true))
    }

    /// A large embedded preview (as found in most RAW files), if one exists. Never decodes the full image.
    static func decodeEmbeddedPreview(_ url: URL, maxPixels: Int) -> CGImage? {
        guard isRaw(url), let src = source(url),
              let t = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions(maxPixels, always: false)),
              max(t.width, t.height) >= 1000 else { return nil }
        return t
    }

    static func decodeFull(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let src = source(url) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOptions(maxPixels, always: true))
    }

    private static let rawExtensions: Set<String> = [
        "arw", "srf", "sr2", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "rwl",
    ]

    static func isRaw(_ url: URL) -> Bool { rawExtensions.contains(url.pathExtension.lowercased()) }
}
