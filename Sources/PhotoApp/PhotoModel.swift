import AVFoundation
import Foundation
import PanoramaKit

struct MediaInfo {
    let date: Date
    let playbackRate: Float
    var movieModificationDate: Date?

    private static var playbackIntent: AVMetadataIdentifier {
        if #available(macOS 15, *) { return .quickTimeMetadataFullFrameRatePlaybackIntent }
        return AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.full-frame-rate-playback-intent")
    }

    static func movie(_ url: URL, fallbackDate: Date, modified: Date? = nil) async -> MediaInfo {
        let asset = AVURLAsset(url: url)
        let date = try? await asset.load(.creationDate)?.load(.dateValue)
        guard let rate = await playbackRate(for: asset) else {
            return MediaInfo(date: date ?? fallbackDate, playbackRate: 1)
        }
        return MediaInfo(date: date ?? fallbackDate, playbackRate: rate, movieModificationDate: modified)
    }

    private static func playbackRate(for asset: AVAsset) async -> Float? {
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let fps = try await track.load(.nominalFrameRate)
            // QuickTime and Photos default to slow motion at 85 fps unless the movie says otherwise.
            let metadata = try await asset.load(.metadata)
            let intent = metadata.first { $0.identifier == playbackIntent }
            let fullSpeed = try await intent?.load(.numberValue)?.boolValue
            guard fullSpeed == false || (fullSpeed == nil && fps >= 85) else { return 1 }
            // An edit list can already contain the camera's slow-motion ranges.
            let segments = try await track.load(.segments)
            guard !segments.contains(where: { !$0.isEmpty && $0.timeMapping.source.duration != $0.timeMapping.target.duration }) else { return 1 }
            if fps >= 200 { return 0.125 }
            return fps >= 85 ? 0.25 : 0.5
        } catch {
            NSLog("Couldn't read video timing: %@", error.localizedDescription)
            return nil
        }
    }
}

enum PhotoScanner {
    private static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "hif", "avif", "tif", "tiff", "gif", "webp", "bmp",
        "arw", "srf", "sr2", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "rwl",
    ]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mts", "m2ts", "mpg", "mpeg", "avi", "3gp",
    ]

    static func isPhoto(_ url: URL) -> Bool {
        photoExtensions.contains(url.pathExtension.lowercased())
    }

    static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// Folder scans hold back recent writes until the next refresh. Favorites are refreshed manually.
    static func scan(_ source: PhotoSource, favorites: Set<String> = [], detector: PanoramaDetector = PanoramaDetector(),
                     previous: [URL: MediaInfo] = [:]) async
        -> (photos: [URL], media: [URL: MediaInfo], unsettled: Bool) {
        var keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey, .fileSizeKey, .isRegularFileKey]
        let items: [URL]
        switch source {
        case .folder(let folder):
            items = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )) ?? []
        case .favorites:
            // Keep unavailable paths in preferences so reconnecting a drive restores its favorites.
            keys.insert(.isReadableKey)
            items = favorites.map { URL(fileURLWithPath: $0, isDirectory: false) }
        }
        let cutoff = Date().addingTimeInterval(-settleInterval)
        var unsettled = false
        var media: [URL: MediaInfo] = [:]
        var jpegDates: [URL: Date] = [:]
        for url in items {
            if Task.isCancelled { break }
            guard isPhoto(url) || isVideo(url),
                  let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true else { continue }
            if source == .favorites {
                guard v.isReadable == true else { continue }
            } else if (v.fileSize ?? 0) == 0 || (v.contentModificationDate ?? .distantPast) > cutoff {
                unsettled = true
                continue
            }
            let fallback = min(v.creationDate ?? .distantFuture, v.contentModificationDate ?? .distantFuture)
            if isVideo(url) {
                if let modified = v.contentModificationDate, let cached = previous[url], cached.movieModificationDate == modified {
                    media[url] = cached
                } else {
                    media[url] = await MediaInfo.movie(url, fallbackDate: fallback, modified: v.contentModificationDate)
                }
            } else {
                let date = detector.info(for: url)?.captureDate
                media[url] = MediaInfo(date: date ?? fallback, playbackRate: 1)
                if let date, ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
                    jpegDates[url.deletingPathExtension()] = date
                }
            }
        }
        // ImageIO can omit the zone offset on RAW files even when the paired JPEG has it.
        for url in media.keys where ImageLoader.isRaw(url) {
            if let date = jpegDates[url.deletingPathExtension()] {
                media[url] = MediaInfo(date: date, playbackRate: 1)
            }
        }
        return (sorted(media), media, unsettled)
    }

    static func sorted(_ media: [URL: MediaInfo]) -> [URL] {
        media.sorted { a, b in
            if a.value.date != b.value.date { return a.value.date < b.value.date }
            return precedes(a.key, b.key)
        }.map(\.key)
    }

    static let settleInterval: TimeInterval = 1.5

    static func precedes(_ a: URL, _ b: URL) -> Bool {
        let order = a.lastPathComponent.localizedStandardCompare(b.lastPathComponent)
        return order == .orderedSame ? a.path < b.path : order == .orderedAscending
    }
}

