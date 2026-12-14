import AppKit

/// Everything SpeedDock can show in its panels. A new module gets a case here and a
/// `make()` branch; the settings window and the panels pick it up from this list.
enum ModuleID: String, CaseIterable {
    case shelf, clipboard, keepAwake
    case quickNote, colorPicker, magnifier, localhost
    case dayProgress, daysCounter, stopwatch, pomodoro, shortcuts, lockScreen, appearance
    case touchScreen, logoLight, windowPresets
    case resources

    var title: String {
        switch self {
        case .shelf: "File Shelf"
        case .clipboard: "Clipboard"
        case .keepAwake: "Keep Awake"
        case .quickNote: "Quick Note"
        case .colorPicker: "Color Picker"
        case .magnifier: "Magnifier"
        case .localhost: "Localhost"
        case .dayProgress: "Day Progress"
        case .daysCounter: "Days Counter"
        case .stopwatch: "Stopwatch"
        case .pomodoro: "Pomodoro"
        case .shortcuts: "Shortcuts"
        case .lockScreen: "Lock Screen"
        case .appearance: "Appearance"
        case .touchScreen: "Touch Screen"
        case .logoLight: "Logo Light"
        case .windowPresets: "Window Presets"
        case .resources: "CPU & Memory"
        }
    }

    var symbol: String {
        switch self {
        case .shelf: "tray"
        case .clipboard: "list.clipboard"
        case .keepAwake: "cup.and.saucer"
        case .quickNote: "note.text"
        case .colorPicker: "eyedropper"
        case .magnifier: "plus.magnifyingglass"
        case .localhost: "server.rack"
        case .dayProgress: "hourglass"
        case .daysCounter: "calendar.badge.clock"
        case .stopwatch: "stopwatch"
        case .pomodoro: "timer"
        case .shortcuts: "square.2.layers.3d"
        case .lockScreen: "lock"
        case .appearance: "circle.lefthalf.filled"
        case .touchScreen: "hand.point.up.left"
        case .logoLight: "apple.logo"
        case .windowPresets: "rectangle.3.group"
        case .resources: "cpu"
        }
    }

    /// The colour of the module's icon in settings.
    var color: NSColor {
        switch self {
        case .shelf: .systemBlue
        case .clipboard: .systemOrange
        case .keepAwake: .systemBrown
        case .quickNote: .systemYellow
        case .colorPicker: .systemPink
        case .magnifier: .systemTeal
        case .localhost: .systemGreen
        case .dayProgress: .systemIndigo
        case .daysCounter: .systemOrange
        case .stopwatch: .systemRed
        case .pomodoro: .systemRed
        case .shortcuts: .systemPurple
        case .lockScreen: .systemGray
        case .appearance: .systemCyan
        case .touchScreen: .systemMint
        case .logoLight: .darkGray
        case .windowPresets: .systemBlue
        case .resources: .systemGreen
        }
    }

    var summary: String {
        switch self {
        case .shelf: "Park files and pick them up later."
        case .clipboard: "Your last 10 copies."
        case .keepAwake: "Keeps the Mac from sleeping."
        case .quickNote: "A scratchpad that stays until you clear it."
        case .colorPicker: "Pick a colour anywhere on screen and copy it."
        case .magnifier: "A loupe that follows the pointer."
        case .localhost: "Dev servers running on this Mac."
        case .dayProgress: "How much of your workday is left."
        case .daysCounter: "Days until a date, or since it."
        case .stopwatch: "Time how long something takes."
        case .pomodoro: "Focus in rounds, with a break after each."
        case .shortcuts: "Run your Shortcuts with one click."
        case .lockScreen: "Locks the Mac right away."
        case .appearance: "Switch the Mac between Light, Dark and Automatic."
        case .touchScreen: "Turn the touch display on or off."
        case .logoLight: "Dim or turn off the glowing logo on the lid."
        case .windowPresets: "Save where your windows are and put them back with a click."
        case .resources: "How busy the processor and memory are."
        }
    }

    /// False when this Mac lacks the hardware the module controls. Such a module is
    /// left out of a first run's layout and can't be turned on in Settings.
    @MainActor
    var isSupported: Bool {
        switch self {
        case .touchScreen: TouchScreen.isAvailable
        case .logoLight: LogoHardware.shared.isAvailable
        default: true
        }
    }

