import AppKit

/// Permissions that only some modules need. SpeedDock asks for each one when the user
/// turns on a module that uses it, never at launch, so a module nobody turns on never
/// leads to a request. "Not Now" turns the module off again; turning it back on asks
/// again. (Accessibility is different: the panels need it to find the Dock, so
/// `DockTracker` asks for it on the first launch.)
@MainActor
enum ModulePermissions {
    /// Called when the user turns a module on in Settings (in `layoutID`).
    static func moduleTurnedOn(_ id: ModuleID, in layoutID: String? = nil) {
        debugLog("permissions: \(id.rawValue) turned on")
        if !isGranted(for: id) { request(for: id, in: layoutID) }
    }

    /// Whether the module has what it needs. True for modules that need nothing.
    static func isGranted(for id: ModuleID) -> Bool {
        switch id {
        case .touchScreen: !TouchScreen.isAvailable || hasFullDiskAccess
        case .magnifier: CGPreflightScreenCaptureAccess()
        case .clipboard: NSPasteboard.general.accessBehavior == .alwaysAllow
        default: true
        }
    }

    /// Explains why the module needs its permission. "Open Privacy Settings" goes
    /// there; "Not Now" turns the module off in `layoutID` (nil: the one showing).
    static func request(for id: ModuleID, in layoutID: String? = nil) {
        let opened: Bool
        switch id {
        case .touchScreen:
            opened = explain(title: "Touch Screen needs Full Disk Access",
                             text: """
                             macOS keeps the touch on/off setting in a protected place that only apps \
                             with Full Disk Access may change. SpeedDock only changes that one setting \
                             and reads nothing else.

                             Turn on SpeedDock under Privacy & Security › Full Disk Access.
                             """,
                             settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        case .magnifier:
            opened = explain(title: "Magnifier needs Screen Recording",
                             text: """
                             The loupe shows an enlarged image of the screen under the pointer, so \
                             SpeedDock needs to see the screen. Nothing is saved or sent anywhere.

                             Turn on SpeedDock under Privacy & Security › Screen & System Audio Recording.
                             """,
                             settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
                             // Makes macOS list SpeedDock in that pane.
                             before: { _ = CGRequestScreenCaptureAccess() })
        case .clipboard:
            opened = explain(title: "Clipboard needs to read what you copy",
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
        default:
            return
        }
        if !opened {
            debugLog("permissions: \(id.rawValue) declined, turning it off")
            // Not right away: this can run inside the module's own button click.
            DispatchQueue.main.async { ModuleSettings.shared.setEnabled(id, false, in: layoutID) }
        }
    }

    /// Settings › Features › Window previews: the pictures need Screen Recording.
    /// False when the user chose Not Now, which turns the previews back off.
    static func allowWindowPreviews() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return explain(title: "Window previews need Screen Recording",
                       text: """
                       Each preview shows a small picture of the window, so SpeedDock needs to see \
                       the screen. Pictures are taken when a preview opens, kept only while it's \
                       open, and never saved or sent anywhere.

                       Turn on SpeedDock under Privacy & Security › Screen & System Audio Recording.
                       """,
                       settings: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
                       // Makes macOS list SpeedDock in that pane.
                       before: { _ = CGRequestScreenCaptureAccess() })
    }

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

    /// True when the user chose to open the settings.
    private static func explain(title: String, text: String, settings: String, before: (() -> Void)? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "Open Privacy Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        before?()
        if let url = URL(string: settings) { NSWorkspace.shared.open(url) }
        return true
    }
}
