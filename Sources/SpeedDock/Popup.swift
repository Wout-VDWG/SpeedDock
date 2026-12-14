import AppKit

/// A glass popup above a panel button (the clipboard history, the file shelf, a
/// widget's details).
///
/// It never takes focus from the app you're in. It closes on Escape, on a click
/// outside it and its button, or when its owner calls `close()`.
@MainActor
final class PopupController: NSObject {
    /// Builds the popup's content each time it opens or reloads. The view should
    /// constrain its own width.
    var buildContent: (() -> NSView)?
    var onClose: (() -> Void)?
    /// For popups you type in: returns the view that gets the keyboard. The popup
    /// takes keyboard focus without activating SpeedDock, like Spotlight.
    var keyboardFocus: (() -> NSView?)?

    private(set) var panel: PopupPanel?
    private(set) weak var anchor: PanelButton?
    private var monitors: [Any] = []

    var isOpen: Bool { panel?.isVisible == true }

    func toggle(from button: PanelButton) {
        if isOpen { close() } else { open(from: button) }
    }

    func open(from button: PanelButton) {
        anchor = button
        if panel == nil { panel = PopupPanel() }
        reload()
        panel?.orderFrontRegardless()
        if let panel, let focus = keyboardFocus?() {
            panel.allowsKey = true
            panel.makeKey()
            panel.makeFirstResponder(focus)
        }
        button.isActive = true
        Self.open.add(self)
        installMonitors()
    }

    /// Gives the keyboard to a view shown after the popup opened (a name field).
    func focus(_ view: NSView) {
        guard let panel, isOpen else { return }
        panel.allowsKey = true
        panel.makeKey()
        panel.makeFirstResponder(view)
    }

    /// Rebuilds the content and resizes the popup around it.
    func reload() {
        guard let panel, let anchor, let anchorWindow = anchor.window,
              let content = buildContent?() else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        content.makeSolidForPointer(cornerRadius: panel.glass.cornerRadius)
        panel.glass.contentView = content
        let size = content.fittingSize

        // Beside the panel, towards the middle of the screen (above it for a bottom
        // Dock), lined up with the button and clamped to the screen.
        let buttonRect = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screen = (anchorWindow.screen ?? NSScreen.screens[0])
        let frame = screen.frame
        let origin: NSPoint
        switch (anchorWindow as? SidePanel)?.edge ?? .bottom {
        case .bottom:
            let x = buttonRect.midX - size.width / 2
            origin = NSPoint(x: min(max(x, frame.minX + 8), frame.maxX - size.width - 8),
                             y: anchorWindow.frame.maxY + 8)
        case let edge:
            let y = buttonRect.midY - size.height / 2
            let top = min(screen.visibleFrame.maxY, frame.maxY)
            origin = NSPoint(x: edge == .left ? anchorWindow.frame.maxX + 8 : anchorWindow.frame.minX - 8 - size.width,
                             y: min(max(y, frame.minY + 8), top - size.height - 8))
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func close() {
        guard isOpen else { return }
        panel?.orderOut(nil)
        panel?.allowsKey = false
        panel?.glass.contentView = nil // release the content's views while closed
        anchor?.isActive = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        Self.open.remove(self)
        onClose?()
        NotificationCenter.default.post(name: Self.didClose, object: self)
    }

    // MARK: Open popups

    /// Posted after a popup closes; a panel kept shown for it may slide away now.
    static let didClose = Notification.Name("SpeedDockPopupDidClose")
    private static let open = NSHashTable<PopupController>.weakObjects()

    /// Whether a popup is open from a button in this window.
    static func isOpen(over window: NSWindow) -> Bool {
        open.allObjects.contains { $0.isOpen && $0.anchor?.window === window }
    }

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks.union(.keyDown), handler: { [weak self] event in
            MainActor.assumeIsolated {
                if event.type == .keyDown && event.keyCode != 53 { return } // 53 = Escape
                self?.close()
            }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel else { return }
                if let anchor = self.anchor, event.window === anchor.window,
                   anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) {
                    return // the button toggles the popup itself
                }
                self.close()
            }
            return event
        }) { monitors.append(local) }
    }
}

/// Borderless, non-activating glass panel that floats above the Dock panels.
final class PopupPanel: NSPanel {
    let glass = NSGlassEffectView()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        glass.cornerRadius = 20
        contentView = glass
    }

    /// Only popups you type in take the keyboard.
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// An image view that never takes part in drag and drop. A plain NSImageView, even
/// a non-editable one, registers for image and file drags; inside a drop target it
/// takes the drag over and then refuses it.
final class StaticImageView: NSImageView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        unregisterDraggedTypes()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
}

/// File and app icons, rendered once at the size they're shown.
///
/// NSWorkspace icons render at up to 1024×1024 pixels when handed to an image view
/// as-is: 4 MB of rendering memory each for a 28pt icon. A 28pt rendering is ~12 KB.
@MainActor
enum SmallIcon {
    static func forFile(_ path: String, points: CGFloat = 28) -> NSImage {
        render(NSWorkspace.shared.icon(forFile: path), points: points)
    }

