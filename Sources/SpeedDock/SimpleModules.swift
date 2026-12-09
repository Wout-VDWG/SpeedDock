import AppKit

/// Opens Settings on a module's options (from a module's right-click menu).
@MainActor
func openOptions(for id: ModuleID) {
    SettingsWindowController.show(pane: .modules)
    SettingsWindowController.showOptions(id)
}

/// A menu item that opens Settings on this module's options.
@MainActor
func optionsMenuItem(for id: ModuleID) -> NSMenuItem {
    ActionMenuItem("Options…") { openOptions(for: id) }
}

// MARK: - Lock Screen

/// Locks the Mac, like ⌃⌘Q.
final class LockScreenModule: PanelModule {
    let view: NSView

    init() {
        let button = IconButton(symbol: ModuleID.lockScreen.symbol, accessibilityLabel: "Lock screen")
        button.toolTip = "Lock screen (⌃⌘Q)"
        button.onClick = { Self.lock() }
        view = button
    }

    func shutDown(_ reason: UnloadReason) {}

    /// macOS's own lock (what ⌃⌘Q and the Apple menu use). It lives in a private
    /// framework, so it's looked up at runtime; if it's ever gone, SpeedDock presses
    /// ⌃⌘Q instead.
    static func lock() {
        typealias LockFunction = @convention(c) () -> Int32
        if let framework = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(framework, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: LockFunction.self)()
            return
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 12, keyDown: down) // 12 = Q
            event?.flags = [.maskCommand, .maskControl]
            event?.post(tap: .cghidEventTap)
        }
    }
}

// MARK: - Stopwatch

/// Click to start and pause; the badge shows the time. Right-click to reset or copy.
/// Keeps running (and keeps its time) across restarts of SpeedDock.
final class StopwatchModule: NSObject, PanelModule, NSMenuDelegate {
    private static let startedKey = "stopwatchStartedAt"
    private static let accumulatedKey = "stopwatchAccumulated"

    let view: NSView
    private let button: IconButton
    private var timer: Timer?
    private var startedAt: Date?
    private var accumulated: TimeInterval

    private var isRunning: Bool { startedAt != nil }
    private var elapsed: TimeInterval { accumulated + (startedAt.map { Date().timeIntervalSince($0) } ?? 0) }

    override init() {
        let defaults = UserDefaults.standard
        startedAt = (defaults.object(forKey: Self.startedKey) as? Double).map(Date.init(timeIntervalSince1970:))
        accumulated = defaults.double(forKey: Self.accumulatedKey)
        button = IconButton(symbol: ModuleID.stopwatch.symbol, accessibilityLabel: "Stopwatch")
        view = button
        super.init()
        button.onClick = { [unowned self] in isRunning ? pause() : start() }
        DebugHooks.shared.stopwatchClick = { [weak self] in self?.button.onClick?() }
        button.menu = NSMenu()
        button.menu?.delegate = self
        update()
    }

    func shutDown(_ reason: UnloadReason) {
        timer?.invalidate()
        timer = nil
    }

    private func start() {
        startedAt = Date()
        save()
    }

    private func pause() {
        accumulated = elapsed
        startedAt = nil
        save()
    }

    private func reset() {
        accumulated = 0
        startedAt = isRunning ? Date() : nil
        timer?.invalidate() // re-aligned to the new start
        timer = nil
        save()
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(startedAt?.timeIntervalSince1970, forKey: Self.startedKey)
        defaults.set(accumulated, forKey: Self.accumulatedKey)
        update()
    }

