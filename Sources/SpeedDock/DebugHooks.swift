import AppKit

/// The hooks below let any local process click, drag and change settings with
/// SpeedDock's permissions, so normal builds leave them out: `scripts/build.sh debug`
/// compiles them in (SPEEDDOCK_TEST_HOOKS), and even then they only run when SpeedDock
/// is launched with SPEEDDOCK_DEBUG=1.
#if SPEEDDOCK_TEST_HOOKS
let testHooksEnabled = debugEnabled
#else
let testHooksEnabled = false
#endif

/// Test hooks, only installed in a test-hooks build launched with SPEEDDOCK_DEBUG=1.
///
/// Post the distributed notification `com.speeddock.debug.click` with userInfo
/// `["x": …, "y": …]` (points, top-left origin like screenshots) to make SpeedDock
/// post a real mouse click there. SpeedDock has the Accessibility permission needed
/// to post events; a test script usually doesn't.
@MainActor
final class DebugHooks: NSObject {
    static let shared = DebugHooks()

    func install() {
        guard testHooksEnabled else { return }
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(click(_:)),
                           name: NSNotification.Name("com.speeddock.debug.click"), object: nil)
        center.addObserver(self, selector: #selector(move(_:)),
                           name: NSNotification.Name("com.speeddock.debug.move"), object: nil)
        center.addObserver(self, selector: #selector(scroll(_:)),
                           name: NSNotification.Name("com.speeddock.debug.scroll"), object: nil)
        center.addObserver(self, selector: #selector(drag(_:)),
                           name: NSNotification.Name("com.speeddock.debug.drag"), object: nil)
        center.addObserver(self, selector: #selector(locate),
                           name: NSNotification.Name("com.speeddock.debug.locate"), object: nil)
        center.addObserver(self, selector: #selector(openSettings(_:)),
                           name: NSNotification.Name("com.speeddock.debug.settings"), object: nil)
        center.addObserver(self, selector: #selector(panelScrollNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.panelscroll"), object: nil)
        center.addObserver(self, selector: #selector(fakePointer(_:)),
                           name: NSNotification.Name("com.speeddock.debug.pointer"), object: nil)
        center.addObserver(self, selector: #selector(setPref(_:)),
                           name: NSNotification.Name("com.speeddock.debug.pref"), object: nil)
        center.addObserver(self, selector: #selector(snapshotNow),
                           name: NSNotification.Name("com.speeddock.debug.snapshot"), object: nil)
        center.addObserver(self, selector: #selector(priorityDragNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.prioritydrag"), object: nil)
        center.addObserver(self, selector: #selector(dragRestNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.dragrest"), object: nil)
        center.addObserver(self, selector: #selector(stopwatchClickNow),
                           name: NSNotification.Name("com.speeddock.debug.stopwatch"), object: nil)
        center.addObserver(self, selector: #selector(pomodoroNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.pomodoro"), object: nil)
        center.addObserver(self, selector: #selector(daysCounterNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.dayscounter"), object: nil)
        center.addObserver(self, selector: #selector(scanPortsNow),
                           name: NSNotification.Name("com.speeddock.debug.scanports"), object: nil)
        center.addObserver(self, selector: #selector(closeSettings),
                           name: NSNotification.Name("com.speeddock.debug.settingsclose"), object: nil)
        center.addObserver(self, selector: #selector(settingsSnapshot),
                           name: NSNotification.Name("com.speeddock.debug.settingssnapshot"), object: nil)
        center.addObserver(self, selector: #selector(place(_:)),
                           name: NSNotification.Name("com.speeddock.debug.place"), object: nil)
        center.addObserver(self, selector: #selector(prioritize(_:)),
                           name: NSNotification.Name("com.speeddock.debug.prioritize"), object: nil)
        center.addObserver(self, selector: #selector(squeeze(_:)),
                           name: NSNotification.Name("com.speeddock.debug.squeeze"), object: nil)
        center.addObserver(self, selector: #selector(keepAwake(_:)),
                           name: NSNotification.Name("com.speeddock.debug.keepawake"), object: nil)
        center.addObserver(self, selector: #selector(appearance(_:)),
                           name: NSNotification.Name("com.speeddock.debug.appearance"), object: nil)
        center.addObserver(self, selector: #selector(appearanceClickNow),
                           name: NSNotification.Name("com.speeddock.debug.appearanceclick"), object: nil)
        center.addObserver(self, selector: #selector(logoLightNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.logo"), object: nil)
        center.addObserver(self, selector: #selector(logoLightPopupNow),
                           name: NSNotification.Name("com.speeddock.debug.logopopup"), object: nil)
        center.addObserver(self, selector: #selector(touchScreenClickNow),
                           name: NSNotification.Name("com.speeddock.debug.touchclick"), object: nil)
        center.addObserver(self, selector: #selector(windowPresetsNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.presets"), object: nil)
        center.addObserver(self, selector: #selector(press(_:)),
                           name: NSNotification.Name("com.speeddock.debug.press"), object: nil)
        center.addObserver(self, selector: #selector(hidePanelsNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.hidepanels"), object: nil)
        center.addObserver(self, selector: #selector(previewNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.preview"), object: nil)
        center.addObserver(self, selector: #selector(previewCloseNow),
                           name: NSNotification.Name("com.speeddock.debug.previewclose"), object: nil)
        center.addObserver(self, selector: #selector(previewCloseCardNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.previewclosecard"), object: nil)
        center.addObserver(self, selector: #selector(layoutsNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.layouts"), object: nil)
        center.addObserver(self, selector: #selector(panelMenuNow),
                           name: NSNotification.Name("com.speeddock.debug.panelmenu"), object: nil)
        center.addObserver(self, selector: #selector(autoQuitNow(_:)),
                           name: NSNotification.Name("com.speeddock.debug.autoquit"), object: nil)
    }

    /// Quitting apps when their last window closes, by userInfo:
    /// - `watch`: a bundle ID to watch even with the setting off, so tests needn't
    ///   change it ("" stops).
    /// - `dryRun`: 1 logs "quitting" instead of quitting, 0 quits again.
    /// - `status`: 1 logs every Dock app's open windows, on this Space and others.
    @objc private func autoQuitNow(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let watch = info["watch"] as? String
        let dryRun = (info["dryRun"] as? String).map { $0 == "1" } ?? (info["dryRun"] as? NSNumber)?.boolValue
        if watch != nil || dryRun != nil { AutoQuit.shared.debug(watch: watch, dryRun: dryRun) }
        if (info["status"] as? String) == "1" || (info["status"] as? NSNumber)?.boolValue == true {
            AutoQuit.shared.debugStatus()
        }
    }

    /// Layouts, by `action` in userInfo:
    /// - `add` with `name`, optional `from` (a layout name, or "empty") and `apps`
    ///   (bundle IDs, comma-separated).
    /// - `assign` with `app` and `layout` (a name; none takes the app's layout away).
    /// - `front` with `app`: as if that running app came to the front.
    /// - `rename` with `layout` and `name`; `delete` with `layout`.
    /// - `newLayout` (optional `apps`), `addApps` (optional `layout`): opens the sheet
    ///   in Settings, behind other windows; `confirm` presses its default button,
    ///   `cancel` its Cancel button.
    /// Every action logs the layouts afterwards.
    @objc private func layoutsNow(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let settings = ModuleSettings.shared
        func id(_ key: String) -> String? {
            guard let name = info[key] as? String else { return nil }
            return settings.layouts.first { $0.name == name || $0.id == name }?.id
        }
        let apps = (info["apps"] as? String)?.split(separator: ",").map(String.init) ?? []
        switch info["action"] as? String {
        case "add":
            let from = (info["from"] as? String) == "empty" ? nil : id("from") ?? NamedLayout.defaultID
            settings.addLayout(name: info["name"] as? String ?? "Layout", from: from, apps: apps)
        case "assign":
            if let app = info["app"] as? String { settings.assign(app: app, to: id("layout")) }
        case "front":
            if let app = info["app"] as? String { LayoutSwitcher.shared.debugFront(app) }
        case "rename":
            if let layout = id("layout"), let name = info["name"] as? String { settings.rename(layout, to: name) }
        case "delete":
            if let layout = id("layout") { settings.delete(layout) }
        case "newLayout": SettingsWindowController.showNewLayout(apps: apps, behindOtherWindows: true)
        case "addApps":
            SettingsWindowController.show(behindOtherWindows: true)
            SettingsWindowController.showAddApps(target: id("layout"))
        case "confirm", "cancel":
            (info["action"] as? String == "confirm" ? sheetConfirm : sheetCancel)?()
            sheetConfirm = nil
            sheetCancel = nil
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            for layout in settings.layouts {
                debugLog("layout \(layout.name)\(layout.id == settings.activeID ? " (showing)" : ""): "
                         + "left \(layout.modules.left.map(\.rawValue)) right \(layout.modules.right.map(\.rawValue)) "
                         + "apps \(layout.apps)")
            }
        }
    }

    /// Set by a sheet while it's open: press its default button, or Cancel.
    var sheetConfirm: (() -> Void)?
    var sheetCancel: (() -> Void)?

    /// Logs the panels' right-click menu, items and submenus.
    @objc private func panelMenuNow() {
        func dump(_ menu: NSMenu, _ indent: String) {
            for item in menu.items {
                debugLog("panel menu \(indent)\(item.isSeparatorItem ? "—" : item.title)\(item.state == .on ? " ✓" : "")"
                         + "\(item.isEnabled ? "" : " (disabled)")")
                if let submenu = item.submenu { dump(submenu, indent + "  ") }
            }
        }
        dump(PanelMenu.shared.makeMenu(), "")
    }

    /// Set by the app: opens the window previews of a running app (userInfo
    /// `["bundle": …]`) as if the pointer rested on its Dock icon, without moving the
    /// pointer. The panel's window number is logged, for `screencapture -l`.
    var preview: ((String) -> Void)?
    var previewClose: (() -> Void)?

    @objc private func previewNow(_ note: Notification) {
        guard let bundleID = note.userInfo?["bundle"] as? String else { return }
        preview?(bundleID)
    }

    @objc private func previewCloseNow() { previewClose?() }

    /// Presses the × on a card of the open preview (userInfo `["index": …]`): closes
    /// that window. Only for windows of a test app.
    var previewCloseCard: ((Int) -> Void)?

    @objc private func previewCloseCardNow(_ note: Notification) {
        previewCloseCard?((note.userInfo?["index"] as? NSNumber)?.intValue ?? 0)
    }

    /// Set by the app: takes the panels off screen for `seconds`, as when the Dock hides.
    var hidePanels: ((TimeInterval) -> Void)?

    @objc private func hidePanelsNow(_ note: Notification) {
        hidePanels?((note.userInfo?["seconds"] as? NSNumber)?.doubleValue ?? 5)
    }

    /// Runs a registered button's click action in-process (userInfo `["name": …]`, a
    /// name from `register`), without posting events: safe while the Mac is in use.
    @objc private func press(_ note: Notification) {
        guard let name = note.userInfo?["name"] as? String, let button = named[name]?()?.panelButton else { return }
        debugLog("debug press \(name)")
        button.onClick?()
    }

    /// Opens settings behind other windows, so it never takes over the screen while
    /// you work; capture it with `screencapture -l <window number>` (logged).
    @objc private func openSettings(_ note: Notification) {
        // `pane`: 0 Per-App Layouts, 1 the Default layout, 2 Features, 3 General; or
        // `layout` with a layout's name.
        let index = (note.userInfo?["pane"] as? NSNumber)?.intValue ?? 1
        var pane: SettingsPane = [.perApp, .layout(NamedLayout.defaultID), .features, .general][min(max(index, 0), 3)]
        if let name = note.userInfo?["layout"] as? String,
           let layout = ModuleSettings.shared.layouts.first(where: { $0.name == name }) {
            pane = .layout(layout.id)
        }
        SettingsWindowController.show(pane: pane, behindOtherWindows: true)
        if let width = (note.userInfo?["width"] as? NSNumber)?.doubleValue,
           let height = (note.userInfo?["height"] as? NSNumber)?.doubleValue {
            SettingsWindowController.resize(to: NSSize(width: width, height: height))
        }
        if let tab = (note.userInfo?["tab"] as? NSNumber)?.intValue { SettingsWindowController.selectLayoutTab(tab) }
        if let module = (note.userInfo?["options"] as? NSNumber)?.intValue,
           ModuleID.allCases.indices.contains(module) {
            SettingsWindowController.showOptions(ModuleID.allCases[module])
        }
    }

    @objc private func closeSettings() { SettingsWindowController.close() }

    /// Renders the open settings window to a PNG (path logged), even on a locked screen.
    @objc private func settingsSnapshot() { SettingsWindowController.snapshot() }

    /// Sets the system appearance: userInfo `["mode": "light" | "dark" | "automatic"]`.
    @objc private func appearance(_ note: Notification) {
        guard let mode = (note.userInfo?["mode"] as? String).flatMap(SystemAppearance.Mode.init(rawValue:)) else { return }
        SystemAppearance.set(mode)
    }

    /// Set by the Appearance module: clicks its button (without moving the pointer).
    var appearanceClick: (() -> Void)?

    @objc private func appearanceClickNow() { appearanceClick?() }

    /// Set by the Logo Light module: userInfo `["choice": "stock" | "off" | "custom", "percent": 0–100]`.
    var logoLight: ((LogoLightModule.Choice, Double?) -> Void)?
    var logoLightPopup: (() -> Void)?

    @objc private func logoLightNow(_ note: Notification) {
        guard let choice = (note.userInfo?["choice"] as? String).flatMap(LogoLightModule.Choice.init(rawValue:)) else { return }
        logoLight?(choice, (note.userInfo?["percent"] as? NSNumber)?.doubleValue)
    }

    @objc private func logoLightPopupNow() { logoLightPopup?() }

    /// Set by the Touch Screen module: clicks its button.
    var touchScreenClick: (() -> Void)?

    @objc private func touchScreenClickNow() { touchScreenClick?() }

    /// Set by the Window Presets module: userInfo `["action": …]` plus its arguments.
    var windowPresets: ((String, [AnyHashable: Any]) -> Void)?

    @objc private func windowPresetsNow(_ note: Notification) {
        guard let action = note.userInfo?["action"] as? String else { return }
        windowPresets?(action, note.userInfo ?? [:])
    }

    /// Places module number `module` (in `ModuleID.allCases`): side 0 = left,
    /// 1 = right, 2 = not used. With `size` (and no side), resizes the module instead.
    /// In the layout named `layout`, or the one showing.
    @objc private func place(_ note: Notification) {
        guard let module = (note.userInfo?["module"] as? NSNumber)?.intValue,
              ModuleID.allCases.indices.contains(module) else { return }
        let layout = layoutID(note)
        if let size = (note.userInfo?["size"] as? NSNumber)?.intValue {
            ModuleSettings.shared.setSize(ModuleID.allCases[module], size, in: layout)
            return
        }
        guard let side = (note.userInfo?["side"] as? NSNumber)?.intValue else { return }
        let index = (note.userInfo?["index"] as? NSNumber)?.intValue ?? .max
        ModuleSettings.shared.place(ModuleID.allCases[module], on: side == 0 ? .left : side == 1 ? .right : nil,
                                    at: index, in: layout)
    }

    /// The layout named by userInfo's `layout`, if any.
    private func layoutID(_ note: Notification) -> String? {
        guard let name = note.userInfo?["layout"] as? String else { return nil }
        return ModuleSettings.shared.layouts.first { $0.name == name }?.id
    }

    /// Moves module number `module` (in `ModuleID.allCases`) to `index` in the priority order.
    @objc private func prioritize(_ note: Notification) {
        guard let module = (note.userInfo?["module"] as? NSNumber)?.intValue,
              let index = (note.userInfo?["index"] as? NSNumber)?.intValue,
              ModuleID.allCases.indices.contains(module) else { return }
        ModuleSettings.shared.prioritize(ModuleID.allCases[module], at: index, in: layoutID(note))
    }

    /// Set by the app: scrolls a panel (side 0 = left, 1 = right) by some points.
    var panelScroll: ((Int, CGFloat) -> Void)?

    @objc private func panelScrollNow(_ note: Notification) {
        let side = (note.userInfo?["side"] as? NSNumber)?.intValue ?? 0
        let points = (note.userInfo?["points"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
        panelScroll?(side, points)
    }

    /// Pretends the pointer is at x, y (screen points, top-left origin); no x clears it.
    @objc private func fakePointer(_ note: Notification) {
        guard let x = (note.userInfo?["x"] as? NSNumber)?.doubleValue,
              let y = (note.userInfo?["y"] as? NSNumber)?.doubleValue,
              let primary = NSScreen.screens.first else {
            PanelButton.debugPointer = nil
            return
        }
        PanelButton.debugPointer = NSPoint(x: x, y: primary.frame.maxY - y)
    }

    /// Debug only: changes a Settings › General option by name (for tests).
    @objc private func setPref(_ note: Notification) {
        let info = note.userInfo ?? [:]
        if let style = (info["style"] as? NSNumber)?.intValue, ModuleStyle.allCases.indices.contains(style) {
            PanelPrefs.moduleStyle = ModuleStyle.allCases[style]
        }
        if let background = (info["background"] as? NSNumber)?.intValue,
           PanelBackground.allCases.indices.contains(background) {
            PanelPrefs.background = PanelBackground.allCases[background]
        }
        if let scrolling = (info["scrolling"] as? NSNumber)?.boolValue { PanelPrefs.scrolling = scrolling }
        if let icon = (info["iconColor"] as? NSNumber)?.intValue, IconColor.allCases.indices.contains(icon) {
            PanelPrefs.iconColor = IconColor.allCases[icon]
        }
        if let left = (info["left"] as? NSNumber)?.boolValue { ModuleSettings.shared.setPanel(.left, on: left) }
        if let right = (info["right"] as? NSNumber)?.boolValue { ModuleSettings.shared.setPanel(.right, on: right) }
        // Restarts the Dock when it changes the setting.
        if let lock = (info["dockLock"] as? NSNumber)?.boolValue { DockLock.setOn(lock) }
        // Quits apps for real unless the autoquit hook's dry run is on.
        if let quit = (info["autoQuit"] as? NSNumber)?.boolValue { AutoQuitPrefs.isOn = quit }
    }

    /// Set by the app: renders each panel's buttons to a PNG in the temp folder.
    var snapshot: (() -> Void)?

    @objc private func snapshotNow() { snapshot?() }

    /// Set by the Priority page: moves row `from` to `to` the way a drag does.
    var priorityDrag: ((Int, Int) -> Void)?

    @objc private func priorityDragNow(_ note: Notification) {
        guard let from = (note.userInfo?["from"] as? NSNumber)?.intValue,
              let to = (note.userInfo?["to"] as? NSNumber)?.intValue else { return }
        priorityDrag?(from, to)
    }

    /// Set by the Layout page: a drag whose pointer rests in one place, to test scrolling
    /// while dragging. userInfo `target`: "left" or "right" (that tray's first tile;
    /// cancelled at the end) or "priority" (row `row`, dropped at the end); `at`: where
    /// along the tray or the list's visible part, 0–1 (the list also takes values past
    /// either end); `seconds` (default 2).
    var dragRest: ((String, Int, CGFloat, Double) -> Void)?

    @objc private func dragRestNow(_ note: Notification) {
        let info = note.userInfo ?? [:]
        dragRest?(info["target"] as? String ?? "priority", (info["row"] as? NSNumber)?.intValue ?? 0,
                  CGFloat((info["at"] as? NSNumber)?.doubleValue ?? 1), (info["seconds"] as? NSNumber)?.doubleValue ?? 2)
    }

    /// Set by the Stopwatch module: same as clicking it.
    var stopwatchClick: (() -> Void)?

    @objc private func stopwatchClickNow() { stopwatchClick?() }

    /// Set by the Pomodoro module: makes the segment end in `seconds` (userInfo
    /// `["seconds": …]`, default 3), starting it if needed, to test the end quickly.
    var pomodoroEndIn: ((TimeInterval) -> Void)?

    @objc private func pomodoroNow(_ note: Notification) {
        pomodoroEndIn?((note.userInfo?["seconds"] as? NSNumber)?.doubleValue ?? 3)
    }

    /// Sets the Days Counter's date (userInfo `["date": "2026-12-24"]`, "" for none)
    /// and name (`["name": …]`), as its popup would.
    @objc private func daysCounterNow(_ note: Notification) {
        if let name = note.userInfo?["name"] as? String {
            UserDefaults.standard.set(name, forKey: DaysCounterModule.nameKey)
        }
        if let date = note.userInfo?["date"] as? String {
            if date.isEmpty {
                UserDefaults.standard.removeObject(forKey: DaysCounterModule.dateKey)
            } else {
                UserDefaults.standard.set(date, forKey: DaysCounterModule.dateKey)
            }
        }
        ModuleOptions.changed(.daysCounter)
    }

    /// Set by the Localhost module: scans ports now (the result is logged).
    var scanPorts: (() -> Void)?

    @objc private func scanPortsNow() { scanPorts?() }

    /// Set by the app: pretends the panels are `points` narrower, to test hiding by priority.
    var squeeze: ((CGFloat) -> Void)?

    @objc private func squeeze(_ note: Notification) {
        squeeze?((note.userInfo?["points"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0)
    }

    /// Set by the app: turns keep-awake on for a number of seconds (to test expiry quickly).
    var keepAwakeFor: ((TimeInterval) -> Void)?

    @objc private func keepAwake(_ note: Notification) {
        guard let seconds = (note.userInfo?["seconds"] as? NSNumber)?.doubleValue else { return }
        keepAwakeFor?(seconds)
    }

    private var named: [String: () -> NSView?] = [:]

    /// Makes a view findable with the `locate` hook (debug only; a no-op otherwise).
    func register(_ name: String, _ view: NSView) {
        guard testHooksEnabled else { return }
        named[name] = { [weak view] in view }
    }

    /// Logs "locate <name> <centerX> <centerY>" for every registered view, in screen
    /// points with a top-left origin, so tests click real positions instead of guessing.
    @objc private func locate() {
        guard let primary = NSScreen.screens.first else { return }
        for (name, find) in named.sorted(by: { $0.key < $1.key }) {
            guard let view = find(), !view.isHiddenOrHasHiddenAncestor,
                  let window = view.window, window.isVisible else {
                debugLog("locate \(name) hidden")
                continue
            }
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            debugLog(String(format: "locate %@ %.0f %.0f", name, rect.midX, primary.frame.maxY - rect.midY))
        }
    }

    /// Drags from (`x1`, `y1`) to (`x2`, `y2`) over `duration` seconds. `press` = 1 starts
    /// with a mouse-down, `release` = 1 ends with a mouse-up, so a drag can be split into
    /// legs with pauses in between (e.g. hover over a target, then move on).
    @objc private func drag(_ note: Notification) {
        let keys = ["x1", "y1", "x2", "y2", "duration", "press", "release"]
        let values = keys.map { (note.userInfo?[$0] as? NSNumber)?.doubleValue ?? 0 }
        debugLog("debug drag (\(values[0]), \(values[1])) → (\(values[2]), \(values[3]))")
        // Posted from a separate process: a drag whose input comes from the drop
        // target's own process doesn't behave like a real one. Launched by SpeedDock,
        // the helper keeps SpeedDock's Accessibility permission.
        guard let executable = Bundle.main.executableURL else { return }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = [Self.dragPosterFlag] + values.map { String($0) }
        try? helper.run()
    }

    static let dragPosterFlag = "--debug-post-drag"

    /// Entry point of the helper process: posts the drag and exits.
    nonisolated static func runDragPoster(_ arguments: [String]) -> Never {
        let v = arguments.compactMap(Double.init)
        guard v.count == 7 else { exit(1) }
        let from = CGPoint(x: v[0], y: v[1]), to = CGPoint(x: v[2], y: v[3])
        let duration = max(v[4], 0.05)
        // Through the HID system state, like real hardware.
        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        if v[5] == 1 { post(.leftMouseDown, from) }
        let steps = max(2, Int(duration * 60))
        for i in 1...steps {
            usleep(useconds_t(duration / Double(steps) * 1_000_000))
            let t = Double(i) / Double(steps)
            post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        }
        if v[6] == 1 {
            usleep(100_000)
            post(.leftMouseUp, to)
        }
        exit(0)
    }

    /// Moves the pointer to `x`, `y`.
    @objc private func move(_ note: Notification) {
        guard let x = (note.userInfo?["x"] as? NSNumber)?.doubleValue,
              let y = (note.userInfo?["y"] as? NSNumber)?.doubleValue else { return }
        debugLog("debug move to \(x), \(y)")
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// Scrolls by `dy` points (negative scrolls content up) at the pointer, in small steps like a trackpad.
    @objc private func scroll(_ note: Notification) {
        guard let dy = (note.userInfo?["dy"] as? NSNumber)?.int32Value else { return }
        debugLog("debug scroll \(dy)")
        let steps: Int32 = 10
        for i in 0..<steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.016) {
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy / steps,
                        wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            }
        }
    }

    @objc private func click(_ note: Notification) {
        guard let x = (note.userInfo?["x"] as? NSNumber)?.doubleValue,
              let y = (note.userInfo?["y"] as? NSNumber)?.doubleValue else { return }
        let right = (note.userInfo?["right"] as? NSNumber)?.boolValue ?? false
        DebugHooks.postClick(at: CGPoint(x: x, y: y), right: right)
    }

    static func postClick(at point: CGPoint, right: Bool = false) {
        debugLog("debug \(right ? "right-" : "")click at \(point)")
        let types: [CGEventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                    mouseButton: right ? .right : .left)?.post(tap: .cghidEventTap)
        }
    }
}
