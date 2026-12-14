import AppKit

// In the code, a widget is a module that draws its own face (`WidgetView`) instead
// of showing a symbol, like CPU & Memory. To the user it's just a module: it's on
// or off in Settings › Modules, has a place in a panel and a rank in Priority, and
// only exists while it's on and has room.
//
// What drawing its own face brings:
// - it can come in more than one size, one to three icons long (`ModuleID.sizes`);
// - the face (`WidgetView`) is drawn in the module style from Settings › General;
// - a ticker (`WidgetTicker`) updates it, and only runs while the face is on screen;
// - a popup with details when clicked, like the clipboard history.

/// The colours a widget draws with, for the module style in Settings › General.
struct WidgetPalette {
    /// Numbers and symbols.
    let text: NSColor
    /// Captions under or beside the numbers.
    let caption: NSColor
    /// The empty part of a ring or bar.
    let track: NSColor
    /// Drawn on the Colored style's coloured plate: fills are white there.
    let onPlate: Bool
    /// High Contrast: heavier type.
    let bold: Bool

    /// A fill for a level that's fine, getting high or too high.
    func fill(_ level: Level) -> NSColor {
        if onPlate { return .white }
        return switch level {
        case .normal: .controlAccentColor
        case .high: .systemOrange
        case .critical: .systemRed
        }
    }

    enum Level { case normal, high, critical }

    /// Fonts are looked up once and kept: making one on every redraw was a good part
    /// of a widget's drawing time.
    @MainActor
    func font(_ size: CGFloat, weight: NSFont.Weight = .semibold) -> NSFont {
        let weight = bold ? .bold : weight
        let key = "\(size)-\(weight.rawValue)"
        if let font = Self.fonts[key] { return font }
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        Self.fonts[key] = font
        return font
    }

    @MainActor private static var fonts: [String: NSFont] = [:]
}

/// A widget's face in a panel. It's as long as the widget's size and drawn in the
/// module style: plain on the glass (Simple), on a plate in the widget's colour
/// (Colored) or on a solid plate (High Contrast). Subclasses draw their content in
/// `drawContent(in:palette:)`, laid out along `isColumn`.
class WidgetView: PanelButton {
    /// Told when the face comes into view and goes out of it: its panel slid away
    /// with the Dock, a full-screen app covers it, the display went to sleep.
    var onVisibilityChange: ((Bool) -> Void)?
    private(set) var isOnScreen = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Beside a Dock on the left or right, widgets are columns: one icon wide and
    /// as tall as their size.
    var isColumn: Bool { bounds.height > bounds.width }

    /// The widget's size in icons, from its length.
    var size: Int {
        let length = isColumn ? bounds.height : bounds.width
        return max(1, Int(((length + ModuleRow.spacing) / (ModuleRow.buttonSize + ModuleRow.spacing)).rounded()))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func styleDidChange() { needsDisplay = true }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let style = PanelPrefs.moduleStyle
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let palette: WidgetPalette
        let content: NSRect
        switch style {
        case .simple:
            // A fixed colour for White and Black, like the icon buttons.
            let text: NSColor = switch PanelPrefs.iconColor {
            case .automatic: .labelColor
            case .white: .white
            case .black: .black
            }
            palette = WidgetPalette(text: text, caption: text.withAlphaComponent(0.6),
                                    track: text.withAlphaComponent(0.18), onPlate: false, bold: false)
            content = bounds.insetBy(dx: 6, dy: 6)
        case .colored:
            let color = moduleColor ?? .systemGray
            let plate = bounds.insetBy(dx: 8, dy: 8)
            let path = NSBezierPath(roundedRect: plate, xRadius: 10, yRadius: 10)
            NSGradient(starting: color.blended(withFraction: 0.25, of: .white) ?? color, ending: color)?
                .draw(in: path, angle: -90)
            palette = WidgetPalette(text: .white, caption: .white.withAlphaComponent(0.8),
                                    track: .white.withAlphaComponent(0.35), onPlate: true, bold: false)
            content = plate.insetBy(dx: 3, dy: 2)
        case .highContrast:
            let plate = bounds.insetBy(dx: 6.75, dy: 6.75)
            let path = NSBezierPath(roundedRect: plate, xRadius: 12, yRadius: 12)
            (dark ? NSColor.black : .white).setFill()
            path.fill()
            path.lineWidth = 1.5
            (dark ? NSColor.white : .black).withAlphaComponent(0.55).setStroke()
            path.stroke()
            let text: NSColor = dark ? .white : .black
            palette = WidgetPalette(text: text, caption: text.withAlphaComponent(0.75),
                                    track: text.withAlphaComponent(0.25), onPlate: false, bold: true)
            content = plate.insetBy(dx: 2, dy: 2)
        }
        drawContent(in: content, palette: palette)
    }

    /// Draws the widget's content inside `rect` (the face minus its padding).
    func drawContent(in rect: NSRect, palette: WidgetPalette) {}

    /// Splits `rect` into one cell per icon along the widget, merging cells for parts
    /// that are longer: `[2, 1]` gives a two-icon cell and a one-icon cell.
    func cells(_ rect: NSRect, lengths: [Int]) -> [NSRect] {
        let total = CGFloat(lengths.reduce(0, +))
        let along = isColumn ? rect.height : rect.width
        let unit = along / total
        var start: CGFloat = 0
        return lengths.map { length in
            defer { start += CGFloat(length) * unit }
            let extent = CGFloat(length) * unit
            // Columns run top to bottom.
            return isColumn
                ? NSRect(x: rect.minX, y: rect.maxY - start - extent, width: rect.width, height: extent)
                : NSRect(x: rect.minX + start, y: rect.minY, width: extent, height: rect.height)
        }
    }

