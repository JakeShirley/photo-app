import AppKit

final class RootViewController: NSViewController, NSWindowDelegate, NSMenuItemValidation {
    private let model = PhotoModel()
    private let split = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let grid = GridViewController()
    private let panorama = PanoramaViewController()
    private let content = NSViewController()
    private let viewer = ViewerView(frame: .zero)
    private var viewerEnteredFullScreen = false
    private var stitchJob: PanoramaStitchJob?
    /// A newly written file to select once the folder watcher picks it up.
    private var pendingReveal: URL?

    private var isViewerOpen: Bool { !viewer.isHidden }
    private var isPanoramaMode: Bool { !panorama.view.isHidden }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        grid.model = model
        viewer.model = model
        panorama.model = model

        content.view = NSView()
        for child in [grid, panorama] {
            content.addChild(child)
            child.view.frame = content.view.bounds
            child.view.autoresizingMask = [.width, .height]
            content.view.addSubview(child.view)
        }
        panorama.view.isHidden = true

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 360
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        split.splitView.autosaveName = "MainSplit"
        addChild(split)
        split.view.frame = view.bounds
        split.view.autoresizingMask = [.width, .height]
        view.addSubview(split.view)

        viewer.frame = view.bounds
        viewer.autoresizingMask = [.width, .height]
        viewer.isHidden = true
        view.addSubview(viewer)

