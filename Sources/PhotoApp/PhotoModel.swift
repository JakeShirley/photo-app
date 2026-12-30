import Foundation
import PanoramaKit

enum PhotoScanner {
    static let extensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "hif", "avif", "tif", "tiff", "gif", "webp", "bmp",
        "arw", "srf", "sr2", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "rwl",
    ]

    static func isPhoto(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// Returns photos in `folder`, excluding files modified in the last couple of seconds
    /// (likely still being copied); `unsettled` reports whether any were held back.
    static func scan(_ folder: URL) -> (photos: [URL], unsettled: Bool) {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )) ?? []
        let cutoff = Date().addingTimeInterval(-settleInterval)
        var unsettled = false
        let photos = items.filter(isPhoto).filter { url in
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            if (v?.fileSize ?? 0) == 0 || (v?.contentModificationDate ?? .distantPast) > cutoff {
                unsettled = true
                return false
            }
            return true
        }
        return (photos.sorted(by: precedes), unsettled)
    }

    static func scanFavorites(_ paths: Set<String>) -> [URL] {
        // Keep unavailable paths in preferences so reconnecting a drive restores its favorites.
        paths.compactMap { path -> URL? in
            let url = URL(fileURLWithPath: path, isDirectory: false)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey])
            return values?.isRegularFile == true && values?.isReadable == true ? url : nil
        }.sorted(by: precedes)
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

/// The photos in the current sidebar selection. Main-thread only.
final class PhotoModel {
    private struct TrashRecord {
        let original: URL
        let trashed: URL
    }

    private(set) var source: PhotoSource?
    var folder: URL? { source?.folderURL }
    private(set) var photos: [URL] = []
    private static let favoritesKey = "favoritePhotoPaths"
    private var favoritePaths = Set(UserDefaults.standard.stringArray(forKey: PhotoModel.favoritesKey) ?? [])
    private var undoStack: [[TrashRecord]] = []
    private var generation = 0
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
        let switchingFavorites = (self.source == .favorites) != (source == .favorites)
        self.source = source
        generation += 1
        let gen = generation
        watch(folder)
        detection?.cancel()
        isDetectingPanoramas = false
        setPanoramas([])
        if switchingFavorites || source == nil {
            photos = []
            onReload?()
        }
        guard let source else { return }
        let favorites = favoritePaths
        DispatchQueue.global(qos: .userInitiated).async {
            let found: (photos: [URL], unsettled: Bool)
            switch source {
            case .folder(let folder):
                found = PhotoScanner.scan(folder)
            case .favorites:
                found = (PhotoScanner.scanFavorites(favorites), false)
            }
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.photos = found.photos
                self.onReload?()
                self.detectPanoramas()
                if found.unsettled { self.scheduleRefresh(after: PhotoScanner.settleInterval) }
            }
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
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, let folder = self.folder, gen == self.generation else { return }
            DispatchQueue.global(qos: .utility).async {
                let found = PhotoScanner.scan(folder)
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    self.apply(found.photos)
                    if found.unsettled { self.scheduleRefresh(after: PhotoScanner.settleInterval) }
                }
            }
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func apply(_ found: [URL]) {
        guard found != photos else { return }
        let old = photos
        let newSet = Set(found), oldSet = Set(old)
        let removed = IndexSet(old.indices.filter { !newSet.contains(old[$0]) })
        let inserted = IndexSet(found.indices.filter { !oldSet.contains(found[$0]) })
        photos = found
        onUpdate?(old, removed, inserted)
        detectPanoramas()
    }

    func reload() { load(source) }

    private func removePhotos(at indices: IndexSet) {
        guard !indices.isEmpty else { return }
        if source == .favorites { generation += 1 }
        for i in indices.reversed() { photos.remove(at: i) }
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
                if let r = resulting as URL? { records.append(TrashRecord(original: url, trashed: r)) }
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
        var restored: [URL] = []
        var failures: [String] = []
        for r in records {
            do {
                try FileManager.default.moveItem(at: r.trashed, to: r.original)
                restored.append(r.original)
            } catch {
                failures.append("\(r.original.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let visible = restored.filter {
            source == .favorites ? isFavorite($0) : $0.deletingLastPathComponent().standardizedFileURL == folder?.standardizedFileURL
        }
        if !visible.isEmpty {
            photos = (photos + visible).sorted(by: PhotoScanner.precedes)
            onReload?()
            detectPanoramas()
        }
        if !failures.isEmpty { onError?("Couldn't restore:\n" + failures.joined(separator: "\n")) }
        return restored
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
            let groups = detector.detect(photos, isCancelled: { flag.isCancelled })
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
