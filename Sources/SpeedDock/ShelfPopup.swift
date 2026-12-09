import AppKit

/// The file shelf: drop files on the shelf icon (the popup springs open while you
/// hover with a file) or into the popup, and drag them out again later.
@MainActor
final class ShelfPopup: NSObject {
    /// Plain files, plus file promises (Mail attachments, Photos, browser images).
    static let dragTypes: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    /// While opened by a hovering drag, the popup checks the pointer this often, and
    /// closes once it has been away from the popup and icon for `awayChecks` checks.
    private static let hoverCheckInterval: TimeInterval = 0.25
    private static let awayChecks = 2

    private let shelf: FileShelf
    private let popup = PopupController()
    private weak var button: IconButton?
    private weak var dropZone: DropZoneView?
    /// Opened by hovering with a file; closes again if the file isn't dropped.
    private var openedByDrag = false {
        didSet { openedByDrag ? startHoverCheck() : stopHoverCheck() }
    }
    private var hoverCheck: Timer?
    private var awayCount = 0

    init(shelf: FileShelf) {
        self.shelf = shelf
        super.init()
        popup.buildContent = { [unowned self] in buildContent() }
        popup.onClose = { [weak self] in self?.openedByDrag = false }
        shelf.onChange = { [weak self] in
            guard let self else { return }
            self.button?.badgeCount = self.shelf.items.count
            if self.popup.isOpen { self.popup.reload() }
        }
    }

    /// Wires up the shelf icon: click toggles, hovering with a file opens.
    func attach(to button: IconButton, dropTarget: DropView) {
        self.button = button
        button.badgeCount = shelf.items.count
        button.onClick = { [unowned self, unowned button] in
            if popup.isOpen { popup.close() } else { open(from: button) }
        }
        dropTarget.registerForDraggedTypes(Self.dragTypes)
        dropTarget.onEnter = { [unowned self, unowned button] info in
            guard canAccept(info) else { return [] }
            debugLog("shelf: drag over icon")
            if !popup.isOpen {
                open(from: button)
                openedByDrag = true
            }
            button.isActive = true
            return .copy
        }
        dropTarget.onExit = { [weak button] in button?.isActive = false }
        dropTarget.onDrop = { [unowned self] info in accept(info) }
    }

    func close() { popup.close() }

    private func open(from button: IconButton) {
        shelf.refresh() // follow moved files, forget deleted ones
        popup.open(from: button)
    }

    // MARK: Dropping

    private func canAccept(_ info: NSDraggingInfo) -> Bool {
        if info.draggingSource is ShelfRow { return false } // dragged out of the shelf itself
        return info.draggingPasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self, NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true])
    }

    private func accept(_ info: NSDraggingInfo) -> Bool {
        guard canAccept(info) else { return false }
        var urls: [URL] = []
        var promises: [NSFilePromiseReceiver] = []
        info.enumerateDraggingItems(options: [], for: nil, classes: [NSURL.self, NSFilePromiseReceiver.self],
                                    searchOptions: [.urlReadingFileURLsOnly: true]) { item, _, _ in
            if let url = item.item as? URL { urls.append(url) }
            else if let promise = item.item as? NSFilePromiseReceiver { promises.append(promise) }
        }
        debugLog("shelf: dropped \(urls.count) file(s), \(promises.count) promise(s)")
        shelf.add(urls)
        shelf.receive(promises)
        openedByDrag = false // something landed: keep the popup open to show it
        dropZone?.highlighted = false
        return !urls.isEmpty || !promises.isEmpty
    }

    // MARK: Closing a hover-opened popup

    /// Polls the pointer only while the popup is open from a hovering drag (a few
    /// seconds at most), because drag-exit events arrive late or not at all.
    private func startHoverCheck() {
        guard hoverCheck == nil else { return }
        awayCount = 0
        let timer = Timer(timeInterval: Self.hoverCheckInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHover() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverCheck = timer
    }

    private func stopHoverCheck() {
        hoverCheck?.invalidate()
        hoverCheck = nil
    }

    private func checkHover() {
        guard openedByDrag, popup.isOpen else { return stopHoverCheck() }
        // The drag ended without dropping anything here: close.
        if NSEvent.pressedMouseButtons & 1 == 0 {
            debugLog("shelf: drag ended without a drop, closing")
            return popup.close()
        }
        awayCount = isPointerNearPopup() ? 0 : awayCount + 1
        if awayCount >= Self.awayChecks {
            debugLog("shelf: dragged away, closing")
            popup.close()
        }
    }

    /// Inside the popup, the icon, or the space between them.
    private func isPointerNearPopup() -> Bool {
        guard let panel = popup.panel, let button, let window = button.window else { return false }
        let buttonRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        return panel.frame.union(buttonRect).insetBy(dx: -12, dy: -12).contains(NSEvent.mouseLocation)
    }

    // MARK: Content

    private func buildContent() -> NSView {
        let content = PopupLayout.container()
        PopupLayout.header("Shelf", action: shelf.items.isEmpty ? nil : ("Clear", self, #selector(clearShelf)),
                           in: content)
        if !shelf.items.isEmpty {
            let rows = shelf.items.enumerated().map { index, item -> HoverRow in
                let row = ShelfRow(item: item)
                row.onPickedUp = { [weak self] in
                    debugLog("shelf: picked up \(item.url.lastPathComponent)")
                    self?.shelf.pickedUp(item)
                }
                row.onRemove = { [weak self] in self?.shelf.remove(item) }
                DebugHooks.shared.register("shelfRow\(index)", row)
                return row
            }
            PopupLayout.addFullWidth(PopupList(rows: rows), to: content)
        }
        let zone = DropZoneView(compact: !shelf.items.isEmpty)
        dropZone = zone
        DebugHooks.shared.register("shelfDropZone", zone)
        PopupLayout.addFullWidth(zone, to: content)

        // The whole popup accepts drops, not just the zone.
        let root = DropView()
        root.registerForDraggedTypes(Self.dragTypes)
        root.onEnter = { [unowned self] info in
            guard canAccept(info) else { return [] }
            debugLog("shelf: drag over popup")
            dropZone?.highlighted = true
            return .copy
        }
        root.onExit = { [unowned self] in dropZone?.highlighted = false }
        root.onDrop = { [unowned self] info in accept(info) }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        return root
    }

    @objc private func clearShelf() {
        shelf.clear()
    }
}

// MARK: - Views

/// A view that forwards drag-and-drop to closures.
final class DropView: NSView {
    var onEnter: ((NSDraggingInfo) -> NSDragOperation)?
    var onExit: (() -> Void)?
    var onDrop: ((NSDraggingInfo) -> Bool)?
    private var operation: NSDragOperation = []

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        operation = onEnter?(sender) ?? []
        debugLog("drop view: drag entered, types \(sender.draggingPasteboard.types?.map(\.rawValue) ?? []), operation \(operation.rawValue)")
        return operation
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        debugLog("drop view: drag exited")
        onExit?()
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        debugLog("drop view: prepare")
        return true
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        debugLog("drop view: perform")
        return onDrop?(sender) ?? false
    }
}

