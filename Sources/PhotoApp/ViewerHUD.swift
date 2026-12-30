import AppKit

/// Floating control bar for navigating the viewer.
final class ViewerHUD: NSVisualEffectView {
    var onGrid: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onTrash: (() -> Void)?
    var onFullScreen: (() -> Void)?
    var onLookUp: (() -> Void)?

    private(set) var isHovered = false
    let favoriteButton = FavoriteButton(side: 30)
    private let nameLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private var fullScreenButton: NSButton!
    private var previousButton: NSButton!
    private var nextButton: NSButton!
    private var lookUpButton: NSButton!

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .vibrantDark)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        let grid = button("square.grid.2x2", "Back to Grid (Esc)", #selector(gridTapped))
        previousButton = button("chevron.left", "Previous (←)", #selector(previousTapped))
        nextButton = button("chevron.right", "Next (→)", #selector(nextTapped))
        let trash = button("trash", "Move to Trash (⌫)", #selector(trashTapped))
        lookUpButton = button("info.circle", "Identify (L)", #selector(lookUpTapped))
        lookUpButton.image = Self.infoSparkle(filled: false)
        fullScreenButton = button("arrow.up.left.and.arrow.down.right", "Full Screen (F)", #selector(fullScreenTapped))

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.alignment = .center
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = NSColor.white.withAlphaComponent(0.65)
        countLabel.alignment = .center
        let labels = NSStackView(views: [nameLabel, countLabel])
        labels.orientation = .vertical
        labels.spacing = 1
        labels.widthAnchor.constraint(equalToConstant: 170).isActive = true

        let stack = NSStackView(views: [grid, separator(), previousButton, labels, nextButton, separator(), favoriteButton, lookUpButton, trash, fullScreenButton])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(name: String, index: Int, count: Int, zoomPercent: Int?, isVideo: Bool) {
        nameLabel.stringValue = name
        countLabel.stringValue = "\(index + 1) of \(count)" + (zoomPercent.map { "  ·  \($0)%" } ?? "")
        previousButton.isEnabled = index > 0
        nextButton.isEnabled = index < count - 1
        lookUpButton.isHidden = isVideo
    }

    func setFullScreen(_ on: Bool) {
        let symbol = on ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        fullScreenButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        fullScreenButton.toolTip = on ? "Exit Full Screen (F)" : "Full Screen (F)"
    }

    func setLookUpActive(_ on: Bool) {
        lookUpButton.image = Self.infoSparkle(filled: on)
    }

    /// iOS Photos–style "info with sparkles" glyph: an info circle with a small sparkle at its top right.
    private static func infoSparkle(filled: Bool) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let info = NSImage(systemSymbolName: filled ? "info.circle.fill" : "info.circle", accessibilityDescription: nil)!
            .withSymbolConfiguration(cfg)!
        let spark = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))!
        let size = NSSize(width: info.size.width + 5, height: info.size.height + 4)
        let img = NSImage(size: size, flipped: false) { _ in
            info.draw(in: NSRect(x: 0, y: 0, width: info.size.width, height: info.size.height))
            // Punch a gap around the sparkle so it reads as a separate badge.
            let sr = NSRect(x: size.width - spark.size.width, y: size.height - spark.size.height,
                            width: spark.size.width, height: spark.size.height)
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: sr.insetBy(dx: -1.5, dy: -1.5)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            spark.draw(in: sr)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Identify"
        return img
    }

    private func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        Self.button(symbol, tip, target: self, action: action)
    }

    static func button(_ symbol: String, _ tip: String, target: AnyObject, action: Selector) -> NSButton {
        let image = (NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: tip)!)
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))!
        let b = NSButton(image: image, target: target, action: action)
        b.isBordered = false
        b.refusesFirstResponder = true
        b.contentTintColor = .white
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        b.heightAnchor.constraint(equalToConstant: 30).isActive = true
        return b
    }

    private func separator() -> NSView {
        let v = NSBox()
        v.boxType = .custom
        v.borderWidth = 0
        v.fillColor = NSColor.white.withAlphaComponent(0.2)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return v
    }

    @objc private func gridTapped() { onGrid?() }
    @objc private func previousTapped() { onPrevious?() }
    @objc private func nextTapped() { onNext?() }
    @objc private func trashTapped() { onTrash?() }
    @objc private func fullScreenTapped() { onFullScreen?() }
    @objc private func lookUpTapped() { onLookUp?() }

    // Clicks on the bar background must not reach the viewer (double-click toggles full screen).
    override func mouseDown(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
}
