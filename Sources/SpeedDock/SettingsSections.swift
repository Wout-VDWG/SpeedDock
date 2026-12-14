import AppKit

/// Groups of rows, each under a heading in a rounded box with dividers, like System
/// Settings. Scrolls when the window is too short for them.
final class SettingsList: NSView {
    init(groups: [(title: String, rows: [NSView])]) {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for (title, rows) in groups where !rows.isEmpty {
            let heading = SettingsSection.heading(title)
            stack.addArrangedSubview(heading)
            stack.setCustomSpacing(8, after: heading)
            let box = Self.box(rows)
            stack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            stack.setCustomSpacing(22, after: box)
        }
        let document = FlippedView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        SettingsSection.flexibleHeight(scroll, content: document.heightAnchor)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// One group's rows in a rounded box, with a divider between rows.
    private static func box(_ rows: [NSView]) -> GroupBox {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                let holder = NSStackView(views: [line])
                holder.edgeInsets = NSEdgeInsets(top: 0, left: 54, bottom: 0, right: 14)
                stack.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let box = GroupBox()
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }
}

// MARK: - Scrolling while dragging

/// Scrolls a scroll view while a drag rests near one of its ends, so something can be
/// moved past what's in view without letting go: slowly just inside the end, faster
/// closer to it, fastest at it (or, where the pointer can leave the view, past it).
/// Runs on a display link only while there's somewhere to scroll.
@MainActor
final class DragAutoscroller: NSObject {
    enum Axis { case horizontal, vertical }

    /// After each step, so whatever follows the pointer can catch up with the content.
    var onScroll: (() -> Void)?

    private weak var scrollView: NSScrollView?
    private let axis: Axis
    /// How far in from an end scrolling starts.
    private let inset: CGFloat
    /// How far past the end it reaches full speed.
    private let reach: CGFloat
    private let maxSpeed: CGFloat
    private static let minSpeed: CGFloat = 60

    /// Points per second; negative toward the start (left, or top in a flipped list).
    private var velocity: CGFloat = 0
    /// The clip view's origin, unrounded, so slow speeds don't get lost to pixel rounding.
    private var position: CGFloat = 0
    private var link: CADisplayLink?
    private var lastStep: CFTimeInterval = 0

    init(_ scrollView: NSScrollView, axis: Axis, inset: CGFloat, reach: CGFloat = 0, maxSpeed: CGFloat) {
        self.scrollView = scrollView
        self.axis = axis
        self.inset = inset
        self.reach = reach
        self.maxSpeed = maxSpeed
    }

    /// The pointer is at `windowPoint`: starts, changes or stops scrolling.
    func update(windowPoint: NSPoint) {
        guard let scrollView else { return stop() }
        let clip = scrollView.contentView
        let point = clip.convert(windowPoint, from: nil)
        let visible = clip.bounds
        let toStart = axis == .horizontal ? point.x - visible.minX : point.y - visible.minY
        let toEnd = axis == .horizontal ? visible.maxX - point.x : visible.maxY - point.y
        let (lower, upper) = limits()
        if toStart < inset, toStart <= toEnd, origin() > lower {
            velocity = -speed(depth: inset - toStart)
        } else if toEnd < inset, origin() < upper {
            velocity = speed(depth: inset - toEnd)
        } else {
            return stop()
        }
        guard link == nil else { return }
        position = origin()
        lastStep = CACurrentMediaTime()
        link = scrollView.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        velocity = 0
        link?.invalidate()
        link = nil
    }

    private func speed(depth: CGFloat) -> CGFloat {
        let fraction = min(max(depth / (inset + reach), 0), 1)
        return Self.minSpeed + (maxSpeed - Self.minSpeed) * fraction
    }

    private func origin() -> CGFloat {
        guard let clip = scrollView?.contentView else { return 0 }
        return axis == .horizontal ? clip.bounds.minX : clip.bounds.minY
    }

    /// The lowest and highest the clip view's origin can go.
    private func limits() -> (CGFloat, CGFloat) {
        guard let clip = scrollView?.contentView, let document = scrollView?.documentView else { return (0, 0) }
        let frame = document.frame
        return axis == .horizontal
            ? (frame.minX, max(frame.minX, frame.maxX - clip.bounds.width))
            : (frame.minY, max(frame.minY, frame.maxY - clip.bounds.height))
    }

