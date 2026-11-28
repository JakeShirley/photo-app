import AppKit
import Vision
import VisionKit

/// Something found in the photo. `rect` is normalized with a bottom-left origin (Vision convention).
struct Detection {
    let rect: CGRect
    let label: String
    let confidence: Float
}

struct LookUpResult {
    let objects: [Detection]
    let scene: [(String, Float)]
}

/// Small panel listing what was recognized in the photo.
final class LookUpPanel: NSVisualEffectView {
    private let stack = NSStackView()
    private let spinner = NSProgressIndicator()
    private let content = NSStackView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let appleToggle = NSButton(checkboxWithTitle: "Apple Visual Look Up", target: nil, action: nil)
    private let appleNote = NSTextField(wrappingLabelWithString: "Off: everything stays on this Mac. On: info about the photo is sent to Apple for species, landmark and plant identification.")
    private static let innerWidth: CGFloat = 216
    var onAppleToggle: ((Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .vibrantDark)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        let title = NSTextField(labelWithString: "Identify")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .white
        let badge = NSTextField(labelWithString: LookUpController.useApple ? "On-device + Apple" : "On-device")
        badge.font = .systemFont(ofSize: 10, weight: .medium)
        badge.textColor = NSColor.white.withAlphaComponent(0.5)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let header = NSStackView(views: [title, badge, NSView(), spinner])
        header.orientation = .horizontal

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 4

        hint.font = .systemFont(ofSize: 11)
        hint.textColor = NSColor.white.withAlphaComponent(0.6)

        appleToggle.target = self
        appleToggle.action = #selector(appleToggled)
        appleToggle.state = LookUpController.useApple ? .on : .off
        appleToggle.font = .systemFont(ofSize: 12)
        appleToggle.contentTintColor = .white
        appleToggle.attributedTitle = NSAttributedString(string: "Apple Visual Look Up", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12)])
        appleNote.font = .systemFont(ofSize: 10)
        appleNote.textColor = NSColor.white.withAlphaComponent(0.5)
        let divider = NSBox()
        divider.boxType = .separator
        self.badge = badge

        stack.setViews([header, content, hint, divider, appleToggle, appleNote], in: .top)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalToConstant: Self.innerWidth),
            content.widthAnchor.constraint(equalToConstant: Self.innerWidth),
            hint.widthAnchor.constraint(equalToConstant: Self.innerWidth),
            divider.widthAnchor.constraint(equalToConstant: Self.innerWidth),
            appleNote.widthAnchor.constraint(equalToConstant: Self.innerWidth),
        ])
    }

    private var badge: NSTextField?

    @objc private func appleToggled() {
        let on = appleToggle.state == .on
        badge?.stringValue = on ? "On-device + Apple" : "On-device"
        onAppleToggle?(on)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {}

    func showLoading() {
        spinner.startAnimation(nil)
        content.setViews([], in: .top)
        hint.stringValue = "Analyzing…"
        hint.isHidden = false
    }

    func show(_ result: LookUpResult, text: Bool, appleLookUp: Bool = false) {
        spinner.stopAnimation(nil)
        var views: [NSView] = []
        if !result.objects.isEmpty {
            views.append(sectionTitle("Objects"))
            views += result.objects.map { row($0.label, $0.confidence) }
        }
        if !result.scene.isEmpty {
            views.append(sectionTitle("Scene"))
            views += result.scene.map { row($0.0, $0.1) }
        }
        content.setViews(views, in: .top)
        var notes: [String] = []
        if appleLookUp { notes.append("Click the ✦ badge on the photo for Apple's identification.") }
        else if LookUpController.useApple { notes.append("Apple Visual Look Up found nothing to identify.") }
        if text { notes.append("Text in the photo can be selected and copied.") }
        if views.isEmpty && notes.isEmpty { notes.append("Nothing recognized.") }
        hint.stringValue = notes.joined(separator: "\n")
        hint.isHidden = hint.stringValue.isEmpty
    }

    private func sectionTitle(_ s: String) -> NSView {
        let t = NSTextField(labelWithString: s.uppercased())
        t.font = .systemFont(ofSize: 10, weight: .semibold)
        t.textColor = NSColor.white.withAlphaComponent(0.5)
        return t
    }

    private func row(_ label: String, _ confidence: Float) -> NSView {
        let name = NSTextField(labelWithString: label)
        name.font = .systemFont(ofSize: 12)
        name.textColor = .white
        name.lineBreakMode = .byTruncatingTail
        let pct = NSTextField(labelWithString: "\(Int((confidence * 100).rounded()))%")
        pct.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pct.textColor = NSColor.white.withAlphaComponent(0.6)
        pct.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = NSStackView(views: [name, NSView(), pct])
        line.orientation = .horizontal
        line.widthAnchor.constraint(equalToConstant: Self.innerWidth).isActive = true

        let track = NSView()
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        track.layer?.cornerRadius = 1.5
        let fill = CALayer()
        fill.backgroundColor = NSColor.controlAccentColor.cgColor
        fill.cornerRadius = 1.5
        fill.frame = CGRect(x: 0, y: 0, width: max(3, CGFloat(confidence) * Self.innerWidth), height: 3)
        track.layer?.addSublayer(fill)
        track.translatesAutoresizingMaskIntoConstraints = false
        track.heightAnchor.constraint(equalToConstant: 3).isActive = true
        track.widthAnchor.constraint(equalToConstant: Self.innerWidth).isActive = true

        let v = NSStackView(views: [line, track])
        v.orientation = .vertical
        v.alignment = .leading
        v.spacing = 3
        return v
    }
}

