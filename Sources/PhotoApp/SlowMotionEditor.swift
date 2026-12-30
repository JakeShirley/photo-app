import AppKit
import AVKit

/// AVKit owns playback. Only the two-handle range editor needs a custom timeline.
@MainActor
final class SlowMotionEditor: NSObject {
    let view: NSView
    let timeline = SlowMotionTimeline(frame: .zero)
    var onPlayPause: (() -> Void)?
    var isEditing: Bool { !view.isHidden }

    private let playButton = NSButton()
    private let menu = NSMenu()
    private let toggle = NSMenuItem()
    private weak var playerView: AVPlayerView?
    private var player: AVPlayer?
    private var observer: Any?
    private var slowRate: Float = 1
    private var selections: [URL: Range<Double>] = [:]
    private var url: URL?
    private var previousSpeed: Float = 1
    private var wasEnabled = true
    private var resumeAfterDrag = false

    override init() {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 12)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 26
            glass.contentView = stack
            view = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .withinWindow
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 14
            effect.layer?.masksToBounds = true
            stack.frame = effect.bounds
            stack.autoresizingMask = [.width, .height]
            effect.addSubview(stack)
            view = effect
        }
        super.init()
        view.appearance = NSAppearance(named: .vibrantDark)
        view.isHidden = true
        playButton.imagePosition = .imageOnly
        playButton.isBordered = false
        playButton.target = self
        playButton.action = #selector(playPause)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEditing))
        let done = NSButton(title: "Done", target: self, action: #selector(finishEditing))
        done.bezelColor = .controlAccentColor
        for button in [playButton, cancel, done] { button.refusesFirstResponder = true }
        let title = NSTextField(labelWithString: "Slo-mo")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        for control in [playButton, title, timeline, cancel, done] { stack.addArrangedSubview(control) }
        playButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        timeline.heightAnchor.constraint(equalToConstant: 36).isActive = true
        timeline.setContentHuggingPriority(.init(1), for: .horizontal)
        timeline.onSeek = { [weak self] fraction in
            guard let player = self?.player, let duration = player.currentItem?.duration,
                  duration.isNumeric, duration.seconds > 0 else { return }
            player.seek(to: CMTimeMultiplyByFloat64(duration, multiplier: fraction), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        timeline.onTracking = { [weak self] tracking in self?.track(tracking) }

        toggle.title = "Play Slo-mo"
        toggle.action = #selector(toggleSlowMotion)
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(withTitle: "Edit Slo-mo…", action: #selector(beginEditing), keyEquivalent: "").target = self
    }

    deinit {
        if let observer { player?.removeTimeObserver(observer) }
    }

    func attach(to playerView: AVPlayerView, url: URL, rate: Float) {
        detach()
        guard rate < 1, let player = playerView.player else { return }
        self.playerView = playerView
        self.player = player
        self.url = url
        slowRate = rate
        timeline.range = selections[url] ?? SlowMotionTimeline.initialRange
        toggle.state = .on
        playerView.actionPopUpButtonMenu = menu
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePlayback() }
        }
    }

    func detach() {
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        playerView?.actionPopUpButtonMenu = nil
        playerView?.controlsStyle = .inline
        playerView = nil
        player = nil
        url = nil
        timeline.releaseFocus()
        view.isHidden = true
        timeline.resetTracking()
    }

    @objc private func playPause() { onPlayPause?() }

    @objc private func toggleSlowMotion() {
        toggle.state = toggle.state == .on ? .off : .on
        if toggle.state == .on { setSpeed(1) }
        updatePlayback()
    }

    @objc func beginEditing() {
        guard !isEditing, let player else { return }
        previousSpeed = player.defaultRate
        wasEnabled = toggle.state == .on
        toggle.state = .on
        playerView?.controlsStyle = .none
        view.isHidden = false
        setSpeed(1)
        updatePlayback()
    }

    @objc func finishEditing() {
        guard isEditing, let url else { return }
        selections[url] = timeline.range
        closeEditor()
    }

    @objc func cancelEditing() {
        guard isEditing, let url else { return }
        timeline.range = selections[url] ?? SlowMotionTimeline.initialRange
        toggle.state = wasEnabled ? .on : .off
        setSpeed(previousSpeed)
        closeEditor()
    }

    private func closeEditor() {
        if timeline.isTracking {
            timeline.resetTracking()
            track(false)
        }
        timeline.releaseFocus()
        view.isHidden = true
        playerView?.controlsStyle = .inline
        updatePlayback()
    }

    private func setSpeed(_ speed: Float) {
        guard let player, player.defaultRate != speed else { return }
        let playing = player.rate > 0
        player.defaultRate = speed
        if playing { player.play() }
    }

    private func track(_ tracking: Bool) {
        guard let player else { return }
        if tracking {
            resumeAfterDrag = player.rate > 0
            player.pause()
        } else if resumeAfterDrag {
            player.play()
        }
        updatePlayback()
    }

    func updatePlayback() {
        guard let player else { return }
        if isEditing {
            let title = player.rate > 0 ? "Pause" : "Play"
            if playButton.toolTip != title {
                playButton.image = NSImage(systemSymbolName: player.rate > 0 ? "pause.fill" : "play.fill", accessibilityDescription: title)
                playButton.toolTip = title
            }
        }
        guard let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
        let fraction = player.currentTime().seconds / duration
        guard fraction.isFinite else { return }
        if isEditing && !timeline.isTracking { timeline.progress = min(1, max(0, fraction)) }
        // Never unpause, or override an explicit speed selected in AVKit.
        guard player.defaultRate == 1, player.rate == 1 || player.rate == slowRate else { return }
        let rate: Float = toggle.state == .on && timeline.range.contains(fraction) ? slowRate : 1
        if player.rate != rate { player.rate = rate }
    }
}

