import AppKit

/// The settings window (right-click a panel › Settings…): a glass sidebar with the
/// sections, and the selected section next to it.
///
/// Built when opened and released when closed, so it costs nothing the rest of the time.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let lastPaneKey = "settingsPane"
    private static let sidebarWidth: CGFloat = 200
    private static let height: CGFloat = 600
    private static var current: SettingsWindowController?

    /// `behindOtherWindows` opens it without taking focus (for tests while you work).
    static func show(pane: SettingsPane? = nil, behindOtherWindows: Bool = false) {
        let controller = current ?? SettingsWindowController()
        current = controller
        if let pane { controller.select(pane) }
        if behindOtherWindows {
            controller.window.orderBack(nil)
            debugLog("settings window \(controller.window.windowNumber) opened behind other windows")
        } else {
            NSApp.activate()
            controller.window.makeKeyAndOrderFront(nil)
            // In front even if macOS declines to activate SpeedDock.
            controller.window.orderFrontRegardless()
        }
    }

    static func close() { current?.window.close() }

    /// Debug only: resizes the window's content (the minimum still applies).
    static func resize(to size: NSSize) {
        current?.window.setContentSize(size)
    }

    /// Debug only: draws the window's content into a PNG in the temp folder. Works
    /// while the screen is locked or asleep, when `screencapture` gets nothing.
    static func snapshot() {
        guard let view = current?.window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speeddock-settings.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        debugLog("settings snapshot → \(url.path)")
    }

    /// Opens a module's options sheet (for the debug hooks).
    static func showOptions(_ id: ModuleID) {
        guard let window = current?.window, window.attachedSheet == nil else { return }
        ModuleOptionsSheet.present(id, over: window)
    }

    private let window: SettingsWindow
    private let sidebar: SettingsSidebar
    private let detail = SettingsDetail()

    private override init() {
        let size = NSSize(width: Self.sidebarWidth + PanelsSection.width, height: Self.height)
        window = SettingsWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        let saved = UserDefaults.standard.string(forKey: Self.lastPaneKey).flatMap(SettingsPane.init(rawValue:))
        sidebar = SettingsSidebar(selected: saved ?? .modules)
        super.init()

        // Like Finder: a toolbar-height title bar that blends into the content, and
        // macOS's own sidebar running flush to the window's edges.
        window.title = "SpeedDock Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbar = NSToolbar(identifier: "settings")
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = Self.sidebarWidth
        sidebarItem.maximumThickness = Self.sidebarWidth
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(NSSplitViewItem(viewController: detail))
        window.contentViewController = split
        window.setContentSize(size)
        window.contentMinSize = size // everything fits at this size
        window.center()
        window.setFrameAutosaveName("SpeedDockSettings") // reopens at the size you left it

        sidebar.onSelect = { [unowned self] pane in
            detail.show(pane)
            UserDefaults.standard.set(pane.rawValue, forKey: Self.lastPaneKey)
        }
        detail.show(saved ?? .modules)
    }

    private func select(_ pane: SettingsPane) {
        sidebar.select(pane)
    }

    func windowWillClose(_ notification: Notification) {
        Self.current = nil
    }
}

enum SettingsPane: String, CaseIterable {
    case modules, panels, priority, features, general

    var title: String {
        switch self {
        case .modules: "Modules"
        case .panels: "Panels"
        case .priority: "Priority"
        case .features: "Features"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .modules: "square.grid.2x2.fill"
        case .panels: "rectangle.split.3x1.fill"
        case .priority: "list.number"
        case .features: "sparkles"
        case .general: "gearshape.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .modules: .systemPurple
        case .panels: .systemBlue
        case .priority: .systemOrange
        case .features: .systemPink
        case .general: .systemGray
        }
    }

    @MainActor
    func makeSection() -> SettingsSection {
        switch self {
        case .modules: ModulesSection()
        case .panels: PanelsSection()
        case .priority: PrioritySection()
        case .features: FeaturesSection()
        case .general: GeneralSection()
        }
    }
}

/// Closes on Escape and ⌘W (the app has no menu bar to provide ⌘W).
final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Sidebar

/// The section list.
final class SettingsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((SettingsPane) -> Void)?
    private let table = NSTableView()
    private var selected: SettingsPane

    init(selected: SettingsPane) {
        self.selected = selected
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("pane")))
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .custom
        table.rowHeight = 34
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.reloadData()
        select(selected)
    }

    func select(_ pane: SettingsPane) {
        guard let row = SettingsPane.allCases.firstIndex(of: pane) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { SettingsPane.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let pane = SettingsPane.allCases[row]
        let icon = SymbolTile(symbol: pane.symbol, color: pane.color, size: 22)
        let label = NSTextField(labelWithString: pane.title)
        label.font = .systemFont(ofSize: 13)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// Always one section selected.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.isEmpty ? tableView.selectedRowIndexes : proposed
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRow >= 0 else { return }
        let pane = SettingsPane.allCases[table.selectedRow]
        guard pane != selected else { return }
        selected = pane
        onSelect?(pane)
    }
}