    @objc private func step() {
        guard let scrollView, velocity != 0 else { return stop() }
        let now = CACurrentMediaTime()
        let elapsed = min(now - lastStep, 1.0 / 30) // no big jump after a stall
        lastStep = now
        // Scrolled some other way since the last step: carry on from there.
        if abs(origin() - position) > 1 { position = origin() }
        let (lower, upper) = limits()
        let next = min(max(position + velocity * elapsed, lower), upper)
        guard next != position else { return stop() } // reached the end
        position = next
        let clip = scrollView.contentView
        clip.scroll(to: axis == .horizontal ? NSPoint(x: next, y: clip.bounds.minY)
                                            : NSPoint(x: clip.bounds.minX, y: next))
        scrollView.reflectScrolledClipView(clip)
        onScroll?()
    }
}

// MARK: - Priority

/// A list you reorder by dragging a row: the row follows the pointer exactly and
/// the others slide out of its way. Every row's position comes from one order, so
/// rows can't end up on top of each other; the new order is saved on release.
/// Near the top or bottom of what's in view (or past it), the list scrolls.
final class PriorityList: NSView {
    static let rowHeight: CGFloat = 52

    var onMove: ((ModuleID, Int) -> Void)?
    var menuForModule: ((ModuleID) -> NSMenu?)?

    private var order: [ModuleID] = []
    private var rows: [ModuleID: PriorityRow] = [:]
    private var detailFor: (ModuleID) -> String = { _ in "" }
    private var drag: Drag?
    /// Made on the first drag, once the list is in its scroll view.
    private var autoscroller: DragAutoscroller?

    private struct Drag {
        let id: ModuleID
        let from: Int
        var to: Int
        /// Where in the row the pointer grabbed it, so the row doesn't jump.
        let grab: CGFloat
        let start: NSPoint
        var started = false
        /// The pointer, in window coordinates: the row stays under it while the list scrolls.
        var pointer: NSPoint = .zero
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ ids: [ModuleID], detail: @escaping (ModuleID) -> String) {
        detailFor = detail
        rows.values.forEach { $0.removeFromSuperview() }
        rows = [:]
        order = ids
        drag = nil
        autoscroller?.stop()
        for (index, id) in ids.enumerated() {
            let row = PriorityRow(id: id)
            row.frame = slot(index)
            row.autoresizingMask = [.width]
            addSubview(row)
            rows[id] = row
        }
        updateLabels(for: ids)
        needsDisplay = true
    }

    private func slot(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
    }

    /// The ranks follow the rows as they move.
    private func updateLabels(for arrangement: [ModuleID]) {
        for (index, id) in arrangement.enumerated() {
            rows[id]?.configure(rank: index + 1, detail: detailFor(id))
        }
    }