/// The dashed "drop files here" area; large when the shelf is empty.
final class DropZoneView: NSView {
    var highlighted = false { didSet { updateColors() } }
    private let border = CAShapeLayer()
    private let label: NSTextField
    private let icon = StaticImageView()

    init(compact: Bool) {
        label = NSTextField(labelWithString: compact ? "Drop more files here" : "Drop files here to keep them for later")
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: compact ? 40 : 120).isActive = true

        border.fillColor = nil
        border.lineWidth = 1.5
        border.lineDashPattern = [6, 4]
        layer?.addSublayer(border)

        label.font = .systemFont(ofSize: 12)
        label.alignment = .center
        icon.image = NSImage(systemSymbolName: "tray.and.arrow.down",
                             accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: compact ? 14 : 26, weight: .regular))
        let stack = NSStackView(views: [icon, label])
        stack.orientation = compact ? .horizontal : .vertical
        stack.spacing = compact ? 6 : 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        border.frame = bounds
        border.path = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 12, cornerHeight: 12,
                             transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint: NSColor = highlighted ? .controlAccentColor : .secondaryLabelColor
            border.strokeColor = tint.withAlphaComponent(highlighted ? 1 : 0.5).cgColor
            layer?.backgroundColor = highlighted ? NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor : nil
            layer?.cornerRadius = 12
            label.textColor = highlighted ? .labelColor : .secondaryLabelColor
            icon.contentTintColor = tint
        }
    }
}

/// A shelved file. Drag it out to use it; double-click opens it; right-click for more.
final class ShelfRow: HoverRow, NSDraggingSource {
    var onPickedUp: (() -> Void)?
    var onRemove: (() -> Void)?
    private let item: ShelfItem
    private let removeButton = NSButton()
    private var mouseDownPoint: NSPoint?

    private static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    init(item: ShelfItem) {
        self.item = item
        let values = try? item.url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        let kind = values?.isDirectory == true ? "Folder"
            : values?.fileSize.map { Self.sizeFormatter.string(fromByteCount: Int64($0)) }
        let place = item.ownsFile ? "Saved by the shelf" : item.url.deletingLastPathComponent().lastPathComponent
        let detail = [kind, place].compactMap { $0 }.joined(separator: " · ")
        super.init(title: item.url.lastPathComponent, detail: detail,
                   icon: SmallIcon.forFile(item.url.path))

        removeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove from shelf")
        removeButton.isBordered = false
        removeButton.contentTintColor = .secondaryLabelColor
        removeButton.target = self
        removeButton.action = #selector(remove)
        removeButton.isHidden = true
        removeButton.toolTip = "Remove from shelf"
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(removeButton)
        NSLayoutConstraint.activate([
            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = item.url.path
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hoverChanged() { removeButton.isHidden = !hovering }

    // MARK: Dragging out

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        mouseDownPoint = nil
        let dragItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
        let iconFrame = iconView.convert(iconView.bounds, to: self)
        dragItem.setDraggingFrame(iconFrame, contents: iconView.image)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        if event.clickCount == 2 { NSWorkspace.shared.open(item.url) }
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Outside SpeedDock, behave like a Finder drag (move on the same disk, ⌥ copies).
        context == .outsideApplication ? [.copy, .move, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if !operation.isEmpty { onPickedUp?() }
    }

    // MARK: Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(openFile), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(revealFile), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remove from Shelf", action: #selector(remove), keyEquivalent: "").target = self
        return menu
    }

    @objc private func openFile() { NSWorkspace.shared.open(item.url) }
    @objc private func revealFile() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    @objc private func remove() { onRemove?() }
}
