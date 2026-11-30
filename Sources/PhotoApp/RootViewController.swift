import AppKit

final class RootViewController: NSViewController, NSWindowDelegate, NSMenuItemValidation {
    private let model = PhotoModel()
    private let split = NSSplitViewController()
    private let sidebar = SidebarViewController()
    private let grid = GridViewController()
    private let viewer = ViewerView(frame: .zero)
    private var viewerEnteredFullScreen = false
    private var stitchJob: PanoramaStitchJob?
    /// A newly written file to select once the folder watcher picks it up.
    private var pendingReveal: URL?

    private var isViewerOpen: Bool { !viewer.isHidden }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        grid.model = model
        viewer.model = model

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 170
        sidebarItem.maximumThickness = 360
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: grid))
        split.splitView.autosaveName = "MainSplit"
        addChild(split)
        split.view.frame = view.bounds
        split.view.autoresizingMask = [.width, .height]
        view.addSubview(split.view)

        viewer.frame = view.bounds
        viewer.autoresizingMask = [.width, .height]
        viewer.isHidden = true
        view.addSubview(viewer)

        sidebar.onSelect = { [weak self] url in
            guard let self, url != self.model.folder || url == nil else { return }
            self.closeViewer()
            self.model.load(folder: url)
            self.view.window?.title = url.map { FileManager.default.displayName(atPath: $0.path) } ?? "Photo App"
        }
        model.onReload = { [weak self] in
            guard let self else { return }
            self.grid.reload()
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelChanged() }
            self.revealPending()
        }
        model.onRemove = { [weak self] removed in
            guard let self else { return }
            self.grid.removed(removed)
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelChanged() }
        }
        model.onUpdate = { [weak self] old, removed, inserted in
            guard let self else { return }
            let current = self.isViewerOpen && self.viewer.index < old.count ? old[self.viewer.index] : nil
            removed.forEach { ImageLoader.shared.evict(old[$0]) }
            self.grid.update(old: old, removed: removed, inserted: inserted)
            self.updateSubtitle()
            if self.isViewerOpen { self.viewer.modelUpdated(previous: current) }
            self.revealPending()
        }
        model.onPanoramasChanged = { [weak self] in
            guard let self else { return }
            self.grid.refreshPanoramaBadges()
            self.sidebar.setPanoramaCount(self.model.panoramas.count)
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
    }

    private func updateSubtitle() {
        let n = model.photos.count
        view.window?.subtitle = model.folder == nil ? "" : "\(n) photo\(n == 1 ? "" : "s")"
    }

    // MARK: Viewer

    func openViewer(at index: Int) {
        guard index >= 0 && index < model.photos.count else { return }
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

    // MARK: Panoramas

    /// What Stitch Panorama would combine: the selected photos when several are selected,
    /// otherwise the detected sweep containing the current photo.
    private func panoramaCandidate(ordered: Bool) -> [URL]? {
        if isViewerOpen {
            return viewer.currentURL.flatMap(model.panorama(containing:))
        }
        let selected = grid.selectedIndices.compactMap { $0 < model.photos.count ? model.photos[$0] : nil }
        if selected.count >= 2 { return ordered ? PanoramaStitchJob.shootingOrder(selected) : selected }
        return selected.first.flatMap(model.panorama(containing:))
    }

    /// Selects the next detected panorama sweep after the current selection, wrapping around.
    @objc func findPanorama(_ sender: Any?) {
        let groups = model.panoramas.map { IndexSet($0.compactMap(model.index(of:))) }.filter { !$0.isEmpty }
            .sorted { $0.first! < $1.first! }
        guard !groups.isEmpty else { NSSound.beep(); return }
        if isViewerOpen { closeViewer() }
        let current = grid.selectedIndices
        let after = current.isEmpty ? -1 : (groups.first { $0 == current }?.last ?? current.first!)
        let next = groups.first { $0.first! > after } ?? groups[0]
        grid.select(next)
        grid.focus()
    }

    @objc func stitchPanorama(_ sender: Any?) {
        guard stitchJob == nil, let window = view.window else { return }
        guard let urls = panoramaCandidate(ordered: true) else {
            NSSound.beep()
            return
        }
        let job = PanoramaStitchJob(urls: urls)
        stitchJob = job
        job.run(in: window) { [weak self] outcome in
            guard let self else { return }
            self.stitchJob = nil
            switch outcome {
            case .success(let url)?:
                self.pendingReveal = url
                self.revealPending()
            case .failure(let error)?:
                let alert = NSAlert()
                alert.messageText = "Couldn't stitch the panorama"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window)
            case nil:
                break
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

    @objc func showInFinder(_ sender: Any?) {
        if isViewerOpen, let url = viewer.currentURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let urls = grid.selectedIndices.map { model.photos[$0] }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            else if let f = model.folder { NSWorkspace.shared.activateFileViewerSelecting([f]) }
        }
    }

    @objc func trashSelection(_ sender: Any?) {
        trash(isViewerOpen ? [viewer.index] : grid.selectedIndices)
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
        switch menuItem.action {
        case #selector(undoTrash(_:)): return model.canUndo
        case #selector(trashSelection(_:)): return isViewerOpen || !grid.selectedIndices.isEmpty
        case #selector(openViewer(_:)): return !isViewerOpen && !grid.selectedIndices.isEmpty
        case #selector(removeFolder(_:)): return sidebar.selectedFolder != nil
        case #selector(reloadFolder(_:)): return model.folder != nil
        case #selector(largerThumbnails(_:)), #selector(smallerThumbnails(_:)):
            menuItem.title = isViewerOpen
                ? (menuItem.action == #selector(largerThumbnails(_:)) ? "Zoom In" : "Zoom Out")
                : (menuItem.action == #selector(largerThumbnails(_:)) ? "Larger Thumbnails" : "Smaller Thumbnails")
            return true
        case #selector(actualSize(_:)), #selector(zoomToFit(_:)): return isViewerOpen
        case #selector(lookUp(_:)): return isViewerOpen || !grid.selectedIndices.isEmpty
        case #selector(findPanorama(_:)): return !model.panoramas.isEmpty
        case #selector(stitchPanorama(_:)): return stitchJob == nil && panoramaCandidate(ordered: false) != nil
        default: return true
        }
    }
}
