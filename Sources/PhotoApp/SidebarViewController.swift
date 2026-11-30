import AppKit

final class SidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let foldersKey = "folders"
    private static let selectedKey = "selectedFolder"

    private(set) var folders: [URL] = []
    var onSelect: ((URL?) -> Void)?

    private let tableView = NSTableView()
    private let panoramaButton = NSButton(title: "", target: nil, action: #selector(RootViewController.togglePanoramaMode(_:)))

    var selectedFolder: URL? {
        let row = tableView.selectedRow
        return row >= 0 && row < folders.count ? folders[row] : nil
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
        let remove = NSButton(image: NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove Folder")!,
                              target: nil, action: #selector(RootViewController.removeFolder(_:)))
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
        let row = folders.firstIndex { $0.path == last } ?? (folders.isEmpty ? -1 : 0)
        if row >= 0 { tableView.selectRowIndexes([row], byExtendingSelection: false) }
        DispatchQueue.main.async { self.onSelect?(self.selectedFolder) }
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
        if let lastAdded, let row = folders.firstIndex(of: lastAdded) {
            tableView.selectRowIndexes([row], byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }
    }

    func removeSelected() {
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard row >= 0 && row < folders.count else { return }
        folders.remove(at: row)
        save()
        tableView.reloadData()
        if !folders.isEmpty {
            tableView.selectRowIndexes([min(row, folders.count - 1)], byExtendingSelection: false)
        } else {
            onSelect?(nil)
        }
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
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folders[row]])
    }

    @objc private func removeClicked() { removeSelected() }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { folders.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("FolderCell")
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
        let url = folders[row]
        cell.textField?.stringValue = FileManager.default.displayName(atPath: url.path)
        cell.toolTip = url.path
        cell.imageView?.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        UserDefaults.standard.set(selectedFolder?.path, forKey: Self.selectedKey)
        onSelect?(selectedFolder)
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
