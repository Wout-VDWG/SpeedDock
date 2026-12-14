import AppKit

// MARK: - Layout

/// One layout's page: which apps use it, the two panels with the Dock between them
/// (drag modules in and between them), and below them the modules (on/off, size,
/// options) or the order they hide in when room runs out.
final class LayoutSection: SettingsSection {
    /// The width of the detail area at the window's smallest size.
    static let width: CGFloat = 678

    let layoutID: String
    private var settings: ModuleSettings { .shared }
    private var layout: ModuleLayout { settings.modules(layoutID) }

    private let showing = Badge("Showing now")
    private let actions = NSButton()
    private let status = FlowView()
    private let strip = PanelStrip()
    private let tabs = NSSegmentedControl(labels: ["Modules", "Priority"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private var modulesList: SettingsList!
    private let priorityView = NSStackView()
    private let priorityList = PriorityList()
    private let priorityBox = GroupBox()
    private let priorityEmpty = SettingsSection.caption("No modules in the panels.", size: 12)
    private let scrollingNote = SettingsSection.caption("Not used while Scroll in Panels is on (General).", size: 12)
    private var priorityHeight: NSLayoutConstraint!
    private var switches: [ModuleID: NSSwitch] = [:]
    private var sizes: [ModuleID: NSPopUpButton] = [:]

    /// The tab shown last, so other layouts open on it too.
    private static var lastTab = 0

    init(layoutID: String) {
        self.layoutID = layoutID
        super.init(title: "", accessories: [showing, actions])

        actions.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Layout actions")
        actions.bezelStyle = .push
        actions.setAccessibilityLabel("Layout actions")
        actions.toolTip = "Rename, duplicate or delete this layout"
        OptionsUI.bind(actions) { [unowned self] in showActions() }

        addFullWidth(status)
        stack.setCustomSpacing(14, after: status)

        for tray in [strip.leftTray, strip.rightTray] {
            tray.onDrop = { [unowned self, unowned tray] id, index in
                settings.place(id, on: tray.kind.side, at: index, in: layoutID)
            }
            tray.menuForModule = { [unowned self] id in trayMenu(for: id) }
        }
        for (side, toggle) in [(PanelSide.left, strip.leftSwitch), (.right, strip.rightSwitch)] {
            OptionsUI.bind(toggle) { [unowned self, unowned toggle] in
                settings.setPanel(side, on: toggle.state == .on, in: layoutID)
            }
        }
        addFullWidth(strip)
        stack.setCustomSpacing(16, after: strip)

        tabs.selectedSegment = Self.lastTab
        tabs.setAccessibilityLabel("Modules or priority")
        OptionsUI.bind(tabs) { [unowned self] in
            Self.lastTab = tabs.selectedSegment
            showTab()
        }
        stack.addArrangedSubview(tabs)
        stack.setCustomSpacing(14, after: tabs)

        modulesList = SettingsList(groups: ModuleCategory.allCases.map { ($0.title, $0.modules.map(moduleRow(for:))) })
        addFullWidth(modulesList)
        buildPriority()
        addFullWidth(priorityView)
        showTab()

        reload()
        for name in [ModuleSettings.didChange, ModuleSettings.activeDidChange,
                     PanelPrefs.didChange, DockPanels.edgeDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
        DebugHooks.shared.priorityDrag = { [weak self] from, to in self?.priorityList.simulateDrag(from: from, to: to) }
        DebugHooks.shared.dragRest = { [weak self] target, row, at, seconds in
            guard let self else { return }
            switch target {
            case "left": strip.leftTray.simulateRest(at: at, seconds: seconds)
            case "right": strip.rightTray.simulateRest(at: at, seconds: seconds)
            default: priorityList.simulateRest(row: row, at: at, seconds: seconds)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func selectTab(_ index: Int) {
        tabs.selectedSegment = index
        Self.lastTab = index
        showTab()
    }

    private func showTab() {
        modulesList.isHidden = tabs.selectedSegment != 0
        priorityView.isHidden = tabs.selectedSegment != 1
    }

    @objc private func reload() {
        guard let named = settings.named(layoutID) else { return } // deleted: the window moves on
        titleLabel.stringValue = named.name
        // Only worth saying once there's another layout it could be.
        showing.isHidden = settings.named.isEmpty || settings.activeID != layoutID
        reloadStatus(named)

        let layout = named.modules
        let edge = DockEdge.current
        strip.setEdge(edge)
        // Both panels' tiles the same size: the size that fits the fuller one.
        let slots = max(layout.left.reduce(0) { $0 + layout.size(of: $1) },
                        layout.right.reduce(0) { $0 + layout.size(of: $1) })
        strip.leftTray.show(layout.left, size: layout.size(of:), slots: slots)
        strip.rightTray.show(layout.right, size: layout.size(of:), slots: slots)
        strip.leftTray.isOn = layout.leftOn
        strip.rightTray.isOn = layout.rightOn
        strip.leftSwitch.state = layout.leftOn ? .on : .off
        strip.rightSwitch.state = layout.rightOn ? .on : .off

        for (id, control) in switches {
            let on = layout.side(of: id) != nil
            control.state = on ? .on : .off
            // Missing hardware: can't be turned on, but one that's on can be turned off.
            control.isEnabled = on || id.isSupported
        }
        for (id, popup) in sizes {
            popup.selectItem(at: id.sizes.firstIndex(of: layout.size(of: id)) ?? 0)
        }
        reloadPriority(layout, edge: edge)
    }

    /// The line under the title: the apps that use this layout. Default has none.
    private func reloadStatus(_ named: NamedLayout) {
        status.isHidden = named.isDefault
        var items: [NSView] = []
        if !named.isDefault {
            let label = NSTextField(labelWithString: "Used for")
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            items.append(label)
            for app in named.apps {
                items.append(AppChip(AppInfo.lookUp(app)) { [unowned self] in
                    settings.assign(app: app, to: nil)
                })
            }
            let add = NSButton(title: "Add App…", target: nil, action: nil)
            add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            add.imagePosition = .imageLeading
            add.controlSize = .small
            add.bezelStyle = .push
            OptionsUI.bind(add) { [unowned self] in
                guard let window else { return }
                AddAppsSheet.present(over: window, target: layoutID)
            }
            items.append(add)
        }
        status.setItems(items)
    }

    // MARK: Actions

    private func showActions() {
        guard let named = settings.named(layoutID) else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !named.isDefault {
            menu.addItem(ActionMenuItem("Rename…") { [unowned self] in rename() })
        }
        menu.addItem(ActionMenuItem("Duplicate") { [unowned self] in
            if let id = settings.duplicate(layoutID) { SettingsWindowController.show(pane: .layout(id)) }
        })
        if !named.isDefault {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem("Delete…") { [unowned self] in confirmDelete() })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.height + 4), in: actions)
    }

    private func rename() {
        guard let window, let named = settings.named(layoutID) else { return }
        let field = NSTextField(string: named.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let alert = NSAlert()
        alert.messageText = "Rename “\(named.name)”"
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .alertFirstButtonReturn else { return }
                self.settings.rename(self.layoutID, to: field.stringValue)
            }
        }
    }

    private func confirmDelete() {
        guard let window, let named = settings.named(layoutID) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(named.name)”?"
        alert.informativeText = named.apps.isEmpty
            ? "This can't be undone."
            : "Its apps will use Default again. This can't be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .alertFirstButtonReturn else { return }
                self.settings.delete(self.layoutID)
            }
        }
    }

    // MARK: Modules

    private func moduleRow(for id: ModuleID) -> NSView {
        let title = NSTextField(labelWithString: id.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.toolTip = id.summary
        var lines: [NSView] = [title]
        if !id.isSupported {
            let missing = NSTextField(labelWithString: "Not available on this Mac")
            missing.font = .systemFont(ofSize: 11)
            missing.textColor = .secondaryLabelColor
            lines.append(missing)
        }
        let text = NSStackView(views: lines)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let control = NSSwitch()
        switches[id] = control
        OptionsUI.bind(control) { [unowned self, unowned control] in
            settings.setEnabled(id, control.state == .on, in: layoutID)
        }
        control.setAccessibilityLabel(id.title)

        var views: [NSView] = [SymbolTile(symbol: id.symbol, color: id.color, size: 28), text, NSView()]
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
                settings.setSize(id, id.sizes[popup.indexOfSelectedItem], in: layoutID)
            }
            sizes[id] = popup
            views.append(popup)
        }
        if id.hasOptions {
            let options = NSButton(title: "Options…", target: nil, action: nil)
            options.controlSize = .small
            options.setAccessibilityLabel("\(id.title) options")
            options.toolTip = "Options are the same in every layout"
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
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return row
    }

    /// The keyboard-free alternative to dragging a tile.
    private func trayMenu(for id: ModuleID) -> NSMenu {
        let layout = layout
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let side = layout.side(of: id) else { return menu }
        let edge = DockEdge.current
        for target in [PanelSide.left, .right] {
            menu.addItem(ActionMenuItem(target.title(edge), checked: side == target) { [unowned self] in
                if side != target { settings.place(id, on: target, at: .max, in: layoutID) }
            })
        }
        let row = side == .left ? layout.left : layout.right
        let index = row.firstIndex(of: id)!
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Move Toward the Dock", enabled: index > 0) { [unowned self] in
            settings.place(id, on: side, at: index - 1, in: layoutID)
        })
        menu.addItem(ActionMenuItem("Move Away from the Dock", enabled: index < row.count - 1) { [unowned self] in
            settings.place(id, on: side, at: index + 1, in: layoutID)
        })
        menu.addItem(.separator())
        if id.isResizable { menu.addItem(ModuleSize.menuItem(for: id, in: layoutID)) }
        menu.addItem(ActionMenuItem("Turn Off") { [unowned self] in settings.setEnabled(id, false, in: layoutID) })
        return menu
    }

    // MARK: Priority

    private func buildPriority() {
        priorityList.onMove = { [unowned self] id, index in settings.prioritize(id, at: index, in: layoutID) }
        priorityList.menuForModule = { [unowned self] id in priorityMenu(for: id) }

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        // Exactly as wide as the scroll view, so the rows end at the box's edge.
        priorityList.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = priorityList
        scroll.translatesAutoresizingMaskIntoConstraints = false
        priorityBox.addSubview(scroll)
        priorityHeight = priorityList.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            priorityList.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            priorityList.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            priorityList.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            priorityHeight,
            scroll.topAnchor.constraint(equalTo: priorityBox.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: priorityBox.bottomAnchor, constant: -4),
            scroll.leadingAnchor.constraint(equalTo: priorityBox.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: priorityBox.trailingAnchor),
        ])
        Self.flexibleHeight(scroll, content: priorityList.heightAnchor)

        let intro = SettingsSection.caption("When a panel runs out of room, modules hide from the bottom up.", size: 12)
        scrollingNote.textColor = .systemOrange
        priorityView.orientation = .vertical
        priorityView.alignment = .leading
        priorityView.spacing = 10
        for view in [intro, scrollingNote, priorityBox, priorityEmpty] {
            priorityView.addArrangedSubview(view)
            if view !== priorityEmpty { view.widthAnchor.constraint(equalTo: priorityView.widthAnchor).isActive = true }
        }
    }

    private func reloadPriority(_ layout: ModuleLayout, edge: DockEdge) {
        let order = layout.enabledByPriority
        priorityList.show(order) { id in
            let panel = (layout.side(of: id) ?? .left).name(edge)
            return id.isResizable ? "\(panel) · \(ModuleSize.detail(layout.size(of: id)))" : panel
        }
        priorityHeight.constant = CGFloat(order.count) * PriorityList.rowHeight
        priorityBox.isHidden = order.isEmpty
        priorityEmpty.isHidden = !order.isEmpty
        let scrolling = PanelPrefs.scrolling
        scrollingNote.isHidden = !scrolling
        priorityBox.alphaValue = scrolling ? 0.4 : 1
        priorityList.isEnabled = !scrolling
    }

    /// The keyboard-free alternative to dragging.
    private func priorityMenu(for id: ModuleID) -> NSMenu {
        let order = layout.enabledByPriority
        let index = order.firstIndex(of: id) ?? 0
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem("Keep Longer", enabled: index > 0) { [unowned self] in
            settings.prioritize(id, at: index - 1, in: layoutID)
        })
        menu.addItem(ActionMenuItem("Hide Sooner", enabled: index < order.count - 1) { [unowned self] in
            settings.prioritize(id, at: index + 1, in: layoutID)
        })
        return menu
    }
}

