import AppKit

/// The Mac's system-wide appearance: Light, Dark, or Automatic (follows the time of day).
@MainActor
enum SystemAppearance {
    enum Mode: String, CaseIterable {
        case light, dark, automatic

        var title: String {
            switch self {
            case .light: "Light"
            case .dark: "Dark"
            case .automatic: "Automatic"
            }
        }

        var symbol: String {
            switch self {
            case .light: "sun.max"
            case .dark: "moon"
            case .automatic: "circle.lefthalf.filled"
            }
        }
    }

    /// Posted (distributed) by macOS whenever the system switches between Light and Dark.
    static let themeChanged = Notification.Name("AppleInterfaceThemeChangedNotification")
    /// The global default behind Automatic. Turning Automatic on or off doesn't post
    /// `themeChanged` when the look stays the same, so it's watched with KVO.
    nonisolated static let automaticKey = "AppleInterfaceStyleSwitchesAutomatically"

    // System Settings sets the appearance through SkyLight. It's a private framework,
    // so the functions are looked up at runtime; if they're ever gone, Light and Dark
    // go through System Events instead (Automatic then isn't available).
    private typealias Getter = @convention(c) () -> Bool
    private typealias Setter = @convention(c) (Bool) -> Void

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

    private static func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let skyLight, let symbol = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    private static let getDark = function("SLSGetAppearanceThemeLegacy", as: Getter.self)
    private static let setDark = function("SLSSetAppearanceThemeLegacy", as: Setter.self)
    private static let getAutomatic = function("SLSGetAppearanceThemeSwitchesAutomatically", as: Getter.self)
    private static let setAutomatic = function("SLSSetAppearanceThemeSwitchesAutomatically", as: Setter.self)

    static var supportsAutomatic: Bool { getAutomatic != nil && setAutomatic != nil }

    /// Whether the system is dark right now (in Automatic too).
    static var isDark: Bool {
        if let getDark { return getDark() }
        return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static var mode: Mode {
        if getAutomatic?() == true { return .automatic }
        return isDark ? .dark : .light
    }

    static func set(_ mode: Mode) {
        debugLog("appearance: \(Self.mode.rawValue) → \(mode.rawValue)")
        if let setDark, let setAutomatic {
            switch mode {
            case .automatic:
                setAutomatic(true)
            case .light, .dark:
                setAutomatic(false)
                setDark(mode == .dark)
            }
            return
        }
        guard mode != .automatic else { return }
        let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(mode == .dark)"
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error { debugLog("appearance: System Events failed: \(error)") }
    }
}

/// Click to cycle the Mac through Light, Dark and Automatic (or only Light and Dark,
/// per its options). Right-click to pick one. The icon shows the current setting.
final class AppearanceModule: NSObject, PanelModule, NSMenuDelegate {
    static let clickKey = "appearanceClick"

    enum Click: String, CaseIterable {
        case cycle, toggle

        var title: String {
            switch self {
            case .cycle: "Light, Dark, Automatic"
            case .toggle: "Light and Dark"
            }
        }
    }

    let view: NSView
    private let button: IconButton

    override init() {
        button = IconButton(symbol: ModuleID.appearance.symbol, accessibilityLabel: "Appearance")
        view = button
        super.init()
        button.onClick = { [unowned self] in SystemAppearance.set(next); update() }
        button.menu = NSMenu()
        button.menu?.delegate = self
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(update),
                                                            name: SystemAppearance.themeChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.appearance))
        UserDefaults.standard.addObserver(self, forKeyPath: SystemAppearance.automaticKey, context: nil)
        DebugHooks.shared.register("appearanceButton", button)
        DebugHooks.shared.appearanceClick = { [weak self] in self?.button.onClick?() }
        update()
    }

    func shutDown(_ reason: UnloadReason) {
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        UserDefaults.standard.removeObserver(self, forKeyPath: SystemAppearance.automaticKey)
    }

    /// Automatic switched on or off, here or in System Settings. Changes from other
    /// processes may arrive off the main thread.
    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private static var click: Click {
        UserDefaults.standard.string(forKey: clickKey).flatMap(Click.init(rawValue:)) ?? .cycle
    }

    /// What a click switches to. Cycling goes round in a fixed order, so every click
    /// is predictable and all three come up; when Automatic already looks like the
    /// next one, only the icon changes. Toggling flips what the Mac shows.
    private var next: SystemAppearance.Mode {
        if Self.click == .cycle, SystemAppearance.supportsAutomatic {
            switch SystemAppearance.mode {
            case .light: return .dark
            case .dark: return .automatic
            case .automatic: return .light
            }
        }
        return SystemAppearance.isDark ? .light : .dark
    }

    @objc private func update() {
        let mode = SystemAppearance.mode
        button.setSymbol(mode.symbol, accessibilityLabel: "Appearance: \(mode.title)")
        let now = mode == .automatic ? " (\(SystemAppearance.isDark ? "Dark" : "Light") now)" : ""
        button.toolTip = "Appearance: \(mode.title)\(now) — click for \(next.title), right-click for more"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        update()
        menu.removeAllItems()
        menu.autoenablesItems = false
        let current = SystemAppearance.mode
        for mode in SystemAppearance.Mode.allCases {
            let enabled = mode != .automatic || SystemAppearance.supportsAutomatic
            let item = ActionMenuItem(mode.title, enabled: enabled, checked: mode == current) { [weak self] in
                SystemAppearance.set(mode)
                self?.update()
            }
            item.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(optionsMenuItem(for: .appearance))
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Click switches", detail: "Right-click always offers all three.",
                          OptionsUI.choice(clickKey, Click.allCases.map { ($0.title, $0.rawValue) },
                                           default: Click.cycle.rawValue, module: .appearance)),
        ])
    }
}
