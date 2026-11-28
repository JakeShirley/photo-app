import AppKit
import Security

// MARK: - API key (Keychain)

enum GeminiKey {
    private static let service = "com.jakeshirley.photoapp.gemini"
    private static let account = "api-key"

    static var value: String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return s?.isEmpty == false ? s : nil
    }

    static func set(_ key: String?) {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(base as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
        var add = base
        add[kSecValueData] = Data(key.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Asks for a key. Calls back with true if one was saved.
    @MainActor
    static func prompt(in window: NSWindow, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Gemini API Key"
        alert.informativeText = """
        Identify uses Google Gemini to name what's in your photos. Create a free key at \
        aistudio.google.com/apikey and paste it below. It's stored in your Keychain.

        A reduced copy of the photo is sent to Google only when you press Identify. \
        On Gemini's free tier, Google may use it to improve its products.
        """
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Paste API key"
        field.stringValue = value ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Get a Key…")
        if value != nil { alert.addButton(withTitle: "Remove Key") }
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            switch response {
            case .alertFirstButtonReturn:
                set(field.stringValue)
                completion(value != nil)
            case .alertThirdButtonReturn:
                NSWorkspace.shared.open(URL(string: "https://aistudio.google.com/apikey")!)
                completion(false)
            case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
                set(nil)
                completion(false)
            default:
                completion(false)
            }
        }
    }
}

// MARK: - Client

struct Identification: Decodable {
    let name: String
    let scientificName: String?
    let category: String?
    let description: String?
    /// [ymin, xmin, ymax, xmax] normalized to 0–1000, top-left origin.
    let box: [Double]

    enum CodingKeys: String, CodingKey {
        case name, category, description
        case scientificName = "scientific_name"
        case box = "box_2d"
    }

    /// Center in normalized image coordinates (top-left origin).
    var center: CGPoint? {
        guard box.count == 4 else { return nil }
        return CGPoint(x: (box[1] + box[3]) / 2000, y: (box[0] + box[2]) / 2000)
    }
}

enum GeminiError: LocalizedError {
    case http(Int, String)
    case empty

    var errorDescription: String? {
        switch self {
        case .http(429, _): return "Gemini rate limit reached — try again in a minute"
        case .http(500, _), .http(503, _): return "Gemini is overloaded right now — try again shortly"
        case .http(400, let m) where m.localizedCaseInsensitiveContains("API key"): return "Gemini rejected the API key"
        case .http(403, _): return "Gemini rejected the API key"
        case .http(let code, _): return "Gemini error \(code)"
        case .empty: return "Gemini returned no answer"
        }
    }
}

enum GeminiClient {
    /// Free-tier models, best first. Later ones are used when earlier ones are overloaded.
    static let models = ["gemini-4-hydrogen", "gemini-3.8-flash", "gemini-3.5-flash-lite"]
    static let maxPixels = 1536

    private static let prompt = """
    Identify the notable subjects in this photo as specifically as possible, like Google Lens. \
    For animals and plants give the exact species common name (e.g. "Red-tailed Hawk", not "bird" or "raptor") \
    and its scientific name. For landmarks, buildings, artworks, products or vehicles give the specific name or model. \
    Only include subjects that are clearly visible and worth identifying (at most 6); skip generic background like sky, grass or clouds. \
    If you're unsure of the exact species, give your best guess and say so in the description. \
    description: one or two short sentences with a useful fact or identifying features. \
    box_2d: [ymin, xmin, ymax, xmax] normalized to 0-1000.
    """

    private static let schema: [String: Any] = [
        "type": "ARRAY",
        "items": [
            "type": "OBJECT",
            "properties": [
                "name": ["type": "STRING"],
                "scientific_name": ["type": "STRING"],
                "category": ["type": "STRING", "enum": ["bird", "animal", "insect", "plant", "fungus", "landmark", "building", "art", "food", "vehicle", "product", "person", "other"]],
                "description": ["type": "STRING"],
                "box_2d": ["type": "ARRAY", "items": ["type": "NUMBER"]],
            ],
            "required": ["name", "category", "description", "box_2d"],
        ],
    ]

    /// Tries each model with a short backoff on transient errors (overload/rate limit).
    /// `onRetry` reports progress so the UI can say it's still working.
    static func identify(_ image: CGImage, key: String, onRetry: @escaping @MainActor (String) -> Void = { _ in }) async throws -> [Identification] {
        var lastError: Error = GeminiError.empty
        for (i, model) in models.enumerated() {
            for attempt in 0..<2 {
                do {
                    return try await identify(image, key: key, model: model)
                } catch GeminiError.http(let code, let body) where [429, 500, 503, 504].contains(code) {
                    lastError = GeminiError.http(code, body)
                    try Task.checkCancellation()
                    let next = attempt == 0 ? "retrying…" : (i + 1 < models.count ? "trying another model…" : "")
                    if !next.isEmpty { await onRetry("Gemini is busy, \(next)") }
                    if attempt == 0 { try await Task.sleep(nanoseconds: 1_500_000_000) }
                } catch GeminiError.http(404, let body) {
                    lastError = GeminiError.http(404, body)
                    break
                }
            }
        }
        throw lastError
    }

    static func identify(_ image: CGImage, key: String, model: String) async throws -> [Identification] {
        guard let jpeg = jpegData(image) else { throw GeminiError.empty }
        let body: [String: Any] = [
            "contents": [[
                "parts": [
                    ["inline_data": ["mime_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
                    ["text": prompt],
                ],
            ]],
            "generationConfig": ["responseMimeType": "application/json", "responseSchema": schema],
        ]
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw GeminiError.http(status, String(data: data, encoding: .utf8) ?? "") }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [Identification] {
        struct Part: Decodable { let text: String?; let thought: Bool? }
        struct Content: Decodable { let parts: [Part]? }
        struct Candidate: Decodable { let content: Content? }
        struct Response: Decodable { let candidates: [Candidate]? }
        let r = try JSONDecoder().decode(Response.self, from: data)
        let text = (r.candidates?.first?.content?.parts ?? [])
            .filter { $0.thought != true }
            .compactMap(\.text)
            .joined()
        guard let json = text.data(using: .utf8), !text.isEmpty else { throw GeminiError.empty }
        return try JSONDecoder().decode([Identification].self, from: json)
    }

    private static func jpegData(_ image: CGImage) -> Data? {
        let long = max(image.width, image.height)
        let scale = min(1, CGFloat(maxPixels) / CGFloat(long))
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: small)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}

// MARK: - Bubbles

/// Lens-style clickable bubble placed on an identified subject.
final class SubjectBubble: NSButton {
    let item: Identification

    init(_ item: Identification) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: 30, height: 30))
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 4
        layer?.shadowOffset = .zero
        layer?.masksToBounds = false
        image = NSImage(systemSymbolName: Self.symbol(for: item.category), accessibilityDescription: item.name)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        contentTintColor = .black
        imagePosition = .imageOnly
        toolTip = item.name
        setAccessibilityLabel(item.name)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    static func symbol(for category: String?) -> String {
        switch category {
        case "bird": return "bird.fill"
        case "animal": return "pawprint.fill"
        case "insect": return "ladybug.fill"
        case "plant": return "leaf.fill"
        case "fungus": return "leaf.fill"
        case "landmark", "building": return "building.columns.fill"
        case "art": return "paintpalette.fill"
        case "food": return "fork.knife"
        case "vehicle": return "car.fill"
        case "person": return "person.fill"
        default: return "sparkle"
        }
    }
}

/// Popover with the details for one subject.
final class SubjectDetailController: NSViewController {
    private let item: Identification

    init(_ item: Identification) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let icon = NSImageView(image: NSImage(systemSymbolName: SubjectBubble.symbol(for: item.category), accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))!)
        icon.contentTintColor = .secondaryLabelColor
        let name = NSTextField(wrappingLabelWithString: item.name)
        name.font = .systemFont(ofSize: 15, weight: .semibold)
        let header = NSStackView(views: [icon, name])
        header.alignment = .firstBaseline
        header.spacing = 6

        var views: [NSView] = [header]
        if let sci = item.scientificName, !sci.isEmpty, sci.caseInsensitiveCompare(item.name) != .orderedSame {
            let l = NSTextField(labelWithString: sci)
            l.font = NSFontManager.shared.convert(.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)
            l.textColor = .secondaryLabelColor
            views.append(l)
        }
        if let d = item.description, !d.isEmpty {
            let l = NSTextField(wrappingLabelWithString: d)
            l.font = .systemFont(ofSize: 12)
            views.append(l)
        }
        let search = NSButton(title: "Search the Web", target: self, action: #selector(searchWeb))
        search.bezelStyle = .rounded
        search.controlSize = .small
        let footer = NSTextField(labelWithString: "Identified by Gemini · may be inaccurate")
        footer.font = .systemFont(ofSize: 10)
        footer.textColor = .tertiaryLabelColor
        views += [search, footer]

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stack.setCustomSpacing(10, after: views[views.count - 3])
        for v in views where v is NSTextField { v.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true }
        name.widthAnchor.constraint(lessThanOrEqualToConstant: 256).isActive = true
        view = stack
    }

    @objc private func searchWeb() {
        let q = [item.name, item.scientificName].compactMap { $0 }.joined(separator: " ")
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        if let url = c.url { NSWorkspace.shared.open(url) }
    }
}

