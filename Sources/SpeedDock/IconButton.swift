import AppKit

/// What every item in a panel has in common: a soft highlight on hover and press, a
/// click action, a right-click menu and the icon colour from Settings › General.
/// Works in non-activating panels (first click counts). `IconButton` draws a symbol
/// in it; `WidgetView` draws a widget's face.
class PanelButton: NSView {
    var onClick: (() -> Void)?
    var isActive = false { didSet { updateBackground() } }
    /// The module's colour, for the Colored style.
    var moduleColor: NSColor? { didSet { styleDidChange() } }

    private var hovering = false
    private var pressed = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false // a badge may stick out past the rounded corner
        applyIconColor()
        setAccessibilityRole(.button)
        NotificationCenter.default.addObserver(self, selector: #selector(prefsChanged),
                                               name: PanelPrefs.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func prefsChanged() {
        applyIconColor()
        styleDidChange()
    }

    /// The module style, the icon colour or light/dark mode changed: subclasses
    /// redraw in the new look.
    func styleDidChange() {}

    /// Applies Settings › General › Icon colour by drawing the button in Light or
    /// Dark mode, so the symbol, hover highlight and High Contrast plate all match.
    private func applyIconColor() {
        let forced = PanelPrefs.iconColor.appearance
        if appearance?.name != forced?.name { appearance = forced }
    }

    /// Opens a menu next to the button, towards the middle of the screen: above it
    /// beside a bottom Dock, to its side beside a Dock on the left or right.
    func popUp(_ menu: NSMenu) {
        let point = switch (window as? SidePanel)?.edge ?? .bottom {
        case .bottom: NSPoint(x: 0, y: bounds.height + 6)
        case .left: NSPoint(x: bounds.width + 6, y: bounds.height)
        case .right: NSPoint(x: -menu.size.width - 6, y: bounds.height)
        }
        menu.popUp(positioning: nil, at: point, in: self)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Debug only: a pretend pointer position (screen points) for testing hover
    /// without moving the real pointer.
    static var debugPointer: NSPoint?

    /// The button's own rectangle; `.inVisibleRect` would track the whole visible
    /// strip when the button sits in a scrolling panel (see `refreshHover`).
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    /// Re-checks whether the pointer is over the button. Scrolling moves buttons under
    /// a still pointer without any enter or exit events.
    func refreshHover() {
        guard let window else { return }
        let screenPoint = Self.debugPointer ?? NSEvent.mouseLocation
        let point = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        // Only the button's own rectangle, and only the part that isn't scrolled out
        // of sight. (`visibleRect` alone isn't enough: views don't clip to their
        // bounds, so inside a scroll view it covers the whole visible strip.)
        let inside = bounds.intersection(visibleRect).contains(point)
        if Self.debugPointer != nil { debugLog("hover check \(accessibilityLabel() ?? "?"): \(inside)") }
        guard inside != hovering else { return }
        hovering = inside
        if !inside { pressed = false }
        updateBackground()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateBackground() }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false; updateBackground() }
    override func mouseDown(with event: NSEvent) { pressed = true; updateBackground() }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateBackground()
        if inside { onClick?() }
    }

    /// Replaces the right-click menu (e.g. to open a popup instead).
    var onRightClick: (() -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        guard let onRightClick else { return super.rightMouseDown(with: event) }
        onRightClick()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    private func updateBackground() {
        let alpha: CGFloat = pressed ? 0.22 : (hovering || isActive ? 0.12 : 0)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
        styleDidChange()
    }
}

/// A Dock-style icon button for the side panels: an SF Symbol, plain or on a plate
/// in the module style, with an optional badge.
final class IconButton: PanelButton {
    /// A small counter in the top-right corner; hidden at 0.
    var badgeCount: Int {
        get { Int(badgeText ?? "") ?? 0 }
        set { badgeText = newValue > 0 ? (newValue > 99 ? "99+" : "\(newValue)") : nil }
    }
    /// Short text in the top-right badge (e.g. "45m"); nil hides it.
    var badgeText: String? { didSet { updateBadge() } }
    /// Colour of the symbol (e.g. the accent colour while a toggle is on). The
    /// Colored style draws every symbol white on the module's colour instead.
    var symbolTint: NSColor = .labelColor { didSet { applyStyle() } }

