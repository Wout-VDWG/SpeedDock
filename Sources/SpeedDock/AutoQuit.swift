import AppKit
import ApplicationServices
import os

// MARK: - Settings

/// Settings › Features › Closing Windows. Posts `didChange` after every change.
@MainActor
enum AutoQuitPrefs {
    static let didChange = Notification.Name("SpeedDockAutoQuitPrefsDidChange")

    private static let onKey = "quitWithLastWindow"
    private static let keepKey = "quitKeepRunning"

    /// The Keep Running list starts with apps that work with no window open: music,
    /// mail, chat and calls.
    static let defaultKeepRunning = [
        "com.apple.Music", "com.spotify.client", "com.apple.podcasts",
        "com.apple.mail", "com.apple.MobileSMS",
        "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "us.zoom.xos",
        "com.hnc.Discord", "net.whatsapp.WhatsApp",
    ]

    /// Never quit, and not in the list: Finder draws the desktop and has no Quit.
    private static let alwaysKeepRunning: Set<String> = ["com.apple.finder"]

    /// Off until turned on.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: onKey) }
        set { set(newValue, onKey) }
    }

    static var keepRunning: [String] {
        get { UserDefaults.standard.stringArray(forKey: keepKey) ?? defaultKeepRunning }
        set { set(newValue, keepKey) }
    }

    static func keepsRunning(_ bundleID: String) -> Bool {
        alwaysKeepRunning.contains(bundleID) || keepRunning.contains(bundleID)
    }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

// MARK: - Controller

/// Quits an app when you close its last window, as on Windows.
///
/// Nothing is polled and nothing runs while the setting is off. Each app in the
/// Dock gets an Accessibility observer that hears its windows open, gain focus and
/// close.
///
/// An app is quit only when all of these hold:
/// - you closed a window of it: not a palette or a tiny helper window, so an app
///   that never had a window (opened hidden at login) is left alone,
/// - a second later it has no window left. Minimized windows count, and so do
///   windows on other Spaces and in full screen, which Accessibility can't see:
///   those are asked of the window server,
/// - it isn't in the Keep Running list, and isn't Finder,
/// - it still has a Dock icon. Apps that drop theirs when their window closes, as
///   many menu bar apps do, are left alone.
///
/// Quitting is the same as ⌘Q, so an app can still ask about unsaved work.
@MainActor
final class AutoQuit {
    static let shared = AutoQuit()

    /// From the last window closing to the app quitting: time for an app that
    /// swaps one window for another (a splash screen, the next document) to open it.
    static let grace: TimeInterval = 1

    private static let log = Logger(subsystem: "com.speeddock.SpeedDock", category: "autoquit")

    private var watchers: [pid_t: AppWatcher] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    /// Debug hooks: an app watched even with the setting off, and logging instead of quitting.
    private var debugApp: String?
    private var dryRun = false

    private init() {}

