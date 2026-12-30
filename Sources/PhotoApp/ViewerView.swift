import AppKit
import AVKit

/// Photo and video viewer. Shows the cached photo thumbnail instantly, then the screen-sized decode,
/// and prefetches neighbours in the direction of travel.
final class ViewerView: NSView, NSMenuItemValidation {
    var model: PhotoModel!
    var onClose: (() -> Void)?
    var onTrash: ((Int) -> Void)?
    var onIndexChange: ((Int) -> Void)?

    private(set) var index = 0
    private(set) var currentURL: URL?
    var isVideo: Bool { currentURL.map(PhotoScanner.isVideo) ?? false }
    private var direction = 1
    private var shownIsFinal = false
    private var showInfo = true
    private var scrollAccumulator: CGFloat = 0
    private var scrollConsumed = false
    private var hideTimer: Timer?

    // Zoom state. `zoom` is relative to aspect-fit (1 = fit); `imageCenter` is in view coordinates.
    private var zoom: CGFloat = 1
    private var imageCenter: CGPoint?
    private var originalLongSide: CGFloat = 0
    private var showingFullRes = false
    private var isPanning = false

    private let imageLayer = CALayer()
    private let playerView = AVPlayerView()
    private let slowMotion = SlowMotionEditor()
    private var videoStatus: NSKeyValueObservation?
    private let hud = ViewerHUD()
    private lazy var hudTop = hud.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 16)
    private lazy var hudBottom = hud.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)
    private let lookUp = LookUpController()
    private let gemini = GeminiLookUp()
    private let toast = NSTextField(labelWithString: "")
    private var toastTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        imageLayer.contentsGravity = .resize
        imageLayer.actions = ["contents": NSNull()]
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)

        playerView.frame = bounds
        playerView.autoresizingMask = [.width, .height]
        playerView.showsFullScreenToggleButton = false
        playerView.speeds = AVPlaybackSpeed.systemDefaultSpeeds + [
            AVPlaybackSpeed(rate: 0.25, localizedName: "0.25×"),
            AVPlaybackSpeed(rate: 0.125, localizedName: "0.125×"),
        ]
        playerView.isHidden = true
        addSubview(playerView)
        slowMotion.view.translatesAutoresizingMaskIntoConstraints = false
        slowMotion.onPlayPause = { [weak self] in self?.togglePlayback() }
        addSubview(slowMotion.view)

        lookUp.overlay.frame = bounds
        lookUp.overlay.autoresizingMask = [.width, .height]
        addSubview(lookUp.overlay)
        gemini.overlay.frame = bounds
        gemini.overlay.autoresizingMask = [.width, .height]
        addSubview(gemini.overlay)
        gemini.onStatus = { [weak self] message in
            guard let self else { return }
            if let message { self.flash(message, sticky: message.hasSuffix("…")) } else { self.hideToast() }
        }
        lookUp.contentsRect = { [weak self] in
            guard let self, self.bounds.width > 0, self.bounds.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
            let f = self.imageLayer.frame, b = self.bounds
            return CGRect(x: f.minX / b.width, y: (b.height - f.maxY) / b.height, width: f.width / b.width, height: f.height / b.height)
        }

        hud.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hud)
        toast.font = .systemFont(ofSize: 13, weight: .medium)
        toast.textColor = .white
        toast.wantsLayer = true
        toast.drawsBackground = true
        toast.backgroundColor = NSColor.black.withAlphaComponent(0.6)
        toast.alignment = .center
        toast.alphaValue = 0
        toast.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toast)
        NSLayoutConstraint.activate([
            slowMotion.view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            slowMotion.view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            slowMotion.view.heightAnchor.constraint(equalToConstant: 52),
            slowMotion.view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            hud.centerXAnchor.constraint(equalTo: centerXAnchor),
            hudBottom,
            toast.centerXAnchor.constraint(equalTo: centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -78),
        ])
        lookUp.onResult = { [weak self] found in
            if !found { self?.flash("Nothing to look up in this photo") }
        }
        hud.onLookUp = { [weak self] in self?.toggleLookUp() }
        hud.onGrid = { [weak self] in self?.onClose?() }
        hud.onPrevious = { [weak self] in self?.previous() }
        hud.onNext = { [weak self] in self?.next() }
        hud.onTrash = { [weak self] in guard let self else { return }; self.onTrash?(self.index) }
        hud.onFullScreen = { [weak self] in self?.window?.toggleFullScreen(nil) }
    }

    override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            if isHidden {
                stopVideo()
                stopIdentify()
                currentURL = nil
                ImageLoader.shared.cancelFullResolution()
            } else {
                revealHUD()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if !isHidden && !isVideo { show(index) }
    }

    override func layout() {
        super.layout()
        applyGeometry(animated: false)
        hud.setFullScreen(window?.styleMask.contains(.fullScreen) == true)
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
        index = max(0, min(newIndex, model.photos.count - 1))
        let url = model.photos[index]
        let changed = currentURL != url
        if changed {
            if let previous = currentURL { ImageLoader.shared.dropCallbacks(for: previous) }
            stopIdentify()
            currentURL = url
        }
        let px = displayPixels
        if isVideo {
            if changed { playVideo(url) }
        } else {
            stopVideo()
            showPhoto(url, maxPixels: px)
        }
        updateInfo()
        hud.favoriteButton.update(for: url, isFavorite: model.isFavorite(url))
        prefetch(px)
        onIndexChange?(index)
    }

    private func showPhoto(_ url: URL, maxPixels px: Int) {
        resetZoom(for: url)
        if let img = ImageLoader.shared.cachedDisplay(url, maxPixels: px) {
            setImage(img, final: true)
        } else {
            shownIsFinal = false
            imageLayer.contents = ImageLoader.shared.cachedThumbnail(url)
            applyGeometry(animated: false)
            ImageLoader.shared.display(url, maxPixels: px, urgent: true) { [weak self] img, final in
                guard let self, self.currentURL == url else { return }
                if final || !self.shownIsFinal { self.setImage(img, final: final) }
            }
        }
    }

    // MARK: Video

    private func playVideo(_ url: URL) {
        resetZoom(for: nil)
        imageLayer.contents = nil
        shownIsFinal = false
        // Keep navigation clear of the native video transport controls.
        hudBottom.isActive = false
        hudTop.isActive = true
        playerView.isHidden = false
        let item = AVPlayerItem(url: url)
        let rate = model.playbackRate(for: url)
        playerView.controlsStyle = .inline
        if rate < 1 { item.audioTimePitchAlgorithm = .varispeed }
        let player = playerView.player ?? AVPlayer()
        playerView.player = player
        videoStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.async {
                guard let self, self.playerView.player?.currentItem === item else { return }
                self.flash(item.error?.localizedDescription ?? "Couldn't play this video", sticky: true)
            }
        }
        player.defaultRate = 1
        player.replaceCurrentItem(with: item)
        slowMotion.attach(to: playerView, url: url, rate: rate)
        player.play()
        revealHUD()
    }

    private func stopVideo() {
        guard let player = playerView.player else { return }
        slowMotion.detach()
        videoStatus = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerView.player = nil
        playerView.isHidden = true
        hudTop.isActive = false
        hudBottom.isActive = true
    }

    private func togglePlayback() {
        guard let player = playerView.player, let item = player.currentItem else { return }
        if player.timeControlStatus == .paused {
            if item.currentTime().seconds >= item.duration.seconds { player.seek(to: .zero) }
            player.play()
        } else {
            player.pause()
        }
        slowMotion.updatePlayback()
    }

    // MARK: Photos

    func favoriteChanged() {
        guard let url = currentURL else { return }
        hud.favoriteButton.update(for: url, isFavorite: model.isFavorite(url))
        revealHUD()
    }

    private func setImage(_ img: CGImage, final: Bool) {
        guard !showingFullRes else { return }
        imageLayer.contents = img
        shownIsFinal = final
        applyGeometry(animated: false)
        if final {
            lookUp.analyze(img)
            if let url = currentURL { gemini.analyze(img, url: url) }
        }
    }

    // MARK: Look Up

    private func flash(_ message: String, sticky: Bool = false) {
        toast.stringValue = "  \(message)  "
        toast.layer?.cornerRadius = 6
        toast.alphaValue = 1
        toastTimer?.invalidate()
        guard !sticky else { return }
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            self?.hideToast()
        }
    }

    private func hideToast() {
        toastTimer?.invalidate()
        guard toast.alphaValue > 0 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.4; toast.animator().alphaValue = 0 }
    }

    private var identifyActive: Bool { gemini.isActive || lookUp.isActive }

    /// Identify (current photo only) uses Gemini when an API key is set; without one it asks for a key and,
    /// if declined, falls back to Apple Visual Look Up.
    func toggleLookUp() {
        guard !isVideo else { return }
        if identifyActive { stopIdentify(); return }
        if GeminiKey.value != nil {
            activate(gemini: true)
        } else if let window {
            GeminiKey.prompt(in: window) { [weak self] saved in
                self?.activate(gemini: saved)
                self?.window?.makeFirstResponder(self)
            }
        }
    }

    /// Identify runs on demand for the current photo only; moving to another photo turns it off.
    private func stopIdentify() {
        gemini.setActive(false)
        lookUp.setActive(false)
        hideToast()
        hud.setLookUpActive(false)
    }

    private func activate(gemini useGemini: Bool) {
        guard !isHidden, !isVideo else { return }
        hud.setLookUpActive(true)
        guard shownIsFinal, let obj = imageLayer.contents else {
            useGemini ? gemini.setActive(true) : lookUp.setActive(true)
            return
        }
        let img = obj as! CGImage
        if useGemini {
            gemini.setActive(true)
            if let url = currentURL { gemini.analyze(img, url: url) }
        } else {
            lookUp.setActive(true)
            lookUp.analyze(img)
        }
    }

    // MARK: Zoom

    private var imageSize: CGSize? {
        guard let obj = imageLayer.contents else { return nil }
        let img = obj as! CGImage
        return CGSize(width: img.width, height: img.height)
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

    private var fitSize: CGSize {
        guard let s = imageSize, s.width > 0, s.height > 0 else { return bounds.size }
        let k = min(bounds.width / s.width, bounds.height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    /// Zoom factor (relative to fit) at which one image pixel maps to one screen pixel.
    private var actualSizeZoom: CGFloat {
        let fitLong = max(fitSize.width, fitSize.height) * backingScale
        guard originalLongSide > 0, fitLong > 0 else { return 1 }
        return originalLongSide / fitLong
    }

    private var minZoom: CGFloat { min(1, actualSizeZoom) }
    private var maxZoom: CGFloat { max(8, actualSizeZoom * 4) }
    var isZoomed: Bool { abs(zoom - 1) > 0.001 }

    private func resetZoom(for url: URL?) {
        zoom = 1
        imageCenter = nil
        showingFullRes = false
        ImageLoader.shared.cancelFullResolution()
        originalLongSide = CGFloat(url.flatMap(ImageLoader.originalLongSide) ?? 0)
    }

    func zoom(to newZoom: CGFloat, anchor: CGPoint? = nil, animated: Bool = false) {
        guard !isVideo else { return }
        let z = max(minZoom, min(maxZoom, newZoom))
        let anchor = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let c = imageCenter ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let k = z / zoom
        imageCenter = CGPoint(x: anchor.x + (c.x - anchor.x) * k, y: anchor.y + (c.y - anchor.y) * k)
        zoom = z
        applyGeometry(animated: animated)
        updateInfo()
        loadFullResolutionIfNeeded()
    }

    func zoomIn() { zoom(to: zoom * 1.5, animated: true) }
    func zoomOut() { zoom(to: zoom / 1.5, animated: true) }
    func zoomToFit() { zoom(to: 1, animated: true) }
    func zoomToActualSize() { zoom(to: actualSizeZoom, animated: true) }

    private func toggleZoom(at point: CGPoint) {
        if isZoomed { zoom(to: 1, animated: true) }
        else { zoom(to: actualSizeZoom > 1.2 ? actualSizeZoom : 2, anchor: point, animated: true) }
    }

    private func pan(dx: CGFloat, dy: CGFloat) {
        guard let c = imageCenter else { return }
        imageCenter = CGPoint(x: c.x + dx, y: c.y + dy)
        applyGeometry(animated: false)
    }

    /// Positions the image layer for the current zoom, keeping it covering the view when larger.
    private func applyGeometry(animated: Bool) {
        let fit = fitSize
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        var c = imageCenter ?? CGPoint(x: bounds.midX, y: bounds.midY)
        c.x = size.width <= bounds.width ? bounds.midX : min(bounds.minX + size.width / 2, max(bounds.maxX - size.width / 2, c.x))
        c.y = size.height <= bounds.height ? bounds.midY : min(bounds.minY + size.height / 2, max(bounds.maxY - size.height / 2, c.y))
        imageCenter = c
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.2)
        imageLayer.frame = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
        imageLayer.magnificationFilter = zoom > actualSizeZoom * 2 ? .nearest : .linear
        if lookUp.isActive { lookUp.overlay.setContentsRectNeedsUpdate() }
        if gemini.isActive { gemini.layout(imageFrame: imageLayer.frame) }
        CATransaction.commit()
    }

    private func loadFullResolutionIfNeeded() {
        guard !showingFullRes, let url = currentURL, let shown = imageSize else { return }
        let neededLong = max(fitSize.width, fitSize.height) * zoom * backingScale
        guard neededLong > max(shown.width, shown.height) * 1.05 else { return }
        ImageLoader.shared.fullResolution(url) { [weak self] img in
            guard let self, self.currentURL == url else { return }
            self.showingFullRes = true
            self.shownIsFinal = true
            self.imageLayer.contents = img
        }
    }

    private func prefetch(_ px: Int) {
        let neighbours = [1, 2, 3, 4, -1].map { index + $0 * direction }
            .filter { model.photos.indices.contains($0) }
            .map { model.photos[$0] }
            .filter(PhotoScanner.isPhoto)
        var keep = Set(neighbours)
        if let currentURL { keep.insert(currentURL) }
        ImageLoader.shared.cancelDisplayLoads(except: keep)
        for url in neighbours {
            ImageLoader.shared.display(url, maxPixels: px, urgent: false)
        }
    }

    private func updateInfo() {
        guard let url = currentURL else { return }
        let percent = isZoomed && originalLongSide > 0 ? Int((zoom / actualSizeZoom * 100).rounded()) : nil
        hud.update(name: url.lastPathComponent, index: index, count: model.photos.count, zoomPercent: percent, isVideo: isVideo)
    }

    func next() { direction = 1; if index < model.photos.count - 1 { show(index + 1) } else { NSSound.beep() } }
    func previous() { direction = -1; if index > 0 { show(index - 1) } else { NSSound.beep() } }

    /// Preserve playback and zoom when other files change in the folder.
    func modelUpdated() {
        if model.photos.isEmpty { onClose?(); return }
        if let currentURL, let i = model.index(of: currentURL) {
            index = i
            updateInfo()
        } else {
            show(min(index, model.photos.count - 1))
        }
    }

    /// Called by the owner after the model removed photos while the viewer is open.
    func modelChanged() {
        if model.photos.isEmpty { onClose?(); return }
        show(min(index, model.photos.count - 1))
    }

    // MARK: Input

    @objc func copy(_ sender: Any?) { copyPhoto(sender) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyPhoto(_:)) {
            menuItem.title = isVideo ? "Copy Video" : "Copy Photo"
        }
        return currentURL != nil
    }

    @objc func copyPhoto(_ sender: Any?) {
        guard !isHidden, let url = currentURL, PhotoPasteboardItem(url).write(to: .general) else {
            flash(isVideo ? "Couldn't copy the video" : "Couldn't copy the photo")
            return
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        switch event.keyCode {
        case 48 where slowMotion.isEditing:
            slowMotion.timeline.moveFocus(backwards: event.modifierFlags.contains(.shift))
        case 123, 126, 116: previous()          // left, up, page up
        case 124, 125, 121: next()               // right, down, page down
        case 49:                                 // space
            if isVideo {
                if !event.isARepeat { togglePlayback() }
            } else { next() }
        case 115: direction = 1; show(0)         // home
        case 119: direction = -1; show(model.photos.count - 1) // end
        case 51, 117: onTrash?(index)            // delete, forward delete
        case 53, 36, 76:                         // escape, return, enter
            if slowMotion.isEditing {
                if event.keyCode == 53 { slowMotion.cancelEditing() } else { slowMotion.finishEditing() }
            } else if event.keyCode == 53, isZoomed {
                zoomToFit()
            } else if event.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {
                window?.toggleFullScreen(nil)
            } else {
                onClose?()
            }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": window?.toggleFullScreen(nil)
            case "l": toggleLookUp()
            case "i": showInfo.toggle(); showInfo ? revealHUD() : setHUDVisible(false)
            default: super.keyDown(with: event)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if !event.modifierFlags.intersection([.command, .option]).isEmpty {
            let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 10
            zoom(to: zoom * exp(d * 0.01), anchor: loc)
            return
        }
        if isZoomed {
            let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            pan(dx: event.scrollingDeltaX * k, dy: -event.scrollingDeltaY * k)
            return
        }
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
        if event.clickCount == 2 {
            toggleZoom(at: convert(event.locationInWindow, from: nil))
        } else if isZoomed {
            isPanning = true
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning { pan(dx: event.deltaX, dy: -event.deltaY) }
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            NSCursor.pop()
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(to: zoom * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) { revealHUD() }

    /// Shows the controls, then fades them (and the cursor, in full screen) after a pause.
    private func revealHUD() {
        if showInfo { setHUDVisible(true) }
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            guard let self, !self.isHidden else { return }
            if self.hud.isHovered { self.revealHUD(); return }
            self.setHUDVisible(false)
            if self.window?.styleMask.contains(.fullScreen) == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private func setHUDVisible(_ visible: Bool) {
        let target: CGFloat = visible ? 1 : 0
        guard hud.alphaValue != target else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = visible ? 0.15 : 0.4
            hud.animator().alphaValue = target
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
}
