import AppKit

// MARK: - Modules

/// Every module, grouped by `ModuleCategory`, with an on/off switch, a size for those
/// that come in more than one, and an Options button for those with options.
final class ModulesSection: SettingsSection {
    private var switches: [ModuleID: NSSwitch] = [:]
    private var sizes: [ModuleID: NSPopUpButton] = [:]
    private var settings: ModuleSettings { .shared }

    init() {
        super.init(title: "Modules",
                   subtitle: "Turn modules on or off. Modules that are on appear in the panels. A few come in more than one size.")
        addFullWidth(SettingsList(groups: ModuleCategory.allCases.map { ($0.title, $0.modules.map(row(for:))) }))
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: ModuleSettings.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func reload() {
        for (id, control) in switches {
            let on = settings.layout.side(of: id) != nil
            control.state = on ? .on : .off
            // Missing hardware: can't be turned on, but one that's on can be turned off.
            control.isEnabled = on || id.isSupported
        }
        for (id, popup) in sizes {
            popup.selectItem(at: id.sizes.firstIndex(of: settings.layout.size(of: id)) ?? 0)
        }
    }

    private func row(for id: ModuleID) -> NSView {
        let title = NSTextField(labelWithString: id.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let summary = NSTextField(labelWithString: id.isSupported ? id.summary : "Not available on this Mac.")
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        let text = NSStackView(views: [title, summary])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        let control = NSSwitch()
        switches[id] = control
        OptionsUI.bind(control) { [unowned self, unowned control] in
            settings.setEnabled(id, control.state == .on)
        }
        control.setAccessibilityLabel(id.title)

        var views: [NSView] = [SymbolTile(symbol: id.symbol, color: id.color, size: 30), text, NSView()]
        if id.isResizable {
            let popup = NSPopUpButton()
            popup.controlSize = .small
            for size in id.sizes {
                popup.addItem(withTitle: ModuleSize.title(size))
                popup.lastItem?.toolTip = ModuleSize.detail(size)
            }
            popup.toolTip = "How much room it takes in its panel"
            popup.setAccessibilityLabel("\(id.title) size")
            OptionsUI.bind(popup) { [unowned self, unowned popup] in
                settings.setSize(id, id.sizes[popup.indexOfSelectedItem])
            }
            sizes[id] = popup
            views.append(popup)
        }
        if id.hasOptions {
            let options = NSButton(title: "Options…", target: nil, action: nil)
            options.controlSize = .small
            options.setAccessibilityLabel("\(id.title) options")
            OptionsUI.bind(options) { [weak self] in
                guard let window = self?.window else { return }
                ModuleOptionsSheet.present(id, over: window)
            }
            views.append(options)
        }
        views.append(control)
        let row = NSStackView(views: views)
        row.spacing = 12
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 14)
        row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        return row
    }

    private static let rowHeight: CGFloat = 52
}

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

// MARK: - Panels

/// The two panels, each on its own row with an on/off switch. Drag modules between
/// them; the first module in a row sits next to the Dock.
final class PanelsSection: SettingsSection {
    /// The width of the detail area at the window's smallest size.
    static var width: CGFloat { ModuleTray.width + 2 * inset }

    private let leftTray = ModuleTray(kind: .left)
    private let rightTray = ModuleTray(kind: .right)
    private let leftSwitch = NSSwitch()
    private let rightSwitch = NSSwitch()
    /// Each panel's title and description; they change when the Dock changes edge.
    private var labels: [PanelSide: (title: NSTextField, detail: NSTextField)] = [:]
    private var settings: ModuleSettings { .shared }

