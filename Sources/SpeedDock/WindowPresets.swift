import AppKit
import ApplicationServices

// MARK: - Model

/// One window in a preset. The frame is in screen points with a top-left origin on
/// the main display (the coordinates Accessibility uses), so it spans displays.
struct SavedWindow: Codable, Equatable {
    var bundleID: String
    var appName: String
    var appPath: String
    var title: String
    /// The file a document window shows (a file URL), to reopen it if it's closed.
    var document: String?
    var frame: CGRect
    /// The display the window was on. Nil in presets saved before displays were kept.
    var display: SavedDisplay?
}

/// Where a window was on its display, so it lands in the same place on that display
/// wherever the display is now, and in the same proportions on another one when it's
/// gone (a preset saved with an external display, restored on the built-in one).
struct SavedDisplay: Codable, Equatable {
    /// The display's UUID, which stays the same across reconnects and restarts.
    var id: String
    var name: String
    /// The window's frame, from the display's top-left corner.
    var window: CGRect
    /// The display's usable area (without menu bar and Dock), in the same terms.
    var visible: CGRect
}

struct WindowPreset: Codable, Equatable {
    var id = UUID()
    var name: String
    var windows: [SavedWindow]

    /// The apps in the preset, front-most first.
    var apps: [(name: String, path: String)] {
        var seen = Set<String>()
        return windows.compactMap { seen.insert($0.bundleID).inserted ? ($0.appName, $0.appPath) : nil }
    }

    /// "3 windows · Safari, Terminal, Xcode"
    var summary: String {
        let count = "\(windows.count) window\(windows.count == 1 ? "" : "s")"
        let names = apps.map(\.name)
        return names.isEmpty ? count : count + " · " + names.joined(separator: ", ")
    }
}

/// The saved presets, as JSON next to the quick note in Application Support.
@MainActor
enum WindowPresetStore {
    static let file = FileShelf.folder.deletingLastPathComponent().appendingPathComponent("WindowPresets.json")

    static func load() -> [WindowPreset] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([WindowPreset].self, from: data)) ?? []
    }

    static func save(_ presets: [WindowPreset]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(presets).write(to: file, options: .atomic)
    }
}

// MARK: - Reading and moving windows