/// The two panels side by side with the Dock between them, as they sit on screen,
/// and a switch for each panel under it.
final class PanelStrip: GroupBox {
    let leftTray = ModuleTray(kind: .left)
    let rightTray = ModuleTray(kind: .right)
    let leftSwitch = NSSwitch()
    let rightSwitch = NSSwitch()
    private let leftLabel = NSTextField(labelWithString: "")
    private let rightLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let dock = DockGlyph()
        dock.setAccessibilityLabel("The Dock")
        let row = NSStackView(views: [leftTray, dock, rightTray])
        row.spacing = 8
        row.alignment = .centerY
        leftTray.widthAnchor.constraint(equalTo: rightTray.widthAnchor).isActive = true

        for (toggle, label) in [(leftSwitch, leftLabel), (rightSwitch, rightLabel)] {
            toggle.controlSize = .small
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        let bottom = NSStackView(views: [leftSwitch, leftLabel, NSView(), rightLabel, rightSwitch])
        bottom.spacing = 6
        bottom.alignment = .centerY

        let column = NSStackView(views: [row, bottom])
        column.orientation = .vertical
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 10, right: 12)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
            bottom.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Names the panels by where they are now ("Left panel", "Top panel").
    func setEdge(_ edge: DockEdge) {
        leftLabel.stringValue = PanelSide.left.name(edge)
        rightLabel.stringValue = PanelSide.right.name(edge)
        leftSwitch.setAccessibilityLabel(PanelSide.left.name(edge))
        rightSwitch.setAccessibilityLabel(PanelSide.right.name(edge))
    }
}

