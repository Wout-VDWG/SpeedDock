import AppKit
import ApplicationServices
import QuartzCore
import os

/// Always-on, but only written when the panels hide or reappear (rare). Read it with:
/// `log show --last 1d --predicate 'subsystem == "com.speeddock.SpeedDock"'`
let speedDockLog = Logger(subsystem: "com.speeddock.SpeedDock", category: "dock")

/// Set SPEEDDOCK_DEBUG=1 (see `scripts/build.sh debug`) to log Dock frame readings to stderr.
let debugEnabled = ProcessInfo.processInfo.environment["SPEEDDOCK_DEBUG"] != nil
private let debugStart = CACurrentMediaTime()

func debugLog(_ message: @autoclosure () -> String) {
    guard debugEnabled else { return }
    let line = String(format: "%8.3f  ", CACurrentMediaTime() - debugStart) + message() + "\n"
    FileHandle.standardError.write(Data(line.utf8))
}

/// The screen edge the Dock is on (System Settings › Desktop & Dock › Position on screen).
enum DockEdge: String {
    case bottom, left, right

    var isVertical: Bool { self != .bottom }

    /// The Dock's current setting.
    static var current: DockEdge {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        let value = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        return value.flatMap(DockEdge.init(rawValue:)) ?? .bottom
    }
}

/// Where the Dock is, in Cocoa screen coordinates (origin bottom-left of the primary screen).
struct DockLayout: Equatable {
    var screenFrame: CGRect
    /// The top of the area below the menu bar; side panels stop there.
    var usableTop: CGFloat
    var edge: DockEdge
    /// The Dock's glass where it is now: sliding in or out while it hides automatically.
    var dockFrame: CGRect
    /// How far the glass sits from the screen edge when it's fully shown.
    var gap: CGFloat

    /// How far the Dock has slid towards its screen edge (0 = fully shown).
    var slide: CGFloat { max(0, gap - currentGap) }

    /// Fully out of view (hidden automatically).
    var isHidden: Bool { slide >= thickness + gap }

    /// The glass's size across the edge it's on (its height for a bottom Dock).
    var thickness: CGFloat { edge.isVertical ? dockFrame.width : dockFrame.height }

    /// The glass's size along its edge (its width for a bottom Dock).
    var length: CGFloat { edge.isVertical ? dockFrame.height : dockFrame.width }

    /// The glass's distance from the screen edge right now (negative once it has
    /// slid past the edge).
    var currentGap: CGFloat {
        switch edge {
        case .bottom: dockFrame.minY - screenFrame.minY
        case .left: dockFrame.minX - screenFrame.minX
        case .right: screenFrame.maxX - dockFrame.maxX
        }
    }
}

/// Follows the Dock's on-screen frame through the Accessibility API.
///
/// Fully event-driven: nothing runs while the Dock is idle. Any event that can
/// change the Dock's size (an app launching or quitting, an Accessibility
/// notification from the Dock, a display change) starts a short "settle" pass
/// that re-reads the frame every display frame until it stops changing, so the
/// panels follow the Dock's own resize animation and then go quiet again.
///
/// Some Dock changes are announced only after their animation has ended, e.g.
/// restoring a minimized window. A click on the Dock starts sampling too, which
/// covers restores from the Dock; any other unannounced shrink (restoring through
/// ⌘-Tab or a Window menu, where the Dock reports no intermediate frames at all)
/// is animated instead of snapped.
///
/// A Dock that hides automatically doesn't announce its slides: the events it
/// does post come from the pointer moving over its icons, so a reveal from a spot
/// without icons (a corner) goes unnoticed. While it hides automatically, the pointer
/// starts the settle pass instead: touching the Dock's screen edge (it slides in),
/// and entering or leaving the Dock's area (it slides out once the pointer has left).
@MainActor
final class DockTracker: NSObject {
    /// Called with the new layout and how long the panels should take to animate
    /// to it (0 = move immediately).
    var onChange: ((DockLayout?, TimeInterval) -> Void)?
    /// Called with the Dock's icon list when its selected icon changes: the pointer
    /// moved onto an icon, to another one, or off them (window previews use it).
    var onSelectionChange: ((AXUIElement) -> Void)?

    /// Where the Dock is now, as last published.
    var currentLayout: DockLayout? { last }
    /// The Dock's icon list.
    var currentList: AXUIElement? { dockList }

