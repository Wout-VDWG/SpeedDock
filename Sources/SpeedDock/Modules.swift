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
    static func menuItem(for id: ModuleID, in layoutID: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        let current = ModuleSettings.shared.modules(layoutID).size(of: id)
        for size in id.sizes {
            menu.addItem(ActionMenuItem("\(title(size)) (\(detail(size)))", checked: size == current) {
                ModuleSettings.shared.setSize(id, size, in: layoutID)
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

/// A layout with a name, and the apps that switch the panels to it (Settings ›
/// Per-App Layouts). Default is the first one: it has no apps of its own, it's for
/// every app without a layout, and it's the only one used while per-app layouts are off.
struct NamedLayout: Equatable {
    static let defaultID = "default"

    let id: String
    var name: String
    var modules: ModuleLayout
    /// Bundle IDs, in the order they were added. An app belongs to one layout at most.
    var apps: [String] = []

    var isDefault: Bool { id == Self.defaultID }
}

/// The saved layouts and which one the panels show. Posts `didChange` after every
/// edit and `activeDidChange` when the panels switch to another layout.
///
/// Edits take the layout to change; without one they change the layout that's
/// showing (a module's own menu in the panels, the debug hooks).
@MainActor
final class ModuleSettings {
    static let shared = ModuleSettings()
    static let didChange = Notification.Name("SpeedDockModuleLayoutDidChange")
    static let activeDidChange = Notification.Name("SpeedDockActiveLayoutDidChange")
    /// Default keeps the key and format it had before there were other layouts.
    private static let defaultsKey = "moduleLayout"
    private static let layoutsKey = "layouts"

    /// Default first, then the others in the order they were made.
    private(set) var layouts: [NamedLayout]
    /// The layout the panels show. Not saved: at launch it follows the app in front.
    private(set) var activeID = NamedLayout.defaultID

    private init() {
        layouts = Self.load()
    }

    /// The modules of the layout the panels show.
    var layout: ModuleLayout { active.modules }
    var active: NamedLayout { named(activeID) ?? layouts[0] }
    var named: [NamedLayout] { Array(layouts.dropFirst()) }

    func named(_ id: String) -> NamedLayout? { layouts.first { $0.id == id } }

    /// A layout's modules; nil means the one showing.
    func modules(_ id: String?) -> ModuleLayout { (id.flatMap(named) ?? active).modules }

    /// The layout an app has, if it has its own.
    func layoutID(forApp bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        return named.first { $0.apps.contains(bundleID) }?.id
    }

    /// True when a module is on in any layout. A module missing only from the layout
    /// showing is just out of sight: it keeps what it's doing (a running Pomodoro
    /// counts on), as when its panel runs out of room.
    func isInUse(_ module: ModuleID) -> Bool {
        layouts.contains { $0.modules.shownSide(of: module) != nil }
    }

    // MARK: Editing a layout

    /// Puts a module in a panel at `index` (0 = next to the Dock), or takes it out
    /// with `side` nil.
    func place(_ id: ModuleID, on side: PanelSide?, at index: Int, in layoutID: String? = nil) {
        let layout = modules(layoutID)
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
        update(new, in: layoutID)
    }

    /// Shows or hides a whole panel.
    func setPanel(_ side: PanelSide, on: Bool, in layoutID: String? = nil) {
        var new = modules(layoutID)
        if side == .left { new.leftOn = on } else { new.rightOn = on }
        update(new, in: layoutID)
    }

    /// Turning a module on puts it at the outer end of its default panel.
    func setEnabled(_ id: ModuleID, _ enabled: Bool, in layoutID: String? = nil) {
        guard enabled != (modules(layoutID).side(of: id) != nil) else { return }
        place(id, on: enabled ? id.defaultSide : nil, at: .max, in: layoutID)
    }

    /// Makes a resizable module `size` icons long.
    func setSize(_ id: ModuleID, _ size: Int, in layoutID: String? = nil) {
        guard id.sizes.contains(size) else { return }
        var new = modules(layoutID)
        new.sizes[id] = size
        update(new, in: layoutID)
    }

    /// Moves a module to `index` among the modules in use (0 = kept longest).
    func prioritize(_ id: ModuleID, at index: Int, in layoutID: String? = nil) {
        let layout = modules(layoutID)
        var new = layout
        var enabled = new.enabledByPriority.filter { $0 != id }
        enabled.insert(id, at: min(max(index, 0), enabled.count))
        // Write the new order back into the slots the modules in use had, so the
        // unused ones keep their ranks.
        var next = enabled.makeIterator()
        new.priority = new.priority.map { layout.shownSide(of: $0) != nil ? next.next()! : $0 }
        update(new, in: layoutID)
    }

    private func update(_ new: ModuleLayout, in layoutID: String?) {
        let id = layoutID ?? activeID
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return }
        let old = layouts[index].modules
        guard new != old else { return }
        let turnedOn = ModuleID.allCases.filter { old.side(of: $0) == nil && new.side(of: $0) != nil }
        layouts[index].modules = new
        changed()
        // After the switch has moved: the module's permission request, if it needs one.
        for module in turnedOn {
            DispatchQueue.main.async { ModulePermissions.moduleTurnedOn(module, in: id) }
        }
    }

    // MARK: Layouts

    /// Makes a layout: a copy of `source`'s modules, or empty panels with `source`
    /// nil. `apps` move to it from any layout they were in. Returns its id.
    @discardableResult
    func addLayout(name: String, from source: String?, apps: [String] = []) -> String {
        var modules = source.flatMap(named)?.modules
            ?? ModuleLayout(left: [], right: [], priority: layouts[0].modules.priority)
        if source == nil { modules.sizes = layouts[0].modules.sizes }
        let layout = NamedLayout(id: UUID().uuidString, name: uniqueName(name), modules: modules)
        layouts.append(layout)
        for app in apps { removeApp(app) }
        layouts[layouts.count - 1].apps = apps
        changed()
        return layout.id
    }

    func rename(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = layouts.firstIndex(where: { $0.id == id }), !layouts[index].isDefault,
              !name.isEmpty, name != layouts[index].name else { return }
        layouts[index].name = uniqueName(name, except: id)
        changed()
    }

    /// A copy of the layout's modules, without its apps (an app has one layout).
    @discardableResult
    func duplicate(_ id: String) -> String? {
        guard let layout = named(id) else { return nil }
        return addLayout(name: layout.name, from: id)
    }

    /// Its apps go back to Default.
    func delete(_ id: String) {
        guard let index = layouts.firstIndex(where: { $0.id == id }), !layouts[index].isDefault else { return }
        layouts.remove(at: index)
        changed()
    }

    /// Gives an app its own layout, moving it from the one it had; `layoutID` nil
    /// (or Default) takes its own layout away.
    func assign(app bundleID: String, to layoutID: String?) {
        removeApp(bundleID)
        if let layoutID, let index = layouts.firstIndex(where: { $0.id == layoutID }), !layouts[index].isDefault {
            layouts[index].apps.append(bundleID)
        }
        changed()
    }

    private func removeApp(_ bundleID: String) {
        for index in layouts.indices { layouts[index].apps.removeAll { $0 == bundleID } }
    }

    /// Switches the panels to a layout (from `LayoutSwitcher`).
    func activate(_ id: String) {
        let id = named(id) == nil ? NamedLayout.defaultID : id
        guard id != activeID else { return }
        activeID = id
        debugLog("layout: showing \(active.name)")
        NotificationCenter.default.post(name: Self.activeDidChange, object: self)
    }

    /// "Coding", or "Coding 2" when there's a Coding already.
    func uniqueName(_ base: String, except id: String? = nil) -> String {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Layout" : base
        let taken = Set(layouts.filter { $0.id != id }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    private func changed() {
        if named(activeID) == nil { activeID = NamedLayout.defaultID } // the one showing was deleted
        save()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: Saving

    /// Each layout is saved with the list of modules SpeedDock knew about, so a module
    /// the user took out stays out, while a module added in a later version gets its
    /// default place.
    private func save() {
        UserDefaults.standard.set(Self.encode(layouts[0].modules), forKey: Self.defaultsKey)
        let others = named.map { layout -> [String: Any] in
            ["id": layout.id, "name": layout.name, "apps": layout.apps, "layout": Self.encode(layout.modules)]
        }
        if others.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.layoutsKey)
        } else {
            UserDefaults.standard.set(others, forKey: Self.layoutsKey)
        }
    }

    private static func encode(_ layout: ModuleLayout) -> [String: Any] {
        [
            "left": layout.left.map(\.rawValue),
            "right": layout.right.map(\.rawValue),
            "priority": layout.priority.map(\.rawValue),
            "leftOn": layout.leftOn,
            "rightOn": layout.rightOn,
            "sizes": Dictionary(uniqueKeysWithValues: layout.sizes.map { ($0.key.rawValue, $0.value) }),
            "known": ModuleID.allCases.map(\.rawValue),
        ]
    }

    private static func load() -> [NamedLayout] {
        let defaults = UserDefaults.standard
        let main = defaults.dictionary(forKey: defaultsKey).map(decode) ?? .standard
        var layouts = [NamedLayout(id: NamedLayout.defaultID, name: "Default", modules: main)]
        var seenApps = Set<String>()
        for saved in defaults.array(forKey: layoutsKey) as? [[String: Any]] ?? [] {
            guard let id = saved["id"] as? String, id != NamedLayout.defaultID,
                  !layouts.contains(where: { $0.id == id }),
                  let name = saved["name"] as? String, let modules = saved["layout"] as? [String: Any] else { continue }
            let apps = (saved["apps"] as? [String] ?? []).filter { seenApps.insert($0).inserted }
            layouts.append(NamedLayout(id: id, name: name, modules: decode(modules), apps: apps))
        }
        return layouts
    }

    private static func decode(_ saved: [String: Any]) -> ModuleLayout {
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
