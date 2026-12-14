import AppKit

/// The settings window (right-click a panel › Settings…): a glass sidebar with the
/// sections, and the selected section next to it.
///
/// Built when opened and released when closed, so it costs nothing the rest of the time.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let lastPaneKey = "settingsPane"
    private static let sidebarWidth: CGFloat = 220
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

    /// Opens the New Layout sheet, with `apps` already ticked, and shows the new
    /// layout once it's made.
    static func showNewLayout(apps: [String] = [], behindOtherWindows: Bool = false) {
        show(behindOtherWindows: behindOtherWindows)
        guard let controller = current, controller.window.attachedSheet == nil else { return }
        NewLayoutSheet.present(over: controller.window, apps: apps) { id in
            show(pane: .layout(id), behindOtherWindows: behindOtherWindows)
        }
    }

    /// Opens the Add Apps sheet for `target` (nil: pick the layout in the sheet).
    static func showAddApps(target: String?) {
        guard let window = current?.window, window.attachedSheet == nil else { return }
        AddAppsSheet.present(over: window, target: target)
    }

    /// Debug only: shows a tab of the layout page that's open (0 Modules, 1 Priority).
    static func selectLayoutTab(_ index: Int) {
        (current?.detail.current as? LayoutSection)?.selectTab(index)
    }

    /// The pane showing now (for the debug hooks).
    static var currentPane: SettingsPane? { current?.sidebar.selected }

    private let window: SettingsWindow
    private let sidebar: SettingsSidebar
    private let detail = SettingsDetail()

    private override init() {
        let size = NSSize(width: Self.sidebarWidth + LayoutSection.width, height: Self.height)
        window = SettingsWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        let saved = UserDefaults.standard.string(forKey: Self.lastPaneKey).flatMap(SettingsPane.init(key:))
            .flatMap { $0.exists ? $0 : nil }
        sidebar = SettingsSidebar(selected: saved ?? .layout(NamedLayout.defaultID))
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
            UserDefaults.standard.set(pane.key, forKey: Self.lastPaneKey)
        }
        sidebar.onNewLayout = { [unowned self] in
            guard window.attachedSheet == nil else { return }
            NewLayoutSheet.present(over: window) { [unowned self] id in select(.layout(id)) }
        }
        detail.show(sidebar.selected)
    }

    private func select(_ pane: SettingsPane) {
        sidebar.select(pane)
    }

    func windowWillClose(_ notification: Notification) {
        Self.current = nil
    }
}

/// A page of Settings. Layout pages come and go with the layouts.
enum SettingsPane: Hashable {
    case perApp
    case layout(String)
    case features, general

    /// For saving the last page shown, and for the debug hooks.
    var key: String {
        switch self {
        case .perApp: "perApp"
        case .layout(let id): "layout:\(id)"
        case .features: "features"
        case .general: "general"
        }
    }

    init?(key: String) {
        switch key {
        case "perApp": self = .perApp
        case "features": self = .features
        case "general": self = .general
        // The pages the Layout page replaced.
        case "modules", "panels", "priority": self = .layout(NamedLayout.defaultID)
        default:
            guard key.hasPrefix("layout:") else { return nil }
            self = .layout(String(key.dropFirst("layout:".count)))
        }
    }

    /// False for the page of a layout that's gone.
    @MainActor
    var exists: Bool {
        guard case .layout(let id) = self else { return true }
        return ModuleSettings.shared.named(id) != nil
    }

    @MainActor
    func makeSection() -> SettingsSection {
        switch self {
        case .perApp: PerAppSection()
        case .layout(let id): LayoutSection(layoutID: id)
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

/// The page list: Per-App Layouts and the layouts under Panels, then Features and
/// General. It changes as layouts are added, renamed or removed, and when per-app
/// layouts are turned on or off.
final class SettingsSidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((SettingsPane) -> Void)?
    var onNewLayout: (() -> Void)?
    private let table = NSTableView()
    private(set) var selected: SettingsPane
    private var rows: [Row] = []

    private enum Row: Equatable {
        case header(String)
        case pane(SettingsPane)
        case newLayout

        var pane: SettingsPane? {
            if case .pane(let pane) = self { pane } else { nil }
        }
    }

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
        table.floatsGroupRows = false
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
        reload()
        for name in [ModuleSettings.didChange, ModuleSettings.activeDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(reload), name: name, object: nil)
        }
    }

    @objc private func reload() {
        let settings = ModuleSettings.shared
        rows = [.header("Panels"), .pane(.perApp), .header("Layouts")]
            + settings.layouts.map { .pane(.layout($0.id)) }
            + [.newLayout, .header("SpeedDock"), .pane(.features), .pane(.general)]
        table.reloadData()
        // The page shown may be gone (its layout deleted).
        if !selected.exists {
            selected = .layout(NamedLayout.defaultID)
            onSelect?(selected)
        }
        select(selected)
    }

