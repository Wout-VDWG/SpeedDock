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
    private let previews = WindowPreviews()
    private lazy var leftRow = ModuleRow(in: panels.leftContent, side: .left)
    private lazy var rightRow = ModuleRow(in: panels.rightContent, side: .right)
    /// The modules currently in a panel. Unused ones aren't created at all.
    private var modules: [ModuleID: PanelModule] = [:]
    /// Each loaded module's width and height: a widget's length follows its size.
    private var frames: [ModuleID: (width: NSLayoutConstraint, height: NSLayoutConstraint)] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        tracker.onChange = { [panels, previews] layout, animation in
            panels.update(layout, animation: animation)
            if layout == nil { previews.close() }
        }
        tracker.onSelectionChange = { [previews] list in previews.dockSelectionChanged(in: list) }
        previews.dockLayout = { [tracker] in tracker.currentLayout }
        previews.dockList = { [tracker] in tracker.currentList }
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
        NotificationCenter.default.addObserver(self, selector: #selector(layoutSwitched),
                                               name: ModuleSettings.activeDidChange, object: nil)
        LayoutSwitcher.shared.start()
        AutoQuit.shared.start()
        LoginItem.enableOnFirstRun()
        DebugHooks.shared.squeeze = { [unowned self] points in
            leftRow.squeeze = points
            rightRow.squeeze = points
        }
        DebugHooks.shared.snapshot = { [unowned self] in snapshotButtons() }
        DebugHooks.shared.hidePanels = { [panels] seconds in panels.debugHide(for: seconds) }
        DebugHooks.shared.panelScroll = { [unowned self] side, points in
            (side == 0 ? leftRow : rightRow).debugScroll(by: points)
        }
        DebugHooks.shared.preview = { [previews] bundleID in previews.debugShow(bundleID: bundleID) }
        DebugHooks.shared.previewClose = { [previews] in previews.close() }
        DebugHooks.shared.previewCloseCard = { [previews] index in previews.debugCloseCard(index) }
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
            return PanelPrefs.scrolling ? ids : row.fitting(ids, priority: layout.priority, size: layout.size(of:))
        }
        let left = shown(layout.left, on: layout.leftOn, row: leftRow)
        let right = shown(layout.right, on: layout.rightOn, row: rightRow)
        let shown = Set(left + right)
        for (id, module) in modules where !shown.contains(id) {
            // Missing from the layout showing but on in another one: out of sight,
            // like a module out of room, so it keeps what it's doing.
            let turnedOff = layout.shownSide(of: id) == nil && !ModuleSettings.shared.isInUse(id)
            // Out of room but busy (Keep Awake on, the loupe open): unloaded once idle.
            guard turnedOff || module.canUnload else { continue }
            module.shutDown(turnedOff ? .turnedOff : .outOfRoom)
            modules[id] = nil
            frames[id] = nil
        }
        leftRow.clear()
        rightRow.clear()
        for (row, ids) in [(leftRow, left), (rightRow, right)] {
            row.show(ids.map { view(for: $0, size: layout.size(of: $0)) },
                     size: ids.reduce(0) { $0 + layout.size(of: $1) })
        }
        debugLog("modules loaded: \(modules.keys.map(\.rawValue).sorted())")
    }

    /// Counts layout switches, so a fade that's overtaken by the next switch doesn't
    /// bring the panels back in the middle of it.
    private var switchCount = 0

    /// The panels switched to another layout (the app in front changed): the modules
    /// fade out, the new ones are put in, and they fade in.
    @objc private func layoutSwitched() {
        switchCount += 1
        let count = switchCount
        let contents = [panels.leftContent, panels.rightContent]
        guard LayoutPrefs.animate else { return applyModuleLayout() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for content in contents { content.animator().alphaValue = 0 }
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, count == self.switchCount else { return }
                self.applyModuleLayout()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    for content in contents { content.animator().alphaValue = 1 }
                }
            }
        })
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
            let length = ids.filter { modules[$0] != nil }.reduce(0) { $0 + layout.size(of: $1) }
            let size = NSSize(width: ModuleRow.length(size: length) + ModuleRow.spacing + 24, height: 80)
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
        // Widgets drawn as columns too, as they are beside a Dock on the left or right
        // (`applyModuleLayout` below sizes them back).
        for (id, module) in modules {
            guard let face = module.view.panelButton as? WidgetView, let frame = frames[id] else { continue }
            for size in id.sizes {
                frame.width.constant = ModuleRow.buttonSize
                frame.height.constant = ModuleRow.length(size: size)
                face.superview?.layoutSubtreeIfNeeded()
                guard let rep = face.bitmapImageRepForCachingDisplay(in: face.bounds) else { continue }
                face.cacheDisplay(in: face.bounds, to: rep)
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("speeddock-snapshot-\(id.rawValue)-column-\(size).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                debugLog("snapshot \(id.rawValue) column \(size) → \(url.path)")
            }
        }
        applyModuleLayout()
    }

    /// The module's view, loading the module if it isn't yet, sized to `size` icons
    /// along the panel (a row beside a bottom Dock, a column beside a side Dock).
    private func view(for id: ModuleID, size: Int) -> NSView {
        let view = (modules[id] ?? makeModule(id)).view
        let length = ModuleRow.length(size: size)
        let vertical = leftRow.vertical
        frames[id]?.width.constant = vertical ? ModuleRow.buttonSize : length
        frames[id]?.height.constant = vertical ? length : ModuleRow.buttonSize
        return view
    }

    private func makeModule(_ id: ModuleID) -> PanelModule {
        let module = id.make()
        module.view.panelButton?.moduleColor = id.color // for the Colored style
        module.view.translatesAutoresizingMaskIntoConstraints = false
        let frame = (width: module.view.widthAnchor.constraint(equalToConstant: ModuleRow.buttonSize),
                     height: module.view.heightAnchor.constraint(equalToConstant: ModuleRow.buttonSize))
        NSLayoutConstraint.activate([frame.width, frame.height])
        frames[id] = frame
        modules[id] = module
        return module
    }
}

extension NSView {
    /// The module's button or widget: the view itself or the first one inside it.
    var panelButton: PanelButton? {
        self as? PanelButton ?? subviews.lazy.compactMap(\.panelButton).first
    }
}