/// A small drawing of the Dock: a rounded bar with a few app icons.
final class DockGlyph: NSView {
    private let size: NSSize

    init(size: NSSize = NSSize(width: 64, height: 40)) {
        self.size = size
        super.init(frame: NSRect(origin: .zero, size: size))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height * 0.3
        let bar = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        bar.fill()
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        bar.stroke()
        let icon = bounds.height * 0.45
        let gap = icon * 0.35
        var x = bounds.midX - (3 * icon + 2 * gap) / 2
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        for _ in 0..<3 {
            let rect = NSRect(x: x, y: bounds.midY - icon / 2, width: icon, height: icon)
            NSBezierPath(roundedRect: rect, xRadius: icon * 0.25, yRadius: icon * 0.25).fill()
            x += icon + gap
        }
    }
}

// MARK: - Per-App Layouts

/// Which app uses which layout, and how the panels switch between them.
final class PerAppSection: SettingsSection {
    private var settings: ModuleSettings { .shared }
    /// Everything under the title; rebuilt when layouts or apps change.
    private var content: [NSView] = []
    private var rebuildPending = false

    init() {
        super.init(title: "Per-App Layouts")
        rebuild()
        for name in [ModuleSettings.didChange, LayoutPrefs.didChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(scheduleRebuild), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// After the control that caused the change has finished with its action.
    @objc private func scheduleRebuild() {
        guard !rebuildPending else { return }
        rebuildPending = true
        DispatchQueue.main.async { [weak self] in
            self?.rebuildPending = false
            self?.rebuild()
        }
    }

    private func rebuild() {
        for view in content {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        content = []
        let width = Self.contentWidth
        addApps()

        let delay = NSPopUpButton()
        delay.addItems(withTitles: SwitchDelay.allCases.map(\.title))
        delay.selectItem(at: SwitchDelay.allCases.firstIndex(of: LayoutPrefs.delay)!)
        OptionsUI.bind(delay) { [unowned delay] in
            LayoutPrefs.delay = SwitchDelay.allCases[delay.indexOfSelectedItem]
        }
        let animate = NSSwitch()
        animate.state = LayoutPrefs.animate ? .on : .off
        OptionsUI.bind(animate) { [unowned animate] in LayoutPrefs.animate = animate.state == .on }
        add(Self.heading("Switching"), spacing: 8)
        add(OptionsUI.group([
            OptionsUI.row("Switch after", delay, width: width),
            OptionsUI.row("Animate the change", animate, width: width),
        ], width: nil), spacing: 0)
    }

    /// Adds a view under the ones before it, `spacing` above the next one.
    private func add(_ view: NSView, spacing: CGFloat) {
        addFullWidth(view)
        stack.setCustomSpacing(spacing, after: view)
        content.append(view)
    }

    /// Each app with its own layout, and what every other app uses.
    private func addApps() {
        let addButton = NSButton(title: "Add App…", target: nil, action: nil)
        addButton.controlSize = .small
        OptionsUI.bind(addButton) { [unowned self] in
            guard let window else { return }
            if settings.named.isEmpty {
                NewLayoutSheet.present(over: window) { id in SettingsWindowController.show(pane: .layout(id)) }
            } else {
                AddAppsSheet.present(over: window, target: nil)
            }
        }
        let header = NSStackView(views: [Self.heading("Apps"), NSView(), addButton])
        header.alignment = .centerY
        add(header, spacing: 8)

        var rows: [NSView] = []
        for layout in settings.named {
            for app in layout.apps { rows.append(appRow(AppInfo.lookUp(app), layoutID: layout.id)) }
        }
        rows.append(otherAppsRow())
        add(OptionsUI.group(rows, width: nil, dividerInset: 46), spacing: 22)
    }

    private func appRow(_ app: AppInfo, layoutID: String) -> NSView {
        let icon = NSImageView(image: app.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let name = NSTextField(labelWithString: app.name)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let popup = NSPopUpButton()
        popup.controlSize = .small
        for layout in settings.named {
            popup.addItem(withTitle: layout.name)
            popup.lastItem?.representedObject = layout.id
        }
        popup.selectItem(at: settings.named.firstIndex { $0.id == layoutID } ?? 0)
        popup.setAccessibilityLabel("Layout for \(app.name)")
        OptionsUI.bind(popup) { [unowned self, unowned popup] in
            guard let id = popup.selectedItem?.representedObject as? String else { return }
            settings.assign(app: app.bundleID, to: id)
        }
        let remove = Self.removeButton(label: "Remove \(app.name)") { [unowned self] in
            settings.assign(app: app.bundleID, to: nil)
        }
        let row = NSStackView(views: [icon, name, NSView(), popup, remove])
        row.spacing = 10
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return row
    }

    /// Apps without their own layout: Default, or the last layout shown.
    private func otherAppsRow() -> NSView {
        let icon = SymbolTile(symbol: "square.dashed", color: .secondaryLabelColor, size: 22, style: .simple)
        let name = NSTextField(labelWithString: "All other apps")
        name.font = .systemFont(ofSize: 13)
        let popup = NSPopUpButton()
        popup.controlSize = .small
        popup.addItems(withTitles: LayoutFallback.allCases.map(\.title))
        popup.selectItem(at: LayoutFallback.allCases.firstIndex(of: LayoutPrefs.fallback)!)
        popup.setAccessibilityLabel("Layout for all other apps")
        OptionsUI.bind(popup) { [unowned popup] in
            LayoutPrefs.fallback = LayoutFallback.allCases[popup.indexOfSelectedItem]
        }
        let row = NSStackView(views: [icon, name, NSView(), popup])
        row.spacing = 10
        row.alignment = .centerY
        // Lines the popup up with the ones above, which have × after them.
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 38)
        row.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return row
    }

    static func removeButton(label: String, _ action: @escaping () -> Void) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: label)!,
                              target: nil, action: nil)
        button.isBordered = false
        button.contentTintColor = .tertiaryLabelColor
        button.setAccessibilityLabel(label)
        button.toolTip = label
        OptionsUI.bind(button, action)
        return button
    }
}