    func select(_ pane: SettingsPane) {
        guard let row = rows.firstIndex(of: .pane(pane)) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { true } else { false }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header: row == 0 ? 26 : 30
        case .pane(.layout(let id)) where !(ModuleSettings.shared.named(id)?.apps.isEmpty ?? true)
                                          || id == NamedLayout.defaultID: 40
        default: 34
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return Self.cell([label], inset: 2)
        case .newLayout:
            let tile = SymbolTile(symbol: "plus", color: .tertiaryLabelColor, size: 22, style: .simple)
            let label = NSTextField(labelWithString: "New Layout…")
            label.font = .systemFont(ofSize: 13)
            label.textColor = .secondaryLabelColor
            return Self.cell([tile, label])
        case .pane(let pane):
            return paneCell(pane)
        }
    }

    private func paneCell(_ pane: SettingsPane) -> NSView {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        switch pane {
        case .perApp:
            label.stringValue = "Per-App Layouts"
            return Self.cell([SymbolTile(symbol: "app.connected.to.app.below.fill", color: .systemTeal, size: 22),
                              label])
        case .features, .general:
            label.stringValue = pane == .features ? "Features" : "General"
            return Self.cell([SymbolTile(symbol: pane == .features ? "sparkles" : "gearshape.fill",
                                         color: pane == .features ? .systemPink : .systemGray, size: 22), label])
        case .layout(let id):
            let settings = ModuleSettings.shared
            let tile = SymbolTile(symbol: "square.grid.2x2.fill", color: .systemPurple, size: 22)
            guard let layout = settings.named(id) else { return Self.cell([tile, label]) }
            label.stringValue = layout.name
            // The apps that use it: "All other apps" for Default.
            var text: NSView = label
            if layout.isDefault || !layout.apps.isEmpty {
                let apps = NSTextField(labelWithString: layout.isDefault ? "All other apps" : Self.appList(layout.apps))
                apps.font = .systemFont(ofSize: 11)
                apps.textColor = .secondaryLabelColor
                apps.lineBreakMode = .byTruncatingTail
                let stack = NSStackView(views: [label, apps])
                stack.orientation = .vertical
                stack.alignment = .leading
                stack.spacing = 0
                stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                text = stack
            }
            var views: [NSView] = [tile, text, NSView()]
            if settings.activeID == id && !settings.named.isEmpty {
                let dot = Dot(color: .controlAccentColor)
                dot.toolTip = "Showing in the panels now"
                views.append(dot)
            }
            return Self.cell(views)
        }
    }

    /// "Xcode, Terminal, Cursor".
    static func appList(_ apps: [String]) -> String {
        apps.map { AppInfo.lookUp($0).name }.joined(separator: ", ")
    }

    private static func cell(_ views: [NSView], inset: CGFloat = 4) -> NSView {
        let stack = NSStackView(views: views)
        stack.spacing = 8
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// Always one page selected; headers can't be, and New Layout… opens its sheet.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        guard let row = proposed.first, rows.indices.contains(row) else { return tableView.selectedRowIndexes }
        switch rows[row] {
        case .pane: return proposed
        case .newLayout:
            DispatchQueue.main.async { [weak self] in self?.onNewLayout?() }
            return tableView.selectedRowIndexes
        case .header: return tableView.selectedRowIndexes
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(table.selectedRow), let pane = rows[table.selectedRow].pane,
              pane != selected else { return }
        selected = pane
        onSelect?(pane)
    }
}

/// A small rounded label in the accent colour ("Showing now").
final class Badge: NSView {
    init(_ text: String) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .controlAccentColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

/// A coloured dot: the layout showing in the panels now.
final class Dot: NSView {
    private let color: NSColor

    init(color: NSColor, size: CGFloat = 8) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

// MARK: - Detail

/// Shows the selected section. Sections are built the first time they're shown.
final class SettingsDetail: NSViewController {
    private var sections: [SettingsPane: SettingsSection] = [:]
    private(set) var current: NSView?

    init() { super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() { view = NSView() }

    func show(_ pane: SettingsPane) {
        // Pages of deleted layouts.
        for key in sections.keys where !key.exists && key != pane { sections[key] = nil }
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

/// A settings section: a large title, then its content.
class SettingsSection: NSView {
    static let inset: CGFloat = 28
    /// Width available to the content at the window's smallest size.
    static var contentWidth: CGFloat { LayoutSection.width - 2 * inset }

    let stack = NSStackView()
    let titleLabel = NSTextField(labelWithString: "")

    /// `accessories` go at the right end of the title's line.
    init(title: String, accessories: [NSView] = []) {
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

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if accessories.isEmpty {
            stack.addArrangedSubview(titleLabel)
            stack.setCustomSpacing(18, after: titleLabel)
        } else {
            let header = NSStackView(views: [titleLabel, NSView()] + accessories)
            header.alignment = .centerY
            header.spacing = 8
            addFullWidth(header)
            stack.setCustomSpacing(18, after: header)
        }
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
