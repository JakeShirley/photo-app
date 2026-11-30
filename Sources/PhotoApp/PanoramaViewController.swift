import AppKit

/// Panorama Stitching mode: lists the detected panorama sweeps in the open folder (plus any
/// photos that were selected on entry), lets the user drop frames, and stitches them.
final class PanoramaViewController: NSViewController {
    struct Sweep {
        /// Stable identity across re-detection: the sweep's first frame.
        var id: URL { frames[0] }
        let title: String
        let frames: [URL]
    }

    var model: PhotoModel!
    /// Asked to stitch `frames` (in shooting order); call the completion with the saved file, if any.
    var onStitch: ((_ frames: [URL], _ completion: @escaping (URL?) -> Void) -> Void)?
    /// Leave the mode, selecting `url` in the browser if given.
    var onDone: ((URL?) -> Void)?

    /// Photos the user selected before entering the mode, offered as an extra sweep.
    var manualFrames: [URL] = [] {
        didSet { reload() }
    }

    private var excluded: Set<URL> = []
    private var results: [URL: URL] = [:]
    private var stitching: URL?

    private let status = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")

    private var sweeps: [Sweep] {
        var list: [Sweep] = []
        if manualFrames.count >= 2 { list.append(Sweep(title: "Selected Photos", frames: manualFrames)) }
        for (i, frames) in model.panoramas.enumerated() where frames.count >= 2 && !manualFrames.contains(frames[0]) {
            list.append(Sweep(title: "Panorama \(i + 1)", frames: frames))
        }
        return list
    }

    override func loadView() {
        let root = KeyView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        root.onCancel = { [weak self] in self?.doneTapped() }

        let icon = NSImageView(image: NSImage(systemSymbolName: "pano", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .systemPurple
        let title = NSTextField(labelWithString: "Panorama Stitching")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let done = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        done.bezelStyle = .rounded
        let header = NSStackView(views: [icon, title, status, spacer, done])
        header.orientation = .horizontal
        header.spacing = 8
        header.setCustomSpacing(14, after: title)
        header.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        header.translatesAutoresizingMaskIntoConstraints = false

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        let scroll = NSScrollView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .underPageBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.preferredMaxLayoutWidth = 420
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(emptyLabel)

        root.addSubview(header)
        root.addSubview(separator)
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.topAnchor.constraint(equalTo: header.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.widthAnchor.constraint(equalToConstant: 420),
        ])
        view = root
    }

    /// Rebuilds the list from the model's current panoramas.
    func reload() {
        guard isViewLoaded, !view.isHidden else { return }
        let sweeps = self.sweeps
        let present = Set(model.photos)
        excluded.formIntersection(present)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for sweep in sweeps {
            let row = SweepRow(sweep: sweep, excluded: excluded, result: results[sweep.id].flatMap { present.contains($0) ? $0 : nil },
                               busy: stitching != nil, isStitching: stitching == sweep.id)
            row.onToggle = { [weak self] url in self?.toggle(url) }
            row.onStitch = { [weak self] in self?.stitch(sweep) }
            row.onReveal = { [weak self] url in self?.onDone?(url) }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }

        let n = sweeps.count - (manualFrames.count >= 2 ? 1 : 0)
        let detected = n == 0 ? "No panoramas found" : "\(n) panorama\(n == 1 ? "" : "s") found"
        status.stringValue = model.folder == nil ? "" : (model.isDetectingPanoramas ? "Looking for panoramas…" : detected)
        emptyLabel.isHidden = !sweeps.isEmpty
        emptyLabel.stringValue = model.folder == nil ? "Add a folder to look for panoramas"
            : model.isDetectingPanoramas ? "Looking for panoramas…"
            : "No panoramas found in this folder.\n\nTo stitch photos that weren't detected, select two or more in the browser and enter Panorama Stitching again."
    }

    func focus() { view.window?.makeFirstResponder(view) }

    private func toggle(_ url: URL) {
        if excluded.contains(url) { excluded.remove(url) } else { excluded.insert(url) }
        reload()
    }

    private func stitch(_ sweep: Sweep) {
        let frames = sweep.frames.filter { !excluded.contains($0) }
        guard stitching == nil, frames.count >= 2 else { NSSound.beep(); return }
        stitching = sweep.id
        reload()
        onStitch?(frames) { [weak self] url in
            guard let self else { return }
            self.stitching = nil
            if let url { self.results[sweep.id] = url }
            self.reload()
        }
    }

    @objc private func doneTapped() { onDone?(nil) }
}

/// Takes focus so Esc leaves the mode.
private final class KeyView: NSView {
    var onCancel: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One sweep: title, frame strip (click a frame to leave it out) and Stitch button.
private final class SweepRow: NSView {
    var onToggle: ((URL) -> Void)?
    var onStitch: (() -> Void)?
    var onReveal: ((URL) -> Void)?
    private let result: URL?

