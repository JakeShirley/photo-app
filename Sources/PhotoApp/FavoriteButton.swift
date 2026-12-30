import AppKit

final class FavoriteButton: NSButton {
    private(set) var url: URL?

    init(side: CGFloat) {
        super.init(frame: .zero)
        action = #selector(RootViewController.toggleFavorite(_:))
        isBordered = false
        refusesFirstResponder = true
        imagePosition = .imageOnly
        symbolConfiguration = .init(pointSize: 14, weight: .medium)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: side).isActive = true
        heightAnchor.constraint(equalToConstant: side).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(for url: URL, isFavorite: Bool) {
        self.url = url
        let title = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        image = NSImage(systemSymbolName: isFavorite ? "heart.fill" : "heart", accessibilityDescription: title)
        contentTintColor = isFavorite ? .systemPink : .labelColor
        toolTip = title
        setAccessibilityLabel("\(title): \(url.lastPathComponent)")
    }
}
