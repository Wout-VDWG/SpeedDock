import AppKit

/// A panel's row of module buttons and widgets. It starts next to the Dock and grows
/// outwards: sideways beside a bottom Dock, up or down from a Dock on the side.
/// It works out how many icons fit at the panel's current length (a widget takes
/// one to three); the app then loads only the modules that fit (the most important
/// first) and unloads the rest, so a module without room costs nothing until the
/// panel grows again.
@MainActor
final class ModuleRow {
    /// Size of a button, its inset from the panel's ends (the same as from its
    /// sides), and the gap between buttons.
    static let buttonSize: CGFloat = 56
    static let inset: CGFloat = 12
    static let spacing: CGFloat = 4

    /// The length of something `size` icons long: the icons and the gaps between
    /// them, so a widget takes exactly the room of that many buttons.
    static func length(size: Int) -> CGFloat {
        CGFloat(size) * buttonSize + CGFloat(max(size - 1, 0)) * spacing
    }

    /// Called when the number of buttons that fit changes.
    var onCapacityChange: (() -> Void)?

    private let side: PanelSide
    private let container: PanelContentView
    private let stack = NSStackView()
    private let scrollView = PanelScrollView()
    private let document = NSView()
    private var pins: [NSLayoutConstraint] = []
    /// Settings › General › Scroll in panels: every module is shown and you scroll to
    /// the ones that don't fit, instead of the lowest-priority ones hiding.
    var scrolls = false { didSet { if scrolls != oldValue { rehost() } } }
    /// A column (Dock on the left or right) instead of a row.
    var vertical = false {
        didSet {
            guard vertical != oldValue else { return }
            scrollView.vertical = vertical
            // A scroll position along the old direction means nothing now: start at
            // the Dock end.
            document.frame = .zero
            laidOutVisible = 0
            scrollView.contentView.scroll(to: .zero)
            rehost()
            fit(length: length(of: container.bounds.size))
        }
    }
    /// The visible length the scroll position was last laid out for: the position
    /// is read against it, since the panel may have changed size since.
    private var laidOutVisible: CGFloat = 0
    /// How many icons fit at the current length (none until the panel has a size).
    private(set) var capacity = 0
    /// How many icons long the items shown now are together.
    private var shownSize = 0
    private var currentLength: CGFloat = 0
    /// Debug only: pretends the panel is this much shorter.
    var squeeze: CGFloat = 0 { didSet { fit(length: currentLength) } }

    init(in container: PanelContentView, side: PanelSide) {
        self.side = side
        self.container = container
        stack.spacing = Self.spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document
        scrollView.autoresizingMask = [.width, .height]
        rehost()
        container.onSizeChange = { [unowned self] size in fit(length: length(of: size)) }
        currentLength = length(of: container.bounds.size)
        capacity = Self.capacity(for: currentLength)
    }

    private func length(of size: NSSize) -> CGFloat { vertical ? size.height : size.width }

    /// The end next to the Dock: the right end of the left panel, the left end of the
    /// right one; for a Dock on the side, the bottom of the panel above it ("left")
    /// and the top of the one below it ("right").
    private var startsAtFarEnd: Bool { side == .left }

    /// The modules of `ids` that fit, in row order. The most important go first; a
    /// widget too long for the room that's left is skipped, and the room goes to
    /// smaller ones further down the priority list instead of staying empty.
    func fitting(_ ids: [ModuleID], priority: [ModuleID], size: (ModuleID) -> Int) -> [ModuleID] {
        var room = capacity
        var kept = Set<ModuleID>()
        for id in priority where ids.contains(id) && size(id) <= room {
            kept.insert(id)
            room -= size(id)
        }
        return ids.filter(kept.contains)
    }

    /// Lets go of all buttons. Call on both rows before `show`, so a button moving
    /// to the other panel is released here first.
    func clear() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    /// Shows these buttons, the first next to the Dock; `size` is how many icons long
    /// they are together. Call `clear()` first.
    func show(_ views: [NSView], size: Int) {
        shownSize = size
        // A vertical stack always runs top to bottom, so the panel above the Dock
        // lists its buttons the other way round.
        (vertical && startsAtFarEnd ? views.reversed() : views).forEach(stack.addArrangedSubview)
        if scrolls { layoutScroll() }
    }