// MARK: - Pieces

/// Lays its views out in lines, left to right, starting a new line when one is full.
final class FlowView: NSView {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    private var items: [NSView] = []
    private var height: CGFloat = 0

    override var isFlipped: Bool { true }

    func setItems(_ views: [NSView]) {
        items.forEach { $0.removeFromSuperview() }
        items = views
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: arrange(width: bounds.width, apply: false))
    }

    override func layout() {
        super.layout()
        let new = arrange(width: bounds.width, apply: true)
        if abs(new - height) > 0.5 {
            height = new
            invalidateIntrinsicContentSize()
        }
    }

    /// The height the lines take at `width`; with `apply`, also places the views.
    private func arrange(width: CGFloat, apply: Bool) -> CGFloat {
        let width = width > 0 ? width : SettingsSection.contentWidth
        var lines: [[(NSView, NSSize)]] = [[]]
        var x: CGFloat = 0
        for item in items {
            let size = item.fittingSize
            if x > 0, x + size.width > width {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append((item, NSSize(width: min(size.width, width), height: size.height)))
            x += size.width + spacing
        }
        var y: CGFloat = 0
        for line in lines where !line.isEmpty {
            let lineHeight = line.map(\.1.height).max() ?? 0
            if apply {
                var x: CGFloat = 0
                for (item, size) in line {
                    item.frame = NSRect(x: x, y: y + ((lineHeight - size.height) / 2).rounded(), width: size.width,
                                        height: size.height)
                    x += size.width + spacing
                }
            }
            y += lineHeight + lineSpacing
        }
        return max(0, y - lineSpacing)
    }
}

/// An app in a layout's list: its icon and name, and × to take it out.
final class AppChip: NSView {
    init(_ app: AppInfo, onRemove: @escaping () -> Void) {
        super.init(frame: .zero)
        let icon = NSImageView(image: app.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let name = NSTextField(labelWithString: app.name)
        name.font = .systemFont(ofSize: 12)
        let remove = PerAppSection.removeButton(label: "Remove \(app.name)", onRemove)
        remove.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Remove \(app.name)")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        let stack = NSStackView(views: [icon, name, remove])
        stack.spacing = 5
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.18).setStroke()
        path.stroke()
    }
}
