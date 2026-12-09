import AppKit

/// Permissions that only some modules need. SpeedDock asks for each one when the user
/// turns on a module that uses it, never at launch, so a module nobody turns on never
/// leads to a request. (Accessibility is different: the panels need it to find the
/// Dock, so `DockTracker` asks for it on the first launch.)
@MainActor
enum ModulePermissions {
    /// Called when the user turns a module on in Settings.
    static func moduleTurnedOn(_ id: ModuleID) {
        debugLog("permissions: \(id.rawValue) turned on")
        switch id {
        case .touchScreen:
            if TouchScreen.isAvailable, !hasFullDiskAccess { explainFullDiskAccess() }
        case .magnifier:
            // macOS shows its own request the first time; later ones do nothing.
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case .clipboard:
            if NSPasteboard.general.accessBehavior != .alwaysAllow { explainClipboardAccess() }
        default:
            break
        }
    }

    // MARK: Full Disk Access (Touch Screen)

    /// macOS has no call that says whether an app has Full Disk Access. Opening a
    /// file only Full Disk Access can read tells: a privacy database. Not every
    /// macOS version has each one, so a missing file moves on to the next. If none
    /// exists, assume access rather than explain needlessly: the Touch Screen
    /// button still explains when a change is refused.
    static var hasFullDiskAccess: Bool {
        let candidates = ["/Library/Application Support/com.apple.TCC/TCC.db",
                          NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"]
        for path in candidates {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                debugLog("permissions: Full Disk Access on (\(path))")
                return true
            }
            let error = errno
            if error == EPERM || error == EACCES {
                debugLog("permissions: Full Disk Access off (\(path))")
                return false
            }
        }
        debugLog("permissions: Full Disk Access unknown, assuming on")
        return true
    }

    static func explainFullDiskAccess() {
        explain(title: "Touch Screen needs Full Disk Access",
                text: """
                macOS keeps the touch on/off setting in a protected place that only apps \
                with Full Disk Access may change. SpeedDock only changes that one setting \
                and reads nothing else.

                Turn on SpeedDock under Privacy & Security › Full Disk Access. You can \
                skip this if you don't use the Touch Screen module.
                """,
                settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    // MARK: Paste from Other Apps (Clipboard)

    static func explainClipboardAccess() {
        explain(title: "Clipboard needs to read what you copy",
                text: """
                To keep a history, SpeedDock has to read the clipboard after you copy \
                something. Copies that password managers mark as secret are never stored, \
                and the history stays in memory: it's gone when SpeedDock quits.

                Set SpeedDock to “Always Allow” under Privacy & Security › Paste from \
                Other Apps.
                """,
                settings: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
                // A user-initiated read makes macOS list SpeedDock in that pane.
                before: { _ = NSPasteboard.general.string(forType: .string) })
    }

    // MARK: -

    private static func explain(title: String, text: String, settings: String, before: (() -> Void)? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Open Privacy Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        before?()
        if let url = URL(string: settings) { NSWorkspace.shared.open(url) }
    }
}
