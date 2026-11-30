import Foundation

/// Finds runs of photos that look like the frames of a panorama sweep: shot moments apart with
/// the same camera, lens and settings, each overlapping the next with a large sideways shift.
public final class PanoramaDetector: @unchecked Sendable {
    public struct Criteria: Sendable {
        /// Frames must be shot within this many seconds of each other…
        public var maxGap: TimeInterval = 30
        /// …but not faster than this (to skip bursts, e.g. tracking a moving subject).
        public var minGap: TimeInterval = 0.25
        /// Shift along the sweep, as a fraction of the frame.
        public var minShift = 0.12
        public var maxShift = 0.88
        /// Maximum shift across the sweep, as a fraction of the frame.
        public var maxCrossShift = 0.3
        /// Minimum correlation of the overlapping parts.
        public var minScore = 0.6
        /// Long side of the copies compared.
        public var side = 320
        public init() {}
    }

    public var criteria = Criteria()

    private let lock = NSLock()
    private var infoCache: [URL: (stamp: Date?, info: PhotoInfo?)] = [:]
    private var pairCache: [String: PanAxis?] = [:]

    public init() {}

    /// Groups of two or more photos that look like panorama sweeps, each in shooting order.
    /// Blocking; call off the main thread. Results for unchanged files are cached.
    public func detect(_ urls: [URL], isCancelled: () -> Bool = { false }) -> [[URL]] {
        var infos: [PhotoInfo] = []
        for url in urls {
            if isCancelled() { return [] }
            if let info = info(for: url) { infos.append(info) }
        }
        var groups: [[URL]] = []
        for run in Self.sequences(infos, criteria: criteria) {
            var current: [PhotoInfo] = [run[0]]
            var currentAxis: PanAxis?
            for (a, b) in zip(run, run.dropFirst()) {
                if isCancelled() { return [] }
                let axis = pairAxis(a, b)
                if let axis, currentAxis == nil || currentAxis == axis {
                    current.append(b)
                    currentAxis = axis
                } else {
                    if current.count >= 2 { groups.append(current.map(\.url)) }
                    current = [b]
                    currentAxis = nil
                    // A rejected pair still lets `b` start a new sweep with the next frame.
                }
            }
            if current.count >= 2 { groups.append(current.map(\.url)) }
        }
        return groups
    }

    /// Splits photos into time-ordered runs of compatible frames (same camera, size and focal
    /// length and file type, shot `minGap…maxGap` apart). Photos without a capture date are ignored.
    public static func sequences(_ infos: [PhotoInfo], criteria: Criteria = Criteria()) -> [[PhotoInfo]] {
        var buckets: [String: [PhotoInfo]] = [:]
        for info in infos where info.captureDate != nil {
            let focal = (info.focalLength ?? info.focalLength35).map { String(format: "%.1f", $0) } ?? "?"
            // File type too, so RAW+JPEG pairs form two parallel sweeps rather than interleaving.
            let type = info.url.pathExtension.lowercased()
            buckets["\(info.camera ?? "?")|\(info.width)x\(info.height)|\(focal)|\(type)", default: []].append(info)
        }
        var runs: [[PhotoInfo]] = []
        for bucket in buckets.values {
            let sorted = bucket.sorted {
                $0.captureDate! != $1.captureDate! ? $0.captureDate! < $1.captureDate!
                    : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            var run: [PhotoInfo] = []
            for info in sorted {
                if let last = run.last {
                    let gap = info.captureDate!.timeIntervalSince(last.captureDate!)
                    if gap > criteria.maxGap || gap < criteria.minGap {
                        if run.count >= 2 { runs.append(run) }
                        run = []
                    }
                }
                run.append(info)
            }
            if run.count >= 2 { runs.append(run) }
        }
        return runs.sorted { $0[0].captureDate! < $1[0].captureDate! }
    }

    /// The sweep direction if `alignment` (of two `width`×`height` frames) looks like neighbouring panorama frames.
    public static func classify(_ alignment: Alignment, width: Int, height: Int, criteria: Criteria = Criteria()) -> PanAxis? {
        guard alignment.score >= criteria.minScore else { return nil }
        let fx = abs(alignment.dx) / Double(width), fy = abs(alignment.dy) / Double(height)
        let (along, across, axis) = fx >= fy ? (fx, fy, PanAxis.horizontal) : (fy, fx, PanAxis.vertical)
        guard along >= criteria.minShift, along <= criteria.maxShift, across <= criteria.maxCrossShift else { return nil }
        return axis
    }

    // MARK: Internals

    private static func stamp(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func info(for url: URL) -> PhotoInfo? {
        let stamp = Self.stamp(url)
        lock.lock()
        if let c = infoCache[url], c.stamp == stamp { lock.unlock(); return c.info }
        lock.unlock()
        let info = PhotoInfo.read(url)
        lock.lock()
        infoCache[url] = (stamp, info)
        lock.unlock()
        return info
    }

    private func pairAxis(_ a: PhotoInfo, _ b: PhotoInfo) -> PanAxis? {
        let key = "\(a.url.path)|\(b.url.path)|\(Self.stamp(a.url)?.timeIntervalSince1970 ?? 0)|\(Self.stamp(b.url)?.timeIntervalSince1970 ?? 0)"
        lock.lock()
        if let cached = pairCache[key] { lock.unlock(); return cached }
        lock.unlock()
        var axis: PanAxis?
        if let ga = gray(a.url), let gb = gray(b.url), ga.width == gb.width, ga.height == gb.height,
           let alignment = Registration.align(ga, gb, minOverlap: 0.08) {
            axis = Self.classify(alignment, width: ga.width, height: ga.height, criteria: criteria)
        }
        lock.lock()
        pairCache[key] = axis
        lock.unlock()
        return axis
    }

    private func gray(_ url: URL) -> GrayImage? {
        let side = criteria.side
        if let embedded = ImageDecoding.decode(url, maxPixels: side, preferEmbedded: true),
           max(embedded.width, embedded.height) * 4 >= side * 3 {
            return GrayImage(embedded)
        }
        return ImageDecoding.decode(url, maxPixels: side).flatMap(GrayImage.init)
    }
}