final class SlowMotionTimeline: NSView {
    static let initialRange = 0.2..<0.8
    private enum Handle: String, CaseIterable {
        case start = "Slo-mo start"
        case end = "Slo-mo end"
        case playhead = "Playhead"
    }

    private final class Thumb: NSView, NSAccessibilitySlider {
        let handle: Handle
        private var timeline: SlowMotionTimeline? { superview as? SlowMotionTimeline }

        init(_ handle: Handle) {
            self.handle = handle
            super.init(frame: .zero)
            focusRingType = .exterior
            setAccessibilityElement(true)
            setAccessibilityRole(.slider)
            setAccessibilityMinValue(0)
            setAccessibilityMaxValue(100)
        }

        required init?(coder: NSCoder) { fatalError() }

        // The timeline handles overlapping hits and keeps tracking outside the thumb.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { true }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill() }

        override func keyDown(with event: NSEvent) {
            guard !event.modifierFlags.contains(.command) else { super.keyDown(with: event); return }
            switch event.keyCode {
            case 123, 125: adjust(-0.01)
            case 124, 126: adjust(0.01)
            case 48: timeline?.moveFocus(backwards: event.modifierFlags.contains(.shift))
            default: super.keyDown(with: event)
            }
        }

        override func accessibilityLabel() -> String? { handle.rawValue }
        override func accessibilityValue() -> Any? { timeline.map { ($0.position(of: handle) * 100).rounded() } }
        override func accessibilityPerformIncrement() -> Bool { adjust(0.01) }
        override func accessibilityPerformDecrement() -> Bool { adjust(-0.01) }

        @discardableResult
        private func adjust(_ delta: Double) -> Bool {
            guard let timeline, timeline.track.width > 0 else { return false }
            timeline.move(handle, to: timeline.position(of: handle) + delta)
            NSAccessibility.post(element: self, notification: .valueChanged)
            return true
        }
    }

