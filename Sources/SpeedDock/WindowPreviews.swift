import AppKit
import ApplicationServices
import QuartzCore

// MARK: - Settings

/// How long the pointer rests on a Dock icon before its previews appear.
enum PreviewDelay: String, CaseIterable {
    case short, normal, long

    var title: String {
        switch self {
        case .short: "Short"
        case .normal: "Normal"
        case .long: "Long"
        }
    }

    var seconds: TimeInterval {
        switch self {
        case .short: 0.15
        case .normal: 0.3
        case .long: 0.6
        }
    }
}

/// Settings › Features › Window previews. Posts `didChange` after every change.
@MainActor
enum WindowPreviewPrefs {
    static let didChange = Notification.Name("SpeedDockWindowPreviewPrefsDidChange")

    private static let onKey = "windowPreviews"
    private static let delayKey = "windowPreviewDelay"

    /// Off until turned on.
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: onKey) }
        set { set(newValue, onKey) }
    }

    static var delay: PreviewDelay {
        get { UserDefaults.standard.string(forKey: delayKey).flatMap(PreviewDelay.init(rawValue:)) ?? .normal }
        set { set(newValue.rawValue, delayKey) }
    }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

// MARK: - Controller

/// Window previews, like the Windows taskbar: rest the pointer on a running app in
/// the Dock and its windows appear above the icon. Click one to bring that window
/// forward, or its × to close it.
///
/// Nothing runs while no preview is open:
/// - Hovering comes from the Dock itself. It selects the icon under the pointer and
///   posts an Accessibility event, which `DockTracker` already receives. No pointer
///   monitor, event tap or repeating timer is added.
/// - An app's windows are listed and captured when its preview opens, for that app
///   only and off the main thread. Pictures are scaled down to the size they're
///   shown at and dropped when the preview closes, so there's no cache to keep
///   up to date.
/// - While a preview is open, a tracking area on it and a watch for clicks, Escape
///   and Space changes close it. They exist only while it's open.
///
/// Lists the windows on the Spaces shown right now (Accessibility can't see other
/// Spaces) and minimized ones.
@MainActor
final class WindowPreviews: NSObject {
    /// Where the Dock is, and its icon list (both from `DockTracker`).
    var dockLayout: (() -> DockLayout?)?
    var dockList: (() -> AXUIElement?)?

    /// How long the pointer may be off both the icon and the preview (crossing the
    /// gap between them) before the preview closes.
    private static let closeGrace: TimeInterval = 0.3