    /// The panel a module goes to when it's turned on (and when SpeedDock first sees it).
    var defaultSide: PanelSide {
        switch self {
        case .shelf, .quickNote, .colorPicker, .magnifier, .localhost, .windowPresets: .left
        case .clipboard, .keepAwake, .dayProgress, .daysCounter, .stopwatch, .pomodoro, .shortcuts, .lockScreen,
             .appearance, .touchScreen, .logoLight, .resources: .right
        }
    }

    /// The group it's listed under in Settings › Modules.
    var category: ModuleCategory {
        switch self {
        case .shelf, .clipboard, .quickNote, .colorPicker, .magnifier, .shortcuts, .windowPresets: .tools
        case .localhost, .dayProgress, .daysCounter, .stopwatch, .pomodoro, .resources: .status
        case .keepAwake, .lockScreen, .appearance, .touchScreen, .logoLight: .thisMac
        }
    }

    /// The sizes it comes in, in icons along the panel. Most modules are one icon;
    /// those that draw their own face (`WidgetView`) can be longer.
    var sizes: [Int] {
        switch self {
        case .resources, .pomodoro, .daysCounter: [1, 2, 3]
        default: [1]
        }
    }

    /// True when it comes in more than one size (Settings and its menu offer them).
    var isResizable: Bool { sizes.count > 1 }

    var defaultSize: Int {
        switch self {
        case .resources, .pomodoro, .daysCounter: 2
        default: 1
        }
    }

    /// Part of a first run's layout, and placed when a new version adds it. CPU &
    /// Memory isn't: it measures the Mac all the time it's on screen, so it waits
    /// until you ask for it. Nor is Days Counter: it has nothing to count until you
    /// choose a date.
    var isOnByDefault: Bool {
        switch self {
        case .resources, .daysCounter: false
        default: true
        }
    }

    @MainActor
    func make() -> PanelModule {
        switch self {
        case .shelf: ShelfModule()
        case .clipboard: ClipboardModule()
        case .keepAwake: KeepAwakeModule()
        case .quickNote: QuickNoteModule()
        case .colorPicker: ColorPickerModule()
        case .magnifier: MagnifierModule()
        case .localhost: LocalhostModule()
        case .dayProgress: DayProgressModule()
        case .daysCounter: DaysCounterModule()
        case .stopwatch: StopwatchModule()
        case .pomodoro: PomodoroModule()
        case .shortcuts: ShortcutsModule()
        case .lockScreen: LockScreenModule()
        case .appearance: AppearanceModule()
        case .touchScreen: TouchScreenModule()
        case .logoLight: LogoLightModule()
        case .windowPresets: WindowPresetsModule()
        case .resources: ResourcesWidget()
        }
    }

    /// The module's options, shown in a sheet from Settings › Modules. Nil when it has none.
    @MainActor
    func makeOptionsView() -> NSView? {
        switch self {
        case .colorPicker: ColorPickerModule.makeOptionsView()
        case .magnifier: MagnifierModule.makeOptionsView()
        case .localhost: LocalhostModule.makeOptionsView()
        case .dayProgress: DayProgressModule.makeOptionsView()
        case .daysCounter: DaysCounterModule.makeOptionsView()
        case .shortcuts: ShortcutsModule.makeOptionsView()
        case .keepAwake: KeepAwake.makeOptionsView()
        case .appearance: AppearanceModule.makeOptionsView()
        case .resources: ResourcesWidget.makeOptionsView()
        case .pomodoro: PomodoroModule.makeOptionsView()
        case .shelf, .clipboard, .quickNote, .stopwatch, .lockScreen, .touchScreen, .logoLight, .windowPresets: nil
        }
    }

    var hasOptions: Bool {
        switch self {
        case .colorPicker, .magnifier, .localhost, .dayProgress, .shortcuts, .keepAwake, .appearance, .resources,
             .pomodoro, .daysCounter: true
        case .shelf, .clipboard, .quickNote, .stopwatch, .lockScreen, .touchScreen, .logoLight, .windowPresets: false
        }
    }
}

/// The groups in Settings › Modules, in the order they're listed.
enum ModuleCategory: CaseIterable {
    /// Something you use: click it and it does a job.
    case tools
    /// Something you look at: it shows how things stand.
    case status
    /// Switches for the Mac itself.
    case thisMac

    var title: String {
        switch self {
        case .tools: "Tools"
        case .status: "Status"
        case .thisMac: "This Mac"
        }
    }

    /// Its modules, in `ModuleID` order.
    var modules: [ModuleID] { ModuleID.allCases.filter { $0.category == self } }
}

