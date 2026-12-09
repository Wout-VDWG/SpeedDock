import AppKit
import ServiceManagement

/// Starting SpeedDock at login, through macOS's own login items (System Settings ›
/// General › Login Items).
///
/// The installed copy turns it on by itself the first time it runs; after that it's
/// the user's choice (the "Open at Login" item in the panels' right-click menu), and
/// SpeedDock never turns it back on by itself.
@MainActor
enum LoginItem {
    private static let configuredKey = "loginItemConfigured"

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Only the copy in an Applications folder registers; a development copy elsewhere
    /// would leave a login item pointing at a folder that gets rebuilt.
    static var isInstalledCopy: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/")
    }

    static func enableOnFirstRun() {
        let status = SMAppService.mainApp.status
        speedDockLog.notice("Login item status at launch: \(describe(status), privacy: .public) (\(Bundle.main.bundlePath, privacy: .public))")
        guard isInstalledCopy, !UserDefaults.standard.bool(forKey: configuredKey) else { return }
        setEnabled(true)
        UserDefaults.standard.set(true, forKey: configuredKey)
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            speedDockLog.notice("Login item \(enabled ? "registered" : "unregistered", privacy: .public); status \(describe(SMAppService.mainApp.status), privacy: .public)")
        } catch {
            speedDockLog.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
        UserDefaults.standard.set(true, forKey: configuredKey)
    }

    private static func describe(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: "enabled"
        case .notRegistered: "not registered"
        case .requiresApproval: "requires approval in System Settings"
        case .notFound: "not found"
        @unknown default: "unknown (\(status.rawValue))"
        }
    }
}