    private let imageView = StaticImageView()
    /// The coloured square (Colored) or solid plate (High Contrast) behind the symbol.
    private let plate = CAGradientLayer()
    private var symbolName: String?
    private var symbolLabel: String?
    private var showsCustomImage = false
    private let pointSize: CGFloat
    private var badge: (view: NSView, label: NSTextField)?

    init(symbol: String, accessibilityLabel: String, pointSize: CGFloat = 24) {
        self.pointSize = pointSize
        super.init(frame: .zero)
        plate.cornerCurve = .continuous
        layer?.insertSublayer(plate, at: 0)
        setSymbol(symbol, accessibilityLabel: accessibilityLabel)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = accessibilityLabel
        setAccessibilityLabel(accessibilityLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func styleDidChange() { applyStyle() }

    func setSymbol(_ symbol: String, accessibilityLabel: String? = nil) {
        symbolName = symbol
        symbolLabel = accessibilityLabel
        showsCustomImage = false
        applyStyle()
    }

    /// Shows a drawn image instead of a symbol (e.g. a progress ring).
    func setImage(_ image: NSImage) {
        showsCustomImage = true
        imageView.image = image
        applyStyle()
    }

    /// Applies Settings › General › Module style.
    private func applyStyle() {
        let style = PanelPrefs.moduleStyle
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if !showsCustomImage, let symbolName {
            let size = style == .colored ? pointSize * 0.78 : pointSize
            let config = NSImage.SymbolConfiguration(pointSize: size, weight: style == .highContrast ? .bold : .regular)
            imageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: symbolLabel)?
                .withSymbolConfiguration(config)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch style {
            case .simple:
                plate.isHidden = true
                // A fixed colour for White and Black: the glass adapts labelColor
                // to what's behind the panel, whatever the button's appearance.
                let fixed: NSColor? = switch PanelPrefs.iconColor {
                case .automatic: nil
                case .white: .white
                case .black: .black
                }
                imageView.contentTintColor = symbolTint == .labelColor ? (fixed ?? symbolTint) : symbolTint
            case .colored:
                let color = moduleColor ?? .systemGray
                plate.isHidden = false
                // Lighter at the top, like the icons in Settings (layer y runs upward).
                plate.colors = [color.cgColor, (color.blended(withFraction: 0.25, of: .white) ?? color).cgColor]
                plate.borderWidth = 0
                plate.cornerRadius = 10
                imageView.contentTintColor = .white
            case .highContrast:
                plate.isHidden = false
                let fill: NSColor = dark ? .black : .white
                plate.colors = [fill.cgColor, fill.cgColor]
                plate.borderWidth = 1.5
                plate.borderColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.55).cgColor
                plate.cornerRadius = 12
                imageView.contentTintColor = symbolTint == .labelColor ? (dark ? .white : .black) : symbolTint
            }
        }
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let side: CGFloat = PanelPrefs.moduleStyle == .colored ? 40 : 44
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        CATransaction.commit()
    }

    private func updateBadge() {
        guard let badgeText else {
            badge?.view.isHidden = true
            setAccessibilityValue(nil)
            return
        }
        let (view, label) = badge ?? makeBadge()
        label.stringValue = badgeText
        view.isHidden = false
        setAccessibilityValue(badgeText)
    }

    private func makeBadge() -> (NSView, NSTextField) {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        view.layer?.cornerRadius = 8
        view.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.required, for: .horizontal) // grow, never truncate
        view.addSubview(label)
        addSubview(view)
        // Sits in the button's top-right corner, above the symbol, and may stick out a
        // little past the button's edge so longer text ("45m") doesn't cover the symbol.
        NSLayoutConstraint.activate([
            view.heightAnchor.constraint(equalToConstant: 16),
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),
            view.topAnchor.constraint(equalTo: topAnchor, constant: 0),
            view.leadingAnchor.constraint(greaterThanOrEqualTo: centerXAnchor, constant: 2),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 2).withPriority(.defaultHigh),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5),
        ])
        badge = (view, label)
        return (view, label)
    }
}

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