/// Transparent layer of bubbles over the viewer; only the bubbles receive clicks.
final class BubbleOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

// MARK: - Controller

@MainActor
final class GeminiLookUp {
    let overlay = BubbleOverlay()
    var onStatus: ((String?) -> Void)?

    private var cache: [URL: [Identification]] = [:]
    private var task: Task<Void, Never>?
    private var currentURL: URL?
    private var items: [Identification] = []
    private var bubbles: [SubjectBubble] = []
    private var imageFrame: CGRect = .zero
    private var popover: NSPopover?
    private weak var popoverAnchor: SubjectBubble?

    private(set) var isActive = false

    init() { overlay.isHidden = true }

    func setActive(_ active: Bool) {
        isActive = active
        overlay.isHidden = !active
        if !active { clear() }
    }

    func clear() {
        task?.cancel()
        task = nil
        currentURL = nil
        setItems([])
        popover?.close()
    }

    func evict(_ url: URL) { cache[url] = nil }

    func analyze(_ image: CGImage, url: URL) {
        guard isActive, url != currentURL else { return }
        clear()
        currentURL = url
        if let cached = cache[url] { show(cached); return }
        guard let key = GeminiKey.value else { return }
        onStatus?("Identifying…")
        task = Task { @MainActor [weak self] in
            do {
                let found = try await GeminiClient.identify(image, key: key) { [weak self] msg in
                    guard let self, self.currentURL == url else { return }
                    self.onStatus?(msg)
                }
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                self.cache[url] = found
                self.show(found)
            } catch {
                guard let self, !Task.isCancelled, self.currentURL == url else { return }
                self.onStatus?(error.localizedDescription)
            }
        }
    }

