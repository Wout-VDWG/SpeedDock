import AppKit

/// How module buttons look in the panels.
enum ModuleStyle: String, CaseIterable {
    /// Plain symbols, like the menu bar (the default).
    case simple
    /// Each symbol on a rounded square in its module's colour, like an app icon.
    case colored
    /// Bold symbols on solid plates, readable over any wallpaper.
    case highContrast

    var title: String {
        switch self {
        case .simple: "Simple"
        case .colored: "Colored"
        case .highContrast: "High Contrast"
        }
    }
}

/// The colour of the symbols in the panels.
enum IconColor: String, CaseIterable {
    /// Black in Light mode, white in Dark mode (the default).
    case automatic
    case white
    case black

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .white: "White"
        case .black: "Black"
        }
    }

    /// The appearance the buttons are drawn in; nil follows the system.
    var appearance: NSAppearance? {
        switch self {
        case .automatic: nil
        case .white: NSAppearance(named: .darkAqua)
        case .black: NSAppearance(named: .aqua)
        }
    }
}

/// What the panels are made of.
enum PanelBackground: String, CaseIterable {
    /// See-through Liquid Glass.
    case clearGlass
    /// Clear glass with the Dock's bright rim along its edges (the default).
    case dockGlass
    /// Liquid Glass that blurs more of what's behind it.
    case frostedGlass
    /// Clear glass tinted with your colour.
    case tintedGlass
    /// A solid colour, no glass.
    case solid
    /// Nothing behind the buttons: they float above the desktop.
    case none

    var title: String {
        switch self {
        case .clearGlass: "Clear Glass"
        case .dockGlass: "Dock Glass"
        case .frostedGlass: "Frosted Glass"
        case .tintedGlass: "Tinted Glass"
        case .solid: "Solid Colour"
        case .none: "None"
        }
    }

    var usesColor: Bool { self == .tintedGlass || self == .solid }
}

/// The panels' look and behaviour from Settings › General. Posts `didChange` after
/// every change.
@MainActor
enum PanelPrefs {
    static let didChange = Notification.Name("SpeedDockPanelPrefsDidChange")

    private static let styleKey = "moduleStyle"
    private static let backgroundKey = "panelBackground"
    private static let colorKey = "panelColor"
    private static let scrollingKey = "panelScrolling"
    private static let iconColorKey = "iconColor"

    static var moduleStyle: ModuleStyle {
        get { UserDefaults.standard.string(forKey: styleKey).flatMap(ModuleStyle.init(rawValue:)) ?? .simple }
        set { set(newValue.rawValue, styleKey) }
    }

    static var iconColor: IconColor {
        get { UserDefaults.standard.string(forKey: iconColorKey).flatMap(IconColor.init(rawValue:)) ?? .automatic }
        set { set(newValue.rawValue, iconColorKey) }
    }

    static var background: PanelBackground {
        get { UserDefaults.standard.string(forKey: backgroundKey).flatMap(PanelBackground.init(rawValue:)) ?? .dockGlass }
        set { set(newValue.rawValue, backgroundKey) }
    }

    /// The colour for Tinted Glass and Solid Colour, in sRGB with alpha.
    static var color: NSColor {
        get {
            guard let parts = UserDefaults.standard.array(forKey: colorKey) as? [Double], parts.count == 4 else {
                return NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.9)
            }
            return NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: parts[3])
        }
        set {
            let srgb = newValue.usingColorSpace(.sRGB) ?? newValue
            set([srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent].map(Double.init),
                colorKey)
        }
    }

    /// Scrolling over a panel reveals the modules that don't fit, instead of
    /// hiding them by priority. Every module in a panel is loaded while this is on.
    static var scrolling: Bool {
        get { UserDefaults.standard.bool(forKey: scrollingKey) }
        set { set(newValue, scrollingKey) }
    }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
