import AppKit

/// Settings › General › Dock: stops the Dock from moving to another display, without
/// turning off "Displays have separate Spaces" (which also makes every display share
/// one Space and one menu bar).
///
/// The Dock moves itself: with separate Spaces on, it registers "dig" tracking areas
/// along the bottom edges of the other displays, and a push into one moves it there
/// (`DockBar.updateDigTrackingRects` in the macOS 27 Dock). Before registering them it
/// checks a hidden setting of its own, `allow-display-switching` (true when absent),
/// and skips them when it's false. So turning the lock on writes that one setting and
/// restarts the Dock, which reads it only at launch. Nothing runs or watches the
/// pointer afterwards; the setting even holds while SpeedDock isn't running.
///
/// The setting lives in the Dock's preferences, not SpeedDock's, so it's read from
/// there: `defaults write com.apple.dock allow-display-switching -bool false` shows as on.
@MainActor
enum DockLock {
    private static let domain = "com.apple.dock" as CFString
    private static let key = "allow-display-switching" as CFString
    /// Toggling twice in quick succession restarts the Dock only once.
    private static var restartTimer: Timer?

    /// Whether the Dock is told not to switch displays.
    static var isOn: Bool {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(key, domain) as? Bool) == false
    }

    static func setOn(_ on: Bool) {
        guard on != isOn else { return }
        // Off removes the key, so the Dock is back to its own default.
        CFPreferencesSetAppValue(key, on ? kCFBooleanFalse : nil, domain)
        CFPreferencesAppSynchronize(domain)
        speedDockLog.notice("Dock lock \(on ? "on" : "off", privacy: .public): restarting the Dock")
        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated { restartDock() }
        }
    }

    /// Like `killall Dock`: launchd starts a new Dock right away, and `DockTracker`
    /// reattaches to it (the panels hide for that second).
    private static func restartDock() {
        restartTimer = nil
        for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") {
            kill(dock.processIdentifier, SIGTERM)
        }
    }
}