    /// The buttons sit straight in the panel, or in a scroll view inside it.
    private func rehost() {
        NSLayoutConstraint.deactivate(pins)
        stack.removeFromSuperview()
        scrollView.removeFromSuperview()
        stack.orientation = vertical ? .vertical : .horizontal
        // The first button sits next to the Dock: right end of the left panel.
        stack.userInterfaceLayoutDirection = !vertical && startsAtFarEnd ? .rightToLeft : .leftToRight
        let host: NSView
        let margin: CGFloat
        if scrolls {
            // Scrolls between the same margins the buttons normally keep.
            scrollView.frame = vertical ? container.bounds.insetBy(dx: 0, dy: Self.inset)
                                        : container.bounds.insetBy(dx: Self.inset, dy: 0)
            container.addSubview(scrollView)
            host = document
            margin = 0
        } else {
            host = container
            margin = Self.inset
        }
        host.addSubview(stack)
        if vertical {
            pins = [
                startsAtFarEnd
                    ? stack.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -margin)
                    : stack.topAnchor.constraint(equalTo: host.topAnchor, constant: margin),
                stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            ]
        } else {
            pins = [
                startsAtFarEnd
                    ? stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -margin)
                    : stack.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: margin),
                stack.centerYAnchor.constraint(equalTo: host.centerYAnchor),
            ]
        }
        NSLayoutConstraint.activate(pins)
        if scrolls { layoutScroll() }
    }

    /// Sizes the scrolling area to the buttons, keeping your scroll position measured
    /// from the Dock (so a resizing Dock doesn't scroll you around).
    private func layoutScroll() {
        scrollView.tile()
        let clip = scrollView.contentView
        let buttons = Self.length(size: shownSize)
        // Positions along the row, measured in the clip view's own axis. Document
        // views aren't flipped, so y runs upwards: the far end of a column is its top.
        let visible = length(of: clip.bounds.size)
        let oldExcess = max(0, length(of: document.frame.size) - laidOutVisible)
        let origin = vertical ? clip.bounds.origin.y : clip.bounds.origin.x
        // Which end of the scroll range the Dock is at: the right end of the left
        // panel in a row; the top end of the panel below a side Dock.
        let dockAtHighEnd = vertical ? !startsAtFarEnd : startsAtFarEnd
        let fromDock = dockAtHighEnd ? oldExcess - origin : origin
        let total = max(visible, buttons)
        document.frame = vertical
            ? NSRect(x: 0, y: 0, width: clip.bounds.width, height: total)
            : NSRect(x: 0, y: 0, width: total, height: clip.bounds.height)
        let excess = max(0, total - visible)
        let offset = min(max(fromDock, 0), excess)
        let position = dockAtHighEnd ? excess - offset : offset
        clip.scroll(to: vertical ? NSPoint(x: 0, y: position) : NSPoint(x: position, y: 0))
        scrollView.reflectScrolledClipView(clip)
        laidOutVisible = visible
    }

    /// Debug only: scrolls as a wheel would.
    func debugScroll(by points: CGFloat) {
        scrollView.scroll(byPoints: points)
    }

    private static func capacity(for length: CGFloat) -> Int {
        let room = length - 2 * inset + spacing
        return max(0, Int((room / (buttonSize + spacing)).rounded(.down)))
    }

    private func fit(length: CGFloat) {
        currentLength = length
        if scrolls { layoutScroll() }
        let fits = Self.capacity(for: length - squeeze)
        guard fits != capacity else { return }
        capacity = fits
        debugLog("\(side) panel: room for \(fits)")
        onCapacityChange?()
    }
}

/// A panel's content view. Tells the row when the panel's size changes (every frame
/// while the panels follow the Dock, so the check is a cheap compare), and the panels
/// when the pointer leaves (a panel kept shown after the Dock hid then slides away).
final class PanelContentView: NSView {
    var onSizeChange: ((NSSize) -> Void)?
    var onMouseExit: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { onSizeChange?(newSize) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect,
                                                              .enabledDuringMouseDrag], owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onMouseExit?()
    }
}

/// A panel's scrolling area: no scroll bars, and any wheel or trackpad direction
/// scrolls along the row (a mouse wheel only scrolls up and down).
final class PanelScrollView: NSScrollView {
    /// Scrolls up and down (a column) instead of sideways.
    var vertical = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        // Mouse wheels report lines, trackpads points. Content follows the fingers:
        // a swipe up moves a column's buttons up.
        let points = event.hasPreciseScrollingDeltas ? delta : delta * 12
        scroll(byPoints: vertical ? points : -points)
    }

    /// Buttons slide under a still pointer while scrolling; fix their hover state.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        documentView?.descendantPanelButtons.forEach { $0.refreshHover() }
    }

    func scroll(byPoints points: CGFloat) {
        guard let document = documentView else { return }
        var origin = contentView.bounds.origin
        if vertical {
            let maxY = max(0, document.frame.height - contentView.bounds.height)
            origin.y = min(max(origin.y + points, 0), maxY)
        } else {
            let maxX = max(0, document.frame.width - contentView.bounds.width)
            origin.x = min(max(origin.x + points, 0), maxX)
        }
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

extension NSView {
    /// Every module button and widget inside this view.
    var descendantPanelButtons: [PanelButton] {
        subviews.flatMap { ($0 as? PanelButton).map { [$0] } ?? $0.descendantPanelButtons }
    }
}