    /// Waiting for the pointer to rest on an icon.
    private var pending: (item: DockItem, timer: Timer)?
    /// The app whose preview is open or loading.
    private var shown: DockItem?
    private var panel: WindowPreviewPanel?
    private var closeTimer: Timer?
    private var clickMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    /// Bumped whenever the preview opens, switches or closes, so a load that
    /// finishes late is dropped.
    private var generation = 0

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(prefsChanged),
                                               name: WindowPreviewPrefs.didChange, object: nil)
    }

    @objc private func prefsChanged() {
        if !WindowPreviewPrefs.isOn { close() }
    }

    // MARK: Hovering

    /// The Dock's selected icon changed: the pointer moved onto an icon, to another
    /// one, or off the icons.
    func dockSelectionChanged(in list: AXUIElement) {
        if debugEnabled { debugLog("previews: Dock selection \(DockItem.hovered(in: list)?.app.localizedName ?? "none")") }
        guard WindowPreviewPrefs.isOn else { return }
        let item = DockItem.hovered(in: list)
        if let item, item.pid == shown?.pid {
            cancelClose() // back on the icon whose preview is open
            return
        }
        if let item, item.pid == pending?.item.pid { return }
        pending?.timer.invalidate()
        pending = nil
        guard let item else {
            if shown != nil { scheduleClose() }
            return
        }
        if shown != nil {
            open(item) // a preview is open: switch to this app at once, like the taskbar
        } else {
            let timer = Timer(timeInterval: WindowPreviewPrefs.delay.seconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.pointerRested() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pending = (item, timer)
        }
    }

    private func pointerRested() {
        guard let item = pending?.item else { return }
        pending = nil
        // Still there? A safeguard in case the Dock didn't report the pointer leaving.
        guard let list = dockList?(), DockItem.hovered(in: list)?.pid == item.pid else { return }
        open(item)
    }

    private func scheduleClose() {
        guard closeTimer == nil else { return }
        let timer = Timer(timeInterval: Self.closeGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeIfLeft() }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    private func cancelClose() {
        closeTimer?.invalidate()
        closeTimer = nil
    }

    /// Closes unless the pointer made it onto the preview or back onto the icon.
    private func closeIfLeft() {
        closeTimer = nil
        if let panel, panel.contains(NSEvent.mouseLocation) { return }
        if let shown, let list = dockList?(), DockItem.hovered(in: list)?.pid == shown.pid { return }
        close()
    }

    // MARK: Opening and closing

    private func open(_ item: DockItem) {
        cancelClose()
        guard let layout = dockLayout?() else { return }
        generation += 1
        let generation = generation
        shown = item
        let pid = item.pid
        let name = item.app.localizedName ?? "?"
        let request = PreviewWindows.Request(
            pid: pid,
            capture: CGPreflightScreenCaptureAccess(),
            maxWidth: PreviewMetrics.maxWidth(layout),
            scale: NSScreen.screens.first { $0.frame == layout.screenFrame }?.backingScaleFactor ?? 2)
        DispatchQueue.global(qos: .userInteractive).async {
            let result = PreviewWindows.load(request)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    debugLog(String(format: "previews: %@, %d windows, %d pictures, listed in %.1f ms, captured in %.1f ms",
                                    name, result.windows.count, result.windows.filter { $0.image != nil }.count,
                                    result.listTime * 1000, result.captureTime * 1000))
                    guard let self, generation == self.generation, let shown = self.shown, shown.pid == pid else { return }
                    self.present(result.windows, for: shown)
                }
            }
        }
    }

    private func present(_ windows: [PreviewWindow], for item: DockItem) {
        guard !windows.isEmpty, let layout = dockLayout?() else {
            // Nothing to show for this app. Stay in "browsing" mode, so moving on to
            // another icon shows its windows at once.
            hidePanel()
            return
        }
        let panel = panel ?? makePanel()
        self.panel = panel
        panel.show(windows, app: item.app, anchor: item.frame, layout: layout)
        installWatchers()
        debugLog("previews: panel \(panel.windowNumber) at \(panel.frame)")
    }

    private func makePanel() -> WindowPreviewPanel {
        let panel = WindowPreviewPanel()
        panel.onPointerInside = { [weak self] inside in
            guard let self else { return }
            if inside { cancelClose() } else { scheduleClose() }
        }
        panel.onOpen = { [weak self] window in self?.bringForward(window) }
        panel.onClose = { [weak self] card in self?.closeWindow(card) }
        return panel
    }

    /// Closes the preview and lets go of everything it used.
    func close() {
        pending?.timer.invalidate()
        pending = nil
        cancelClose()
        generation += 1
        shown = nil
        hidePanel()
    }

    private func hidePanel() {
        removeWatchers()
        guard let old = panel else { return }
        old.close()
        panel = nil
        // Released on the next turn of the run loop: this can run inside a click on
        // the panel itself.
        DispatchQueue.main.async { withExtendedLifetime(old) {} }
    }

    /// Clicks anywhere else (the Dock included), Escape and Space changes close the
    /// preview. Installed only while it's open.
    private func installWatchers() {
        if clickMonitor == nil {
            let events: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated {
                    if event.type == .keyDown && event.keyCode != 53 { return } // 53 = Escape
                    self?.close()
                }
            }
        }
        if spaceObserver == nil {
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }

    private func removeWatchers() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
    }

    // MARK: Actions

    /// Brings the window forward: restores it if minimized, shows its app if hidden,
    /// raises it above the app's other windows and activates the app.
    private func bringForward(_ window: PreviewWindow) {
        guard let item = shown else { return }
        let pid = item.pid
        close()
        if item.app.isHidden { item.app.unhide() }
        DispatchQueue.global(qos: .userInteractive).async {
            PreviewWindows.raise(window)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Self.activate(pid) }
            }
        }
    }

    /// Activates the app. macOS can decline an activation asked for by an app that
    /// isn't active itself; then the app is asked to come forward through
    /// Accessibility, as a click on its window would.
    private static func activate(_ pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else { return }
            debugLog("previews: activation declined, asking through Accessibility")
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, 0.5)
            AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    /// Presses the window's close button. The card dims until the window is gone; if
    /// the app keeps it open (to ask about unsaved changes), the card comes back.
    private func closeWindow(_ card: WindowCard) {
        let window = card.previewWindow
        card.isClosing = true
        nonisolated(unsafe) let card = card // only touched back on the main thread
        let queue = DispatchQueue.global(qos: .userInteractive)
        queue.async {
            PreviewWindows.pressClose(window)
            // Gives the app time for its close animation, or to put up a save prompt.
            queue.asyncAfter(deadline: .now() + 0.35) {
                let gone = !PreviewWindows.exists(window)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, let panel = self.panel, panel.has(card) else { return }
                        guard gone else {
                            card.isClosing = false
                            return
                        }
                        if panel.remove(card) == 0 { self.close() }
                    }
                }
            }
        }
    }

    // MARK: Debug

    /// Opens the previews for a running app as if the pointer rested on its Dock
    /// icon (for the debug hooks; works with the setting off, so tests don't change it).
    func debugShow(bundleID: String) {
        guard let list = dockList?(), let item = DockItem.find(bundleID: bundleID, in: list) else {
            debugLog("previews: no running Dock icon for \(bundleID)")
            return
        }
        open(item)
    }

    /// Presses the × of the open preview's card at `index` (for the debug hooks).
    func debugCloseCard(_ index: Int) {
        guard let card = panel?.card(at: index) else { return }
        closeWindow(card)
    }
}