/// Other apps' windows through Accessibility (the permission SpeedDock already has
/// for following the Dock).
@MainActor
enum WindowAccess {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Apps with windows of their own, front-most first; hidden apps left out.
    static func visibleApps() -> [NSRunningApplication] {
        let me = getpid()
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isHidden && !$0.isTerminated
        }
        // The window list is front to back; an app's first window gives its place.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var rank: [pid_t: Int] = [:]
        for (index, info) in list.enumerated() {
            if let pid = info[kCGWindowOwnerPID as String] as? pid_t, rank[pid] == nil { rank[pid] = index }
        }
        return apps.sorted { rank[$0.processIdentifier, default: .max] < rank[$1.processIdentifier, default: .max] }
    }

    /// Every window in the preset-worthy sense: normal windows, not full screen.
    /// Minimized ones are included (so they can be brought back). Accessibility only
    /// lists windows on the Spaces shown right now.
    static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1) // a hung app mustn't stall SpeedDock
        guard let list = value(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return list.filter {
            value($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
                && value($0, "AXFullScreen") as? Bool != true
        }
    }

    /// A connected display, in Accessibility coordinates.
    struct Display {
        let id: String
        let name: String
        let frame: CGRect
        let visible: CGRect
    }

    /// The connected displays, the main one first.
    static func displays() -> [Display] {
        guard let primary = NSScreen.screens.first else { return [] }
        func flip(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue(),
                  let id = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            return Display(id: id, name: screen.localizedName, frame: flip(screen.frame), visible: flip(screen.visibleFrame))
        }
    }

    /// The display holding most of the window, with the window's place on it.
    static func savedDisplay(for frame: CGRect, among displays: [Display]) -> SavedDisplay? {
        func area(_ display: Display) -> CGFloat {
            let overlap = display.frame.intersection(frame)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        guard let display = displays.max(by: { area($0) < area($1) }), area(display) > 0 else { return nil }
        let origin = display.frame.origin
        return SavedDisplay(id: display.id, name: display.name,
                            window: frame.offsetBy(dx: -origin.x, dy: -origin.y),
                            visible: display.visible.offsetBy(dx: -origin.x, dy: -origin.y))
    }

    /// The open, unminimized windows of every visible app, front-most app first.
    static func capture() -> [SavedWindow] {
        let displays = displays()
        return visibleApps().flatMap { app -> [SavedWindow] in
            guard let bundleID = app.bundleIdentifier, let url = app.bundleURL else { return [] }
            let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
            return windows(of: app.processIdentifier).compactMap { window in
                guard !isMinimized(window), let frame = frame(of: window), frame.width > 0, frame.height > 0 else { return nil }
                return SavedWindow(bundleID: bundleID, appName: name, appPath: url.path, title: title(of: window),
                                   document: document(of: window), frame: frame,
                                   display: savedDisplay(for: frame, among: displays))
            }
        }
    }

    static func title(of window: AXUIElement) -> String { value(window, kAXTitleAttribute) as? String ?? "" }
    static func document(of window: AXUIElement) -> String? {
        (value(window, kAXDocumentAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    static func isMinimized(_ window: AXUIElement) -> Bool { value(window, kAXMinimizedAttribute) as? Bool == true }

    static func unminimize(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let position = value(window, kAXPositionAttribute), let size = value(window, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// Moves first (so the size is limited by the right display), then resizes, then
    /// moves again in case the resize nudged it.
    static func setFrame(_ frame: CGRect, of window: AXUIElement) {
        var origin = frame.origin
        var size = frame.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    }

    /// Whether a window's title bar would be on one of the displays connected now
    /// (a preset saved with an external display may point past the built-in one).
    static func isOnScreen(_ frame: CGRect, among displays: [Display]) -> Bool {
        let titleBar = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 30)
        return displays.contains { display in
            let overlap = display.frame.intersection(titleBar)
            return !overlap.isNull && overlap.width >= 40
        }
    }

    /// Clicks the app's own "New Window" menu item (no keyboard or mouse involved).
    /// Prefers ⌘N items named like a window, then a "New Window" on another shortcut
    /// (VS Code's ⇧⌘N), then plain ⌘N ("New" in document apps). False if none.
    static func openNewWindow(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let barValue = value(app, kAXMenuBarAttribute),
              CFGetTypeID(barValue) == AXUIElementGetTypeID() else { return false }
        let bar = barValue as! AXUIElement
        let windowWords = ["window", "venster", "fenêtre", "fenster"]
        let privateWords = ["private", "incognito", "privé", "privat"]
        var best: (item: AXUIElement, rank: Int)?
        // Skip the Apple menu; "New Window" lives in the first few menus (usually File).
        for barItem in children(bar).dropFirst().prefix(4) {
            for menu in children(barItem) {
                for item in children(menu) {
                    guard value(item, kAXMenuItemCmdCharAttribute) as? String == "N",
                          value(item, kAXEnabledAttribute) as? Bool == true else { continue }
                    let plain = (value(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) == 0 // ⌘ only
                    let title = (value(item, kAXTitleAttribute) as? String ?? "").lowercased()
                    let isWindow = windowWords.contains(where: title.contains)
                    let isPrivate = privateWords.contains(where: title.contains)
                    let rank = plain && isWindow ? 0 : isWindow && !isPrivate ? 1 : plain ? 2 : nil
                    if let rank, rank < (best?.rank ?? .max) { best = (item, rank) }
                }
            }
        }
        guard let best else { return false }
        return AXUIElementPerformAction(best.item, kAXPressAction as CFString) == .success
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }
}

// MARK: - Restoring

/// Puts a preset's windows back: launches apps that aren't running, reopens
/// documents and opens new windows where windows are missing, then moves and sizes
/// each window. Windows that aren't in the preset are left alone.
@MainActor
enum PresetRestorer {
    /// `onlyBundleID` limits it to one app and `ignoring` pretends displays are
    /// unplugged (both for tests).
    static func restore(_ preset: WindowPreset, onlyBundleID: String? = nil, ignoring: Set<String> = []) {
        let displays = WindowAccess.displays().filter { !ignoring.contains($0.id) }
        var order: [String] = []
        var byApp: [String: [SavedWindow]] = [:]
        for window in preset.windows where onlyBundleID == nil || window.bundleID == onlyBundleID {
            if byApp[window.bundleID] == nil { order.append(window.bundleID) }
            byApp[window.bundleID, default: []].append(window)
        }
        debugLog("presets: restoring “\(preset.name)”, \(order.count) apps")
        // Each app on its own, so one slow launch doesn't hold up the rest.
        for bundleID in order {
            Task { await restoreApp(bundleID, byApp[bundleID]!, displays: displays) }
        }
    }

    /// Where a saved window goes on the displays connected now: the same place on its
    /// own display, wherever that display is; scaled onto the main display's usable
    /// area when its display is gone. Nil to leave it where it is.
    static func placement(of window: SavedWindow, on displays: [WindowAccess.Display]) -> CGRect? {
        guard let saved = window.display else {
            // An older preset: only its absolute frame, used if it's still on screen.
            return WindowAccess.isOnScreen(window.frame, among: displays) ? window.frame : nil
        }
        if let same = displays.first(where: { $0.id == saved.id }) {
            return saved.window.offsetBy(dx: same.frame.minX, dy: same.frame.minY)
        }
        guard let main = displays.first, saved.visible.width > 0, saved.visible.height > 0 else { return nil }
        // Each axis on its own, so halves stay halves and a full-height window stays full height.
        let from = saved.visible, to = main.visible
        let scaleX = to.width / from.width, scaleY = to.height / from.height
        let width = min(saved.window.width * scaleX, to.width)
        let height = min(saved.window.height * scaleY, to.height)
        let x = to.minX + (saved.window.minX - from.minX) * scaleX
        let y = to.minY + (saved.window.minY - from.minY) * scaleY
        return CGRect(x: min(max(x, to.minX), to.maxX - width), y: min(max(y, to.minY), to.maxY - height),
                      width: width, height: height)
    }

    private static func restoreApp(_ bundleID: String, _ saved: [SavedWindow], displays: [WindowAccess.Display]) async {
        let app: NSRunningApplication
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated }) {
            app = running
            if app.isHidden { app.unhide() }
        } else {
            guard let launched = await launch(saved) else { return }
            app = launched
            await waitForWindows(of: app.processIdentifier, atLeast: 1, timeout: 10)
            // Apps that restore their own windows open them one after another.
            try? await Task.sleep(for: .milliseconds(700))
        }
        let pid = app.processIdentifier

        // Document windows that were closed: open their files again.
        var current = WindowAccess.windows(of: pid)
        let openDocuments = Set(current.compactMap(WindowAccess.document))
        var missingDocuments: [URL] = []
        for document in saved.compactMap(\.document) where !openDocuments.contains(document) {
            if let url = URL(string: document), url.isFileURL, FileManager.default.fileExists(atPath: url.path),
               !missingDocuments.contains(url) { missingDocuments.append(url) }
        }
        if !missingDocuments.isEmpty, let appURL = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            _ = try? await NSWorkspace.shared.open(missingDocuments, withApplicationAt: appURL, configuration: configuration)
            await waitForWindows(of: pid, atLeast: current.count + missingDocuments.count, timeout: 5)
        }

        // Other missing windows: the app's New Window, one at a time.
        current = WindowAccess.windows(of: pid)
        for _ in 0..<max(0, saved.count - current.count) {
            let before = WindowAccess.windows(of: pid).count
            if !WindowAccess.openNewWindow(pid: pid) {
                // No such menu item; with no windows at all, a reopen usually makes one.
                if before == 0, let appURL = app.bundleURL {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
                    await waitForWindows(of: pid, atLeast: 1, timeout: 3)
                }
                break
            }
            guard await waitForWindows(of: pid, atLeast: before + 1, timeout: 3) else { break }
        }

        current = WindowAccess.windows(of: pid)
        for (window, element) in match(saved, to: current) {
            if WindowAccess.isMinimized(element) { WindowAccess.unminimize(element) }
            guard let frame = placement(of: window, on: displays) else { continue }
            WindowAccess.setFrame(frame, of: element)
        }
        debugLog("presets: \(bundleID) \(saved.count) saved, \(current.count) open")
    }

    /// Launches the app without bringing it forward, with its documents if it had any.
    private static func launch(_ saved: [SavedWindow]) async -> NSRunningApplication? {
        guard let first = saved.first else { return nil }
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: first.bundleID)
            ?? URL(fileURLWithPath: first.appPath)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        var documents: [URL] = []
        for document in saved.compactMap(\.document) {
            if let url = URL(string: document), url.isFileURL, FileManager.default.fileExists(atPath: url.path),
               !documents.contains(url) { documents.append(url) }
        }
        do {
            return documents.isEmpty
                ? try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
                : try await NSWorkspace.shared.open(documents, withApplicationAt: appURL, configuration: configuration)
        } catch {
            debugLog("presets: couldn't launch \(first.bundleID): \(error)")
            return nil
        }
    }

    /// Checks a few times a second until the app has `count` windows; only while a
    /// restore runs, and never longer than `timeout`.
    @discardableResult
    private static func waitForWindows(of pid: pid_t, atLeast count: Int, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if WindowAccess.windows(of: pid).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return WindowAccess.windows(of: pid).count >= count
    }

    /// Pairs saved windows with open ones: same document first, then same title, then
    /// the rest in order (titles change, e.g. with a browser's tab).
    static func match(_ saved: [SavedWindow], to current: [AXUIElement]) -> [(SavedWindow, AXUIElement)] {
        let documents = current.map(WindowAccess.document)
        let titles = current.map(WindowAccess.title)
        var free = Array(current.indices)
        var pairs: [(SavedWindow, AXUIElement)] = []
        var rest: [SavedWindow] = []

        func take(_ window: SavedWindow, where test: (Int) -> Bool) -> Bool {
            guard let index = free.firstIndex(where: test) else { return false }
            pairs.append((window, current[free.remove(at: index)]))
            return true
        }

        for window in saved {
            if let document = window.document, take(window, where: { documents[$0] == document }) { continue }
            rest.append(window)
        }
        var untitled: [SavedWindow] = []
        for window in rest {
            if !window.title.isEmpty, take(window, where: { titles[$0] == window.title }) { continue }
            untitled.append(window)
        }
        for window in untitled where !free.isEmpty {
            _ = take(window, where: { _ in true })
        }
        return pairs
    }
}

// MARK: - Module

/// Saves where your windows are as named presets, and puts them back with a click.
final class WindowPresetsModule: NSObject, PanelModule, NSTextFieldDelegate {
    let view: NSView
    private let button: IconButton
    private let popup = PopupController()
    private var presets = WindowPresetStore.load()

    /// What the name field is for while it's shown.
    private enum Naming {
        case new([SavedWindow])
        case rename(UUID)
    }

    private var naming: Naming?
    private weak var nameField: NSTextField?

    override init() {
        button = IconButton(symbol: ModuleID.windowPresets.symbol, accessibilityLabel: "Window presets")
        view = button
        super.init()
        button.toolTip = "Window presets"
        popup.buildContent = { [unowned self] in buildContent() }
        popup.onClose = { [weak self] in self?.naming = nil }
        button.onClick = { [unowned self, unowned button] in popup.toggle(from: button) }
        DebugHooks.shared.register("windowPresetsButton", button)
        DebugHooks.shared.windowPresets = { [weak self] action, info in self?.debugAction(action, info) }
    }

    func shutDown(_ reason: UnloadReason) { popup.close() }

    // MARK: Actions

    @objc private func saveCurrent() {
        guard WindowAccess.isTrusted else { return }
        startNaming(.new(WindowAccess.capture()))
    }

    private func startNaming(_ purpose: Naming, focus: Bool = true) {
        naming = purpose
        popup.reload()
        if focus, let nameField { popup.focus(nameField) }
    }

    @objc private func commitName() {
        guard let naming, let nameField else { return }
        let typed = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = typed.isEmpty ? nameField.placeholderString ?? "Preset" : typed
        switch naming {
        case let .new(windows):
            presets.insert(WindowPreset(name: name, windows: windows), at: 0)
        case let .rename(id):
            if let index = presets.firstIndex(where: { $0.id == id }) { presets[index].name = name }
        }
        WindowPresetStore.save(presets)
        self.naming = nil
        popup.reload()
    }

    private func cancelNaming() {
        naming = nil
        popup.reload()
    }

    private func restore(_ preset: WindowPreset) {
        popup.close()
        PresetRestorer.restore(preset)
    }

    private func update(_ preset: WindowPreset) {
        guard let index = presets.firstIndex(where: { $0.id == preset.id }) else { return }
        presets[index].windows = WindowAccess.capture()
        WindowPresetStore.save(presets)
        popup.reload()
    }

    private func delete(_ preset: WindowPreset) {
        presets.removeAll { $0.id == preset.id }
        WindowPresetStore.save(presets)
        popup.reload()
    }

    /// A name that isn't taken yet: "Preset 1", "Preset 2", …
    private var nextDefaultName: String {
        let names = Set(presets.map(\.name))
        return (1...).lazy.map { "Preset \($0)" }.first { !names.contains($0) }!
    }

    // MARK: Popup

    private func buildContent() -> NSView {
        let content = PopupLayout.container()
        let canSave = WindowAccess.isTrusted && naming == nil
        PopupLayout.header("Window Presets", action: canSave ? ("Save Current", self, #selector(saveCurrent)) : nil,
                           in: content)
        if !WindowAccess.isTrusted {
            content.addArrangedSubview(permissionNotice())
        }
        if let naming {
            PopupLayout.addFullWidth(nameEditor(for: naming), to: content)
        }
        let rows = presets.map { preset -> HoverRow in
            let row = PresetRow(preset: preset)
            row.onClick = { [weak self] in self?.restore(preset) }
            row.onRename = { [weak self] in self?.startNaming(.rename(preset.id)) }
            row.onUpdate = { [weak self] in self?.update(preset) }
            row.onDelete = { [weak self] in self?.delete(preset) }
            return row
        }
        PopupLayout.addFullWidth(PopupList(rows: rows, emptyText: "Save your windows to bring them back later"),
                                 to: content)
        return content
    }

    /// A name field with a Save button; Return saves, Escape cancels.
    private func nameEditor(for purpose: Naming) -> NSView {
        let field = NSTextField()
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.target = self
        field.action = #selector(commitName)
        field.cell?.sendsActionOnEndEditing = false // clicking away cancels, it doesn't save
        field.lineBreakMode = .byTruncatingTail
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        switch purpose {
        case let .new(windows):
            field.placeholderString = nextDefaultName
            field.toolTip = WindowPreset(name: "", windows: windows).summary
        case let .rename(id):
            field.stringValue = presets.first { $0.id == id }?.name ?? ""
            field.placeholderString = "Name"
        }
        nameField = field

        let save = NSButton(title: "Save", target: self, action: #selector(commitName))
        save.bezelStyle = .push
        save.keyEquivalent = "\r"
        let row = NSStackView(views: [field, save])
        row.orientation = .horizontal
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 4, right: 4)
        return row
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        cancelNaming()
        return true
    }

    private func permissionNotice() -> NSView {
        let label = NSTextField(wrappingLabelWithString:
            "To save and move windows, turn SpeedDock on under Privacy & Security › Accessibility.")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = PopupLayout.width - 32
        let button = NSButton(title: "Open Settings", target: self, action: #selector(openAccessibilitySettings))
        button.controlSize = .small
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
        return stack
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        popup.close()
    }

    // MARK: Debug

    /// `com.speeddock.debug.presets`: action "save" (name), "restore" (name, only =
    /// bundle ID, missing = display UUIDs to treat as unplugged), "plan" (name, missing: logs
    /// where the windows would go), "delete" (name), "list", "naming" (name field, unfocused).
    private func debugAction(_ action: String, _ info: [AnyHashable: Any]) {
        let name = info["name"] as? String
        switch action {
        case "save":
            presets.insert(WindowPreset(name: name ?? nextDefaultName, windows: WindowAccess.capture()), at: 0)
            WindowPresetStore.save(presets)
            if popup.isOpen { popup.reload() }
        case "restore":
            if let preset = presets.first(where: { $0.name == name }) {
                let missing = (info["missing"] as? String).map { Set($0.split(separator: ",").map(String.init)) } ?? []
                PresetRestorer.restore(preset, onlyBundleID: info["only"] as? String, ignoring: missing)
            }
        case "plan":
            // Logs where each window would go, without moving anything.
            let missing = Set((info["missing"] as? String ?? "").split(separator: ",").map(String.init))
            let displays = WindowAccess.displays().filter { !missing.contains($0.id) }
            debugLog("presets: displays " + displays.map { "\($0.name) [\($0.id)] \($0.frame) visible \($0.visible)" }
                .joined(separator: "; "))
            for window in presets.first(where: { $0.name == name })?.windows ?? [] {
                debugLog("presets: plan “\(window.title)” → \(PresetRestorer.placement(of: window, on: displays).map { "\($0)" } ?? "left alone")")
            }
            return
        case "delete":
            presets.removeAll { $0.name == name }
            WindowPresetStore.save(presets)
            if popup.isOpen { popup.reload() }
        case "naming":
            if !popup.isOpen { popup.open(from: button) }
            startNaming(.new(WindowAccess.capture()), focus: false)
        default:
            break
        }
        for preset in presets {
            debugLog("presets: “\(preset.name)” " + preset.windows.map {
                "\($0.bundleID) “\($0.title)” \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))"
                    + ($0.display.map { " on \($0.name) [\($0.id)] local \($0.window) visible \($0.visible)" } ?? "")
            }.joined(separator: "; "))
        }
    }
}

/// A preset in the popup: its apps' icons, its name and what's in it. Click to put
/// the windows back; hover for delete, right-click for more.
final class PresetRow: HoverRow {
    var onRename: (() -> Void)?
    var onUpdate: (() -> Void)?
    var onDelete: (() -> Void)?
    private let deleteButton = NSButton()

    init(preset: WindowPreset) {
        super.init(title: preset.name, detail: preset.summary, icon: Self.icon(for: preset))
        toolTip = "Put these windows back"
        deleteButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Delete preset")
        deleteButton.isBordered = false
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.isHidden = true
        deleteButton.toolTip = "Delete preset"
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(deleteButton)
        NSLayoutConstraint.activate([
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hoverChanged() { deleteButton.isHidden = !hovering }

    @objc private func deleteClicked() { onDelete?() }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Restore Windows") { [weak self] in self?.onClick?() })
        menu.addItem(ActionMenuItem("Rename…") { [weak self] in self?.onRename?() })
        menu.addItem(ActionMenuItem("Replace with Current Windows") { [weak self] in self?.onUpdate?() })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Delete") { [weak self] in self?.onDelete?() })
        return menu
    }

    /// Up to three app icons stacked diagonally, the front-most app in front.
    private static func icon(for preset: WindowPreset) -> NSImage? {
        let paths = preset.apps.prefix(3).map(\.path)
        guard !paths.isEmpty else { return NSImage(systemSymbolName: ModuleID.windowPresets.symbol, accessibilityDescription: nil) }
        if paths.count == 1 { return SmallIcon.forFile(paths[0]) }
        let step: CGFloat = 5
        let side = 28 - step * CGFloat(paths.count - 1)
        let icons = paths.map { SmallIcon.forFile($0, points: side) }
        let image = NSImage(size: NSSize(width: 28, height: 28))
        image.lockFocus()
        for (index, icon) in icons.enumerated().reversed() {
            let offset = step * CGFloat(index)
            icon.draw(in: NSRect(x: offset, y: offset, width: side, height: side))
        }
        image.unlockFocus()
        return image
    }
}