/// The names of the sizes a resizable module comes in (`ModuleID.sizes`).
enum ModuleSize {
    static func title(_ size: Int) -> String {
        switch size {
        case 1: "Small"
        case 2: "Medium"
        default: "Large"
        }
    }

    /// "1 icon wide", "2 icons wide".
    static func detail(_ size: Int) -> String {
        size == 1 ? "1 icon wide" : "\(size) icons wide"
    }

    /// A Size submenu that resizes the module, for its right-click menus.
    @MainActor
    static func menuItem(for id: ModuleID) -> NSMenuItem {
        let item = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let current = ModuleSettings.shared.layout.size(of: id)
        for size in id.sizes {
            menu.addItem(ActionMenuItem("\(title(size)) (\(detail(size)))", checked: size == current) {
                ModuleSettings.shared.setSize(id, size)
            })
        }
        item.submenu = menu
        return item
    }
}

/// Module options live in UserDefaults; options views post this after a change so
/// running modules can pick it up. The object is `object(id)`: observe with that.
enum ModuleOptions {
    static let didChange = Notification.Name("SpeedDockModuleOptionsDidChange")

    @MainActor
    static func changed(_ id: ModuleID) {
        NotificationCenter.default.post(name: didChange, object: object(id))
    }

    /// The notification's object for `id`, the same one every time. Observers are
    /// matched by identity, and a Swift string bridged twice only gives the same
    /// object when it's short enough to be a tagged pointer: "pomodoro" is, while
    /// "dayProgress" became a new object on each post and its module never heard.
    @MainActor
    static func object(_ id: ModuleID) -> NSString { objects[id]! }

    @MainActor private static let objects: [ModuleID: NSString] =
        Dictionary(uniqueKeysWithValues: ModuleID.allCases.map { ($0, $0.rawValue as NSString) })
}

/// A panel's place next to the Dock. Beside a Dock on the left or right of the
/// screen, the left panel goes above it and the right panel below it.
enum PanelSide: String {
    case left, right

    /// The panel's name in Settings, by where it is now ("Left Panel", "Top Panel").
    func title(_ edge: DockEdge) -> String {
        switch (self, edge.isVertical) {
        case (.left, false): "Left Panel"
        case (.right, false): "Right Panel"
        case (.left, true): "Top Panel"
        case (.right, true): "Bottom Panel"
        }
    }

    /// The name in running text ("Left panel").
    func name(_ edge: DockEdge) -> String {
        title(edge).replacingOccurrences(of: " Panel", with: " panel")
    }

    /// Where the panel is and where its modules start, for Settings › Panels.
    func detail(_ edge: DockEdge) -> String {
        switch (self, edge.isVertical) {
        case (.left, false): "Left of the Dock. Modules start at the right end, next to the Dock."
        case (.right, false): "Right of the Dock. Modules start at the left end, next to the Dock."
        case (.left, true): "Above the Dock. The module at the right end here sits next to the Dock."
        case (.right, true): "Below the Dock. The module at the left end here sits next to the Dock."
        }
    }
}

/// A button in a panel, plus whatever runs behind it. Created only while the module
/// is on and has room in its panel; shut down and released otherwise, so a module
/// that's off or out of room costs nothing.
@MainActor
protocol PanelModule: AnyObject {
    var view: NSView { get }
    /// False while the module is doing something that shouldn't stop just because
    /// the Dock grew (Keep Awake on, the loupe open). It's unloaded once idle; it
    /// posts `PanelModules.becameIdle` then.
    var canUnload: Bool { get }
    /// Stops everything the module runs (monitors, timers, power assertions).
    func shutDown(_ reason: UnloadReason)
}

extension PanelModule {
    var canUnload: Bool { true }
}

enum UnloadReason {
    /// Turned off in Settings.
    case turnedOff
    /// Its panel ran out of room; it comes back when there's room again.
    case outOfRoom
}

@MainActor
enum PanelModules {
    static let becameIdle = Notification.Name("SpeedDockModuleBecameIdle")

    /// Posted on the next pass of the run loop, never in the middle of a layout.
    static func announceIdle() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: becameIdle, object: nil)
        }
    }
}

// MARK: - Layout

/// Which modules sit in which panel, and in which order they hide when space runs out.
struct ModuleLayout: Equatable {
    /// Each side's modules, the one next to the Dock first.
    var left: [ModuleID]
    var right: [ModuleID]
    /// Every module, the one to keep longest first. Unused modules keep their rank
    /// so they return to the same place.
    var priority: [ModuleID]
    /// A panel switched off isn't shown, and its modules aren't loaded.
    var leftOn = true
    var rightOn = true
    /// Sizes the user picked, in icons, for modules that come in more than one. A
    /// module not listed has its default size.
    var sizes: [ModuleID: Int] = [:]