// MARK: - Dock icons

/// A running app's icon in the Dock.
@MainActor
struct DockItem {
    let app: NSRunningApplication
    /// The icon, in Cocoa screen coordinates.
    let frame: CGRect

    var pid: pid_t { app.processIdentifier }

    /// The running app under the pointer, from the Dock's selected icon. Nil for
    /// anything else: no icon, a folder, the Trash, a minimized window's tile, an
    /// app that isn't running.
    static func hovered(in list: AXUIElement) -> DockItem? {
        guard let selected = axCopy(list, kAXSelectedChildrenAttribute) as? [AXUIElement],
              let icon = selected.first else { return nil }
        return make(icon)
    }

    /// The Dock icon of the running app with this bundle ID.
    static func find(bundleID: String, in list: AXUIElement) -> DockItem? {
        guard let icons = axCopy(list, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        return icons.lazy.compactMap(make).first { $0.app.bundleIdentifier == bundleID }
    }

    private static let iconAttributes = [kAXSubroleAttribute, kAXURLAttribute, kAXPositionAttribute,
                                         kAXSizeAttribute] as CFArray

    private static func make(_ icon: AXUIElement) -> DockItem? {
        var values: CFArray?
        // One round trip to the Dock for all four.
        guard AXUIElementCopyMultipleAttributeValues(icon, iconAttributes, [], &values) == .success,
              let values = values as? [AnyObject], values.count == 4,
              values[0] as? String == "AXApplicationDockItem",
              let url = values[1] as? URL,
              let app = runningApp(at: url) else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard CFGetTypeID(values[2]) == AXValueGetTypeID(), CFGetTypeID(values[3]) == AXValueGetTypeID(),
              AXValueGetValue(values[2] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(values[3] as! AXValue, .cgSize, &size) else { return nil }
        // Accessibility measures from the top left of the main display, Cocoa from its bottom left.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return DockItem(app: app, frame: CGRect(x: origin.x, y: top - origin.y - size.height,
                                                width: size.width, height: size.height))
    }

    /// Each Dock app's bundle ID, by its location (read once from its Info.plist).
    private static var bundleIDs: [String: String] = [:]