    // MARK: Visibility

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(visibilityMayHaveChanged),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        // Not right away: a layout pass takes every view out of its panel and puts
        // it back, which shouldn't count as going away.
        DispatchQueue.main.async { [weak self] in self?.visibilityMayHaveChanged() }
    }

    @objc private func visibilityMayHaveChanged() {
        let visible = window?.occlusionState.contains(.visible) == true
        guard visible != isOnScreen else { return }
        isOnScreen = visible
        onVisibilityChange?(visible)
    }
}

/// Runs a widget's update every `interval` seconds, but only while its face is on
/// screen: nothing runs while the panel is out of view or the display sleeps. Back
/// in view, it updates at once, so the face never shows old numbers for long.
@MainActor
final class WidgetTicker {
    var interval: TimeInterval { didSet { if interval != oldValue { reschedule() } } }
    /// `resumed` is true for the update right after the face came back into view.
    private let tick: (_ resumed: Bool) -> Void
    private weak var face: WidgetView?
    private var timer: Timer?

    init(face: WidgetView, interval: TimeInterval, tick: @escaping (_ resumed: Bool) -> Void) {
        self.face = face
        self.interval = interval
        self.tick = tick
        face.onVisibilityChange = { [weak self] visible in
            guard let self else { return }
            debugLog("widget \(self.face?.accessibilityLabel() ?? "?") \(visible ? "in view, updating" : "out of view, paused")")
            if visible { tick(true) }
            reschedule()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        face?.onVisibilityChange = nil
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        guard face?.isOnScreen == true else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(false) }
        }
        // Lets macOS line the wake-up up with others instead of waking just for this.
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

/// Shapes widgets draw with.
@MainActor
enum WidgetDrawing {
    /// A ring filled clockwise from the top.
    static func ring(center: NSPoint, radius: CGFloat, fraction: Double?, width: CGFloat,
                     track: NSColor, fill: NSColor) {
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        path.lineWidth = width
        track.setStroke()
        path.stroke()
        guard let fraction, fraction > 0.005 else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                      endAngle: 90 - 360 * CGFloat(min(fraction, 1)), clockwise: true)
        arc.lineWidth = width
        arc.lineCapStyle = .round
        fill.setStroke()
        arc.stroke()
    }

    /// A rounded bar filled from the bottom (`vertical`) or from the left.
    static func bar(_ rect: NSRect, fraction: Double?, vertical: Bool, track: NSColor, fill: NSColor) {
        let radius = min(rect.width, rect.height) / 2
        track.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        guard let fraction, fraction > 0.005 else { return }
        var filled = rect
        if vertical {
            filled.size.height = max(rect.width, rect.height * CGFloat(min(fraction, 1)))
        } else {
            filled.size.width = max(rect.height, rect.width * CGFloat(min(fraction, 1)))
        }
        fill.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }

    /// A line chart of `values` (0–1), newest on the right, with the area under it
    /// shaded. `capacity` is how many values fill the width.
    static func graph(_ rect: NSRect, values: [Double], capacity: Int, line: NSColor, lineWidth: CGFloat = 1.5) {
        guard values.count > 1, capacity > 1 else { return }
        let step = rect.width / CGFloat(capacity - 1)
        let shown = values.suffix(capacity)
        let points = shown.enumerated().map { index, value in
            NSPoint(x: rect.maxX - CGFloat(shown.count - 1 - index) * step,
                    y: rect.minY + rect.height * CGFloat(min(max(value, 0), 1)))
        }
        let stroke = NSBezierPath()
        stroke.move(to: points[0])
        points.dropFirst().forEach(stroke.line(to:))
        let area = stroke.copy() as! NSBezierPath
        area.line(to: NSPoint(x: points[points.count - 1].x, y: rect.minY))
        area.line(to: NSPoint(x: points[0].x, y: rect.minY))
        area.close()
        line.withAlphaComponent(0.25).setFill()
        area.fill()
        stroke.lineWidth = lineWidth
        stroke.lineJoinStyle = .round
        line.setStroke()
        stroke.stroke()
    }

    /// Draws `text` centred on `point`.
    static func text(_ text: String, centeredAt point: NSPoint, font: NSFont, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), withAttributes: attributes)
    }

    /// The first text that fits `width`; the last one otherwise.
    static func first(_ texts: [String], fitting width: CGFloat, font: NSFont) -> String {
        texts.first { $0.size(withAttributes: [.font: font]).width <= width } ?? texts.last ?? ""
    }

    /// The palette's font at `size`, smaller if `text` doesn't fit `width`.
    static func fitted(_ text: String, size: CGFloat, width: CGFloat, palette: WidgetPalette,
                       weight: NSFont.Weight = .semibold) -> NSFont {
        var size = size
        var font = palette.font(size, weight: weight)
        while size > 7, text.size(withAttributes: [.font: font]).width > width {
            size -= 1
            font = palette.font(size, weight: weight)
        }
        return font
    }

    /// Symbols are looked up once and kept, like the palette's fonts: one per
    /// symbol, size, weight and colour.
    private static var symbols: [String: NSImage] = [:]

    /// A symbol in `color`, centred on `center`.
    static func symbol(_ name: String, center: NSPoint, pointSize: CGFloat, bold: Bool, color: NSColor) {
        let key = "\(name)-\(pointSize)-\(bold)-\(color)"
        let image: NSImage
        if let cached = symbols[key] {
            image = cached
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: bold ? .bold : .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return }
            symbols[key] = symbol
            image = symbol
        }
        image.draw(in: NSRect(x: (center.x - image.size.width / 2).rounded(),
                              y: (center.y - image.size.height / 2).rounded(),
                              width: image.size.width, height: image.size.height))
    }
}