enum PhotoSource: Equatable {
    case favorites
    case folder(URL)

    var folderURL: URL? {
        if case .folder(let url) = self { return url }
        return nil
    }

    var title: String {
        switch self {
        case .favorites: return "Favorites"
        case .folder(let url): return FileManager.default.displayName(atPath: url.path)
        }
    }
}

/// The photos and videos in the current sidebar selection. Main-thread only.
final class PhotoModel {
    private struct TrashRecord {
        let original: URL
        let trashed: URL
        let info: MediaInfo
    }

    private(set) var source: PhotoSource?
    var folder: URL? { source?.folderURL }
    private(set) var photos: [URL] = []
    private var media: [URL: MediaInfo] = [:]
    func playbackRate(for url: URL) -> Float { media[url]?.playbackRate ?? 1 }
    private static let favoritesKey = "favoritePhotoPaths"
    private var favoritePaths = Set(UserDefaults.standard.stringArray(forKey: PhotoModel.favoritesKey) ?? [])
    private var undoStack: [[TrashRecord]] = []
    private var scanTask: Task<Void, Never>?
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingRefresh: DispatchWorkItem?

    /// Called after the list was replaced wholesale.
    var onReload: (() -> Void)?
    /// Called with the (pre-removal) indices that were removed.
    var onRemove: ((IndexSet) -> Void)?
    /// Called after the folder changed on disk: the previous list, removed (old) and inserted (new) indices.
    var onUpdate: ((_ old: [URL], _ removed: IndexSet, _ inserted: IndexSet) -> Void)?
    var onError: ((String) -> Void)?
    /// Called when the detected panorama groups or detection state changed.
    var onPanoramasChanged: (() -> Void)?

    /// Runs of photos that look like panorama sweeps, each in shooting order.
    private(set) var panoramas: [[URL]] = []
    /// True while panorama detection is running for the current photos.
    private(set) var isDetectingPanoramas = false
    private let panoramaDetector = PanoramaDetector()
    private var detection: CancellationFlag?

    var canUndo: Bool { !undoStack.isEmpty }

    func isFavorite(_ url: URL) -> Bool {
        favoritePaths.contains(url.path)
    }

    func toggleFavorites(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if urls.allSatisfy(isFavorite) {
            favoritePaths.subtract(urls.map(\.path))
        } else {
            favoritePaths.formUnion(urls.map(\.path))
        }
        UserDefaults.standard.set(Array(favoritePaths), forKey: Self.favoritesKey)
        if source == .favorites {
            removePhotos(at: IndexSet(photos.indices.filter { !isFavorite(photos[$0]) }))
        }
    }

    func load(_ source: PhotoSource?) {
        let switchingSources = self.source != source
        self.source = source
        scanTask?.cancel()
        watch(folder)
        detection?.cancel()
        isDetectingPanoramas = false
        setPanoramas([])
        if source == nil || (switchingSources && !photos.isEmpty) {
            photos = []
            media = [:]
            onReload?()
        }
        guard let source else { return }
        scan(source, reload: true)
    }