    /// The running copy of the app at `url`. Looked up by bundle ID, which macOS
    /// indexes; comparing every running app's location touches the disk.
    private static func runningApp(at url: URL) -> NSRunningApplication? {
        let path = url.path
        let bundleID: String
        if let known = bundleIDs[path] {
            bundleID = known
        } else {
            let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any]
            bundleID = info?[kCFBundleIdentifierKey as String] as? String ?? ""
            bundleIDs[path] = bundleID
        }
        guard !bundleID.isEmpty else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }
}

// MARK: - Windows and pictures

/// One window in a preview.
struct PreviewWindow: @unchecked Sendable {
    let element: AXUIElement
    /// 0 when it couldn't be found.
    let id: CGWindowID
    let title: String
    let isMinimized: Bool
    /// In points.
    let size: CGSize
    /// The window scaled to fit its card; nil when it can't be captured (minimized,
    /// hidden, no Screen Recording permission).
    var image: CGImage?
}

/// Lists an app's windows and captures them. Runs off the main thread.
enum PreviewWindows {
    struct Request: Sendable {
        let pid: pid_t
        /// Screen Recording is allowed.
        let capture: Bool
        /// Room for the row of cards, in points.
        let maxWidth: CGFloat
        /// The Dock's display's pixels per point.
        let scale: CGFloat
    }

    struct Result: Sendable {
        var windows: [PreviewWindow] = []
        var listTime: CFTimeInterval = 0
        var captureTime: CFTimeInterval = 0
    }

    /// A slow or hung app mustn't hold a preview up for long.
    private static let timeout: Float = 0.5
    private static let parallelCaptures = 2

    static func load(_ request: Request) -> Result {
        var result = Result()
        let start = CACurrentMediaTime()
        var windows = list(request.pid)
        result.listTime = CACurrentMediaTime() - start
        guard request.capture, !windows.isEmpty else {
            result.windows = windows
            return result
        }
        let box = PreviewMetrics.thumbnailSize(count: windows.count, maxWidth: request.maxWidth)
        let pixels = CGSize(width: box.width * request.scale, height: box.height * request.scale)
        // Two at a time: a full-size capture of a large window is tens of MB until
        // it's scaled down, so capturing them all at once would add up.
        windows.withUnsafeMutableBufferPointer { buffer in
            for first in stride(from: 0, to: buffer.count, by: Self.parallelCaptures) {
                let count = min(Self.parallelCaptures, buffer.count - first)
                DispatchQueue.concurrentPerform(iterations: count) { offset in
                    let window = buffer[first + offset]
                    guard window.id != 0 else { return }
                    buffer[first + offset].image = SkyLight.capture(window.id, size: window.size, fitting: pixels)
                }
            }
        }
        result.captureTime = CACurrentMediaTime() - start - result.listTime
        result.windows = windows
        return result
    }

    /// The app's ordinary windows, in the order they were opened.
    private static func list(_ pid: pid_t) -> [PreviewWindow] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let elements = axCopy(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        let attributes = [kAXSubroleAttribute, kAXTitleAttribute, kAXMinimizedAttribute, kAXSizeAttribute] as CFArray
        let windows = elements.compactMap { element -> PreviewWindow? in
            AXUIElementSetMessagingTimeout(element, timeout)
            var values: CFArray?
            // One round trip to the app for all four.
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                  let values = values as? [AnyObject], values.count == 4,
                  values[0] as? String == kAXStandardWindowSubrole else { return nil }
            var size = CGSize.zero
            if CFGetTypeID(values[3]) == AXValueGetTypeID() {
                AXValueGetValue(values[3] as! AXValue, .cgSize, &size)
            }
            guard size.width >= 40, size.height >= 40 else { return nil } // invisible helper windows
            return PreviewWindow(element: element, id: SkyLight.windowID(of: element) ?? 0,
                                 title: values[1] as? String ?? "", isMinimized: values[2] as? Bool ?? false,
                                 size: size)
        }
        // Window numbers grow as windows open; unknown ones go last.
        return windows.sorted { ($0.id == 0 ? .max : $0.id) < ($1.id == 0 ? .max : $1.id) }
    }