    private func show(_ found: [Identification]) {
        setItems(found)
        onStatus?(found.isEmpty ? "Nothing identified in this photo" : nil)
    }

    private func setItems(_ new: [Identification]) {
        bubbles.forEach { $0.removeFromSuperview() }
        items = new
        bubbles = new.map { item in
            let b = SubjectBubble(item)
            b.target = self
            b.action = #selector(bubbleClicked(_:))
            overlay.addSubview(b)
            return b
        }
        layout(imageFrame: imageFrame)
    }

    /// `frame` is the displayed image's rect in the overlay's coordinates (bottom-left origin).
    func layout(imageFrame frame: CGRect) {
        imageFrame = frame
        for b in bubbles {
            guard let c = b.item.center else { b.isHidden = true; continue }
            let p = CGPoint(x: frame.minX + c.x * frame.width, y: frame.maxY - c.y * frame.height)
            b.isHidden = !overlay.bounds.insetBy(dx: -10, dy: -10).contains(p)
            b.setFrameOrigin(CGPoint(x: p.x - 15, y: p.y - 15))
        }
        if let pop = popover, pop.isShown, let b = popoverAnchor, b.isHidden { pop.close() }
    }

    @objc private func bubbleClicked(_ sender: SubjectBubble) {
        popover?.close()
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = SubjectDetailController(sender.item)
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        popover = pop
        popoverAnchor = sender
    }
}