    var unused: [ModuleID] { ModuleID.allCases.filter { side(of: $0) == nil } }
    /// Modules in a panel that's on, in priority order.
    var enabledByPriority: [ModuleID] { priority.filter { shownSide(of: $0) != nil } }

    func isOn(_ side: PanelSide) -> Bool { side == .left ? leftOn : rightOn }

    /// How many icons of room it takes in its panel.
    func size(of id: ModuleID) -> Int {
        sizes[id].flatMap { id.sizes.contains($0) ? $0 : nil } ?? id.defaultSize
    }

    /// The module's side if it's on and its panel is on.
    func shownSide(of id: ModuleID) -> PanelSide? {
        side(of: id).flatMap { isOn($0) ? $0 : nil }
    }

    func side(of id: ModuleID) -> PanelSide? {
        if left.contains(id) { return .left }
        if right.contains(id) { return .right }
        return nil
    }

    /// A first run: every module this Mac supports and that's on by default, in its
    /// default panel.
    @MainActor
    static var standard: ModuleLayout {
        let supported = ModuleID.allCases.filter { $0.isSupported && $0.isOnByDefault }
        return ModuleLayout(left: supported.filter { $0.defaultSide == .left },
                            right: supported.filter { $0.defaultSide == .right },
                            priority: ModuleID.allCases)
    }
}

/// The saved module layout. Posts `didChange` after every change.
@MainActor
final class ModuleSettings {
    static let shared = ModuleSettings()
    static let didChange = Notification.Name("SpeedDockModuleLayoutDidChange")
    private static let defaultsKey = "moduleLayout"

    private(set) var layout: ModuleLayout

    private init() {
        layout = Self.load()
    }

    /// Puts a module in a panel at `index` (0 = next to the Dock), or takes it out
    /// with `side` nil.
    func place(_ id: ModuleID, on side: PanelSide?, at index: Int) {
        // An unsupported module can still be taken out (or moved, if a saved layout has it).
        guard side == nil || id.isSupported || layout.side(of: id) != nil else { return }
        var new = layout
        new.left.removeAll { $0 == id }
        new.right.removeAll { $0 == id }
        switch side {
        case .left: new.left.insert(id, at: min(max(index, 0), new.left.count))
        case .right: new.right.insert(id, at: min(max(index, 0), new.right.count))
        case nil: break
        }
        update(new)
    }

    /// Shows or hides a whole panel.
    func setPanel(_ side: PanelSide, on: Bool) {
        var new = layout
        if side == .left { new.leftOn = on } else { new.rightOn = on }
        update(new)
    }

    /// Turning a module on puts it at the outer end of its default panel.
    func setEnabled(_ id: ModuleID, _ enabled: Bool) {
        guard enabled != (layout.side(of: id) != nil) else { return }
        place(id, on: enabled ? id.defaultSide : nil, at: .max)
    }

    /// Makes a resizable module `size` icons long.
    func setSize(_ id: ModuleID, _ size: Int) {
        guard id.sizes.contains(size) else { return }
        var new = layout
        new.sizes[id] = size
        update(new)
    }

    /// Moves a module to `index` among the modules in use (0 = kept longest).
    func prioritize(_ id: ModuleID, at index: Int) {
        var new = layout
        var enabled = new.enabledByPriority.filter { $0 != id }
        enabled.insert(id, at: min(max(index, 0), enabled.count))
        // Write the new order back into the slots the modules in use had, so the
        // unused ones keep their ranks.
        var next = enabled.makeIterator()
        new.priority = new.priority.map { layout.shownSide(of: $0) != nil ? next.next()! : $0 }
        update(new)
    }

    private func update(_ new: ModuleLayout) {
        guard new != layout else { return }
        let turnedOn = ModuleID.allCases.filter { layout.side(of: $0) == nil && new.side(of: $0) != nil }
        layout = new
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
        // After the switch has moved: the module's permission request, if it needs one.
        for id in turnedOn {
            DispatchQueue.main.async { ModulePermissions.moduleTurnedOn(id) }
        }
    }

    // MARK: Saving