    private func scan(_ source: PhotoSource, reload: Bool) {
        scanTask?.cancel()
        scanTask = Task(priority: reload ? .userInitiated : .utility) { @MainActor [weak self, panoramaDetector, favoritePaths, media] in
            let found = await PhotoScanner.scan(source, favorites: favoritePaths, detector: panoramaDetector, previous: media)
            guard let self, !Task.isCancelled else { return }
            self.media = found.media
            if reload {
                self.photos = found.photos
                self.onReload?()
                self.detectPanoramas()
            } else {
                self.apply(found.photos)
            }
            if found.unsettled { self.scheduleRefresh(after: PhotoScanner.settleInterval) }
        }
    }

    // MARK: Watching

    private func watch(_ folder: URL?) {
        watcher?.cancel()
        watcher = nil
        pendingRefresh?.cancel()
        guard let folder else { return }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleRefresh(after: 0.3) }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Debounced rescan that applies an incremental diff instead of a full reload.
    private func scheduleRefresh(after delay: TimeInterval) {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let folder = self.folder else { return }
            self.scan(.folder(folder), reload: false)
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func apply(_ found: [URL]) {
        guard found != photos else { return }
        let old = photos
        var removed = IndexSet(), inserted = IndexSet()
        for change in found.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        photos = found
        onUpdate?(old, removed, inserted)
        detectPanoramas()
    }

    func reload() { load(source) }

    private func removePhotos(at indices: IndexSet) {
        guard !indices.isEmpty else { return }
        scanTask?.cancel()
        for i in indices.reversed() {
            media.removeValue(forKey: photos.remove(at: i))
        }
        onRemove?(indices)
        detectPanoramas()
    }

    /// Moves the photos at `indices` to the macOS Trash. Returns the indices actually removed.
    @discardableResult
    func trash(_ indices: IndexSet) -> IndexSet {
        var removed = IndexSet()
        var records: [TrashRecord] = []
        var failures: [String] = []
        for i in indices where i < photos.count {
            let url = photos[i]
            var resulting: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                removed.insert(i)
                if let info = media[url], let r = resulting as URL? {
                    records.append(TrashRecord(original: url, trashed: r, info: info))
                }
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !records.isEmpty { undoStack.append(records) }
        removePhotos(at: removed)
        if !failures.isEmpty { onError?("Couldn't move to Trash:\n" + failures.joined(separator: "\n")) }
        return removed
    }

    /// Restores the most recent trash operation. Returns the restored URLs.
    @discardableResult
    func undoTrash() -> [URL] {
        guard let records = undoStack.popLast() else { return [] }
        var restored: [TrashRecord] = []
        var failures: [String] = []
        for r in records {
            do {
                try FileManager.default.moveItem(at: r.trashed, to: r.original)
                restored.append(r)
            } catch {
                failures.append("\(r.original.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let visible = restored.filter {
            source == .favorites ? isFavorite($0.original) : $0.original.deletingLastPathComponent().standardizedFileURL == folder?.standardizedFileURL
        }
        if !visible.isEmpty {
            scanTask?.cancel()
            for record in visible { media[record.original] = record.info }
            photos = PhotoScanner.sorted(media)
            onReload?()
            detectPanoramas()
        }
        if !failures.isEmpty { onError?("Couldn't restore:\n" + failures.joined(separator: "\n")) }
        return restored.map(\.original)
    }

    func index(of url: URL) -> Int? { photos.firstIndex(of: url) }

    // MARK: Panoramas

    private func detectPanoramas() {
        guard folder != nil else { return }
        detection?.cancel()
        let flag = CancellationFlag()
        detection = flag
        isDetectingPanoramas = true
        onPanoramasChanged?()
        let photos = self.photos, detector = panoramaDetector
        DispatchQueue.global(qos: .utility).async {
            let groups = detector.detect(photos.filter(PhotoScanner.isPhoto), isCancelled: { flag.isCancelled })
            DispatchQueue.main.async {
                guard !flag.isCancelled else { return }
                // Drop anything removed while detection was running.
                let present = Set(self.photos)
                self.isDetectingPanoramas = false
                self.setPanoramas(groups.map { $0.filter(present.contains) }.filter { $0.count >= 2 })
            }
        }
    }

    private func setPanoramas(_ groups: [[URL]]) {
        panoramas = groups
        onPanoramasChanged?()
    }
}

/// Thread-safe cancellation flag for background work.
final class CancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}