    private static let dockBundleID = "com.apple.dock"
    /// How long to keep sampling after an event, and after the last observed change.
    private static let settleWindow: CFTimeInterval = 0.6
    private static let settleTail: CFTimeInterval = 0.25
    /// After an app quits, the Dock only starts shrinking once the process is fully
    /// gone, and only reports it (AXUIElementDestroyed) when the animation has ended.
    /// Keep sampling long enough to catch the start of that animation.
    private static let quitWindow: CFTimeInterval = 2.0
    /// Animation for Dock shrinks we only learn about once they're done.
    private static let catchUpDuration: TimeInterval = 0.25
    /// A width change bigger than this between two readings is a jump, not a
    /// sampled animation step.
    private static let jumpThreshold: CGFloat = 8

    private var dockApp: AXUIElement?
    private var dockList: AXUIElement? {
        didSet { glassVertical = nil }
    }
    /// Where the glass sits within the icon list, for the list height it was measured
    /// at (it changes with the icon size, possibly mid-animation).
    private var glassVertical: (offset: CGFloat, height: CGFloat, listHeight: CGFloat)?
    private var observer: AXObserver?

    private var last: DockLayout?
    private var hasPublished = false
    private var dockAutohides = false
    private var dockEdge = DockEdge.bottom
    /// The glass's distance from the screen edge, last seen while the Dock was shown
    /// and still. A hiding Dock's resting place can't be read mid-slide.
    private var restingGap: CGFloat?
    /// Measured on macOS 27 (bottom and side Docks alike); used until the Dock has
    /// been seen at rest.
    private static let defaultGap: CGFloat = 5
    /// A side Dock's icon list sits this much further from the screen edge than its
    /// glass (measured on macOS 27: list at 10 pt, glass at 5 pt, on both sides).
    /// Its icons can't be used to find the glass as they are for a bottom Dock: on
    /// the right, their frames are off by a few points.
    private static let sideGlassShift: CGFloat = 5
    /// Why the last reading produced no layout (for the log).
    private var noLayoutReason = ""
    private var settleTimer: Timer?
    private var settleDeadline: CFTimeInterval = 0
    /// Like `settleDeadline`, but cleared as soon as the frame changes.
    private var waitDeadline: CFTimeInterval = 0
    private var trustTimer: Timer?
    private var clickMonitor: Any?
    /// Pointer movement, watched only while the Dock hides automatically.
    private var moveMonitor: Any?
    /// Whether the pointer was in the Dock's area at its last movement.
    private var pointerInDock = false
    /// The Dock waits a moment before sliding in or out once the pointer arrives or
    /// leaves (System Settings has no control for it; `autohide-delay` sets it); keep
    /// watching that long, plus its slide's start, for it to move.
    private var revealWait: CFTimeInterval = 1.0
    private var debugReads = 0
    private var debugReadTime: CFTimeInterval = 0