/// Fully on-device analysis of the shown photo: salient-object detection with per-object
/// classification, whole-image scene labels, people/animal detection, and VisionKit text
/// selection. Apple's Visual Look Up (which queries Apple's servers) is opt-in via `useApple`.
/// Its results are only shown in Apple's own popup; VisionKit exposes no API to read them.
@MainActor
final class LookUpController: NSObject, ImageAnalysisOverlayViewDelegate {
    let overlay = ImageAnalysisOverlayView()
    let panel = LookUpPanel()
    /// Container for detection boxes; add as a sublayer of the image layer so it tracks zoom/pan.
    let boxesLayer = CALayer()
    /// Normalized rect of the image within the overlay's bounds (top-left origin).
    var contentsRect: () -> CGRect = { CGRect(x: 0, y: 0, width: 1, height: 1) }

    private let analyzer = ImageAnalyzer()
    private var task: Task<Void, Never>?
    private weak var analyzedImage: CGImage?
    private var lastImage: CGImage?

    nonisolated static var useApple: Bool { UserDefaults.standard.bool(forKey: "appleVisualLookUp") }
    private var detections: [Detection] = []

    private(set) var isActive = false

    override init() {
        super.init()
        overlay.delegate = self
        updateInteractionTypes()
        panel.onAppleToggle = { [weak self] on in
            UserDefaults.standard.set(on, forKey: "appleVisualLookUp")
            guard let self else { return }
            self.updateInteractionTypes()
            if let img = self.lastImage {
                self.clear()
                self.analyze(img)
            }
        }
        overlay.isHidden = true
        panel.isHidden = true
        boxesLayer.isHidden = true
        boxesLayer.actions = ["sublayers": NSNull()]
    }

    private func updateInteractionTypes() {
        overlay.preferredInteractionTypes = Self.useApple ? [.textSelection, .dataDetectors, .visualLookUp] : [.textSelection, .dataDetectors]
    }

    func setActive(_ active: Bool) {
        isActive = active
        overlay.isHidden = !active
        panel.isHidden = !active
        boxesLayer.isHidden = !active
        if !active { clear() }
    }

    func clear() {
        task?.cancel()
        task = nil
        analyzedImage = nil
        lastImage = nil
        overlay.analysis = nil
        detections = []
        boxesLayer.sublayers = nil
        if isActive { panel.showLoading() }
    }