// MARK: - Detail

/// Shows the selected section. Sections are built the first time they're shown.
final class SettingsDetail: NSViewController {
    private var sections: [SettingsPane: SettingsSection] = [:]
    private var current: NSView?

    init() { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() { view = NSView() }

    func show(_ pane: SettingsPane) {
        let section = sections[pane] ?? pane.makeSection()
        sections[pane] = section
        guard section !== current else { return }
        current?.removeFromSuperview()
        section.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(section)
        NSLayoutConstraint.activate([
            section.topAnchor.constraint(equalTo: view.topAnchor),
            section.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            section.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            section.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        current = section
    }
}

/// A settings section: a large title and a line of explanation, then its content.
class SettingsSection: NSView {
    static let inset: CGFloat = 28
    /// Width available to the content at the window's smallest size.
    static var contentWidth: CGFloat { PanelsSection.width - 2 * inset }

    let stack = NSStackView()

    init(title: String, subtitle: String) {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            // Below the transparent title bar.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 44),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            // The section fills the window's height; lists grow into the room.
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -Self.inset),
        ])

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        stack.addArrangedSubview(titleLabel)
        let subtitleLabel = Self.caption(subtitle, size: 12)
        stack.addArrangedSubview(subtitleLabel)
        stack.setCustomSpacing(20, after: subtitleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Adds a view across the full content width (following the window's width).
    func addFullWidth(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    /// A heading and a group of rows, with an optional note under the group.
    func addGroup(_ title: String, _ rows: [NSView], note: String? = nil) {
        let heading = Self.heading(title)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(8, after: heading)
        let group = OptionsUI.group(rows, width: nil)
        addFullWidth(group)
        var last: NSView = group
        if let note {
            stack.setCustomSpacing(6, after: group)
            let caption = Self.caption(note)
            stack.addArrangedSubview(caption)
            last = caption
        }
        stack.setCustomSpacing(22, after: last)
    }

    /// Wrapping text rewraps to the current width as the window resizes.
    override func layout() {
        super.layout()
        let width = stack.bounds.width
        for case let label as NSTextField in stack.arrangedSubviews
        where label.maximumNumberOfLines != 1 && label.preferredMaxLayoutWidth != width {
            label.preferredMaxLayoutWidth = width
        }
    }

    /// A scroll view that's as tall as its content when there's room, and shrinks
    /// (and scrolls) when the window is shorter. Never shorter than ~2 rows.
    static func flexibleHeight(_ scroll: NSView, content: NSLayoutDimension) {
        let fit = scroll.heightAnchor.constraint(equalTo: content)
        fit.priority = NSLayoutConstraint.Priority(490) // below the window's own size, so it never resizes the window
        NSLayoutConstraint.activate([
            fit,
            scroll.heightAnchor.constraint(lessThanOrEqualTo: content),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 104).withPriority(.defaultHigh),
        ])
    }

    static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    static func caption(_ text: String, size: CGFloat = 11) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = contentWidth
        return label
    }
}

// MARK: - Shared pieces

/// An SF Symbol on a rounded colour square, like the icons in System Settings.
final class SymbolTile: NSView {
    private let color: NSColor
    private let size: CGFloat
    private let style: ModuleStyle
    private let image = StaticImageView()

    /// `style` draws it like a panel button in that module style; Colored (the
    /// default) is the app-icon look used across Settings.
    init(symbol: String, color: NSColor, size: CGFloat, style: ModuleStyle = .colored) {
        self.color = color
        self.size = size
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        let (scale, weight): (CGFloat, NSFont.Weight) = switch style {
        case .colored: (0.48, .semibold)
        case .simple: (0.6, .regular)
        case .highContrast: (0.5, .bold)
        }
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * scale, weight: weight))
        image.translatesAutoresizingMaskIntoConstraints = false
        addSubview(image)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    private func updateTint() {
        image.contentTintColor = switch style {
        case .colored: .white
        case .simple: .labelColor
        case .highContrast: isDark ? .white : .black
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        switch style {
        case .simple:
            break
        case .colored:
            let path = NSBezierPath(roundedRect: bounds, xRadius: size * 0.26, yRadius: size * 0.26)
            let top = color.blended(withFraction: 0.25, of: .white) ?? color
            NSGradient(starting: top, ending: color)?.draw(in: path, angle: -90)
        case .highContrast:
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: size * 0.27, yRadius: size * 0.27)
            (isDark ? NSColor.black : NSColor.white).setFill()
            path.fill()
            (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}

/// A rounded group, like the grouped rows in System Settings.
class GroupBox: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        path.stroke()
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = enabled
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}