    func start() {
        NotificationCenter.default.addObserver(forName: AutoQuitPrefs.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AutoQuit.shared.sync() }
        }
        sync()
    }

    /// Watches exactly the apps that should be watched.
    private func sync() {
        let on = AutoQuitPrefs.isOn || debugApp != nil
        if on && workspaceObservers.isEmpty { observeWorkspace() }
        if !on { stopObservingWorkspace() }
        var wanted = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications where shouldWatch(app) {
            wanted.insert(app.processIdentifier)
            if watchers[app.processIdentifier] == nil { watch(app) }
        }
        for (pid, watcher) in watchers where !wanted.contains(pid) {
            watcher.stop()
            watchers[pid] = nil
        }
        debugLog("autoquit: watching \(watchers.values.compactMap(\.app.localizedName).sorted())")
    }

    private func shouldWatch(_ app: NSRunningApplication) -> Bool {
        guard !app.isTerminated, app.activationPolicy == .regular, let id = app.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return false }
        return id == debugApp || (AutoQuitPrefs.isOn && !AutoQuitPrefs.keepsRunning(id))
    }

    private func watch(_ app: NSRunningApplication) {
        let watcher = AppWatcher(app: app) { app in
            AutoQuit.shared.lastWindowClosed(app)
        }
        watchers[app.processIdentifier] = watcher
        watcher.start()
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated {
                    let quit = AutoQuit.shared
                    if let app, quit.watchers[app.processIdentifier] == nil, quit.shouldWatch(app) { quit.watch(app) }
                }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    guard let pid else { return }
                    AutoQuit.shared.watchers.removeValue(forKey: pid)?.stop()
                }
            },
        ]
    }

    private func stopObservingWorkspace() {
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        workspaceObservers = []
    }

    /// The app's last window it had open closed a moment ago, as far as
    /// Accessibility can tell. Quits it unless it has windows on another Space.
    private func lastWindowClosed(_ app: NSRunningApplication) {
        guard shouldWatch(app), app.isFinishedLaunching else { return }
        let name = app.localizedName ?? app.bundleIdentifier ?? "?"
        guard let elsewhere = Self.windowsOnHiddenSpaces(app.processIdentifier) else {
            Self.log.error("Not quitting \(name, privacy: .public): can't see other Spaces")
            return
        }
        guard elsewhere == 0 else {
            debugLog("autoquit: \(name) keeps \(elsewhere) window(s) on another Space")
            return
        }
        Self.log.notice("Quitting \(name, privacy: .public): its last window closed")
        debugLog("autoquit: quitting \(name)\(dryRun ? " (dry run: not quitting)" : "")")
        if !dryRun { app.terminate() }
    }

    /// The app's windows that are open but not on screen: on a Space that isn't
    /// showing (full-screen ones included), or minimized there. Accessibility only
    /// lists windows on the Spaces shown now. Nil when that can't be told (a later
    /// macOS dropped the private calls).
    ///
    /// Many apps keep the windows you close (Notion and Spotify hide theirs and stay
    /// running), and every app has a few never shown. Those are ordered out and
    /// don't count.
    private static func windowsOnHiddenSpaces(_ pid: pid_t) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let offscreen = list.compactMap { info -> CGWindowID? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowIsOnscreen as String] as? Bool != true,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary)
                      .flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.width >= AppWatcher.minSize, bounds.height >= AppWatcher.minSize else { return nil }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
        return SkyLight.openWindows(offscreen)?.count
    }

    // MARK: Debug

    /// Watches `bundleID` even with the setting off (nil or "" stops), and with
    /// `dryRun` logs instead of quitting.
    func debug(watch bundleID: String?, dryRun: Bool?) {
        if let bundleID { debugApp = bundleID.isEmpty ? nil : bundleID }
        if let dryRun { self.dryRun = dryRun }
        sync()
    }

    /// Logs every Dock app: its windows on the Spaces shown, on other Spaces, and
    /// whether it's watched.
    func debugStatus() {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let pid = app.processIdentifier
            let shown = AppWatcher.openWindows(of: AXUIElementCreateApplication(pid))
            let hidden = Self.windowsOnHiddenSpaces(pid).map(String.init) ?? "unknown"
            debugLog("autoquit: \(app.localizedName ?? "?"): \(shown) open, \(hidden) on other Spaces, "
                     + (watchers[pid] != nil ? "watched" : "not watched"))
        }
    }
}

// MARK: - One app

/// One app's windows, heard through an Accessibility observer: windows opening and
/// gaining focus are tracked, and each tracked window reports when it closes.
@MainActor
private final class AppWatcher {
    /// Smaller windows are invisible helpers, not windows you use.
    static let minSize: CGFloat = 40
    /// A hung app mustn't hold SpeedDock up for long.
    private static let timeout: Float = 0.25
    private static let maxAttempts = 6

    let app: NSRunningApplication
    private let element: AXUIElement
    private let onLastWindowClosed: (NSRunningApplication) -> Void
    private var observer: AXObserver?
    /// The windows that report closing: every one but palettes. `real` once it was
    /// seen big enough to be a window you use.
    private var windows: [(element: AXUIElement, real: Bool)] = []
    /// A real window closed since the last check.
    private var closedReal = false
    private var check: Timer?
    private var retry: Timer?
    private var attempts = 0

