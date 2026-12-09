import AppKit

@main
@MainActor
enum SpeedDockApp {
    static func main() {
        let arguments = CommandLine.arguments
        if testHooksEnabled, let flag = arguments.firstIndex(of: DebugHooks.dragPosterFlag) {
            DebugHooks.runDragPoster(Array(arguments[(flag + 1)...]))
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = editMenu()
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// SpeedDock has no menu bar, but text fields (Quick Note, settings) need the Edit
/// menu's shortcuts: ⌘X ⌘C ⌘V ⌘A ⌘Z. A main menu provides them without being shown.
@MainActor
private func editMenu() -> NSMenu {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let item = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    item.submenu = edit
    let main = NSMenu()
    main.addItem(item)
    return main
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let tracker = DockTracker()
    private let panels = DockPanels()
    private lazy var leftRow = ModuleRow(in: panels.leftContent, side: .left)
    private lazy var rightRow = ModuleRow(in: panels.rightContent, side: .right)
    /// The modules currently in a panel. Unused ones aren't created at all.
    private var modules: [ModuleID: PanelModule] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        tracker.onChange = { [panels] layout, animation in panels.update(layout, animation: animation) }
        panels.onEdgeChange = { [unowned self] edge in
            leftRow.vertical = edge.isVertical
            rightRow.vertical = edge.isVertical
            applyModuleLayout() // a column lists its buttons in another order
        }
        tracker.start()
        leftRow.onCapacityChange = { [unowned self] in applyModuleLayout() }
        rightRow.onCapacityChange = { [unowned self] in applyModuleLayout() }
        leftRow.scrolls = PanelPrefs.scrolling
        rightRow.scrolls = PanelPrefs.scrolling
        applyModuleLayout()
        NotificationCenter.default.addObserver(self, selector: #selector(panelPrefsChanged),
                                               name: PanelPrefs.didChange, object: nil)
        for name in [ModuleSettings.didChange, PanelModules.becameIdle] {
            NotificationCenter.default.addObserver(self, selector: #selector(applyModuleLayout), name: name, object: nil)
        }
        LoginItem.enableOnFirstRun()
        DebugHooks.shared.squeeze = { [unowned self] points in
            leftRow.squeeze = points
            rightRow.squeeze = points
        }
        DebugHooks.shared.snapshot = { [unowned self] in snapshotButtons() }
        DebugHooks.shared.panelScroll = { [unowned self] side, points in
            (side == 0 ? leftRow : rightRow).debugScroll(by: points)
        }
        DebugHooks.shared.install()
    }

    /// Loads exactly the modules that are on and fit in their panel, unloads every
    /// other one, and lays out both rows. Runs when the layout changes and when a
    /// panel gains or loses room for a button.
    @objc private func applyModuleLayout() {
        let layout = ModuleSettings.shared.layout
        panels.leftOn = layout.leftOn
        panels.rightOn = layout.rightOn
        // With scrolling on, nothing needs to hide: every module in a panel is shown.
        func shown(_ ids: [ModuleID], on: Bool, row: ModuleRow) -> [ModuleID] {
            guard on else { return [] }
            return PanelPrefs.scrolling ? ids : row.fitting(ids, priority: layout.priority)
        }
        let left = shown(layout.left, on: layout.leftOn, row: leftRow)
        let right = shown(layout.right, on: layout.rightOn, row: rightRow)
        let shown = Set(left + right)
        for (id, module) in modules where !shown.contains(id) {
            let turnedOff = layout.shownSide(of: id) == nil
            // Out of room but busy (Keep Awake on, the loupe open): unloaded once idle.
            guard turnedOff || module.canUnload else { continue }
            module.shutDown(turnedOff ? .turnedOff : .outOfRoom)
            modules[id] = nil
        }
        leftRow.clear()
        rightRow.clear()
        leftRow.show(left.map { (modules[$0] ?? makeModule($0)).view })
        rightRow.show(right.map { (modules[$0] ?? makeModule($0)).view })
        debugLog("modules loaded: \(modules.keys.map(\.rawValue).sorted())")
    }

    /// Settings › General changed: scrolling, background or module style (buttons
    /// restyle themselves).
    @objc private func panelPrefsChanged() {
        leftRow.scrolls = PanelPrefs.scrolling
        rightRow.scrolls = PanelPrefs.scrolling
        panels.applyBackground()
        applyModuleLayout()
    }

    /// Debug only: draws each panel's (loaded) buttons into an image, even while the
    /// panels are hidden (e.g. behind a full-screen app), then puts them back.
    private func snapshotButtons() {
        let layout = ModuleSettings.shared.layout
        for (side, ids) in [("left", layout.left), ("right", layout.right)] {
            let views = ids.compactMap { modules[$0]?.view }
            let stack = NSStackView(views: views)
            stack.spacing = ModuleRow.spacing
            let size = NSSize(width: CGFloat(views.count) * (ModuleRow.buttonSize + ModuleRow.spacing) + 24, height: 80)
            let container = NSView(frame: NSRect(origin: .zero, size: size))
            container.appearance = NSApp.effectiveAppearance
            stack.frame = container.bounds.insetBy(dx: 12, dy: 12)
            container.addSubview(stack)
            container.layoutSubtreeIfNeeded()
            guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { continue }
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
                container.cacheDisplay(in: container.bounds, to: rep)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("speeddock-snapshot-\(side).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            debugLog("snapshot \(side) → \(url.path)")
        }
        applyModuleLayout()
    }

    private func makeModule(_ id: ModuleID) -> PanelModule {
        let module = id.make()
        module.view.iconButton?.moduleColor = id.color // for the Colored style
        module.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            module.view.widthAnchor.constraint(equalToConstant: ModuleRow.buttonSize),
            module.view.heightAnchor.constraint(equalToConstant: ModuleRow.buttonSize),
        ])
        modules[id] = module
        return module
    }
}

extension NSView {
    /// The module's button: the view itself or the first one inside it.
    var iconButton: IconButton? {
        self as? IconButton ?? subviews.lazy.compactMap(\.iconButton).first
    }
}
