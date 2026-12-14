import AppKit

/// The open preview: a row of window cards on glass, above the Dock icon (beside it
/// for a side Dock). Built when a preview opens and released when it closes.
@MainActor
final class WindowPreviewPanel {
    var onOpen: ((PreviewWindow) -> Void)?
    var onClose: ((WindowCard) -> Void)?
    /// The pointer moved onto (true) or off (false) the preview.
    var onPointerInside: ((Bool) -> Void)?

    private static let cornerRadius: CGFloat = 18
    /// Between the Dock's glass and the preview.
    private static let gap: CGFloat = 8

    private let panel = PopupPanel()
    private let content = PointerTrackingView()
    private let scroll = NSScrollView()
    private let row = NSView()
    private var cards: [WindowCard] = []
    private var thumbnail = CGSize.zero
    private var anchor = CGRect.zero
    private var layout: DockLayout?

    init() {
        panel.glass.cornerRadius = Self.cornerRadius
        content.makeSolidForPointer(cornerRadius: Self.cornerRadius)
        content.onInside = { [weak self] inside in self?.onPointerInside?(inside) }
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.documentView = row
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        content.translatesAutoresizingMaskIntoConstraints = false
        panel.glass.contentView = content
    }

    var windowNumber: Int { panel.windowNumber }
    var frame: NSRect { panel.frame }

    func contains(_ point: NSPoint) -> Bool { panel.isVisible && panel.frame.contains(point) }

    func has(_ card: WindowCard) -> Bool { cards.contains { $0 === card } }

    func card(at index: Int) -> WindowCard? { cards.indices.contains(index) ? cards[index] : nil }

    func show(_ windows: [PreviewWindow], app: NSRunningApplication, anchor: CGRect, layout: DockLayout) {
        self.anchor = anchor
        self.layout = layout
        thumbnail = PreviewMetrics.thumbnailSize(count: windows.count, maxWidth: PreviewMetrics.maxWidth(layout))
        let appIcon = app.icon ?? NSImage()
        let icon = SmallIcon.render(appIcon, points: 16)
        let placeholder = windows.contains { $0.image == nil } ? SmallIcon.render(appIcon, points: 48) : nil
        cards.forEach { $0.removeFromSuperview() }
        cards = windows.map { window in
            let card = WindowCard(window: window, appName: app.localizedName ?? "", icon: icon,
                                  placeholder: placeholder, thumbnail: thumbnail)
            card.onOpen = { [weak self] in self?.onOpen?(window) }
            card.onClose = { [weak self, unowned card] in self?.onClose?(card) }
            return card
        }
        layoutCards()
        if panel.glass.contentView !== content { panel.glass.contentView = content }
        panel.orderFrontRegardless()
    }

    /// Takes a closed window's card away. Returns how many are left.
    func remove(_ card: WindowCard) -> Int {
        cards.removeAll { $0 === card }
        card.removeFromSuperview()
        if !cards.isEmpty { layoutCards() }
        return cards.count
    }

    func close() {
        panel.orderOut(nil)
        panel.glass.contentView = nil
        cards.removeAll()
    }

    /// Cards side by side; the row scrolls sideways if even the smallest cards don't fit.
    private func layoutCards() {
        guard let layout else { return }
        let card = PreviewMetrics.cardSize(thumbnail: thumbnail)
        let inset = PreviewMetrics.inset
        let spacing = PreviewMetrics.spacing
        let count = CGFloat(cards.count)
        let rowSize = NSSize(width: 2 * inset + count * card.width + (count - 1) * spacing,
                             height: 2 * inset + card.height)
        row.frame = NSRect(origin: .zero, size: rowSize)
        for (index, view) in cards.enumerated() {
            view.frame = NSRect(x: inset + CGFloat(index) * (card.width + spacing), y: inset,
                                width: card.width, height: card.height)
            if view.superview !== row { row.addSubview(view) }
        }
        let maxWidth = PreviewMetrics.maxWidth(layout)
        scroll.hasHorizontalScroller = rowSize.width > maxWidth
        let size = NSSize(width: min(rowSize.width, maxWidth), height: rowSize.height)
        panel.setFrame(NSRect(origin: origin(for: size, layout), size: size), display: true)
    }

