import AppKit

/// Gradient "AI" pill button with a sparkles icon, a periodic shimmer, and a glow when active.
final class SparkleButton: NSButton {
    private let gradient = CAGradientLayer()
    private let shimmer = CAGradientLayer()
    private let glow = CALayer()

    var isActive = false {
        didSet { updateActive() }
    }

    init(title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        refusesFirstResponder = true
        wantsLayer = true
        imagePosition = .imageLeading
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(.init(paletteColors: [.white, NSColor.white.withAlphaComponent(0.75)]))
        image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: title)?.withSymbolConfiguration(config)
        attributedTitle = NSAttributedString(string: " " + title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
        ])
        setAccessibilityLabel(title)

        gradient.colors = [
            NSColor(red: 0.45, green: 0.30, blue: 1.00, alpha: 1).cgColor,
            NSColor(red: 0.85, green: 0.30, blue: 0.85, alpha: 1).cgColor,
            NSColor(red: 1.00, green: 0.50, blue: 0.35, alpha: 1).cgColor,
        ]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.cornerRadius = 8
        gradient.masksToBounds = true

        shimmer.colors = [NSColor.clear.cgColor, NSColor.white.withAlphaComponent(0.45).cgColor, NSColor.clear.cgColor]
        shimmer.locations = [0, 0.5, 1]
        shimmer.startPoint = CGPoint(x: 0, y: 0.3)
        shimmer.endPoint = CGPoint(x: 1, y: 0.7)
        gradient.addSublayer(shimmer)

        glow.backgroundColor = NSColor(red: 0.8, green: 0.35, blue: 1, alpha: 1).cgColor
        glow.cornerRadius = 8
        glow.shadowColor = NSColor(red: 0.85, green: 0.4, blue: 1, alpha: 1).cgColor
        glow.shadowOffset = .zero
        glow.shadowRadius = 10
        glow.shadowOpacity = 0

        layer?.masksToBounds = false
        layer?.insertSublayer(glow, at: 0)
        layer?.insertSublayer(gradient, above: glow)
        startShimmer()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        glow.frame = bounds
        shimmer.frame = CGRect(x: -bounds.width, y: 0, width: bounds.width, height: bounds.height)
        CATransaction.commit()
        startShimmer()
    }

    private func startShimmer() {
        guard bounds.width > 0 else { return }
        shimmer.removeAnimation(forKey: "shimmer")
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -bounds.width / 2
        move.toValue = bounds.width * 1.5
        move.duration = 1.1
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let group = CAAnimationGroup()
        group.animations = [move]
        group.duration = isActive ? 1.6 : 4
        group.repeatCount = .infinity
        shimmer.add(group, forKey: "shimmer")
    }

    private func updateActive() {
        glow.removeAllAnimations()
        if isActive {
            let pulse = CABasicAnimation(keyPath: "shadowOpacity")
            pulse.fromValue = 0.5
            pulse.toValue = 1
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            glow.shadowOpacity = 0.8
            glow.add(pulse, forKey: "pulse")
        } else {
            glow.shadowOpacity = 0
        }
        startShimmer()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
