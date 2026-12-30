import AppKit

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    private static let foldersKey = "folders"
    private static let selectedKey = "selectedFolder"
    private static let favoritesKey = "favorites"
    private static let firstFolderRow = 2 // Favorites, then the Folders heading.

    private(set) var folders: [URL] = []
    var onSelect: ((PhotoSource?) -> Void)?

    private let tableView = NSTableView()
    private let remove = NSButton(image: NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove Folder")!,
                                  target: nil, action: #selector(RootViewController.removeFolder(_:)))
    private let panoramaButton = NSButton(title: "", target: nil, action: #selector(RootViewController.togglePanoramaMode(_:)))

    private var selection: PhotoSource? { source(at: tableView.selectedRow) }

    private func source(at row: Int) -> PhotoSource? {
        if row == 0 { return .favorites }
        let index = row - Self.firstFolderRow
        return folders.indices.contains(index) ? .folder(folders[index]) : nil
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 600))

        let column = NSTableColumn(identifier: .init("folder"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowSizeStyle = .default
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.menu = contextMenu()

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "Add Folder")!,
                           target: nil, action: #selector(RootViewController.addFolder(_:)))
        remove.isEnabled = false
        for b in [add, remove] {
            b.bezelStyle = .smallSquare
            b.isBordered = false
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        panoramaButton.image = NSImage(systemSymbolName: "pano", accessibilityDescription: "Panorama Stitching")
        panoramaButton.imagePosition = .imageLeading
        panoramaButton.bezelStyle = .smallSquare
        panoramaButton.isBordered = false
        panoramaButton.setButtonType(.pushOnPushOff)
        panoramaButton.font = .systemFont(ofSize: 11)
        panoramaButton.translatesAutoresizingMaskIntoConstraints = false
        setPanoramaState(count: 0, active: false)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [add, remove, spacer, panoramaButton])
        bar.orientation = .horizontal
        bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 6, right: 8)
        bar.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scroll)
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            panoramaButton.heightAnchor.constraint(equalToConstant: 22),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            add.widthAnchor.constraint(equalToConstant: 24), add.heightAnchor.constraint(equalToConstant: 22),
            remove.widthAnchor.constraint(equalToConstant: 24), remove.heightAnchor.constraint(equalToConstant: 22),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        folders = (UserDefaults.standard.stringArray(forKey: Self.foldersKey) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
        tableView.reloadData()
        let last = UserDefaults.standard.string(forKey: Self.selectedKey)
        if last == Self.favoritesKey {
            tableView.selectRowIndexes([0], byExtendingSelection: false)
        } else if !folders.isEmpty {
            let index = folders.firstIndex { $0.path == last } ?? 0
            tableView.selectRowIndexes([Self.firstFolderRow + index], byExtendingSelection: false)
        }
        DispatchQueue.main.async { self.onSelect?(self.selection) }
    }

    func add(_ urls: [URL]) {
        var lastAdded: URL?
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let std = url.standardizedFileURL
            if !folders.contains(std) { folders.append(std) }
            lastAdded = std
        }
        save()
        tableView.reloadData()
        if let lastAdded, let index = folders.firstIndex(of: lastAdded) {
            let row = Self.firstFolderRow + index
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }
    }

    func removeSelected() {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        let index = row - Self.firstFolderRow
        guard folders.indices.contains(index) else { return }
        let previous = selection
        folders.remove(at: index)
        save()
        tableView.reloadData()
        if previous == .favorites {
            tableView.selectRowIndexes([0], byExtendingSelection: false)
        } else if !folders.isEmpty {
            let next = previous?.folderURL.flatMap { folders.firstIndex(of: $0) } ?? min(index, folders.count - 1)
            tableView.selectRowIndexes([Self.firstFolderRow + next], byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        publishSelection()
    }

    func focus() { view.window?.makeFirstResponder(tableView) }

    /// Shows how many panorama sweeps were found in the open folder and whether the mode is on.
    func setPanoramaState(count: Int, active: Bool) {
        panoramaButton.title = count > 0 ? " \(count)" : ""
        panoramaButton.state = active ? .on : .off
        panoramaButton.contentTintColor = active ? .controlAccentColor : nil
        panoramaButton.toolTip = active ? "Leave Panorama Stitching (⌥⌘P)"
            : count == 0 ? "Panorama Stitching (⌥⌘P)"
            : "Panorama Stitching: \(count) panorama\(count == 1 ? "" : "s") found (⌥⌘P)"
    }

    private func save() {
        UserDefaults.standard.set(folders.map(\.path), forKey: Self.foldersKey)
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Show in Finder", action: #selector(showClickedInFinder), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Remove from List", action: #selector(removeClicked), keyEquivalent: "").target = self
        return menu
    }

    @objc private func showClickedInFinder() {
        guard let folder = source(at: tableView.clickedRow)?.folderURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    @objc private func removeClicked() { removeSelected() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        source(at: tableView.clickedRow)?.folderURL != nil
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        folders.isEmpty ? 1 : Self.firstFolderRow + folders.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { row == 1 }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { source(at: row) != nil }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let source = source(at: row) else { return NSTextField(labelWithString: "Folders") }
        let id = NSUserInterfaceItemIdentifier("SourceCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let image = NSImageView()
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            for v in [image, text] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            cell.imageView = image
            cell.textField = text
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = source.title
        cell.toolTip = source.folderURL?.path
        cell.imageView?.image = NSImage(systemSymbolName: source == .favorites ? "heart.fill" : "folder", accessibilityDescription: nil)
        cell.imageView?.contentTintColor = source == .favorites ? .systemPink : nil
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        publishSelection()
    }

    private func publishSelection() {
        let selected = selection
        remove.isEnabled = selected?.folderURL != nil
        panoramaButton.isEnabled = selected != .favorites
        UserDefaults.standard.set(selected == .favorites ? Self.favoritesKey : selected?.folderURL?.path, forKey: Self.selectedKey)
        onSelect?(selected)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        tableView.setDropRow(-1, dropOperation: .on)
        return droppedFolders(info).isEmpty ? [] : .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = droppedFolders(info)
        add(urls)
        return !urls.isEmpty
    }

    private func droppedFolders(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}