    /// Dividers between the rows, drawn under them.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        for index in 1..<max(order.count, 1) {
            NSRect(x: 54, y: CGFloat(index) * Self.rowHeight - 0.5, width: bounds.width - 54 - 16, height: 1).fill()
        }
    }

    // MARK: Dragging

    /// The list handles every click itself, so dragging works anywhere on a row.
    /// Off while priority isn't used (scrolling panels): no dragging, no menu.
    var isEnabled = true

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return isEnabled && bounds.contains(local) ? self : nil
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    private func index(at point: NSPoint) -> Int? {
        let index = Int(point.y / Self.rowHeight)
        return order.indices.contains(index) ? index : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point) else { return }
        drag = Drag(id: order[index], from: index, to: index, grab: point.y - CGFloat(index) * Self.rowHeight,
                    start: point)
    }

    override func mouseDragged(with event: NSEvent) { follow(event.locationInWindow) }

    /// Puts the dragged row under the pointer (window coordinates), and scrolls the
    /// list while the pointer is near its top or bottom.
    private func follow(_ pointer: NSPoint) {
        guard var drag, let row = rows[drag.id] else { return }
        let point = convert(pointer, from: nil)
        if !drag.started {
            guard hypot(point.x - drag.start.x, point.y - drag.start.y) > 3 else { return }
            drag.started = true
            addSubview(row, positioned: .above, relativeTo: nil)
            row.setLifted(true)
            NSCursor.closedHand.push()
        }
        drag.pointer = pointer
        let top = min(max(point.y - drag.grab, 0), CGFloat(order.count - 1) * Self.rowHeight)
        row.setFrameOrigin(NSPoint(x: 0, y: top))
        let target = min(max(Int((top + Self.rowHeight / 2) / Self.rowHeight), 0), order.count - 1)
        if target != drag.to {
            drag.to = target
            arrangeOthers(around: drag)
        }
        self.drag = drag
        scroller()?.update(windowPoint: pointer)
    }

    private func scroller() -> DragAutoscroller? {
        if autoscroller == nil, let scroll = enclosingScrollView {
            autoscroller = DragAutoscroller(scroll, axis: .vertical, inset: 24, reach: 48, maxSpeed: 800)
            autoscroller?.onScroll = { [unowned self] in
                if let drag { follow(drag.pointer) }
            }
        }
        return autoscroller
    }

    override func mouseUp(with event: NSEvent) { endDrag() }

    private func endDrag() {
        autoscroller?.stop()
        guard let drag else { return }
        self.drag = nil
        guard drag.started, let row = rows[drag.id] else { return }
        NSCursor.pop()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            row.animator().setFrameOrigin(slot(drag.to).origin)
        }, completionHandler: { [weak self, weak row] in
            MainActor.assumeIsolated {
                row?.setLifted(false)
                if drag.to != drag.from { self?.onMove?(drag.id, drag.to) }
            }
        })
    }

    /// The other rows close up around the dragged row's new place.
    private func arrangeOthers(around drag: Drag) {
        var arrangement = order.filter { $0 != drag.id }
        arrangement.insert(drag.id, at: drag.to)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (index, id) in arrangement.enumerated() where id != drag.id {
                rows[id]?.animator().setFrameOrigin(slot(index).origin)
            }
        }
        updateLabels(for: arrangement)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard drag == nil, let index = index(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return menuForModule?(order[index])
    }

    /// Debug only: moves a row through the same steps a drag takes, without the mouse.
    func simulateDrag(from: Int, to: Int) {
        guard order.indices.contains(from), order.indices.contains(to), let row = rows[order[from]] else { return }
        var drag = Drag(id: order[from], from: from, to: from, grab: Self.rowHeight / 2, start: .zero, started: true)
        addSubview(row, positioned: .above, relativeTo: nil)
        row.setLifted(true)
        drag.to = to
        row.setFrameOrigin(slot(to).origin)
        arrangeOthers(around: drag)
        debugLog("priority drag: \(drag.id.rawValue) \(from) → \(to)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            row.setLifted(false)
            self?.onMove?(drag.id, to)
        }
    }

    /// Debug only: picks up row `index`, holds the pointer still at `fraction` of the
    /// visible part's height (below 0 or above 1 is past its top or bottom) for
    /// `seconds`, then lets go. Logs how far the list scrolled and where the row went.
    func simulateRest(row index: Int, at fraction: CGFloat, seconds: Double) {
        guard order.indices.contains(index) else { return }
        let start = NSPoint(x: bounds.midX, y: slot(index).midY)
        drag = Drag(id: order[index], from: index, to: index, grab: Self.rowHeight / 2, start: start)
        let visible = visibleRect
        let before = visible.minY
        follow(convert(NSPoint(x: bounds.midX, y: visible.minY + visible.height * fraction), to: nil))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, let drag else { return }
            debugLog("priority rest: row \(index) → \(drag.to), list scrolled \(before) → \(visibleRect.minY) "
                     + "(can go to \(bounds.height - visibleRect.height))")
            endDrag()
        }
    }
}

/// One module in the priority list: rank, icon, name, where it sits, and a grip.
final class PriorityRow: NSView {
    private let rankLabel = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")

    init(id: ModuleID) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous

        rankLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        rankLabel.textColor = .tertiaryLabelColor
        rankLabel.alignment = .center
        rankLabel.widthAnchor.constraint(equalToConstant: 16).isActive = true