    init() {
        super.init(title: "Panels",
                   subtitle: "Drag modules between the panels. Turn modules on or off in Modules.")
        for tray in [leftTray, rightTray] {
            tray.onDrop = { [unowned self, unowned tray] id, index in
                settings.place(id, on: tray.kind.side, at: index)
            }
            tray.menuForModule = { [unowned self] id in menu(for: id) }
        }
        for (side, toggle, tray) in [(PanelSide.left, leftSwitch, leftTray), (.right, rightSwitch, rightTray)] {
            OptionsUI.bind(toggle) { [unowned self, unowned toggle] in
                settings.setPanel(side, on: toggle.state == .on)
            }
            let title = NSTextField(labelWithString: "")
            let detail = NSTextField(labelWithString: "")
            labels[side] = (title, detail)
            let header = Self.header(title, detail, toggle)
            addFullWidth(header)
            stack.setCustomSpacing(10, after: header)
            addFullWidth(tray)
            stack.setCustomSpacing(26, after: tray)
        }
        reload()
        for name in [ModuleSettings.didChange, PanelPrefs.didChange, DockPanels.edgeDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func reload() {
        let edge = DockEdge.current
        for (side, toggle) in [(PanelSide.left, leftSwitch), (.right, rightSwitch)] {
            labels[side]?.title.stringValue = side.title(edge)
            labels[side]?.detail.stringValue = side.detail(edge)
            toggle.setAccessibilityLabel(side.name(edge))
        }
        let layout = settings.layout
        leftTray.show(layout.left)
        rightTray.show(layout.right)
        leftTray.isOn = layout.leftOn
        rightTray.isOn = layout.rightOn
        leftSwitch.state = layout.leftOn ? .on : .off
        rightSwitch.state = layout.rightOn ? .on : .off
    }

    private static func header(_ title: NSTextField, _ detail: NSTextField, _ toggle: NSSwitch) -> NSView {
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSStackView(views: [text, NSView(), toggle])
        row.alignment = .centerY
        return row
    }

    /// The keyboard-free alternative to dragging.
    private func menu(for id: ModuleID) -> NSMenu {
        let layout = settings.layout
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let side = layout.side(of: id) else { return menu }
        let edge = DockEdge.current
        for target in [PanelSide.left, .right] {
            menu.addItem(ActionMenuItem(target.title(edge), checked: side == target) { [unowned self] in
                if side != target { settings.place(id, on: target, at: .max) }
            })
        }
        let row = side == .left ? layout.left : layout.right
        let index = row.firstIndex(of: id)!
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Move Toward the Dock", enabled: index > 0) { [unowned self] in
            settings.place(id, on: side, at: index - 1)
        })
        menu.addItem(ActionMenuItem("Move Away from the Dock", enabled: index < row.count - 1) { [unowned self] in
            settings.place(id, on: side, at: index + 1)
        })
        menu.addItem(.separator())
        if id.isResizable { menu.addItem(ModuleSize.menuItem(for: id)) }
        menu.addItem(ActionMenuItem("Turn Off") { [unowned self] in settings.setEnabled(id, false) })
        return menu
    }
}

// MARK: - Priority

/// The order in which modules hide when a panel runs out of room: a list you drag
/// to reorder; the bottom one hides first.
final class PrioritySection: SettingsSection {
    private let list = PriorityList()
    private let box = GroupBox()
    private let empty = SettingsSection.caption("Modules you place in a panel show up here.", size: 12)
    private let scrollingNote = SettingsSection.caption(
        "Not used while “Scroll in panels” is on (General): nothing hides, you scroll to it instead.", size: 12)
    private var contentHeight: NSLayoutConstraint!
    private var settings: ModuleSettings { .shared }