    /// Above the icon for a bottom Dock, beside it for a side Dock; kept on screen.
    private func origin(for size: NSSize, _ layout: DockLayout) -> NSPoint {
        let screen = layout.screenFrame
        let dock = layout.dockFrame
        switch layout.edge {
        case .bottom:
            let x = min(max(anchor.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
            return NSPoint(x: x, y: dock.maxY + Self.gap)
        case .left, .right:
            let y = min(max(anchor.midY - size.height / 2, screen.minY + 8), layout.usableTop - size.height - 8)
            let x = layout.edge == .left ? dock.maxX + Self.gap : dock.minX - Self.gap - size.width
            return NSPoint(x: x, y: y)
        }
    }
}

/// Reports the pointer entering and leaving it.
final class PointerTrackingView: NSView {
    var onInside: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onInside?(true) }
    override func mouseExited(with event: NSEvent) { onInside?(false) }
}

/// One window: the app's icon and the window's title, a picture of the window, and a
/// close button while the pointer is on it. Click to bring the window forward;
/// middle-click closes it, as on the Windows taskbar.
final class WindowCard: NSView {
    let previewWindow: PreviewWindow
    var onOpen: (() -> Void)?
    var onClose: (() -> Void)?
    /// Dimmed while its window is closing.
    var isClosing = false {
        didSet { alphaValue = isClosing ? 0.4 : 1 }
    }

    private let closeButton = NSButton()
    private var hovering = false {
        didSet { if hovering != oldValue { updateHover() } }
    }

    init(window: PreviewWindow, appName: String, icon: NSImage, placeholder: NSImage?, thumbnail: CGSize) {
        previewWindow = window
        let size = PreviewMetrics.cardSize(thumbnail: thumbnail)
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        let pad = PreviewMetrics.cardPadding
        let header = PreviewMetrics.headerHeight
        let headerY = size.height - pad - header
        let iconView = StaticImageView(frame: NSRect(x: pad, y: headerY + 1, width: 16, height: 16))
        iconView.image = icon
        addSubview(iconView)

        let name = window.title.isEmpty ? appName : window.title
        let title = NSTextField(labelWithString: name)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        let titleX = iconView.frame.maxX + 6
        title.frame = NSRect(x: titleX, y: headerY, width: size.width - titleX - pad - 22, height: header)
        addSubview(title)

        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close window")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = "Close window"
        closeButton.frame = NSRect(x: size.width - pad - 18, y: headerY, width: 18, height: 18)
        closeButton.isHidden = true
        addSubview(closeButton)

        let box = NSRect(x: pad, y: pad, width: thumbnail.width, height: thumbnail.height)
        if let image = window.image {
            let picture = NSView(frame: Self.fit(CGSize(width: image.width, height: image.height), in: box))
            picture.wantsLayer = true
            picture.layer?.contents = image
            picture.layer?.contentsGravity = .resize
            picture.layer?.cornerRadius = 6
            picture.layer?.cornerCurve = .continuous
            picture.layer?.masksToBounds = true
            addSubview(picture)
        } else {
            // No picture (minimized, hidden, no Screen Recording): the app's icon.
            let tile = NSView(frame: box)
            tile.wantsLayer = true
            tile.layer?.cornerRadius = 6
            tile.layer?.cornerCurve = .continuous
            tile.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor
            addSubview(tile)
            let big = StaticImageView(frame: NSRect(x: box.midX - 24, y: box.midY - 24 + (window.isMinimized ? 8 : 0),
                                                    width: 48, height: 48))
            big.image = placeholder
            addSubview(big)
            if window.isMinimized {
                let caption = NSTextField(labelWithString: "Minimized")
                caption.font = .systemFont(ofSize: 11)
                caption.textColor = .secondaryLabelColor
                caption.alignment = .center
                caption.frame = NSRect(x: box.minX, y: big.frame.minY - 20, width: box.width, height: 15)
                addSubview(caption)
            }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(name)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `size` scaled to fit `box`, centred in it.
    private static func fit(_ size: CGSize, in box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let factor = min(box.width / size.width, box.height / size.height)
        let fitted = CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
        return CGRect(x: (box.midX - fitted.width / 2).rounded(), y: (box.midY - fitted.height / 2).rounded(),
                      width: fitted.width, height: fitted.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func updateHover() {
        closeButton.isHidden = !hovering
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.1).cgColor : nil
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Clicks count on release, inside the card.
    override func mouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard !isClosing, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen?()
    }

    override func otherMouseUp(with event: NSEvent) {
        guard !isClosing, event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClose?()
    }

    @objc private func closeClicked() {
        guard !isClosing else { return }
        onClose?()
    }
}
