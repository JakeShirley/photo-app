import AppKit
import VisionKit

/// Apple Visual Look Up on the shown photo: places Apple's clickable ✦ bubble on recognized
/// subjects (animals, plants, landmarks, art…). Uses Apple's servers for identification.
@MainActor
final class LookUpController: NSObject, ImageAnalysisOverlayViewDelegate {
    let overlay = ImageAnalysisOverlayView()
    /// Normalized rect of the image within the overlay's bounds (top-left origin).
    var contentsRect: () -> CGRect = { CGRect(x: 0, y: 0, width: 1, height: 1) }
    /// Called when analysis finishes with whether anything can be looked up.
    var onResult: ((Bool) -> Void)?

    private let analyzer = ImageAnalyzer()
    private var task: Task<Void, Never>?
    private weak var analyzedImage: CGImage?

    private(set) var isActive = false

    override init() {
        super.init()
        overlay.delegate = self
        overlay.preferredInteractionTypes = .visualLookUp
        overlay.isHidden = true
    }

    func setActive(_ active: Bool) {
        isActive = active
        overlay.isHidden = !active
        if !active { clear() }
    }

    func clear() {
        task?.cancel()
        task = nil
        analyzedImage = nil
        overlay.analysis = nil
    }

    func analyze(_ image: CGImage) {
        guard isActive, image !== analyzedImage else { return }
        clear()
        analyzedImage = image
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let config = ImageAnalyzer.Configuration(.visualLookUp)
            let analysis = try? await self.analyzer.analyze(image, orientation: .up, configuration: config)
            guard !Task.isCancelled, self.analyzedImage === image else { return }
            self.overlay.analysis = analysis
            self.overlay.setContentsRectNeedsUpdate()
            self.onResult?(analysis?.hasResults(for: .visualLookUp) ?? false)
        }
    }

    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect { contentsRect() }
}