    init() {
        super.init(title: "Priority",
                   subtitle: "When the Dock grows and a panel runs out of room, modules hide from the bottom of this list up. A wide module that doesn't fit in the room that's left gives it to smaller ones below it. Drag to reorder.")
        list.onMove = { [unowned self] id, index in settings.prioritize(id, at: index) }
        list.menuForModule = { [unowned self] id in menu(for: id) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        // Exactly as wide as the scroll view, so the rows end at the box's edge.
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        scroll.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        contentHeight = list.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            contentHeight,
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        Self.flexibleHeight(scroll, content: list.heightAnchor)
        scrollingNote.textColor = .systemOrange
        addFullWidth(scrollingNote)
        stack.setCustomSpacing(12, after: scrollingNote)
        addFullWidth(box)
        stack.addArrangedSubview(empty)

        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: PanelPrefs.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: ModuleSettings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: DockPanels.edgeDidChange, object: nil)
        DebugHooks.shared.priorityDrag = { [weak self] from, to in self?.list.simulateDrag(from: from, to: to) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func reload() {
        let order = settings.layout.enabledByPriority
        let layout = settings.layout
        let edge = DockEdge.current
        list.show(order) { id in
            let panel = (layout.side(of: id) ?? .left).name(edge)
            return id.isResizable ? "\(panel) · \(ModuleSize.detail(layout.size(of: id)))" : panel
        }
        contentHeight.constant = CGFloat(order.count) * PriorityList.rowHeight
        box.isHidden = order.isEmpty
        empty.isHidden = !order.isEmpty
        let scrolling = PanelPrefs.scrolling
        scrollingNote.isHidden = !scrolling
        box.alphaValue = scrolling ? 0.4 : 1
        list.isEnabled = !scrolling
    }

    /// The keyboard-free alternative to dragging.
    private func menu(for id: ModuleID) -> NSMenu {
        let order = settings.layout.enabledByPriority
        let index = order.firstIndex(of: id) ?? 0
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem("Keep Longer", enabled: index > 0) { [unowned self] in
            settings.prioritize(id, at: index - 1)
        })
        menu.addItem(ActionMenuItem("Hide Sooner", enabled: index < order.count - 1) { [unowned self] in
            settings.prioritize(id, at: index + 1)
        })
        return menu
    }
}

/// A list you reorder by dragging a row: the row follows the pointer exactly and
/// the others slide out of its way. Every row's position comes from one order, so
/// rows can't end up on top of each other; the new order is saved on release.
final class PriorityList: NSView {
    static let rowHeight: CGFloat = 52

    var onMove: ((ModuleID, Int) -> Void)?
    var menuForModule: ((ModuleID) -> NSMenu?)?

    private var order: [ModuleID] = []
    private var rows: [ModuleID: PriorityRow] = [:]
    private var detailFor: (ModuleID) -> String = { _ in "" }
    private var drag: Drag?

    private struct Drag {
        let id: ModuleID
        let from: Int
        var to: Int
        /// Where in the row the pointer grabbed it, so the row doesn't jump.
        let grab: CGFloat
        let start: NSPoint
        var started = false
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