    /// Restores (if minimized), makes main and raises the window.
    static func raise(_ window: PreviewWindow) {
        let element = window.element
        if window.isMinimized {
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    static func pressClose(_ window: PreviewWindow) {
        guard let button = axCopy(window.element, kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    }

    static func exists(_ window: PreviewWindow) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(window.element, kAXRoleAttribute as CFString, &role) != .invalidUIElement
    }
}

/// Private calls from SkyLight (the window server's client library) and HIServices,
/// looked up when first used: if a later macOS drops one, previews show icons
/// instead of pictures rather than SpeedDock failing to launch.
///
/// `CGSHWCaptureWindowList` captures one window by its number, without fetching the
/// system's whole window list first as ScreenCaptureKit does. It needs the Screen
/// Recording permission all the same.
enum SkyLight {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CaptureWindowList = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, UInt32, UInt32) -> Unmanaged<CFArray>?

    nonisolated(unsafe) private static let getWindow: GetWindow? = lookup("_AXUIElementGetWindow")
    nonisolated(unsafe) private static let mainConnection: MainConnection? = lookup("CGSMainConnectionID")
    nonisolated(unsafe) private static let captureWindowList: CaptureWindowList? = lookup("CGSHWCaptureWindowList")
    private typealias QueryWindows = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias QueryResultCopyWindows = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias IteratorAdvance = @convention(c) (CFTypeRef) -> Bool
    private typealias IteratorWindowID = @convention(c) (CFTypeRef) -> UInt32
    private typealias IteratorBits = @convention(c) (CFTypeRef) -> UInt64
    nonisolated(unsafe) private static let queryWindows: QueryWindows? = lookup("SLSWindowQueryWindows")
    nonisolated(unsafe) private static let queryResultCopyWindows: QueryResultCopyWindows? = lookup("SLSWindowQueryResultCopyWindows")
    nonisolated(unsafe) private static let iteratorAdvance: IteratorAdvance? = lookup("SLSWindowIteratorAdvance")
    nonisolated(unsafe) private static let iteratorWindowID: IteratorWindowID? = lookup("SLSWindowIteratorGetWindowID")
    nonisolated(unsafe) private static let iteratorAttributes: IteratorBits? = lookup("SLSWindowIteratorGetAttributes")
    nonisolated(unsafe) private static let iteratorTags: IteratorBits? = lookup("SLSWindowIteratorGetTags")

    // Capture options.
    private static let bestResolution: UInt32 = 1 << 8 // every pixel on Retina
    private static let nominalResolution: UInt32 = 1 << 9 // one pixel per point: a quarter of the work
    private static let ignoreGlobalClipShape: UInt32 = 1 << 11
    private static let fullSize: UInt32 = 1 << 19 // unaffected by Stage Manager's scaling

    private static func lookup<T>(_ name: String) -> T? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { // RTLD_DEFAULT
            debugLog("previews: \(name) not found")
            return nil
        }
        return unsafeBitCast(symbol, to: T.self)
    }

    /// Of `ids`, the windows still open somewhere: shown on a Space (the one on
    /// screen or one that isn't) or minimized. A window its app closed but kept for
    /// later is ordered out, and isn't. Nil when the calls are missing.
    ///
    /// Read from each window's attributes and tags (measured on macOS 27): bit 0x2 of
    /// the attributes is set while the window is ordered in, also on a Space that
    /// isn't showing; tag bit 58 is yabai's other sign of that; tag bit 60 marks
    /// a minimized window.
    static func openWindows(_ ids: [CGWindowID]) -> Set<CGWindowID>? {
        guard let queryWindows, let queryResultCopyWindows, let iteratorAdvance, let iteratorWindowID,
              let iteratorAttributes, let iteratorTags, let mainConnection else { return nil }
        guard !ids.isEmpty else { return [] }
        guard let query = queryWindows(mainConnection(), ids as CFArray, Int32(ids.count))?.takeRetainedValue(),
              let iterator = queryResultCopyWindows(query)?.takeRetainedValue() else { return nil }
        var open = Set<CGWindowID>()
        while iteratorAdvance(iterator) {
            let orderedIn = iteratorAttributes(iterator) & 0x2 != 0 || iteratorTags(iterator) & (1 << 58) != 0
            let minimized = iteratorTags(iterator) & (1 << 60) != 0
            if orderedIn || minimized { open.insert(iteratorWindowID(iterator)) }
        }
        return open
    }