        let title = NSTextField(labelWithString: id.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        let text = NSStackView(views: [title, subtitle])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        let grip = StaticImageView()
        grip.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        grip.contentTintColor = .tertiaryLabelColor

        let row = NSStackView(views: [rankLabel, SymbolTile(symbol: id.symbol, color: id.color, size: 30), text,
                                      NSView(), grip])
        row.spacing = 12
        row.setCustomSpacing(10, after: rankLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(rank: Int, detail: String) {
        rankLabel.stringValue = "\(rank)"
        subtitle.stringValue = detail
        setAccessibilityLabel("\(rank). \(subtitle.stringValue)")
    }

    /// Picked up: a solid background and a shadow, so it reads as floating above the list.
    func setLifted(_ lifted: Bool) {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // A card a shade lighter than the list in dark mode, white in light mode.
        layer.backgroundColor = lifted ? (dark ? NSColor(white: 0.27, alpha: 1) : .white).cgColor : nil
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = lifted ? 0.25 : 0
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: -2)
        layer.masksToBounds = false
    }
}

// MARK: - Features

/// Extras for the Dock itself. Each one is off until you turn it on, and nothing
/// runs for one that's off.
final class FeaturesSection: SettingsSection {
    private let previews = NSSwitch()
    private let delay = NSPopUpButton()
    private let quit = NSSwitch()
    private let keepRunning = KeepRunningList()