    /// Rank and "kept longest" / "hides first" follow the rows as they move.
    private func updateLabels(for arrangement: [ModuleID]) {
        for (index, id) in arrangement.enumerated() {
            let hint = arrangement.count < 2 ? "" : index == 0 ? " · kept longest"
                : index == arrangement.count - 1 ? " · hides first" : ""
            rows[id]?.configure(rank: index + 1, detail: detailFor(id) + hint)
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

    override func mouseDragged(with event: NSEvent) {
        guard var drag, let row = rows[drag.id] else { return }
        autoscroll(with: event) // keeps the list moving near the scroll view's edges
        let point = convert(event.locationInWindow, from: nil)
        if !drag.started {
            guard hypot(point.x - drag.start.x, point.y - drag.start.y) > 3 else { return }
            drag.started = true
            addSubview(row, positioned: .above, relativeTo: nil)
            row.setLifted(true)
            NSCursor.closedHand.push()
        }
        let top = min(max(point.y - drag.grab, 0), CGFloat(order.count - 1) * Self.rowHeight)
        row.setFrameOrigin(NSPoint(x: 0, y: top))
        let target = min(max(Int((top + Self.rowHeight / 2) / Self.rowHeight), 0), order.count - 1)
        if target != drag.to {
            drag.to = target
            arrangeOthers(around: drag)
        }
        self.drag = drag
    }

    override func mouseUp(with event: NSEvent) {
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

    init() {
        super.init(title: "Features", subtitle: "Extras for the Dock itself. Nothing runs for a feature that's off.")
        let width = Self.contentWidth

        // Dock
        let dockLock = NSSwitch()
        dockLock.state = DockLock.isOn ? .on : .off
        OptionsUI.bind(dockLock) { [unowned dockLock] in DockLock.setOn(dockLock.state == .on) }
        addGroup("Dock", [
            OptionsUI.row("Lock the Dock to one display",
                          detail: "Stops the Dock from moving to another display when the pointer pushes against that display's bottom edge, so Displays have separate Spaces can stay on. Uses the Dock's own hidden setting; the Dock restarts once when you change this.",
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
                          detail: "Rest the pointer on a running app in the Dock to see its windows. Click one to bring it forward, or its × to close it. Shows the windows on the Spaces you're on, and minimized ones. Pictures need Screen Recording.",
                          previews, width: width),
            OptionsUI.row("Delay", detail: "How long the pointer rests on an icon before the previews appear.",
                          delay, width: width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

// MARK: - General

final class GeneralSection: SettingsSection {
    private let loginSwitch = NSSwitch()
    private let colorWell = NSColorWell(style: .minimal)

    init() {
        super.init(title: "General", subtitle: "How SpeedDock starts, looks and scrolls.")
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
            OptionsUI.row("Open at Login", detail: LoginItem.isInstalledCopy
                ? "Start SpeedDock when you log in to your Mac."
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
            OptionsUI.row("Module style", detail: "Simple symbols, app-like coloured icons, or bold symbols on solid plates.",
                          style, width: width),
            OptionsUI.row("Icon colour", detail: "White or black symbols whatever the system appearance, or Automatic to follow Light and Dark mode. The Colored style always uses white.",
                          iconColor, width: width),
            OptionsUI.row("Panel background", detail: "Liquid Glass (Dock Glass matches the Dock), a colour of your own, or none.",
                          background, width: width),
            OptionsUI.row("Colour", detail: "For Tinted Glass and Solid Colour. Its opacity sets how strong the tint is; Solid Colour is always opaque.",
                          colorWell, width: width),
        ])

        // Scrolling
        let scrolling = NSSwitch()
        scrolling.state = PanelPrefs.scrolling ? .on : .off
        OptionsUI.bind(scrolling) { [unowned scrolling] in PanelPrefs.scrolling = scrolling.state == .on }
        addGroup("Scrolling", [
            OptionsUI.row("Scroll in panels",
                          detail: "Scroll up, down or sideways over a panel to reach modules that don't fit, instead of hiding them by priority. Every module in a panel stays loaded.",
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

/// One panel's row of module tiles; tiles can be dragged in and between rows.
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

    static let padding: CGFloat = 12
    static let spacing: CGFloat = 6
    static var height: CGFloat { ModuleTile.height + 20 }
    /// The width at the window's smallest size; it widens with the window.
    static let width: CGFloat = 622

    let kind: Kind
    var onDrop: ((ModuleID, Int) -> Void)?
    var menuForModule: ((ModuleID) -> NSMenu)?

    private let stack = NSStackView()
    private let placeholder = NSTextField(labelWithString: "Drag modules here")
    /// A panel that's off is dimmed and takes no drops (its modules can still be
    /// dragged out).
    var isOn = true {
        didSet {
            alphaValue = isOn ? 1 : 0.45
            placeholder.stringValue = isOn ? "Drag modules here" : "Panel off"
            if !isOn { placeholder.isHidden = false }
            updatePlaceholder()
        }
    }
    private let indicator = NSView()
    private var tiles: [ModuleTile] = []
    private var dropTargeted = false { didSet { needsDisplay = true } }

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
        addSubview(stack)

        placeholder.font = .systemFont(ofSize: 11)
        placeholder.textColor = .secondaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)

        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 1.5
        indicator.isHidden = true
        addSubview(indicator)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            rightToLeft
                ? stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.padding)
                : stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.padding),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var ids: [ModuleID] = []
    private var laidOutWidth: CGFloat = 0

    /// Tiles shrink, and drop their names, when a panel holds many modules. A wide
    /// module's tile is as long as the room it takes in the panel.
    func show(_ ids: [ModuleID]) {
        self.ids = ids
        tiles.forEach { $0.removeFromSuperview() }
        let width = bounds.width > 0 ? bounds.width : Self.width
        laidOutWidth = width
        let layout = ModuleSettings.shared.layout
        let slots = CGFloat(max(ids.reduce(0) { $0 + layout.size(of: $1) }, 1))
        let room = width - 2 * Self.padding - Self.spacing * (slots - 1)
        let unit = max(32, min(ModuleTile.fullWidth, (room / slots).rounded(.down)))
        tiles = ids.map { id in
            let tile = ModuleTile(id: id, unit: unit, size: layout.size(of: id))
            tile.menuProvider = { [weak self] in self?.menuForModule?(id) }
            tile.onDragChange = { [weak self] in self?.updatePlaceholder() }
            stack.addArrangedSubview(tile)
            return tile
        }
        updatePlaceholder()
    }

    private func updatePlaceholder() {
        placeholder.isHidden = tiles.contains { !$0.isHidden }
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
            show(ids)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        path.fill()
        if dropTargeted {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        }
        path.stroke()
    }

    // MARK: Dropping

    private static func read(_ info: NSDraggingInfo) -> ModuleID? {
        info.draggingPasteboard.string(forType: .moduleTile).flatMap(ModuleID.init(rawValue:))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isOn, let id = Self.read(sender) else { return [] }
        dropTargeted = true
        showIndicator(at: insertionIndex(at: convert(sender.draggingLocation, from: nil), excluding: id),
                      excluding: id)
        return .move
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
        dropTargeted = false
        indicator.isHidden = true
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
        indicator.frame = NSRect(x: x - 1.5, y: 14, width: 3, height: bounds.height - 28)
        indicator.isHidden = false
    }
}

/// A draggable module: its icon and name.
final class ModuleTile: NSView, NSDraggingSource {
    static let fullWidth: CGFloat = 60
    static let height: CGFloat = 64

    let id: ModuleID
    var menuProvider: (() -> NSMenu?)?
    var onDragChange: (() -> Void)?
    private var mouseDownPoint: NSPoint?
    /// A module more than one icon wide: a faint outline shows how far it reaches.
    private let isWide: Bool

    /// `unit` is the width of one icon's room; a wide module's tile spans `size` of them.
    /// Narrower than full width, the tile shows only its icon (the name is in the tooltip).
    init(id: ModuleID, unit: CGFloat = fullWidth, size: Int = 1) {
        self.id = id
        let width = unit * CGFloat(size) + ModuleTray.spacing * CGFloat(size - 1)
        isWide = size > 1
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        let compact = unit < Self.fullWidth - 4
        toolTip = "\(id.title): \(id.summary)"

        // Drawn in the module style chosen in General, like the buttons in the panels.
        let icon = SymbolTile(symbol: id.symbol, color: id.color, size: compact ? min(40, unit - 2) : 40,
                              style: PanelPrefs.moduleStyle)
        let stack = NSStackView(views: [icon])
        if !compact {
            let title = NSTextField(labelWithString: id.title)
            title.font = .systemFont(ofSize: 10, weight: .medium)
            title.alignment = .center
            title.lineBreakMode = .byTruncatingTail
            title.widthAnchor.constraint(lessThanOrEqualToConstant: width + 4).isActive = true
            stack.addArrangedSubview(title)
        }
        stack.orientation = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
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
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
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
