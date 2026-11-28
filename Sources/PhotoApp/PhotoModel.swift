import Foundation

enum PhotoScanner {
    static let extensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "heic", "heif", "hif", "avif", "tif", "tiff", "gif", "webp", "bmp",
        "arw", "srf", "sr2", "cr2", "cr3", "crw", "nef", "nrw", "dng", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "rwl",
    ]

    static func isPhoto(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    static func scan(_ folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )) ?? []
        return items.filter(isPhoto).sorted(by: precedes)
    }

    static func precedes(_ a: URL, _ b: URL) -> Bool {
        a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
    }
}

/// The photos in the currently selected folder. Main-thread only.
final class PhotoModel {
    private struct TrashRecord {
        let original: URL
        let trashed: URL
    }

    private(set) var folder: URL?
    private(set) var photos: [URL] = []
    private var undoStack: [[TrashRecord]] = []
    private var generation = 0

    /// Called after the list was replaced wholesale.
    var onReload: (() -> Void)?
    /// Called with the (pre-removal) indices that were removed.
    var onRemove: ((IndexSet) -> Void)?
    var onError: ((String) -> Void)?

    var canUndo: Bool { !undoStack.isEmpty }

    func load(folder: URL?) {
        self.folder = folder
        generation += 1
        let gen = generation
        guard let folder else {
            photos = []
            onReload?()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = PhotoScanner.scan(folder)
            DispatchQueue.main.async {
                guard gen == self.generation else { return }
                self.photos = found
                self.onReload?()
            }
        }
    }

    func reload() { load(folder: folder) }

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
        if !removed.isEmpty {
            for i in removed.reversed() { photos.remove(at: i) }
            if !records.isEmpty { undoStack.append(records) }
            onRemove?(removed)
        }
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
        let inFolder = restored.filter { $0.deletingLastPathComponent().standardizedFileURL == folder?.standardizedFileURL }
        if !inFolder.isEmpty {
            photos = (photos + inFolder).sorted(by: PhotoScanner.precedes)
            onReload?()
        }
        if !failures.isEmpty { onError?("Couldn't restore:\n" + failures.joined(separator: "\n")) }
        return restored
    }

    func index(of url: URL) -> Int? { photos.firstIndex(of: url) }
}