        sidebar.onSelect = { [weak self] source in
            guard let self, source != self.model.source || source == nil else { return }
            self.closeViewer()
            if source == .favorites { self.exitPanoramaMode(revealing: nil) }
            self.panorama.manualFrames = []
            self.model.load(source)
            self.view.window?.title = source?.title ?? "Photo App"
        }
        model.onReload = { [weak self] in
            guard let self else { return }
            self.grid.reload()
            self.panorama.reload()
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelChanged() }
            self.revealPending()
        }
        model.onRemove = { [weak self] removed in
            guard let self else { return }
            self.grid.removed(removed)
            self.panorama.reload()
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelChanged() }
        }
        model.onUpdate = { [weak self] old, removed, inserted in
            guard let self else { return }
            // A move in the capture timeline is a removal and insertion of the same URL.
            let reinserted = Set(inserted.map { self.model.photos[$0] })
            for i in removed where !reinserted.contains(old[i]) { ImageLoader.shared.evict(old[i]) }
            self.grid.update(old: old, removed: removed, inserted: inserted)
            self.panorama.reload()
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelUpdated() }
            self.revealPending()
        }
        model.onPanoramasChanged = { [weak self] in
            guard let self else { return }
            self.updatePanoramaState()
            self.panorama.reload()
        }
        model.onError = { [weak self] message in
            guard let window = self?.view.window else { return }
            let alert = NSAlert()
            alert.messageText = message
            alert.beginSheetModal(for: window)
        }
        grid.onOpen = { [weak self] in self?.openViewer(at: $0) }
        grid.onTrash = { [weak self] in self?.trash($0) }
        viewer.onClose = { [weak self] in self?.closeViewer() }
        viewer.onTrash = { [weak self] in self?.trash([$0]) }
        panorama.onDone = { [weak self] in self?.exitPanoramaMode(revealing: $0) }
        panorama.onStitch = { [weak self] frames, completion in self?.stitch(frames, completion: completion) }
    }

    private func updateSubtitle() {
        let videos = model.photos.lazy.filter(PhotoScanner.isVideo).count
        let photos = model.photos.count - videos
        var counts = [String]()
        if photos > 0 || videos == 0 { counts.append("\(photos) photo\(photos == 1 ? "" : "s")") }
        if videos > 0 { counts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        view.window?.subtitle = model.source == nil ? "" : isPanoramaMode ? "Panorama Stitching" : counts.joined(separator: ", ")
    }

    // MARK: Viewer

    func openViewer(at index: Int) {
        guard !isPanoramaMode, index >= 0 && index < model.photos.count else { return }
        viewer.isHidden = false
        setChromeHidden(true)
        viewer.show(index)
        view.window?.makeFirstResponder(viewer)
    }

    func closeViewer() {
        guard isViewerOpen else { return }
        let index = viewer.index
        viewer.isHidden = true
        setChromeHidden(false)
        ImageLoader.shared.cancelDisplayLoads(except: [])
        if viewerEnteredFullScreen, view.window?.styleMask.contains(.fullScreen) == true {
            view.window?.toggleFullScreen(nil)
        }
        viewerEnteredFullScreen = false
        grid.select(index)
        grid.refreshFavorites()
        grid.focus()
    }

    /// Lets the viewer cover the whole window, title bar included.
    private func setChromeHidden(_ hidden: Bool) {
        guard let window = view.window else { return }
        window.titlebarAppearsTransparent = hidden
        window.titleVisibility = hidden ? .hidden : .visible
        window.titlebarSeparatorStyle = hidden ? .none : .automatic
        split.view.isHidden = hidden
    }

    private func trash(_ indices: IndexSet) {
        guard !indices.isEmpty else { return }
        let urls = indices.compactMap { $0 < model.photos.count ? model.photos[$0] : nil }
        let removed = model.trash(indices)
        urls.forEach { ImageLoader.shared.evict($0) }
        if removed.isEmpty { NSSound.beep() }
    }

    private func revealPending() {
        guard let url = pendingReveal, let i = model.index(of: url) else { return }
        pendingReveal = nil
        if isViewerOpen { viewer.show(i) } else { grid.select(i) }
    }

    // MARK: Panorama Stitching mode

    private func updatePanoramaState() {
        sidebar.setPanoramaState(count: model.panoramas.count, active: isPanoramaMode)
    }

    @objc func togglePanoramaMode(_ sender: Any?) {
        guard model.source != .favorites else { return }
        isPanoramaMode ? exitPanoramaMode(revealing: nil) : enterPanoramaMode()
        updatePanoramaState()
    }

    /// Swaps the browser for the stitching view. Two or more selected photos are offered as an
    /// extra sweep, so frames that weren't detected can still be stitched.
    private func enterPanoramaMode() {
        guard !isPanoramaMode else { return }
        closeViewer()
        let selected = grid.selectedIndices.compactMap { $0 < model.photos.count ? model.photos[$0] : nil }
            .filter(PhotoScanner.isPhoto)
        panorama.manualFrames = selected.count >= 2 ? PanoramaStitchJob.shootingOrder(selected) : []
        grid.view.isHidden = true
        panorama.view.isHidden = false
        panorama.reload()
        updatePanoramaState()
        updateSubtitle()
        panorama.focus()
    }

    private func exitPanoramaMode(revealing url: URL?) {
        guard isPanoramaMode, stitchJob == nil else { return }
        panorama.view.isHidden = true
        grid.view.isHidden = false
        panorama.manualFrames = []
        updatePanoramaState()
        updateSubtitle()
        if let url {
            pendingReveal = url
            revealPending()
        }
        grid.focus()
    }

    private func stitch(_ frames: [URL], completion: @escaping (URL?) -> Void) {
        guard stitchJob == nil, let window = view.window else { completion(nil); return }
        let job = PanoramaStitchJob(urls: frames)
        stitchJob = job
        job.run(in: window) { [weak self] outcome in
            guard let self else { return }
            self.stitchJob = nil
            switch outcome {
            case .success(let url)?:
                completion(url)
            case .failure(let error)?:
                completion(nil)
                let alert = NSAlert()
                alert.messageText = "Couldn't stitch the panorama"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window)
            case nil:
                completion(nil)
            }
        }
    }

    // MARK: Window

    func windowDidEnterFullScreen(_ notification: Notification) {
        if isViewerOpen { viewerEnteredFullScreen = true }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        viewerEnteredFullScreen = false
        if isViewerOpen { view.window?.makeFirstResponder(viewer) }
    }

    // MARK: Actions

    @objc func addFolder(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            self?.sidebar.add(panel.urls)
        }
    }

    @objc func removeFolder(_ sender: Any?) { sidebar.removeSelected() }

    @objc func reloadFolder(_ sender: Any?) { model.reload() }

    private var selectedPhotos: [URL] {
        let indices: IndexSet = isViewerOpen ? [viewer.index] : grid.selectedIndices
        return indices.compactMap { $0 < model.photos.count ? model.photos[$0] : nil }
    }

    @objc func showInFinder(_ sender: Any?) {
        let urls = selectedPhotos
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        else if let f = model.folder { NSWorkspace.shared.activateFileViewerSelecting([f]) }
    }

    @objc func trashSelection(_ sender: Any?) {
        trash(isViewerOpen ? [viewer.index] : grid.selectedIndices)
    }

    @objc func toggleFavorite(_ sender: Any?) {
        guard !isPanoramaMode else { return }
        if let button = sender as? FavoriteButton {
            guard let url = button.url else { return }
            model.toggleFavorites([url])
        } else {
            model.toggleFavorites(selectedPhotos)
        }
        if isViewerOpen { viewer.favoriteChanged() } else { grid.refreshFavorites() }
    }

    @objc func undoTrash(_ sender: Any?) {
        let restored = model.undoTrash()
        guard let first = restored.first, let i = model.index(of: first) else { return }
        if isViewerOpen { viewer.show(i) } else { grid.select(i) }
    }

    @objc func openViewer(_ sender: Any?) {
        if let i = grid.selectedIndices.first { openViewer(at: i) }
    }

    @objc func largerThumbnails(_ sender: Any?) { isViewerOpen ? viewer.zoomIn() : grid.adjustSize(by: 30) }
    @objc func smallerThumbnails(_ sender: Any?) { isViewerOpen ? viewer.zoomOut() : grid.adjustSize(by: -30) }
    @objc func setGeminiKey(_ sender: Any?) {
        guard let window = view.window else { return }
        GeminiKey.prompt(in: window) { _ in }
    }

    @objc func lookUp(_ sender: Any?) {
        if !isViewerOpen { openViewer(sender) }
        if isViewerOpen { viewer.toggleLookUp() }
    }
    @objc func actualSize(_ sender: Any?) { viewer.zoomToActualSize() }
    @objc func zoomToFit(_ sender: Any?) { viewer.zoomToFit() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(togglePanoramaMode(_:)) {
            menuItem.state = isPanoramaMode ? .on : .off
            return stitchJob == nil && model.source != .favorites
        }
        // Browsing commands don't apply while stitching.
        let modeless: Set<Selector?> = [#selector(addFolder(_:)), #selector(removeFolder(_:)), #selector(reloadFolder(_:)),
                                        #selector(showInFinder(_:)), #selector(setGeminiKey(_:))]
        if isPanoramaMode && !modeless.contains(menuItem.action) { return false }
        switch menuItem.action {
        case #selector(undoTrash(_:)): return model.canUndo
        case #selector(toggleFavorite(_:)):
            let urls = selectedPhotos
            menuItem.title = !urls.isEmpty && urls.allSatisfy(model.isFavorite) ? "Remove from Favorites" : "Add to Favorites"
            return !urls.isEmpty
        case #selector(trashSelection(_:)): return isViewerOpen || !grid.selectedIndices.isEmpty
        case #selector(openViewer(_:)): return !isViewerOpen && !grid.selectedIndices.isEmpty
        case #selector(removeFolder(_:)): return model.folder != nil
        case #selector(reloadFolder(_:)):
            menuItem.title = model.source == .favorites ? "Reload Favorites" : "Reload Folder"
            return model.source != nil
        case #selector(showInFinder(_:)): return model.folder != nil || !selectedPhotos.isEmpty
        case #selector(largerThumbnails(_:)), #selector(smallerThumbnails(_:)):
            menuItem.title = isViewerOpen
                ? (menuItem.action == #selector(largerThumbnails(_:)) ? "Zoom In" : "Zoom Out")
                : (menuItem.action == #selector(largerThumbnails(_:)) ? "Larger Thumbnails" : "Smaller Thumbnails")
            return !isViewerOpen || !viewer.isVideo
        case #selector(actualSize(_:)), #selector(zoomToFit(_:)): return isViewerOpen && !viewer.isVideo
        case #selector(lookUp(_:)):
            if isViewerOpen { return !viewer.isVideo }
            guard let i = grid.selectedIndices.first, i < model.photos.count else { return false }
            return PhotoScanner.isPhoto(model.photos[i])
        default: return true
        }
    }
}