    init() {
        super.init(title: "Features")
        let width = Self.contentWidth

        // Dock
        let dockLock = NSSwitch()
        dockLock.state = DockLock.isOn ? .on : .off
        OptionsUI.bind(dockLock) { [unowned dockLock] in DockLock.setOn(dockLock.state == .on) }
        addGroup("Dock", [
            OptionsUI.row("Lock the Dock to one display",
                          detail: "Stops the Dock from moving to another display when the pointer pushes against its bottom edge. The Dock restarts once when you change this.",
                          dockLock, width: width),
        ], note: NSScreen.screensHaveSeparateSpaces ? nil
            : "Displays have separate Spaces is off (Desktop & Dock), so macOS already keeps the Dock on the main display. This setting takes effect once you turn that back on and log out.")

        // Window previews
        previews.state = WindowPreviewPrefs.isOn ? .on : .off
        OptionsUI.bind(previews) { [unowned self] in
            var on = previews.state == .on
            if on && !ModulePermissions.allowWindowPreviews() {
                on = false
                previews.state = .off
            }
            WindowPreviewPrefs.isOn = on
            delay.isEnabled = on
        }
        delay.addItems(withTitles: PreviewDelay.allCases.map(\.title))
        delay.selectItem(at: PreviewDelay.allCases.firstIndex(of: WindowPreviewPrefs.delay)!)
        delay.isEnabled = WindowPreviewPrefs.isOn
        OptionsUI.bind(delay) { [unowned self] in
            WindowPreviewPrefs.delay = PreviewDelay.allCases[delay.indexOfSelectedItem]
        }
        addGroup("Window Previews", [
            OptionsUI.row("Show window previews",
                          detail: "Rest the pointer on an app in the Dock to see its windows. Needs Screen Recording.",
                          previews, width: width),
            OptionsUI.row("Delay", delay, width: width),
        ])

        // Closing windows
        quit.state = AutoQuitPrefs.isOn ? .on : .off
        OptionsUI.bind(quit) { [unowned self] in
            AutoQuitPrefs.isOn = quit.state == .on
            keepRunning.isHidden = quit.state == .off
        }
        addGroup("Closing Windows", [
            OptionsUI.row("Quit an app when its last window closes", quit, width: width),
        ])
        keepRunning.isHidden = !AutoQuitPrefs.isOn
        addFullWidth(keepRunning)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Settings › Features › Keep Running: apps that stay open without windows.
/// Lists only apps that are installed.
final class KeepRunningList: NSStackView {
    private var group: NSView?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        let add = NSButton(title: "Add App…", target: nil, action: nil)
        add.controlSize = .small
        OptionsUI.bind(add) { [unowned self] in
            if let window { KeepRunningSheet.present(over: window) }
        }
        let header = NSStackView(views: [SettingsSection.heading("Keep Running"), NSView(), add])
        header.alignment = .centerY
        addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: AutoQuitPrefs.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func reload() {
        group?.removeFromSuperview()
        let apps = AutoQuitPrefs.keepRunning.map(AppInfo.lookUp).filter { $0.url != nil }
        var rows = apps.map(row)
        if rows.isEmpty {
            let none = NSTextField(labelWithString: "None")
            none.textColor = .secondaryLabelColor
            let row = NSStackView(views: [none])
            row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
            row.heightAnchor.constraint(equalToConstant: 40).isActive = true
            rows = [row]
        }
        let group = OptionsUI.group(rows, width: nil, dividerInset: 46)
        addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        self.group = group
    }

    private func row(_ app: AppInfo) -> NSView {
        let icon = NSImageView(image: app.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let name = NSTextField(labelWithString: app.name)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let remove = PerAppSection.removeButton(label: "Remove \(app.name)") {
            AutoQuitPrefs.keepRunning.removeAll { $0 == app.bundleID }
        }
        let row = NSStackView(views: [icon, name, NSView(), remove])
        row.spacing = 10
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return row
    }
}

/// Settings › Features › Keep Running › Add App…
@MainActor
enum KeepRunningSheet {
    private static let width: CGFloat = 440

    static func present(over window: NSWindow) {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let title = NSTextField(labelWithString: "Keep Apps Running")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let chooser = AppChooser(target: nil, selected: [])
        chooser.alreadyIn = Set(AutoQuitPrefs.keepRunning)

        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"
        let add = NSButton(title: "Add", target: nil, action: nil)
        add.keyEquivalent = "\r"
        add.isEnabled = false
        chooser.onChange = { [weak add] in add?.isEnabled = !chooser.selected.isEmpty }
        OptionsUI.bind(cancel) { [weak sheet, weak window] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }
        OptionsUI.bind(add) { [weak sheet, weak window] in
            guard let sheet else { return }
            let list = AutoQuitPrefs.keepRunning
            AutoQuitPrefs.keepRunning = list + chooser.selectedInOrder.filter { !list.contains($0) }
            window?.endSheet(sheet)
        }
        let buttons = NSStackView(views: [NSView(), cancel, add])

        let content = NSStackView(views: [title, chooser, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.setCustomSpacing(16, after: title)
        content.setCustomSpacing(18, after: chooser)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        for view in [chooser, buttons] {
            view.widthAnchor.constraint(equalToConstant: width - 44).isActive = true
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(equalToConstant: width).isActive = true

        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
        window.beginSheet(sheet)
        DebugHooks.shared.sheetConfirm = { [weak add] in add?.performClick(nil) }
        DebugHooks.shared.sheetCancel = { [weak cancel] in cancel?.performClick(nil) }
    }
}

// MARK: - General

final class GeneralSection: SettingsSection {
    private let loginSwitch = NSSwitch()
    private let colorWell = NSColorWell(style: .minimal)

    init() {
        super.init(title: "General")
        let width = Self.contentWidth

        // Startup
        loginSwitch.state = LoginItem.isEnabled ? .on : .off
        loginSwitch.isEnabled = LoginItem.isInstalledCopy
        OptionsUI.bind(loginSwitch) { [unowned self] in
            LoginItem.setEnabled(loginSwitch.state == .on)
            loginSwitch.state = LoginItem.isEnabled ? .on : .off
        }
        let version = NSTextField(labelWithString:
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
        version.textColor = .secondaryLabelColor
        addGroup("Startup", [
            OptionsUI.row("Open at Login", detail: LoginItem.isInstalledCopy ? nil
                : "Only the copy in the Applications folder can open at login.", loginSwitch, width: width),
            OptionsUI.row("Version", version, width: width),
        ])

        // Style
        let style = Self.popup(ModuleStyle.allCases.map(\.title), selected: ModuleStyle.allCases.firstIndex(of: PanelPrefs.moduleStyle)!) {
            PanelPrefs.moduleStyle = ModuleStyle.allCases[$0]
        }
        let background = Self.popup(PanelBackground.allCases.map(\.title),
                                    selected: PanelBackground.allCases.firstIndex(of: PanelPrefs.background)!) {
            [unowned self] index in
            PanelPrefs.background = PanelBackground.allCases[index]
            colorWell.isEnabled = PanelPrefs.background.usesColor
        }
        let iconColor = NSSegmentedControl(labels: IconColor.allCases.map(\.title), trackingMode: .selectOne,
                                           target: nil, action: nil)
        iconColor.selectedSegment = IconColor.allCases.firstIndex(of: PanelPrefs.iconColor)!
        OptionsUI.bind(iconColor) { [unowned iconColor] in
            PanelPrefs.iconColor = IconColor.allCases[iconColor.selectedSegment]
        }
        colorWell.supportsAlpha = true
        colorWell.color = PanelPrefs.color
        colorWell.isEnabled = PanelPrefs.background.usesColor
        OptionsUI.bind(colorWell) { [unowned self] in PanelPrefs.color = colorWell.color }
        addGroup("Style", [
            OptionsUI.row("Module style", style, width: width),
            OptionsUI.row("Icon colour", detail: "The Colored style always uses white.", iconColor, width: width),
            OptionsUI.row("Panel background", background, width: width),
            OptionsUI.row("Colour", colorWell, width: width),
        ])

        // Scrolling
        let scrolling = NSSwitch()
        scrolling.state = PanelPrefs.scrolling ? .on : .off
        OptionsUI.bind(scrolling) { [unowned scrolling] in PanelPrefs.scrolling = scrolling.state == .on }
        addGroup("Scrolling", [
            OptionsUI.row("Scroll in panels",
                          detail: "Scroll over a panel to reach modules that don't fit, instead of hiding them.",
                          scrolling, width: width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private static func popup(_ titles: [String], selected: Int, _ changed: @escaping (Int) -> Void) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: titles)
        popup.selectItem(at: selected)
        OptionsUI.bind(popup) { [weak popup] in
            if let popup { changed(popup.indexOfSelectedItem) }
        }
        return popup
    }
}

// MARK: - Trays and tiles

extension NSPasteboard.PasteboardType {
    static let moduleTile = NSPasteboard.PasteboardType("com.speeddock.module-tile")
}

/// One panel's row of module tiles on the Layout page; tiles can be dragged in and
/// between rows. Tiles shrink as a panel fills up; past that, the row scrolls sideways.
final class ModuleTray: NSView {
    enum Kind {
        case left, right

        var side: PanelSide {
            switch self {
            case .left: .left
            case .right: .right
            }
        }
    }

    static let padding: CGFloat = 8
    static let spacing: CGFloat = 4
    static var height: CGFloat { ModuleTile.height + 2 * padding }

    let kind: Kind
    var onDrop: ((ModuleID, Int) -> Void)?
    var menuForModule: ((ModuleID) -> NSMenu)?

    private let stack = NSStackView()
    private let scroll = NSScrollView()
    private let document = NSView()
    private let placeholder = NSTextField(labelWithString: "Drag modules here")
    /// A panel that's off is dimmed and takes no drops (its modules can still be
    /// dragged out).
    var isOn = true {
        didSet {
            alphaValue = isOn ? 1 : 0.45
            updatePlaceholder()
        }
    }
    private let indicator = NSView()
    private var tiles: [ModuleTile] = []
    private var dropTargeted = false { didSet { needsDisplay = true } }
    /// A full tray scrolls while a tile is held near either end.
    private lazy var autoscroller = DragAutoscroller(scroll, axis: .horizontal, inset: 28, maxSpeed: 400)
    /// The tile being dragged over the tray, and the pointer in window coordinates.
    private var hovering: (id: ModuleID, pointer: NSPoint)?

    /// The left panel's tiles start at its right end, next to the Dock.
    private var rightToLeft: Bool { kind == .left }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        registerForDraggedTypes([.moduleTile])

        stack.orientation = .horizontal
        stack.spacing = Self.spacing
        stack.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        document.translatesAutoresizingMaskIntoConstraints = false

        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        placeholder.font = .systemFont(ofSize: 11)
        placeholder.textColor = .secondaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)

        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 1.5
        indicator.isHidden = true
        addSubview(indicator)

        translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        let fill = document.widthAnchor.constraint(equalTo: clip.widthAnchor)
        fill.priority = .defaultLow
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.heightAnchor.constraint(equalTo: clip.heightAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            document.widthAnchor.constraint(greaterThanOrEqualTo: stack.widthAnchor, constant: 2 * Self.padding - 2),
            fill,
            stack.centerYAnchor.constraint(equalTo: document.centerYAnchor),
            rightToLeft
                ? stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -(Self.padding - 1))
                : stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Self.padding - 1),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // The tiles slide under a resting pointer, so the drop spot moves with them.
        autoscroller.onScroll = { [unowned self] in updateIndicator() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var ids: [ModuleID] = []
    private var sizeOf: (ModuleID) -> Int = { _ in 1 }
    private var sharedSlots = 0
    private var laidOutWidth: CGFloat = 0

    /// Tiles shrink when a panel holds many modules. A wide module's tile is as long
    /// as the room it takes in the panel. `slots` sizes the tiles for that many icons
    /// of room, so two trays can share a tile size.
    func show(_ ids: [ModuleID], size: @escaping (ModuleID) -> Int, slots shared: Int = 0) {
        self.ids = ids
        sizeOf = size
        sharedSlots = shared
        tiles.forEach { $0.removeFromSuperview() }
        let width = bounds.width > 0 ? bounds.width : 240
        laidOutWidth = width
        let slots = CGFloat(max(ids.reduce(0) { $0 + size($1) }, shared, 1))
        let room = width - 2 * Self.padding - Self.spacing * (slots - 1)
        let unit = max(ModuleTile.minWidth, min(ModuleTile.fullWidth, (room / slots).rounded(.down)))
        tiles = ids.map { id in
            let tile = ModuleTile(id: id, unit: unit, size: size(id))
            tile.menuProvider = { [weak self] in self?.menuForModule?(id) }
            tile.onDragChange = { [weak self] in self?.updatePlaceholder() }
            stack.addArrangedSubview(tile)
            return tile
        }
        updatePlaceholder()
        // A full left panel shows its end next to the Dock.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            layoutSubtreeIfNeeded()
            let x = rightToLeft ? max(0, document.frame.width - scroll.contentView.bounds.width) : 0
            scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func updatePlaceholder() {
        placeholder.isHidden = isOn && tiles.contains { !$0.isHidden }
        placeholder.stringValue = isOn ? "Drag modules here" : "Panel off"
    }

    /// Wider or narrower (the window resized): lay the tiles out again, after this
    /// layout pass.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard abs(newSize.width - laidOutWidth) >= 1, !ids.isEmpty else { return }
        laidOutWidth = newSize.width
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            show(ids, size: sizeOf, slots: sharedSlots)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        path.fill()
        if dropTargeted {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        }
        path.stroke()
    }

    // MARK: Dropping

    private static func read(_ info: NSDraggingInfo) -> ModuleID? {
        info.draggingPasteboard.string(forType: .moduleTile).flatMap(ModuleID.init(rawValue:))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    /// Also sent every so often while the pointer rests.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isOn, let id = Self.read(sender) else { return [] }
        dragMoved(id, to: sender.draggingLocation)
        return .move
    }

    private func dragMoved(_ id: ModuleID, to pointer: NSPoint) {
        dropTargeted = true
        hovering = (id, pointer)
        updateIndicator()
        autoscroller.update(windowPoint: pointer)
    }

    private func updateIndicator() {
        guard let hovering else { return }
        showIndicator(at: insertionIndex(at: convert(hovering.pointer, from: nil), excluding: hovering.id),
                      excluding: hovering.id)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { endTargeting() }
    override func draggingEnded(_ sender: NSDraggingInfo) { endTargeting() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isOn, let id = Self.read(sender) else { return false }
        let index = insertionIndex(at: convert(sender.draggingLocation, from: nil), excluding: id)
        endTargeting()
        // After the drag session finishes with the tile, which the change replaces.
        DispatchQueue.main.async { [weak self] in self?.onDrop?(id, index) }
        return true
    }

    private func endTargeting() {
        autoscroller.stop()
        hovering = nil
        dropTargeted = false
        indicator.isHidden = true
    }

    /// Debug only: drags the first tile and holds the pointer still at `fraction` of
    /// the tray's width for `seconds`, then cancels. Logs how far the tray scrolled.
    func simulateRest(at fraction: CGFloat, seconds: Double) {
        guard let tile = tiles.first else { return }
        tile.isHidden = true
        updatePlaceholder()
        layoutSubtreeIfNeeded()
        let before = scroll.contentView.bounds.minX
        dragMoved(tile.id, to: convert(NSPoint(x: bounds.width * fraction, y: bounds.midY), to: nil))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            debugLog("tray rest: scrolled \(before) → \(scroll.contentView.bounds.minX) "
                     + "(can go 0 to \(document.frame.width - scroll.contentView.bounds.width))")
            endTargeting()
            tile.isHidden = false
            updatePlaceholder()
        }
    }

    /// The other tiles, the one nearest the Dock first.
    private func otherTiles(excluding id: ModuleID) -> [ModuleTile] {
        tiles.filter { $0.id != id && !$0.isHidden }
    }

    private func insertionIndex(at point: NSPoint, excluding id: ModuleID) -> Int {
        otherTiles(excluding: id).filter { tile in
            let mid = tile.frame(in: self).midX
            return rightToLeft ? mid > point.x : mid < point.x
        }.count
    }

    private func showIndicator(at index: Int, excluding id: ModuleID) {
        let others = otherTiles(excluding: id)
        let half = Self.spacing / 2
        let x: CGFloat
        if index < others.count {
            let frame = others[index].frame(in: self)
            x = rightToLeft ? frame.maxX + half : frame.minX - half
        } else if let last = others.last?.frame(in: self) {
            x = rightToLeft ? last.minX - half : last.maxX + half
        } else {
            x = rightToLeft ? bounds.maxX - Self.padding : Self.padding
        }
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        indicator.frame = NSRect(x: min(max(x, 2), bounds.width - 5) - 1.5, y: 8, width: 3, height: bounds.height - 16)
        indicator.isHidden = false
    }
}

/// A draggable module: its icon, drawn in the module style chosen in General (the
/// name is in the tooltip).
final class ModuleTile: NSView, NSDraggingSource {
    static let fullWidth: CGFloat = 40
    static let minWidth: CGFloat = 26
    static let height: CGFloat = 40

    let id: ModuleID
    var menuProvider: (() -> NSMenu?)?
    var onDragChange: (() -> Void)?
    private var mouseDownPoint: NSPoint?
    /// A module more than one icon wide: a faint outline shows how far it reaches.
    private let isWide: Bool

    /// `unit` is the width of one icon's room; a wide module's tile spans `size` of them.
    init(id: ModuleID, unit: CGFloat = fullWidth, size: Int = 1) {
        self.id = id
        let width = unit * CGFloat(size) + ModuleTray.spacing * CGFloat(size - 1)
        isWide = size > 1
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        toolTip = "\(id.title): \(id.summary)"

        let icon = SymbolTile(symbol: id.symbol, color: id.color, size: min(32, unit - 4),
                              style: PanelPrefs.moduleStyle)
        addSubview(icon)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: Self.height),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(id.title)
        setAccessibilityHelp("Drag to move, or open the menu for options.")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func draw(_ dirtyRect: NSRect) {
        guard isWide else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        path.stroke()
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = menuProvider?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height), in: self)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
        mouseDownPoint = nil

        let item = NSPasteboardItem()
        item.setString(id.rawValue, forType: .moduleTile)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        dragItem.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    /// The tile leaves its tray while dragged, so the others close up like in the Dock.
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        NSCursor.closedHand.push()
        isHidden = true
        onDragChange?()
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        NSCursor.pop()
        isHidden = false
        onDragChange?()
    }

    /// This tile's frame in `view`'s coordinates.
    func frame(in view: NSView) -> NSRect { convert(bounds, to: view) }
}