    /// Shows 0:00 the moment it starts, then ticks as each whole second passes;
    /// nothing runs while paused.
    private func update() {
        let shown = isRunning || elapsed >= 1
        button.setSymbol(isRunning ? "stopwatch.fill" : "stopwatch", accessibilityLabel: "Stopwatch")
        button.symbolTint = isRunning ? .controlAccentColor : .labelColor
        button.badgeText = shown ? Self.short(elapsed) : nil
        if isRunning { debugLog(String(format: "stopwatch: badge %@ at %.3f s", button.badgeText ?? "-", elapsed)) }
        button.toolTip = (isRunning ? "Running: " : shown ? "Paused: " : "Stopwatch — click to start")
            + (shown ? Self.long(elapsed) : "") + " — right-click for more"
        if isRunning, timer == nil {
            // After a pause the time is mid-second: the first tick waits for the next
            // whole second, so the display never lags behind.
            let untilNextSecond = 1 - elapsed.truncatingRemainder(dividingBy: 1) + 0.005
            let timer = Timer(fire: Date().addingTimeInterval(untilNextSecond), interval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !isRunning {
            timer?.invalidate()
            timer = nil
        }
    }

    /// "0:42", "12:05", then "1h05" once past an hour.
    static func short(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        if seconds < 3600 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%dh%02d", seconds / 3600, seconds % 3600 / 60)
    }

    /// "1:05:42"
    static func long(_ time: TimeInterval) -> String {
        let seconds = Int(time)
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let status = NSMenuItem(title: Self.long(elapsed), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(isRunning ? "Pause" : "Start") { [unowned self] in
            isRunning ? pause() : start()
        })
        menu.addItem(ActionMenuItem("Reset", enabled: elapsed >= 1) { [unowned self] in reset() })
        menu.addItem(ActionMenuItem("Copy Time", enabled: elapsed >= 1) { [unowned self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Self.long(elapsed), forType: .string)
        })
    }
}

// MARK: - Color Picker

/// Click, then click anywhere on screen: the colour is copied in the chosen format.
/// Right-click for the last few colours.
final class ColorPickerModule: NSObject, PanelModule, NSMenuDelegate {
    static let formatKey = "colorPickerFormat"
    private static let historyKey = "colorPickerHistory"
    private static let historyLimit = 8

    enum Format: String, CaseIterable {
        case hex, rgb, hsl, swiftUI

        var title: String {
            switch self {
            case .hex: "Hex"
            case .rgb: "CSS rgb()"
            case .hsl: "CSS hsl()"
            case .swiftUI: "SwiftUI"
            }
        }
    }

    let view: NSView
    private let button: IconButton
    private var sampler: NSColorSampler?
    private var tintReset: DispatchWorkItem?

    override init() {
        button = IconButton(symbol: ModuleID.colorPicker.symbol, accessibilityLabel: "Color picker")
        view = button
        super.init()
        button.toolTip = "Pick a colour on screen — right-click for recent colours"
        button.onClick = { [unowned self] in pick() }
        button.menu = NSMenu()
        button.menu?.delegate = self
    }

    /// Stays loaded while you're picking a colour.
    var canUnload: Bool { sampler == nil }

    func shutDown(_ reason: UnloadReason) { tintReset?.cancel() }

    private func pick() {
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { [weak self] color in
            MainActor.assumeIsolated {
                self?.sampler = nil
                if let color { self?.picked(color) }
                PanelModules.announceIdle()
            }
        }
    }

    private func picked(_ picked: NSColor) {
        guard let color = picked.usingColorSpace(.sRGB) else { return }
        copy(color)
        var history = Self.history.filter { $0 != Self.hex(color) }
        history.insert(Self.hex(color), at: 0)
        UserDefaults.standard.set(Array(history.prefix(Self.historyLimit)), forKey: Self.historyKey)

        // Show the colour on the icon for a moment as confirmation.
        button.symbolTint = color
        tintReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.button.symbolTint = .labelColor }
        tintReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reset)
    }

    private func copy(_ color: NSColor) {
        let format = UserDefaults.standard.string(forKey: Self.formatKey).flatMap(Format.init(rawValue:)) ?? .hex
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.text(color, format), forType: .string)
    }

    private static var history: [String] {
        UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    // MARK: Formats

    static func hex(_ color: NSColor) -> String {
        String(format: "#%02X%02X%02X", byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }

    private static func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }

    static func text(_ color: NSColor, _ format: Format) -> String {
        switch format {
        case .hex:
            return hex(color)
        case .rgb:
            return "rgb(\(byte(color.redComponent)), \(byte(color.greenComponent)), \(byte(color.blueComponent)))"
        case .hsl:
            let (h, s, l) = hsl(color)
            return "hsl(\(h), \(s)%, \(l)%)"
        case .swiftUI:
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { String(format: "%.3f", $0) }
            return "Color(red: \(parts[0]), green: \(parts[1]), blue: \(parts[2]))"
        }
    }

    private static func hsl(_ color: NSColor) -> (Int, Int, Int) {
        let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
        let high = max(r, g, b), low = min(r, g, b)
        let lightness = (high + low) / 2
        guard high != low else { return (0, 0, Int((lightness * 100).rounded())) }
        let delta = high - low
        let saturation = lightness > 0.5 ? delta / (2 - high - low) : delta / (high + low)
        var hue: CGFloat
        switch high {
        case r: hue = (g - b) / delta + (g < b ? 6 : 0)
        case g: hue = (b - r) / delta + 2
        default: hue = (r - g) / delta + 4
        }
        hue *= 60
        return (Int(hue.rounded()) % 360, Int((saturation * 100).rounded()), Int((lightness * 100).rounded()))
    }

    // MARK: Menu and options

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let colors = Self.history.compactMap { NSColor(hexString: $0) }
        if colors.isEmpty {
            let empty = NSMenuItem(title: "No colours picked yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        let format = UserDefaults.standard.string(forKey: Self.formatKey).flatMap(Format.init(rawValue:)) ?? .hex
        for color in colors {
            let item = ActionMenuItem(Self.text(color, format)) { [unowned self] in copy(color) }
            item.image = Self.swatch(color)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Pick a Colour") { [unowned self] in pick() })
        menu.addItem(ActionMenuItem("Clear History", enabled: !colors.isEmpty) {
            UserDefaults.standard.removeObject(forKey: Self.historyKey)
        })
        menu.addItem(optionsMenuItem(for: .colorPicker))
    }

    private static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            color.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            path.stroke()
            return true
        }
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Copy as", detail: "How a picked colour is copied, e.g. #3A7BFF.",
                          OptionsUI.choice(formatKey, Format.allCases.map { ($0.title, $0.rawValue) },
                                           default: Format.hex.rawValue, module: .colorPicker)),
        ])
    }
}

extension NSColor {
    /// "#RRGGBB" in sRGB.
    convenience init?(hexString: String) {
        let digits = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