    private let thumbs = Handle.allCases.map(Thumb.init)
    private weak var previousResponder: NSResponder?
    private var dragging: Handle?
    var isTracking: Bool { dragging != nil }
    var onSeek: ((Double) -> Void)?
    var onTracking: ((Bool) -> Void)?
    var range = initialRange { didSet { needsDisplay = true; needsLayout = true } }
    var progress = 0.0 { didSet { needsDisplay = true; needsLayout = true } }
    var track: NSRect { bounds.insetBy(dx: 10, dy: 11) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for thumb in thumbs { addSubview(thumb) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func position(of handle: Handle) -> Double {
        switch handle {
        case .start: return range.lowerBound
        case .end: return range.upperBound
        case .playhead: return progress
        }
    }

    private func markerRect(at x: CGFloat) -> NSRect {
        NSRect(x: x - 3, y: bounds.midY - 14, width: 6, height: 28)
    }

    override func layout() {
        super.layout()
        for thumb in thumbs {
            let x = track.minX + position(of: thumb.handle) * track.width
            thumb.frame = markerRect(at: x)
        }
    }

    func moveFocus(backwards: Bool) {
        guard let window else { return }
        let current = thumbs.firstIndex { window.firstResponder === $0 }
        if current == nil { previousResponder = window.firstResponder }
        let next = backwards ? (current ?? thumbs.count) - 1 : (current ?? -1) + 1
        if thumbs.indices.contains(next) { window.makeFirstResponder(thumbs[next]) }
        else { releaseFocus() }
    }

    func releaseFocus() {
        guard let window, thumbs.contains(where: { window.firstResponder === $0 }) else { return }
        window.makeFirstResponder(previousResponder)
        previousResponder = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let line = track
        let start = line.minX + range.lowerBound * line.width
        let end = line.minX + range.upperBound * line.width
        let playhead = line.minX + progress * line.width
        var x = line.minX
        while x <= line.maxX {
            let slow = x >= start && x < end
            (slow ? NSColor.systemYellow : NSColor.secondaryLabelColor).setFill()
            NSRect(x: x, y: line.minY, width: 1, height: line.height).fill()
            x += slow ? 10 : 4
        }
        NSColor.systemYellow.setFill()
        for x in [start, end] {
            let handle = markerRect(at: x)
            NSBezierPath(roundedRect: handle, xRadius: 3, yRadius: 3).fill()
        }
        NSColor.labelColor.setFill()
        NSRect(x: playhead - 1, y: bounds.midY - 13, width: 2, height: 26).fill()
        NSBezierPath(ovalIn: NSRect(x: playhead - 4, y: bounds.midY - 16, width: 8, height: 8)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 1, track.width > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let x = point.x - track.minX
        let left = abs(x - range.lowerBound * track.width)
        let right = abs(x - range.upperBound * track.width)
        let nearest = left < right ? Handle.start : .end
        let marker = markerRect(at: track.minX + position(of: nearest) * track.width)
        if marker.insetBy(dx: -6, dy: 0).contains(point) {
            dragging = nearest
        } else {
            dragging = .playhead
        }
        onTracking?(true)
        if dragging == .playhead { seek(to: x / track.width) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragging, track.width > 0 else { return }
        let x = convert(event.locationInWindow, from: nil).x
        move(dragging, to: (x - track.minX) / track.width)
    }

    private func move(_ handle: Handle, to position: Double) {
        let gap = min(0.1, 12 / track.width)
        switch handle {
        case .start:
            range = max(0, min(position, range.upperBound - gap))..<range.upperBound
            seek(to: range.lowerBound)
        case .end:
            range = range.lowerBound..<min(1, max(position, range.lowerBound + gap))
            seek(to: range.upperBound)
        case .playhead:
            seek(to: position)
        }
    }

    private func seek(to fraction: Double) {
        progress = min(1, max(0, fraction))
        onSeek?(progress)
    }

    func resetTracking() { dragging = nil }

    override func mouseUp(with event: NSEvent) {
        guard dragging != nil else { return }
        resetTracking()
        onTracking?(false)
    }
}