    init(app: NSRunningApplication, onLastWindowClosed: @escaping (NSRunningApplication) -> Void) {
        self.app = app
        self.onLastWindowClosed = onLastWindowClosed
        element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, Self.timeout)
    }

    func start() {
        attempts += 1
        let callback: AXObserverCallback = { _, element, name, refcon in
            guard let refcon else { return }
            let watcher = Unmanaged<AppWatcher>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.handle(name as String, element) }
        }
        var created: AXObserver?
        guard AXObserverCreate(app.processIdentifier, callback, &created) == .success, let obs = created else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(obs, element, kAXWindowCreatedNotification as CFString, refcon)
        guard result == .success || result == .notificationAlreadyRegistered else {
            // An app that just launched isn't listening yet: try again shortly.
            if attempts < Self.maxAttempts {
                let timer = Timer(timeInterval: 0.25 * pow(2, Double(attempts - 1)), repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.start() }
                }
                RunLoop.main.add(timer, forMode: .common)
                retry = timer
            } else {
                debugLog("autoquit: \(app.localizedName ?? "?") can't be watched (\(result.rawValue))")
            }
            return
        }
        // Brings in windows from Spaces that weren't showing when the observer started.
        AXObserverAddNotification(obs, element, kAXFocusedWindowChangedNotification as CFString, refcon)
        observer = obs
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        for window in Self.windowElements(of: element) { track(window) }
        debugLog("autoquit: watching \(app.localizedName ?? "?"), \(windows.count) window(s)")
    }

    func stop() {
        retry?.invalidate()
        check?.invalidate()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        windows = []
    }

    private func handle(_ name: String, _ element: AXUIElement) {
        switch name {
        case kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification:
            track(element)
        case kAXUIElementDestroyedNotification:
            guard let index = windows.firstIndex(where: { CFEqual($0.element, element) }) else { return }
            if windows[index].real { closedReal = true }
            windows.remove(at: index)
            debugLog("autoquit: \(app.localizedName ?? "?") closed a window, \(windows.count) left")
            scheduleCheck()
        default:
            break
        }
    }

    /// Starts listening for the window closing, unless it's a palette. A window
    /// that's still tiny (some apps size it after creating it) is looked at again
    /// once it has settled.
    private func track(_ window: AXUIElement) {
        if let index = windows.firstIndex(where: { CFEqual($0.element, window) }) {
            if !windows[index].real, Self.describe(window)?.isOpen == true { windows[index].real = true }
            return
        }
        guard let observer, let info = Self.describe(window) else { return }
        guard !info.isPalette else { return debugLog("autoquit: \(app.localizedName ?? "?") opened a palette") }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
        guard result == .success || result == .notificationAlreadyRegistered else { return }
        windows.append((window, info.isOpen))
        debugLog("autoquit: \(app.localizedName ?? "?") tracks a window\(info.isOpen ? "" : " (too small to count yet)")")
        if !info.isOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.track(window) }
        }
    }

    private func scheduleCheck() {
        check?.invalidate()
        let timer = Timer(timeInterval: AutoQuit.grace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkWindows() }
        }
        RunLoop.main.add(timer, forMode: .common)
        check = timer
    }

    private func checkWindows() {
        check = nil
        guard closedReal else { return }
        closedReal = false
        // Listed again rather than trusting the count: a window's open event can be missed.
        let current = Self.windowElements(of: element)
        for window in current { track(window) }
        let open = current.filter { Self.describe($0)?.isOpen == true }.count
        debugLog("autoquit: \(app.localizedName ?? "?") has \(open) window(s) open")
        if open == 0 { onLastWindowClosed(app) }
    }

    // MARK: Reading windows

    private struct WindowInfo {
        let isPalette: Bool
        /// A window you'd call open: not a palette, and not a tiny helper. Minimized counts.
        let isOpen: Bool
    }

    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXSizeAttribute] as CFArray

    private static func describe(_ window: AXUIElement) -> WindowInfo? {
        AXUIElementSetMessagingTimeout(window, timeout)
        var values: CFArray?
        // One round trip to the app for all three.
        guard AXUIElementCopyMultipleAttributeValues(window, attributes, [], &values) == .success,
              let values = values as? [AnyObject], values.count == 3,
              values[0] as? String == kAXWindowRole else { return nil }
        let isPalette = values[1] as? String == kAXFloatingWindowSubrole
        var size = CGSize.zero
        if CFGetTypeID(values[2]) == AXValueGetTypeID() { AXValueGetValue(values[2] as! AXValue, .cgSize, &size) }
        return WindowInfo(isPalette: isPalette,
                          isOpen: !isPalette && size.width >= minSize && size.height >= minSize)
    }

    private static func windowElements(of app: AXUIElement) -> [AXUIElement] {
        axCopy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    /// How many windows the app has open on the Spaces shown now (for the debug log).
    static func openWindows(of app: AXUIElement) -> Int {
        AXUIElementSetMessagingTimeout(app, timeout)
        return windowElements(of: app).filter { describe($0)?.isOpen == true }.count
    }
}