    /// The window number behind an Accessibility window.
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    /// The window (`size` in points), scaled down to fit `box` (in pixels). Nil when
    /// it can't be captured: minimized, hidden, on another Space or mid-transition
    /// (those come back blank).
    static func capture(_ id: CGWindowID, size: CGSize, fitting box: CGSize) -> CGImage? {
        guard let captureWindowList, let mainConnection else { return nil }
        // One pixel per point is plenty unless the window is smaller than the card.
        var id = id
        let small = size.width < box.width || size.height < box.height
        let options = ignoreGlobalClipShape | fullSize | (small ? bestResolution : nominalResolution)
        let started = CACurrentMediaTime()
        guard let array = captureWindowList(mainConnection(), &id, 1, options)?.takeRetainedValue(),
              CFArrayGetCount(array) > 0, let raw = CFArrayGetValueAtIndex(array, 0) else {
            debugLog("previews: window \(id) gave no capture")
            return nil
        }
        let image = Unmanaged<CGImage>.fromOpaque(raw).takeUnretainedValue()
        let captured = CACurrentMediaTime()
        let result = scaled(image, fitting: box)
        debugLog(String(format: "previews: window %u: %dx%d (format %u) captured in %.1f ms, scaled in %.1f ms",
                        id, image.width, image.height, image.bitmapInfo.rawValue,
                        (captured - started) * 1000, (CACurrentMediaTime() - captured) * 1000))
        return result
    }

    /// Draws the capture at the size it's shown, so a preview holds a few hundred
    /// KB per window instead of the full-size capture's megabytes.
    private static func scaled(_ image: CGImage, fitting box: CGSize) -> CGImage? {
        let factor = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height), 1)
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        let space = image.colorSpace.flatMap { $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // The window server's own format (BGRA), so nothing needs converting.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .medium // as sharp as .high at this size, ~40% faster
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard !isBlank(context) else {
            debugLog("previews: capture is blank")
            return nil
        }
        return context.makeImage()
    }

    /// Whether every sampled pixel is fully transparent.
    private static func isBlank(_ context: CGContext) -> Bool {
        guard let data = context.data else { return true }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for y in stride(from: 0, to: context.height, by: 4) {
            let row = y * context.bytesPerRow
            for x in stride(from: 0, to: context.width, by: 4) where bytes[row + x * 4 + 3] != 0 {
                return false
            }
        }
        return true
    }
}

// MARK: - Sizes

/// Card and picture sizes, shared by the capture (which scales to them) and the panel.
enum PreviewMetrics {
    /// The largest picture; cards shrink when many windows share the row.
    static let thumbnail = CGSize(width: 220, height: 138)
    static let minThumbnailWidth: CGFloat = 120
    static let cardPadding: CGFloat = 8
    static let headerHeight: CGFloat = 18
    static let headerGap: CGFloat = 6
    static let spacing: CGFloat = 6
    static let inset: CGFloat = 8

    /// Room for the row of cards next to the Dock.
    static func maxWidth(_ layout: DockLayout) -> CGFloat {
        let screen = layout.screenFrame.width - 16
        return layout.edge == .bottom ? screen : screen - layout.thickness - layout.gap - 8
    }

    /// The picture size for `count` cards side by side in `maxWidth` points.
    static func thumbnailSize(count: Int, maxWidth: CGFloat) -> CGSize {
        let n = CGFloat(max(count, 1))
        let room = ((maxWidth - 2 * inset - (n - 1) * spacing) / n - 2 * cardPadding).rounded(.down)
        let width = max(minThumbnailWidth, min(thumbnail.width, room))
        return CGSize(width: width, height: (width * thumbnail.height / thumbnail.width).rounded())
    }

    static func cardSize(thumbnail: CGSize) -> CGSize {
        CGSize(width: thumbnail.width + 2 * cardPadding,
               height: cardPadding + headerHeight + headerGap + thumbnail.height + cardPadding)
    }
}

// MARK: - Accessibility helpers

func axCopy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}