    // MARK: Lifecycle

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(appLaunched(_:)),
                       name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        ws.addObserver(self, selector: #selector(appTerminated(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for key in Self.dockSettingKeys {
            dockDefaults?.addObserver(self, forKeyPath: key, options: [], context: nil)
        }
        if testHooksEnabled {
            // Test hook: `notifyutil`-style trigger to click the first minimized-window tile.
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(debugClickMinimizedTile),
                name: NSNotification.Name("com.speeddock.debug.clickMinimizedTile"), object: nil)
        }
        if debugEnabled {
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
                         NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didHideApplicationNotification,
                         NSWorkspace.activeSpaceDidChangeNotification] {
                ws.addObserver(self, selector: #selector(logWorkspace(_:)), name: name, object: nil)
            }
        }

        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if AXIsProcessTrustedWithOptions(prompt) {
            attach()
        } else {
            waitForTrust()
        }
    }

    // MARK: Accessibility permission

    private func waitForTrust() {
        // Posted system-wide when the Accessibility list changes; the timer is a
        // fallback. Both only exist until permission is granted.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(trustMayHaveChanged),
            name: NSNotification.Name("com.apple.accessibility.api"), object: nil)
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trustMayHaveChanged() }
        }
    }

    @objc private func trustMayHaveChanged() {
        // The trust flag updates slightly after the notification fires.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.dockApp == nil, AXIsProcessTrusted() else { return }
            self.trustTimer?.invalidate()
            self.trustTimer = nil
            DistributedNotificationCenter.default().removeObserver(
                self, name: NSNotification.Name("com.apple.accessibility.api"), object: nil)
            self.attach()
        }
    }

    // MARK: Dock attachment

    private func attach() {
        detach()
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleID).first else {
            noLayoutReason = "the Dock isn't running"
            publish(nil)
            return
        }
        let pid = dock.processIdentifier
        watchForExit(of: pid)
        let app = AXUIElementCreateApplication(pid)
        dockApp = app
        dockList = Self.findList(in: app)

        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, name, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<DockTracker>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                debugLog("AX \(name)")
                tracker.settle()
                if name as String == kAXSelectedChildrenChangedNotification { tracker.selectionChanged() }
            }
        }
        if AXObserverCreate(pid, callback, &created) == .success, let obs = created {
            observer = obs
            registerNotifications()
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        if debugEnabled { dumpDock() }
        installClickMonitor()
        settle()
    }

    fileprivate func selectionChanged() {
        if let dockList { onSelectionChange?(dockList) }
    }

    // MARK: Clicks on the Dock

    /// Watches mouse-ups (only clicks, never mouse movement). A click on the Dock can
    /// start an animation the Dock doesn't announce, like restoring a minimized window.
    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                guard let self, let layout = self.last, layout.dockFrame.contains(location) else { return }
                debugLog("click on Dock")
                // A click's animation starts within ~0.1s; if nothing moves by then, stop.
                self.settle(window: Self.settleWindow, stopOnChange: true)
            }
        }
    }

    /// While the Dock hides automatically, watches the pointer (see the type's notes).
    /// Off otherwise, so an always-shown Dock costs nothing per mouse movement.
    private func updateMoveMonitor() {
        let wanted = dockAutohides && dockApp != nil
        guard wanted != (moveMonitor != nil) else { return }
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor) }
        moveMonitor = nil
        guard wanted else { return }
        moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.pointerMoved(to: location) }
        }
    }

    private func pointerMoved(to point: CGPoint) {
        guard let layout = last else { return }
        let inDock = Self.dockArea(layout).contains(point)
        defer { pointerInDock = inDock }
        if inDock != pointerInDock || (layout.isHidden && Self.isAtDockEdge(point, layout)) {
            settle(window: revealWait, stopOnChange: true)
        }
    }

    /// The Dock's glass reaching to the screen edge, where the shown Dock stays up.
    private static func dockArea(_ layout: DockLayout) -> CGRect {
        let dock = layout.dockFrame, screen = layout.screenFrame
        let area = switch layout.edge {
        case .bottom: CGRect(x: dock.minX, y: screen.minY, width: dock.width, height: dock.maxY - screen.minY)
        case .left: CGRect(x: screen.minX, y: dock.minY, width: dock.maxX - screen.minX, height: dock.height)
        case .right: CGRect(x: dock.minX, y: dock.minY, width: screen.maxX - dock.minX, height: dock.height)
        }
        return area.insetBy(dx: -2, dy: -2)
    }

    /// On the screen edge the Dock is on (where touching it reveals the Dock).
    private static func isAtDockEdge(_ point: CGPoint, _ layout: DockLayout) -> Bool {
        let screen = layout.screenFrame
        switch layout.edge {
        case .bottom: return point.y < screen.minY + 2 && point.x >= screen.minX && point.x < screen.maxX
        case .left: return point.x < screen.minX + 2 && point.y >= screen.minY && point.y < screen.maxY
        case .right: return point.x >= screen.maxX - 2 && point.y >= screen.minY && point.y < screen.maxY
        }
    }

    private func dumpDock() {
        for screen in NSScreen.screens {
            debugLog("screen \(screen.localizedName) frame \(screen.frame) visible \(screen.visibleFrame)")
        }
        guard let list = dockList else { debugLog("no dock list"); return }
        debugLog("list AX frame \(Self.frame(of: list).map { "\($0)" } ?? "nil")")
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &value)
        for item in (value as? [AXUIElement]) ?? [] {
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &title)
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXSubroleAttribute as CFString, &subrole)
            debugLog("  item \(title ?? "-" as CFString) [\(subrole ?? "-" as CFString)] \(Self.frame(of: item).map { "\($0)" } ?? "nil")")
        }
    }

    private func registerNotifications() {
        guard let obs = observer, let app = dockApp else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // The Dock may not post all of these; unsupported ones just fail to register.
        // The Dock (macOS 27) supports created, destroyed and selected-children-changed.
        // The last one sometimes fires when a minimized window starts being restored
        // (not reliably), which the Dock otherwise only announces once it has finished.
        var names = [kAXCreatedNotification, kAXUIElementDestroyedNotification,
                     kAXSelectedChildrenChangedNotification,
                     kAXResizedNotification, kAXMovedNotification, kAXLayoutChangedNotification]
        if debugEnabled {
            // Cast a wide net while investigating which events precede a Dock change.
            names += [kAXValueChangedNotification,
                      kAXTitleChangedNotification, kAXFocusedUIElementChangedNotification,
                      kAXRowCountChangedNotification, kAXElementBusyChangedNotification,
                      kAXWindowCreatedNotification, kAXAnnouncementRequestedNotification,
                      kAXMenuOpenedNotification, kAXMenuClosedNotification]
        }
        for name in names {
            // Selection changes come from the list: registered on the Dock as well,
            // each one would arrive twice.
            let onListOnly = name == kAXSelectedChildrenChangedNotification && dockList != nil
            let r1 = onListOnly ? .success : AXObserverAddNotification(obs, app, name as CFString, refcon)
            var r2 = AXError.success
            if let list = dockList { r2 = AXObserverAddNotification(obs, list, name as CFString, refcon) }
            debugLog("register \(name): app \(onListOnly ? "skipped" : "\(r1.rawValue)") list \(r2.rawValue)")
        }
    }

    private func detach() {
        if let obs = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        observer = nil
        dockApp = nil
        dockList = nil
        updateMoveMonitor()
    }

    private static func findList(in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return nil }
        return children.first { child in
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
            return (role as? String) == (kAXListRole as String)
        }
    }

    // MARK: Events

    @objc private func appLaunched(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        debugLog("launched \(app?.bundleIdentifier ?? "?")")
        if app?.bundleIdentifier == Self.dockBundleID {
            // The restarted Dock needs a moment to build its accessibility tree.
            attachToRestartedDock(attempt: 0)
        } else {
            settle()
        }
    }

    /// The Dock's process, watched for exiting: NSWorkspace doesn't announce the Dock
    /// quitting or starting (`killall Dock`, a crash, some settings changes).
    private var dockExit: DispatchSourceProcess?

    private func watchForExit(of pid: pid_t) {
        dockExit?.cancel()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                debugLog("Dock exited")
                self.dockExit?.cancel()
                self.dockExit = nil
                self.detach()
                self.noLayoutReason = "the Dock isn't running"
                self.publish(nil)
                self.attachToRestartedDock(attempt: 0)
            }
        }
        source.resume()
        dockExit = source
    }

    /// Attaches to a Dock that just (re)started. launchd starts a new one right away,
    /// but its accessibility tree can take a few seconds to appear, and no event says
    /// when it has: try every half second until the Dock can be read, for up to 30 s.
    private func attachToRestartedDock(attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 1.0 : 0.5)) { [weak self] in
            guard let self, AXIsProcessTrusted() else { return }
            if NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleID).first != nil {
                self.attach()
                guard self.last == nil else { return }
            }
            debugLog("restarted Dock not readable yet (\(self.noLayoutReason)), attempt \(attempt + 1)")
            if attempt < 60 { self.attachToRestartedDock(attempt: attempt + 1) }
        }
    }

    @objc private func appTerminated(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        debugLog("terminated \(app?.bundleIdentifier ?? "?")")
        if app?.bundleIdentifier == Self.dockBundleID {
            detach()
            noLayoutReason = "the Dock isn't running"
            publish(nil)
        } else {
            settle(window: Self.quitWindow, stopOnChange: true)
        }
    }

    /// Debug only: posts a real click on the first minimized window's Dock tile.
    @objc private func debugClickMinimizedTile() {
        guard let list = dockList else { return }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &value)
        let tile = ((value as? [AXUIElement]) ?? []).first { item in
            var subrole: CFTypeRef?
            AXUIElementCopyAttributeValue(item, kAXSubroleAttribute as CFString, &subrole)
            return (subrole as? String) == "AXMinimizedWindowDockItem"
        }
        guard let tile, let frame = Self.frame(of: tile) else { debugLog("no minimized tile"); return }
        DebugHooks.postClick(at: CGPoint(x: frame.midX, y: frame.midY - 10)) // AX coordinates, top-left origin
    }

    @objc private func logWorkspace(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        debugLog("ws \(note.name.rawValue) \(app?.bundleIdentifier ?? "")")
    }

    // MARK: Dock settings

    /// The Dock's own settings, watched for changes (any process may make them:
    /// System Settings, `defaults`, System Events). Their notifications arrive right
    /// away; the screen-change notification isn't posted when the Dock grows.
    private let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
    private static let dockSettingKeys = ["tilesize", "orientation", "autohide", "autohide-delay", "magnification"]
    /// The Dock resizes or moves a moment after its setting changes.
    private static let settingWindow: CFTimeInterval = 1.5

    override nonisolated func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                debugLog("Dock setting changed: \(keyPath ?? "?")")
                self.glassVertical = nil
                self.restingGap = nil
                self.refreshDockSettings() // even mid-settle
                self.settle(window: Self.settingWindow, stopOnChange: true)
            }
        }
    }

    @objc private func screensChanged() {
        // Also fires when the Dock's icon size, position or auto-hide setting changes
        // (its reserved area changes).
        glassVertical = nil
        restingGap = nil
        refreshDockSettings() // even mid-settle: the Dock may have just moved edge
        settle()
    }

    // MARK: Settle loop

    /// Samples the Dock frame every display frame until `window` has passed and the
    /// frame has stopped changing. With `stopOnChange`, the long window is only a
    /// wait for the animation to start: once a change is seen, the normal tail applies.
    fileprivate func settle(window: CFTimeInterval = DockTracker.settleWindow, stopOnChange: Bool = false) {
        guard dockApp != nil else { return }
        if settleTimer == nil { refreshDockSettings() } // once per burst, not every frame
        let deadline = CACurrentMediaTime() + window
        if stopOnChange {
            waitDeadline = max(waitDeadline, deadline)
        } else {
            settleDeadline = max(settleDeadline, deadline)
        }
        // Already sampling: the next frame reads it (pointer events can come faster).
        guard settleTimer == nil else { return }
        tick()
        guard settleTimer == nil, CACurrentMediaTime() < max(settleDeadline, waitDeadline) else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        settleTimer = timer
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let layout = readLayout()
        if debugEnabled { debugReads += 1; debugReadTime += CACurrentMediaTime() - now }
        if !hasPublished || layout != last {
            debugLog("dock \(layout.map { "\($0.dockFrame)" } ?? "none")")
            publish(layout, animation: animation(from: last, to: layout))
            settleDeadline = max(settleDeadline, now + Self.settleTail)
            waitDeadline = 0
        }
        if now >= max(settleDeadline, waitDeadline) {
            // Still now: if it's on screen (not hidden), this is where the Dock rests.
            if let layout, layout.currentGap >= 0 { restingGap = layout.currentGap }
            if settleTimer != nil {
                debugLog(String(format: "settled after %d reads, %.2f ms reading in total", debugReads, debugReadTime * 1000))
            }
            debugReads = 0
            debugReadTime = 0
            settleTimer?.invalidate()
            settleTimer = nil
        }
    }

    /// Animate when the Dock shrank in one jump, which means its own animation
    /// wasn't visible to us. Growth is never animated: lagging behind a growing
    /// Dock would make the panels overlap it.
    private func animation(from old: DockLayout?, to new: DockLayout?) -> TimeInterval {
        guard let old, let new, old.screenFrame == new.screenFrame, old.edge == new.edge,
              old.length - new.length > Self.jumpThreshold else { return 0 }
        return Self.catchUpDuration
    }

    private func publish(_ layout: DockLayout?, animation: TimeInterval = 0) {
        if !hasPublished || (layout == nil) != (last == nil) || layout?.screenFrame != last?.screenFrame {
            if let layout {
                speedDockLog.notice("Panels shown: Dock at \(String(describing: layout.dockFrame), privacy: .public) on screen \(String(describing: layout.screenFrame), privacy: .public)")
            } else {
                speedDockLog.notice("Panels hidden: \(self.noLayoutReason, privacy: .public)")
            }
        }
        last = layout
        hasPublished = true
        onChange?(layout, animation)
    }

    // MARK: Reading the frame

    /// Reads the Dock's frame. When there's no usable layout, `noLayoutReason` says why.
    private func readLayout() -> DockLayout? {
        func none(_ reason: String) -> DockLayout? {
            noLayoutReason = reason
            return nil
        }
        guard let app = dockApp else { return none("not connected to the Dock") }
        if dockList == nil {
            dockList = Self.findList(in: app)
            if dockList != nil { registerNotifications() }
        }
        guard let list = dockList else { return none("the Dock's icon list wasn't found") }
        guard var axFrame = Self.frame(of: list) else {
            dockList = nil // stale element, re-resolve next time
            return none("the Dock's frame couldn't be read")
        }
        // While the Dock moves to another edge, a reading can mix the old shape and
        // the new position; the next one is right.
        guard dockEdge.isVertical == (axFrame.height > axFrame.width) else {
            return none("the Dock is moving to the \(dockEdge.rawValue) edge")
        }
        switch dockEdge {
        case .bottom:
            // The list's frame matches the visible glass horizontally, but sits a few
            // points higher than it. The icons' frames match the glass vertically.
            if glassVertical?.listHeight != axFrame.height {
                glassVertical = Self.firstItemVertical(in: list, listFrame: axFrame)
            }
            if let v = glassVertical {
                axFrame.origin.y += v.offset
                axFrame.size.height = v.height
            }
        case .left: axFrame.origin.x -= Self.sideGlassShift
        case .right: axFrame.origin.x += Self.sideGlassShift
        }

        // AX uses a top-left origin on the primary screen; Cocoa uses bottom-left.
        guard let primary = NSScreen.screens.first else { return none("no screens") }
        let dock = CGRect(x: axFrame.minX, y: primary.frame.maxY - axFrame.maxY,
                          width: axFrame.width, height: axFrame.height)

        // A hidden Dock lies past its screen's edge, so look a little further in.
        let inside = switch dockEdge {
        case .bottom: CGPoint(x: dock.midX, y: dock.maxY + dock.height)
        case .left: CGPoint(x: dock.maxX + dock.width, y: dock.midY)
        case .right: CGPoint(x: dock.minX - dock.width, y: dock.midY)
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(inside) }) else {
            return none("the Dock at \(dock) isn't on any screen")
        }
        // Not NSScreen.visibleFrame to detect an auto-hidden Dock: after a display is
        // unplugged it can stay outdated in a running app (still showing no Dock area
        // on the screen the Dock moved to), which hid the panels until a restart. Its
        // top (the menu bar) is fine; a menu bar that hides automatically leaves none.
        let usableTop = min(screen.visibleFrame.maxY, screen.frame.maxY)

        var layout = DockLayout(screenFrame: screen.frame, usableTop: usableTop, edge: dockEdge,
                                dockFrame: dock, gap: 0)
        // A Dock that's always shown is always at rest; one that hides automatically
        // rests where it was last seen still and shown.
        layout.gap = dockAutohides ? (restingGap ?? Self.defaultGap) : layout.currentGap
        return layout
    }

    /// Reads the Dock's position and auto-hide setting (cheap; done once per burst of events).
    private func refreshDockSettings() {
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        dockAutohides = CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool ?? false
        let delay = CFPreferencesCopyAppValue("autohide-delay" as CFString, "com.apple.dock" as CFString) as? Double ?? 0
        revealWait = max(1.0, delay + 0.5)
        let edge = DockEdge.current
        if edge != dockEdge {
            dockEdge = edge
            glassVertical = nil
            restingGap = nil
        }
        updateMoveMonitor()
    }

    /// The vertical position of the Dock's icons relative to its list, which is where
    /// the glass is drawn. Cached, since it only changes with the icon size (and with
    /// it the list's height).
    private static func firstItemVertical(in list: AXUIElement, listFrame: CGRect) -> (offset: CGFloat, height: CGFloat, listHeight: CGFloat)? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(list, kAXChildrenAttribute as CFString, &value) == .success,
              let first = (value as? [AXUIElement])?.first,
              let item = frame(of: first) else { return nil }
        return (item.minY - listFrame.minY, item.height, listFrame.height)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posValue, let sizeValue else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