    /// Saved with the list of modules SpeedDock knew about, so a module the user took
    /// out stays out, while a module added in a later version gets its default place.
    private func save() {
        UserDefaults.standard.set([
            "left": layout.left.map(\.rawValue),
            "right": layout.right.map(\.rawValue),
            "priority": layout.priority.map(\.rawValue),
            "leftOn": layout.leftOn,
            "rightOn": layout.rightOn,
            "sizes": Dictionary(uniqueKeysWithValues: layout.sizes.map { ($0.key.rawValue, $0.value) }),
            "known": ModuleID.allCases.map(\.rawValue),
        ], forKey: Self.defaultsKey)
    }

    private static func load() -> ModuleLayout {
        guard let saved = UserDefaults.standard.dictionary(forKey: defaultsKey) else { return .standard }
        func ids(_ key: String) -> [ModuleID] {
            (saved[key] as? [String] ?? []).compactMap(ModuleID.init(rawValue:))
        }
        var layout = ModuleLayout(left: ids("left"), right: ids("right"), priority: ids("priority"),
                                  leftOn: saved["leftOn"] as? Bool ?? true, rightOn: saved["rightOn"] as? Bool ?? true)
        for (key, size) in saved["sizes"] as? [String: Int] ?? [:] {
            if let id = ModuleID(rawValue: key) { layout.sizes[id] = size }
        }
        let known = Set(ids("known"))
        for id in ModuleID.allCases where !known.contains(id) && id.isSupported && id.isOnByDefault {
            switch id.defaultSide {
            case .left: layout.left.append(id)
            case .right: layout.right.append(id)
            }
        }
        // Every module needs a rank; new ones hide first.
        layout.priority += ModuleID.allCases.filter { !layout.priority.contains($0) }
        return layout
    }
}

// MARK: - Modules

final class ShelfModule: PanelModule {
    let view: NSView
    private let shelf = FileShelf()
    private let popup: ShelfPopup

    init() {
        popup = ShelfPopup(shelf: shelf)
        let button = IconButton(symbol: ModuleID.shelf.symbol, accessibilityLabel: "File shelf")
        // Wrapped in a drop target so hovering with a file opens the shelf.
        let dropTarget = DropView()
        button.translatesAutoresizingMaskIntoConstraints = false
        dropTarget.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: dropTarget.topAnchor),
            button.bottomAnchor.constraint(equalTo: dropTarget.bottomAnchor),
            button.leadingAnchor.constraint(equalTo: dropTarget.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: dropTarget.trailingAnchor),
        ])
        popup.attach(to: button, dropTarget: dropTarget)
        view = dropTarget
        DebugHooks.shared.register("shelfButton", button)
    }

    /// The shelf's files are saved, so they're there again when it comes back.
    func shutDown(_ reason: UnloadReason) { popup.close() }
}

final class ClipboardModule: PanelModule {
    let view: NSView
    private let history = ClipboardHistory()
    private let popup: ClipboardPopup

    /// The history while the module is out of room: kept (it's only data), but
    /// nothing watches the clipboard until the module has room again.
    private static var keptHistory: [ClipEntry] = []

    init() {
        history.adopt(Self.keptHistory)
        Self.keptHistory = []
        popup = ClipboardPopup(history: history)
        let button = IconButton(symbol: ModuleID.clipboard.symbol, accessibilityLabel: "Clipboard history")
        button.onClick = { [unowned popup, unowned button] in popup.toggle(from: button) }
        view = button
        history.start()
        DebugHooks.shared.register("clipboardButton", button)
    }

    /// Stops watching the clipboard. Turned off, the history is forgotten; out of
    /// room, it's kept for when the module returns.
    func shutDown(_ reason: UnloadReason) {
        popup.close()
        history.stop()
        if reason == .outOfRoom { Self.keptHistory = history.entries }
    }
}

final class KeepAwakeModule: PanelModule {
    let view: NSView
    private let keepAwake: KeepAwake

    init() {
        let button = IconButton(symbol: ModuleID.keepAwake.symbol, accessibilityLabel: "Keep awake")
        keepAwake = KeepAwake(button: button)
        view = button
        DebugHooks.shared.register("keepAwakeButton", button)
        DebugHooks.shared.keepAwakeFor = { [weak keepAwake] in keepAwake?.turnOn(for: $0) }
        keepAwake.onChange = { [weak keepAwake] in
            if keepAwake?.isOn == false { PanelModules.announceIdle() }
        }
    }

    /// Stays loaded while on, so the Mac doesn't fall asleep because the Dock grew.
    var canUnload: Bool { !keepAwake.isOn }

    /// Lets the Mac sleep again: nobody could see or turn it off otherwise.
    func shutDown(_ reason: UnloadReason) {
        keepAwake.onChange = nil
        keepAwake.turnOff()
    }
}