    init(sweep: PanoramaViewController.Sweep, excluded: Set<URL>, result: URL?, busy: Bool, isStitching: Bool) {
        self.result = result
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        translatesAutoresizingMaskIntoConstraints = false

        let included = sweep.frames.filter { !excluded.contains($0) }.count
        let title = NSTextField(labelWithString: sweep.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let detail = NSTextField(labelWithString: included == sweep.frames.count
            ? "\(sweep.frames.count) frames"
            : "\(included) of \(sweep.frames.count) frames")
        detail.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        var controls: [NSView] = [title, detail, spacer]
        if let result {
            let saved = NSButton(title: "Show \(result.lastPathComponent)", target: self, action: #selector(revealTapped))
            saved.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Saved")
            saved.contentTintColor = .systemGreen
            saved.imagePosition = .imageLeading
            saved.bezelStyle = .rounded
            saved.toolTip = "Return to the browser with the panorama selected"
            controls.append(saved)
        }
        if isStitching {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            controls.append(spinner)
        }
        let stitch = NSButton(title: result == nil ? "Stitch" : "Stitch Again", target: self, action: #selector(stitchTapped))
        stitch.bezelStyle = .rounded
        stitch.isEnabled = !busy && included >= 2
        controls.append(stitch)
        let top = NSStackView(views: controls)
        top.orientation = .horizontal
        top.spacing = 8

        let frames = NSStackView(views: sweep.frames.enumerated().map { i, url in
            let frame = FrameThumb(url: url, position: i + 1, included: !excluded.contains(url))
            frame.isEnabled = !busy
            frame.onClick = { [weak self] in self?.onToggle?(url) }
            return frame
        })
        frames.orientation = .horizontal
        frames.spacing = 6
        frames.translatesAutoresizingMaskIntoConstraints = false
        let strip = NSScrollView()
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(frames)
        strip.documentView = document
        strip.hasHorizontalScroller = true
        strip.autohidesScrollers = true
        strip.drawsBackground = false
        strip.horizontalScrollElasticity = .allowed
        strip.verticalScrollElasticity = .none

        let column = NSStackView(views: [top, strip])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            top.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
            strip.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
            strip.heightAnchor.constraint(equalToConstant: FrameThumb.side + 14),
            document.topAnchor.constraint(equalTo: strip.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: strip.contentView.leadingAnchor),
            frames.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            frames.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            frames.topAnchor.constraint(equalTo: document.topAnchor),
            frames.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func stitchTapped() { onStitch?() }
    @objc private func revealTapped() { if let result { onReveal?(result) } }
}

/// A frame thumbnail; click to include or leave it out of the stitch.
private final class FrameThumb: NSControl {
    static let side: CGFloat = 140

    var onClick: (() -> Void)?
    private let url: URL
    private let included: Bool
    private let imageLayer = CALayer()
    private var op: Operation?

    init(url: URL, position: Int, included: Bool) {
        self.url = url
        self.included = included
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.15).cgColor
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        imageLayer.frame = bounds
        imageLayer.opacity = included ? 1 : 0.3
        layer?.addSublayer(imageLayer)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
        ])

        let badge = NSTextField(labelWithString: "\(position)")
        badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        badge.textColor = .white
        badge.wantsLayer = true
        badge.layer?.backgroundColor = (included ? NSColor.systemPurple : NSColor.gray).withAlphaComponent(0.85).cgColor
        badge.layer?.cornerRadius = 4
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        var constraints = [
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            badge.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ]
        if !included {
            let mark = NSImageView(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Left out")!)
            mark.symbolConfiguration = .init(pointSize: 28, weight: .regular)
            mark.contentTintColor = .white
            mark.translatesAutoresizingMaskIntoConstraints = false
            addSubview(mark)
            constraints += [mark.centerXAnchor.constraint(equalTo: centerXAnchor), mark.centerYAnchor.constraint(equalTo: centerYAnchor)]
        }
        NSLayoutConstraint.activate(constraints)
        toolTip = "\(url.lastPathComponent) — click to \(included ? "leave this frame out" : "include this frame")"

        op = ImageLoader.shared.thumbnail(url) { [weak self] img in self?.imageLayer.contents = img }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { op?.cancel() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { onClick?() }
    }
}
