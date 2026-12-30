import AppKit

final class PhotoCollectionView: NSCollectionView {
    var onOpen: ((Int) -> Void)?
    var onTrash: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: // return, enter, space
            if let i = selectionIndexPaths.map(\.item).min() { onOpen?(i) }
        case 51, 117: // delete, forward delete
            onTrash?()
        default:
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2,
           let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            onOpen?(ip.item)
        }
    }
}

final class ThumbnailItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("ThumbnailItem")

    private let imageLayer = CALayer()
    private let label = NSTextField(labelWithString: "")
    private let videoBadge = NSImageView()
    let favoriteButton = FavoriteButton(side: 20)
    private(set) var url: URL?
    private var op: Operation?

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        imageLayer.minificationFilter = .trilinear
        v.layer?.addSublayer(imageLayer)

        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(label)
        v.addSubview(favoriteButton)
        videoBadge.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Video")
        videoBadge.contentTintColor = .white
        videoBadge.wantsLayer = true
        videoBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        videoBadge.layer?.cornerRadius = 12
        videoBadge.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(videoBadge)
        NSLayoutConstraint.activate([
            videoBadge.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
            videoBadge.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -24),
            videoBadge.widthAnchor.constraint(equalToConstant: 24),
            videoBadge.heightAnchor.constraint(equalToConstant: 24),
            favoriteButton.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 3),
            favoriteButton.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: favoriteButton.trailingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -3),
        ])

        view = v
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = view.bounds
        imageLayer.frame = NSRect(x: 6, y: 20, width: max(0, b.width - 12), height: max(0, b.height - 26))
        CATransaction.commit()
    }

    func configure(_ url: URL, isFavorite: Bool) {
        favoriteButton.update(for: url, isFavorite: isFavorite)
        guard url != self.url else { return }
        op?.cancel()
        self.url = url
        label.stringValue = url.lastPathComponent
        videoBadge.isHidden = !PhotoScanner.isVideo(url)
        imageLayer.contents = nil
        op = ImageLoader.shared.thumbnail(url) { [weak self] img in
            guard let self, self.url == url else { return }
            self.imageLayer.contents = img
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        op?.cancel()
        op = nil
        url = nil
        imageLayer.contents = nil
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateSelection()
    }

    private func updateSelection() {
        view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil
        view.layer?.borderWidth = isSelected ? 2 : 0
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
    }
}

final class GridViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var model: PhotoModel!
    var onOpen: ((Int) -> Void)?
    var onTrash: ((IndexSet) -> Void)?

    let collectionView = PhotoCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private let emptyLabel = NSTextField(labelWithString: "")
    private static let sizeKey = "thumbnailSize"
    private var itemSide: CGFloat = 180

    var selectedIndices: IndexSet { IndexSet(collectionView.selectionIndexPaths.map(\.item)) }

    override func loadView() {
        let saved = UserDefaults.standard.double(forKey: Self.sizeKey)
        if saved > 0 { itemSide = saved }

        layout.itemSize = NSSize(width: itemSide, height: itemSide)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(ThumbnailItem.self, forItemWithIdentifier: ThumbnailItem.id)
        collectionView.onOpen = { [weak self] in self?.onOpen?($0) }
        collectionView.onTrash = { [weak self] in
            guard let self else { return }
            self.onTrash?(self.selectedIndices)
        }

        let scroll = NSScrollView()
        scroll.documentView = collectionView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .underPageBackgroundColor

        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        view = scroll
    }

    func reload() {
        collectionView.reloadData()
        updateEmptyState()
        if model.photos.isEmpty { return }
        collectionView.selectionIndexPaths = [IndexPath(item: 0, section: 0)]
        collectionView.scrollToItems(at: [IndexPath(item: 0, section: 0)], scrollPosition: .top)
    }

    func removed(_ indices: IndexSet) {
        let next = indices.first.map { min($0, model.photos.count - 1) } ?? -1
        collectionView.animator().deleteItems(at: Set(indices.map { IndexPath(item: $0, section: 0) }))
        updateEmptyState()
        if next >= 0 { select(next) }
    }

    /// Applies an on-disk change without disturbing scroll position or selection.
    func update(old: [URL], removed: IndexSet, inserted: IndexSet) {
        if old.isEmpty { reload(); return }
        let selectedURLs = collectionView.selectionIndexPaths.map { old[$0.item] }
        let firstSelected = collectionView.selectionIndexPaths.map(\.item).min()
        collectionView.performBatchUpdates({
            collectionView.deleteItems(at: Set(removed.map { IndexPath(item: $0, section: 0) }))
            collectionView.insertItems(at: Set(inserted.map { IndexPath(item: $0, section: 0) }))
        })
        var keep = Set(selectedURLs.compactMap { model.index(of: $0) }.map { IndexPath(item: $0, section: 0) })
        if keep.isEmpty, let firstSelected, !model.photos.isEmpty {
            keep = [IndexPath(item: min(firstSelected, model.photos.count - 1), section: 0)]
        }
        collectionView.selectionIndexPaths = keep
        updateEmptyState()
    }

    func select(_ index: Int) {
        guard index >= 0 && index < model.photos.count else { return }
        let ip = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [ip]
        collectionView.scrollToItems(at: [ip], scrollPosition: .nearestHorizontalEdge)
    }

    func focus() { view.window?.makeFirstResponder(collectionView) }

    func refreshFavorites() {
        for case let item as ThumbnailItem in collectionView.visibleItems() {
            if let url = item.url {
                item.favoriteButton.update(for: url, isFavorite: model.isFavorite(url))
            }
        }
    }

    func adjustSize(by delta: CGFloat) {
        itemSide = min(400, max(90, itemSide + delta))
        UserDefaults.standard.set(itemSide, forKey: Self.sizeKey)
        layout.itemSize = NSSize(width: itemSide, height: itemSide)
        layout.invalidateLayout()
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = !model.photos.isEmpty
        switch model.source {
        case .favorites: emptyLabel.stringValue = "Click the heart on a photo or video to add it here"
        case .folder: emptyLabel.stringValue = "No photos or videos in this folder"
        case nil: emptyLabel.stringValue = "Add a folder with ⌘O or drag one onto the sidebar"
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        model.photos.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ThumbnailItem.id, for: indexPath) as! ThumbnailItem
        let url = model.photos[indexPath.item]
        item.configure(url, isFavorite: model.isFavorite(url))
        return item
    }
}
