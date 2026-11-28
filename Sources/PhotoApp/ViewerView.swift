import AppKit

/// Single-photo viewer. Shows the cached thumbnail instantly, then the screen-sized decode,
/// and prefetches neighbours in the direction of travel.
final class ViewerView: NSView {
    var model: PhotoModel!
    var onClose: (() -> Void)?
    var onTrash: ((Int) -> Void)?
    var onIndexChange: ((Int) -> Void)?

    private(set) var index = 0
    private var direction = 1
    private var shownIsFinal = false
    private var showInfo = true
    private var scrollAccumulator: CGFloat = 0
    private var scrollConsumed = false
    private var hideCursorTimer: Timer?

    private let imageLayer = CALayer()
    private let infoLayer = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        let noAnim: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = noAnim
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)

        infoLayer.actions = noAnim.merging(["string": NSNull(), "opacity": NSNull()]) { $1 }
        infoLayer.fontSize = 13
        infoLayer.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        infoLayer.foregroundColor = NSColor.white.cgColor
        infoLayer.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        infoLayer.cornerRadius = 8
        infoLayer.alignmentMode = .center
        infoLayer.truncationMode = .middle
        layer?.addSublayer(infoLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        infoLayer.contentsScale = window?.backingScaleFactor ?? 2
        if !isHidden { show(index) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        layoutInfo()
        CATransaction.commit()
    }

    private func layoutInfo() {
        let text = (infoLayer.string as? String) ?? ""
        let width = min(bounds.width - 40, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width + 28)
        infoLayer.frame = NSRect(x: (bounds.width - width) / 2, y: 18, width: width, height: 26)
        infoLayer.opacity = showInfo ? 1 : 0
    }

    /// Max pixel dimension needed to fill this screen at native resolution.
    private var displayPixels: Int {
        let screen = window?.screen ?? NSScreen.main
        let size = screen?.frame.size ?? NSSize(width: 1920, height: 1080)
        let scale = screen?.backingScaleFactor ?? 2
        return Int(max(size.width, size.height) * scale)
    }

    // MARK: Navigation

    func show(_ newIndex: Int) {
        guard !model.photos.isEmpty else { onClose?(); return }
        let previous = index < model.photos.count ? model.photos[index] : nil
        index = max(0, min(newIndex, model.photos.count - 1))
        let url = model.photos[index]
        if let previous, previous != url { ImageLoader.shared.dropCallbacks(for: previous) }

        let px = displayPixels
        if let img = ImageLoader.shared.cachedDisplay(url, maxPixels: px) {
            setImage(img, final: true)
        } else {
            shownIsFinal = false
            imageLayer.contents = ImageLoader.shared.cachedThumbnail(url)
            ImageLoader.shared.display(url, maxPixels: px, urgent: true) { [weak self] img, final in
                guard let self, self.currentURL == url else { return }
                if final || !self.shownIsFinal { self.setImage(img, final: final) }
            }
        }
        updateInfo()
        prefetch(px)
        onIndexChange?(index)
    }

    var currentURL: URL? { index < model.photos.count ? model.photos[index] : nil }

    private func setImage(_ img: CGImage, final: Bool) {
        imageLayer.contents = img
        shownIsFinal = final
    }

    private func prefetch(_ px: Int) {
        let ahead = (1...4).map { index + $0 * direction }
        let behind = [index - direction]
        var keep: Set<URL> = []
        if let c = currentURL { keep.insert(c) }
        for i in ahead + behind where i >= 0 && i < model.photos.count {
            keep.insert(model.photos[i])
        }
        ImageLoader.shared.cancelDisplayLoads(except: keep)
        for i in ahead + behind where i >= 0 && i < model.photos.count {
            ImageLoader.shared.display(model.photos[i], maxPixels: px, urgent: false)
        }
    }

    private func updateInfo() {
        guard let url = currentURL else { return }
        infoLayer.string = "\(url.lastPathComponent)    \(index + 1) / \(model.photos.count)"
        layoutInfo()
    }

    func next() { direction = 1; if index < model.photos.count - 1 { show(index + 1) } else { NSSound.beep() } }
    func previous() { direction = -1; if index > 0 { show(index - 1) } else { NSSound.beep() } }

    /// Called by the owner after the model removed photos while the viewer is open.
    func modelChanged() {
        if model.photos.isEmpty { onClose?(); return }
        show(min(index, model.photos.count - 1))
    }

    // MARK: Input

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123, 126, 116: previous()          // left, up, page up
        case 124, 125, 49, 121: next()           // right, down, space, page down
        case 115: direction = 1; show(0)         // home
        case 119: direction = -1; show(model.photos.count - 1) // end
        case 51, 117: onTrash?(index)            // delete, forward delete
        case 53, 36, 76:                         // escape, return, enter
            if event.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {
                window?.toggleFullScreen(nil)
            } else {
                onClose?()
            }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": window?.toggleFullScreen(nil)
            case "i": showInfo.toggle(); layoutInfo()
            default: super.keyDown(with: event)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            if event.phase == .began || event.phase == .mayBegin {
                scrollAccumulator = 0
                scrollConsumed = false
            }
            if event.momentumPhase != [] { return }
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            scrollAccumulator += delta
            if !scrollConsumed && abs(scrollAccumulator) > 40 {
                scrollConsumed = true
                scrollAccumulator > 0 ? previous() : next()
            }
        } else {
            let d = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            if d > 0 { previous() } else if d < 0 { next() }
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.toggleFullScreen(nil) }
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.unhide()
        scheduleCursorHide()
    }

    private func scheduleCursorHide() {
        hideCursorTimer?.invalidate()
        hideCursorTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            guard let self, !self.isHidden, self.window?.styleMask.contains(.fullScreen) == true else { return }
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}