    func analyze(_ image: CGImage) {
        guard isActive, image !== analyzedImage else { return }
        clear()
        analyzedImage = image
        lastImage = image
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            async let vision = Self.runVision(image)
            var types: ImageAnalyzer.AnalysisTypes = [.text, .machineReadableCode]
            if Self.useApple { types.insert(.visualLookUp) }
            let config = ImageAnalyzer.Configuration(types)
            let analysis = try? await self.analyzer.analyze(image, orientation: .up, configuration: config)
            let result = await vision
            guard !Task.isCancelled, self.analyzedImage === image else { return }
            self.overlay.analysis = analysis
            self.overlay.setContentsRectNeedsUpdate()
            self.detections = result.objects
            self.rebuildBoxes()
            self.panel.show(result, text: analysis?.hasResults(for: .text) ?? false,
                            appleLookUp: Self.useApple && (analysis?.hasResults(for: .visualLookUp) ?? false))
        }
    }

    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect { contentsRect() }

    // MARK: Boxes

    private func rebuildBoxes() {
        boxesLayer.sublayers = detections.map { d in
            let box = CAShapeLayer()
            box.fillColor = nil
            box.strokeColor = NSColor.white.cgColor
            box.lineWidth = 2
            box.shadowColor = NSColor.black.cgColor
            box.shadowOpacity = 0.6
            box.shadowRadius = 2
            box.shadowOffset = .zero

            let tag = CATextLayer()
            tag.string = "\(d.label)  \(Int((d.confidence * 100).rounded()))%"
            tag.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            tag.fontSize = 12
            tag.foregroundColor = NSColor.black.cgColor
            tag.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
            tag.cornerRadius = 5
            tag.alignmentMode = .center
            tag.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            box.addSublayer(tag)
            return box
        }
        layoutBoxes()
    }

    /// Positions boxes for the image layer's current bounds. Call inside the caller's transaction.
    func layoutBoxes() {
        let b = boxesLayer.superlayer?.bounds ?? .zero
        boxesLayer.frame = b
        for (d, box) in zip(detections, boxesLayer.sublayers ?? []) {
            guard let box = box as? CAShapeLayer, let tag = box.sublayers?.first as? CATextLayer else { continue }
            let r = CGRect(x: d.rect.minX * b.width, y: d.rect.minY * b.height,
                           width: d.rect.width * b.width, height: d.rect.height * b.height)
            box.frame = r
            box.path = CGPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerWidth: 8, cornerHeight: 8, transform: nil)
            let text = (tag.string as? String) ?? ""
            let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width + 14
            let h: CGFloat = 20
            // Above the box when there's room, otherwise just inside its top edge.
            let y = r.maxY + h + 4 <= b.maxY ? r.height + 4 : r.height - h - 4
            tag.frame = CGRect(x: 0, y: y, width: w, height: h)
        }
    }

    // MARK: Vision (background)

    nonisolated private static func runVision(_ image: CGImage) async -> LookUpResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: detect(image))
            }
        }
    }

    nonisolated static func detect(_ image: CGImage) -> LookUpResult {
        let scene = VNClassifyImageRequest()
        let salient = VNGenerateObjectnessBasedSaliencyImageRequest()
        let animals = VNRecognizeAnimalsRequest()
        let humans = VNDetectHumanRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([scene, salient, animals, humans])

        var objects: [Detection] = []
        for a in animals.results ?? [] {
            guard let top = a.labels.first else { continue }
            objects.append(Detection(rect: a.boundingBox, label: top.identifier, confidence: top.confidence))
        }
        for h in humans.results ?? [] where h.confidence > 0.5 {
            objects.append(Detection(rect: h.boundingBox, label: "Person", confidence: h.confidence))
        }
        let salientObjects = (salient.results?.first?.salientObjects ?? []).prefix(5)
        for o in salientObjects where !objects.contains(where: { iou($0.rect, o.boundingBox) > 0.4 }) {
            guard let crop = crop(image, o.boundingBox, pad: 0.15) else { continue }
            let req = VNClassifyImageRequest()
            try? VNImageRequestHandler(cgImage: crop).perform([req])
            if let best = leaves(req.results ?? [], minimum: 0.03).first {
                objects.append(Detection(rect: o.boundingBox, label: best.0, confidence: best.1))
            }
        }
        return LookUpResult(objects: objects, scene: Array(leaves(scene.results ?? [], minimum: 0.1).prefix(6)))
    }

    /// Vision reports ancestors ("animal", "bird") with the same confidence as the most specific
    /// label ("hummingbird") but exposes no hierarchy, so ties are resolved by how generic a label is.
    nonisolated private static let topLevel: Set<String> = [
        "animal", "structure", "plant", "outdoor", "indoor", "people", "material", "liquid", "sky", "land",
        "food", "vehicle", "clothing", "art", "decoration", "furniture", "machine", "tool", "sport",
        "document", "container", "conveyance", "consumable", "recreation", "games", "music", "textile",
    ]
    nonisolated private static let intermediate: Set<String> = [
        "mammal", "bird", "canine", "feline", "fish", "insect", "reptile", "amphibian", "rodent", "ungulates",
        "dog", "cat", "tree", "flower", "foliage", "fruit", "vegetable", "water", "water_body", "wood_natural",
        "wood_processed", "rocks", "grass", "building", "housewares", "footwear", "aircraft", "boat",
        "motor_vehicle", "car", "drink", "dessert", "baked_goods", "meat", "seafood", "invertebrate",
    ]

    nonisolated private static func specificity(_ id: String) -> Int {
        topLevel.contains(id) ? 0 : intermediate.contains(id) ? 1 : 2
    }

    /// Most specific label of each confidence tier, highest confidence first.
    nonisolated private static func leaves(_ results: [VNClassificationObservation], minimum: Float) -> [(String, Float)] {
        let sorted = results.filter { $0.confidence >= minimum }.sorted { $0.confidence > $1.confidence }
        var groups: [[VNClassificationObservation]] = []
        for o in sorted {
            if let last = groups.last?.first, abs(last.confidence - o.confidence) <= 0.002 {
                groups[groups.count - 1].append(o)
            } else {
                groups.append([o])
            }
        }
        return groups.compactMap { group in
            group.max { (specificity($0.identifier), $0.identifier.count) < (specificity($1.identifier), $1.identifier.count) }
                .map { (pretty($0.identifier), $0.confidence) }
        }
    }

    nonisolated private static func crop(_ image: CGImage, _ box: CGRect, pad: CGFloat) -> CGImage? {
        let r = box.insetBy(dx: -box.width * pad, dy: -box.height * pad)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return image.cropping(to: CGRect(x: r.minX * w, y: (1 - r.maxY) * h, width: r.width * w, height: r.height * h).integral)
    }

    nonisolated private static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let inter = i.width * i.height
        return inter / (a.width * a.height + b.width * b.height - inter)
    }

    nonisolated private static func pretty(_ id: String) -> String {
        let s = id.replacingOccurrences(of: "_", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}
