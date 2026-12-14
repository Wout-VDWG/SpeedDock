import AppKit

/// Settings › Per-App Layouts: how the panels follow the app in front.
/// Posts `didChange` after every change.
@MainActor
enum LayoutPrefs {
    static let didChange = Notification.Name("SpeedDockLayoutPrefsDidChange")

    private static let fallbackKey = "layoutFallback"
    private static let delayKey = "layoutSwitchDelay"
    private static let animateKey = "layoutAnimate"

    static var fallback: LayoutFallback {
        get { UserDefaults.standard.string(forKey: fallbackKey).flatMap(LayoutFallback.init(rawValue:)) ?? .useDefault }
        set { set(newValue.rawValue, fallbackKey) }
    }

    static var delay: SwitchDelay {
        get {
            let seconds = UserDefaults.standard.object(forKey: delayKey) as? Double ?? SwitchDelay.standard.rawValue
            return SwitchDelay(rawValue: seconds) ?? .standard
        }
        set { set(newValue.rawValue, delayKey) }
    }

    static var animate: Bool {
        get { UserDefaults.standard.object(forKey: animateKey) as? Bool ?? true }
        set { set(newValue, animateKey) }
    }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// What the panels show for an app without its own layout (Finder, the desktop).
enum LayoutFallback: String, CaseIterable {
    case useDefault, keepLast

    var title: String {
        switch self {
        case .useDefault: "Default"
        case .keepLast: "Last Layout Shown"
        }
    }
}

/// How long an app has to stay in front before the panels switch to its layout,
/// so ⌘-Tabbing past it doesn't flash its layout.
enum SwitchDelay: Double, CaseIterable {
    case none = 0
    case short = 0.3
    case medium = 0.6
    case long = 1

    static let standard = SwitchDelay.short

    var title: String {
        switch self {
        case .none: "Immediately"
        case .short: "0.3 Seconds"
        case .medium: "0.6 Seconds"
        case .long: "1 Second"
        }
    }
}

/// Switches the panels to the layout of the app in front, when macOS says another
/// app came to the front (nothing polls). SpeedDock itself never counts: opening
/// Settings keeps the layout showing.
@MainActor
final class LayoutSwitcher: NSObject {
    static let shared = LayoutSwitcher()

    /// The last app other than SpeedDock that was in front.
    private(set) var frontApp: NSRunningApplication?
    private var pending: DispatchWorkItem?

    func start() {
        let center = NotificationCenter.default
        // An app given another layout in Settings, or another fallback: the panels
        // follow right away.
        center.addObserver(self, selector: #selector(changed), name: LayoutPrefs.didChange, object: nil)
        center.addObserver(self, selector: #selector(changed), name: ModuleSettings.didChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        remember(NSWorkspace.shared.frontmostApplication)
        apply()
    }

    @objc private func changed() {
        apply()
    }

    @objc private func appActivated(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        frontAppChanged(to: app)
    }

    private func frontAppChanged(to app: NSRunningApplication?) {
        guard remember(app) else { return }
        pending?.cancel()
        let delay = LayoutPrefs.delay.rawValue
        guard delay > 0 else { return apply() }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = nil
                self?.apply()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// False for SpeedDock itself, which is never the app in front for this.
    @discardableResult
    private func remember(_ app: NSRunningApplication?) -> Bool {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        frontApp = app
        return true
    }

    private func apply() {
        let settings = ModuleSettings.shared
        if let id = settings.layoutID(forApp: frontApp?.bundleIdentifier) {
            settings.activate(id)
        } else if LayoutPrefs.fallback == .useDefault {
            settings.activate(NamedLayout.defaultID)
        }
    }

    /// Debug only: as if `bundleID`'s app came to the front.
    func debugFront(_ bundleID: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            debugLog("layout: \(bundleID) isn't running")
            return
        }
        frontAppChanged(to: app)
    }
}

/// An app you can give a layout: from the running apps and the Applications folders.
struct AppInfo {
    let bundleID: String
    let name: String
    let url: URL?

    @MainActor
    var icon: NSImage {
        let image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)!
        return image
    }

    /// The app's name and icon from its bundle ID, for apps saved in a layout.
    @MainActor
    static func lookUp(_ bundleID: String) -> AppInfo {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return AppInfo(bundleID: bundleID, name: running.localizedName ?? bundleID, url: running.bundleURL)
        }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
        return AppInfo(bundleID: bundleID, name: name ?? bundleID, url: url)
    }

    /// Running apps first, then the rest of the Applications folders, each A to Z.
    /// Built when a picker opens and dropped when it closes.
    @MainActor
    static func catalog() -> [AppInfo] {
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var running: [AppInfo] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, id != me, seen.insert(id).inserted else { continue }
            running.append(AppInfo(bundleID: id, name: app.localizedName ?? id, url: app.bundleURL))
        }
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                       "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var installed: [AppInfo] = []
        let files = FileManager.default
        for folder in folders {
            let base = URL(fileURLWithPath: folder)
            for url in (try? files.contentsOfDirectory(at: base, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles])) ?? []
            where url.pathExtension == "app" {
                guard let id = Bundle(url: url)?.bundleIdentifier, id != me, seen.insert(id).inserted else { continue }
                let name = files.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                installed.append(AppInfo(bundleID: id, name: name, url: url))
            }
        }
        let byName: (AppInfo, AppInfo) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return running.sorted(by: byName) + installed.sorted(by: byName)
    }
}