    /// Takes the icon's own bitmap closest to the needed pixel size (e.g. 128 px for
    /// 28 pt on Retina, ~64 KB) and keeps only that.
    static func render(_ source: NSImage, points: CGFloat) -> NSImage {
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        var rect = NSRect(x: 0, y: 0, width: points * scale, height: points * scale)
        guard let bitmap = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return source }
        return NSImage(cgImage: bitmap, size: NSSize(width: points, height: points))
    }
}

extension NSView {
    /// Glass is drawn behind the window's own pixels, so a glass-only window is
    /// see-through to macOS: drags and clicks on empty areas fall through to whatever
    /// is behind it. An imperceptible 1% fill, shaped like the glass, makes it solid.
    func makeSolidForPointer(cornerRadius: CGFloat) {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
    }
}

// MARK: - Building blocks

@MainActor
enum PopupLayout {
    static let width: CGFloat = 340
    static let rowHeight: CGFloat = 48
    static let maxListHeight: CGFloat = 6.5 * rowHeight // scrolls beyond ~6 rows

    /// The popup's vertical stack, fixed to the popup width (or `width`).
    static func container(width: CGFloat = PopupLayout.width) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        return stack
    }

    /// Title on the left, optional small action button on the right.
    static func header(_ title: String, action: (title: String, target: AnyObject, selector: Selector)?,
                       in container: NSStackView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let header = NSStackView(views: [label, NSView()])
        header.orientation = .horizontal
        if let action {
            let button = NSButton(title: action.title, target: action.target, action: action.selector)
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
            header.addArrangedSubview(button)
        }
        header.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 4)
        container.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -16).isActive = true
    }

    /// Adds `view` stretched to the container's inner width.
    static func addFullWidth(_ view: NSView, to container: NSStackView) {
        container.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -16).isActive = true
    }
}

/// A scrolling list of rows that keeps hover highlights right while scrolling.
final class PopupList: NSScrollView {
    private let stack = NSStackView()
    private var rows: [HoverRow] = []

    init(rows: [HoverRow], emptyText: String? = nil) {
        self.rows = rows
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if rows.isEmpty, let emptyText {
            let empty = NSTextField(labelWithString: emptyText)
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.translatesAutoresizingMaskIntoConstraints = false
            // A label draws its text at the top of its frame: center it in a row-high box.
            let box = NSView()
            box.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(empty)
            stack.addArrangedSubview(box)
            NSLayoutConstraint.activate([
                box.heightAnchor.constraint(equalToConstant: PopupLayout.rowHeight),
                box.widthAnchor.constraint(equalTo: stack.widthAnchor),
                empty.leadingAnchor.constraint(equalTo: box.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: box.trailingAnchor),
                empty.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
        }

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        documentView = document
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: contentView.widthAnchor),
        ])
        let count = max(rows.count, emptyText == nil ? 0 : 1)
        heightAnchor.constraint(equalToConstant: min(PopupLayout.maxListHeight,
                                                     CGFloat(count) * PopupLayout.rowHeight)).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Rows slide under a still pointer while scrolling, which tracking areas don't
    /// notice; re-check which row is under it.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        rows.forEach { $0.refreshHover() }
    }
}

/// Top-to-bottom coordinates, so the list starts at the top of the scroll view.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A list row: icon, title and a detail line, highlighted on hover.
class HoverRow: NSView {
    var onClick: (() -> Void)?
    let iconView = StaticImageView()
    let titleField = NSTextField(labelWithString: "")
    let detailField = NSTextField(labelWithString: "")
    private(set) var hovering = false

    init(title: String, detail: String, icon: NSImage?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: PopupLayout.rowHeight).isActive = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.image = icon
        titleField.stringValue = title
        titleField.font = .systemFont(ofSize: 13)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 1
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailField.stringValue = detail
        detailField.font = .systemFont(ofSize: 11)
        detailField.textColor = .secondaryLabelColor
        detailField.lineBreakMode = .byTruncatingTail
        detailField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let texts = NSStackView(views: [titleField, detailField])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let stack = NSStackView(views: [iconView, texts])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    /// Re-checks whether the pointer is over this row (used while scrolling).
    func refreshHover() {
        guard let window else { return setHovering(false) }
        // Bounds too: views don't clip, so `visibleRect` alone can cover the whole list.
        setHovering(bounds.intersection(visibleRect).contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    func setHovering(_ value: Bool) {
        guard value != hovering else { return }
        hovering = value
        layer?.backgroundColor = value ? NSColor.labelColor.withAlphaComponent(0.1).cgColor : nil
        hoverChanged()
    }

    /// Subclasses can react to hover changes (e.g. show a button).
    func hoverChanged() {}

    override func mouseDown(with event: NSEvent) {} // keep the click for mouseUp
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
