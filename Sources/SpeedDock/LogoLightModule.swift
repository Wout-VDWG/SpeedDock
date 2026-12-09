import AppKit
import IOKit

// MARK: - Hardware

/// The glowing Apple logo on the lid of the OLED MacBook Pro (PROLED XDR display).
///
/// macOS has no setting for it. This follows how LogoLight (github.com/jaxmef/LogoLight,
/// MIT) drives it, through private interfaces that a macOS update may change:
/// - CoreBrightness's `LEBacklightMode`: 2 = macOS drives the logo (it follows the
///   display and turns off with it), 0 = hands off, so the logo stays dark. macOS
///   keeps this across restarts.
/// - For a fixed brightness, the logo's own PWM channel (`bklb-backlight`), written
///   with the same properties CoreBrightness uses, while the mode is 0.
///
/// Every call can block for a moment, so they all run on `queue`.
final class LogoHardware: @unchecked Sendable {
    static let shared = LogoHardware()
    let queue = DispatchQueue(label: "com.speeddock.logo")

    /// The most macOS itself drives the logo at (~1000 nits), and the dimmest glow you
    /// can see (0.5 % looks off on this Mac; 1 % is a faint glow).
    private static let maxDuty = 77.0
    private static let minDuty = 1.0
    private static let hertz: Int64 = 25_000
    /// 24 MHz ticks per 25 kHz period.
    private static let periodTicks = 960

    private typealias GetFn = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
    private typealias SetFn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Bool
    private let getSelector = NSSelectorFromString("copyPropertyForKey:")
    private let setSelector = NSSelectorFromString("setProperty:forKey:")
    private var client: NSObject?
    private var get: GetFn?
    private var set: SetFn?
    private var pwm: io_service_t = 0

    /// False on Macs without the logo light (or if macOS changed how it works).
    private(set) var isAvailable = false

    private init() {
        queue.sync { connect() }
    }

    private func connect() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let type = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else { return }
        let client = type.init()
        guard client.responds(to: getSelector), client.responds(to: setSelector) else { return }
        self.client = client
        get = unsafeBitCast(client.method(for: getSelector), to: GetFn.self)
        set = unsafeBitCast(client.method(for: setSelector), to: SetFn.self)

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMPWMDevice"), &iterator)
                == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(service, &name)
            if pwm == 0, String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) == "bklb-backlight" { pwm = service } else { IOObjectRelease(service) }
        }
        // Only when everything looks like the Mac this was made for.
        isAvailable = pwm != 0 && [0, 1, 2].contains(mode ?? -1) && pwmState() != nil
    }

    // MARK: Mode

    /// `LEBacklightMode`.
    var mode: Int? {
        guard let client, let get else { return nil }
        return (get(client, getSelector, "LEBacklightMode" as NSString)?.takeRetainedValue() as? NSNumber)?.intValue
    }

    @discardableResult
    private func setMode(_ mode: Int) -> Bool {
        guard let client, let set else { return false }
        return set(client, setSelector, NSNumber(value: mode), "LEBacklightMode" as NSString)
    }

    // MARK: PWM

    struct PWMState {
        var enabled: Bool
        var high: Int
        var low: Int
        var duty: Double { high + low > 0 ? 100 * Double(high) / Double(high + low) : 0 }
    }

    func pwmState() -> PWMState? {
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(pwm, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        guard pwm != 0, let enabled = property("enabled") as? Bool,
              let high = (property("high-period") as? NSNumber)?.intValue,
              let low = (property("low-period") as? NSNumber)?.intValue else { return nil }
        return PWMState(enabled: enabled, high: high, low: low)
    }

    @discardableResult
    private func write(_ properties: [String: Any]) -> Bool {
        IORegistryEntrySetCFProperties(pwm, properties as CFDictionary) == KERN_SUCCESS
    }

    /// The LED driver needs this pulse after its channel was off (values from
    /// CoreBrightness): one 80 µs period at 12.5 kHz / 65 %, then 1 % at 25 kHz.
    private func wake() {
        func step(_ duty: Int64, _ hertz: Int64, _ interval: Int64) -> [String: Any] {
            ["duty cycle": NSNumber(value: duty), "frequency": NSNumber(value: hertz), "interval": NSNumber(value: interval)]
        }
        write(["hertz_millisecs": [step(2_791_728_742, 12_500, 79_999), NSNumber(value: 0),
                                   step(42_949_672, 25_000, 3_600_000_000_000), NSNumber(value: 0)] as [Any],
               "repeat": kCFBooleanFalse as Any])
    }

    // MARK: Brightness (0–100 %)

    /// 0 % is the dimmest glow, 100 % the brightest macOS itself uses. Quadratic, so
    /// equal steps look about equal.
    static func duty(forPercent percent: Double) -> Double {
        let lowest = (minDuty / maxDuty).squareRoot()
        let level = lowest + (1 - lowest) * min(max(percent, 0), 100) / 100
        return max(minDuty, maxDuty * level * level)
    }

    static func percent(forDuty duty: Double) -> Double {
        let lowest = (minDuty / maxDuty).squareRoot()
        let level = min(max((duty / maxDuty).squareRoot(), 0), 1)
        return min(max((level - lowest) / (1 - lowest), 0), 1) * 100
    }

    /// How bright the logo is now, in the same 0–100 % (nil while it's dark).
    var currentPercent: Double? {
        guard let state = pwmState(), state.enabled, state.high > 0 else { return nil }
        return Self.percent(forDuty: state.duty)
    }

    // MARK: Actions (call on `queue`)

    /// Back to how macOS drives it. Passing through mode 0 makes CoreBrightness wake the LED.
    func useStock() {
        setMode(0)
        Thread.sleep(forTimeInterval: 0.3)
        setMode(2)
    }

    /// Dark, also across restarts, until `useStock()`.
    func turnOff() { setMode(0) }

    /// A fixed brightness. macOS no longer turns the logo off with the display or the
    /// lid in this mode: the module does (`turnOff()`, then this again on wake).
    func setBrightness(percent: Double) {
        if mode != 0 {
            setMode(0)
            // CoreBrightness turns the channel off a moment later; our write must land after it.
            for _ in 0..<20 where pwmState()?.enabled == true { Thread.sleep(forTimeInterval: 0.05) }
        }
        if pwmState()?.enabled != true {
            wake()
            Thread.sleep(forTimeInterval: 0.01)
        }
        let duty = min(max(Self.duty(forPercent: percent), Self.minDuty), Self.maxDuty)
        write(["set-enabled": kCFBooleanTrue as Any,
               "set-hz": NSNumber(value: Self.hertz),
               "set-duty-cycle": NSNumber(value: UInt64((duty / 100 * 4_294_967_296).rounded()))])
    }

    /// Whether the logo still shows `percent` (macOS may have taken it back).
    func isShowing(percent: Double) -> Bool {
        guard mode == 0, let state = pwmState(), state.enabled else { return false }
        let expected = Int((Self.duty(forPercent: percent) / 100 * Double(Self.periodTicks)).rounded())
        return abs(state.high - expected) <= 2
    }

    static var isLidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool ?? false
    }
}

// MARK: - Module

/// Click to turn the logo light off and on again. Right-click for a brightness
/// slider and a way back to how macOS drives it.
final class LogoLightModule: NSObject, PanelModule {
    enum Choice: String {
        /// macOS drives it (follows the display).
        case stock
        case off
        /// A fixed brightness, `percent`.
        case custom
    }

    private static let choiceKey = "logoLightChoice"
    private static let percentKey = "logoLightPercent"
    /// What a click turns the logo back on to: stock or custom.
    private static let lastOnKey = "logoLightLastOn"

    static var choice: Choice {
        get { UserDefaults.standard.string(forKey: choiceKey).flatMap(Choice.init(rawValue:)) ?? .stock }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: choiceKey) }
    }

    static var percent: Double {
        get { UserDefaults.standard.object(forKey: percentKey) as? Double ?? 50 }
        set { UserDefaults.standard.set(min(max(newValue, 0), 100), forKey: percentKey) }
    }

    let view: NSView
    private let button: IconButton
    private let hardware = LogoHardware.shared
    private let popup = PopupController()
    private weak var slider: NSSlider?
    private weak var valueLabel: NSTextField?
    private weak var stockButton: NSButton?
    /// The logo is dark for now because the display slept or the lid closed.
    private var paused = false
    private var lidPort: IONotificationPortRef?
    private var lidNotifier: io_object_t = 0

    override init() {
        button = IconButton(symbol: ModuleID.logoLight.symbol, accessibilityLabel: "Logo light")
        view = button
        super.init()
        button.onClick = { [unowned self] in toggle() }
        button.onRightClick = { [unowned self] in
            guard hardware.isAvailable else { return }
            popup.toggle(from: button)
        }
        popup.buildContent = { [unowned self] in buildPopup() }
        DebugHooks.shared.register("logoLightButton", button)
        DebugHooks.shared.logoLight = { [weak self] choice, percent in
            if let percent { Self.percent = percent }
            self?.choose(choice)
        }
        DebugHooks.shared.logoLightPopup = { [weak self] in
            guard let self else { return }
            popup.toggle(from: button)
        }

        guard hardware.isAvailable else {
            button.symbolTint = .tertiaryLabelColor
            button.toolTip = "Logo light — not available on this Mac"
            return
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(pause), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(pause), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(resume), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(resume), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillQuit),
                                               name: NSApplication.willTerminateNotification, object: nil)
        watchLid()
        apply()
    }

    /// Stays loaded while SpeedDock is driving the logo: off and custom need putting
    /// right after sleep, and custom needs turning off when the lid closes.
    var canUnload: Bool { Self.choice == .stock }

    func shutDown(_ reason: UnloadReason) {
        popup.close()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        if lidNotifier != 0 { IOObjectRelease(lidNotifier); lidNotifier = 0 }
        if let lidPort { IONotificationPortDestroy(lidPort); self.lidPort = nil }
        // Turned off in Settings: nobody could see or change the logo any more.
        if reason == .turnedOff, Self.choice != .stock {
            Self.choice = .stock
            let hardware = hardware
            hardware.queue.async { hardware.useStock() }
        }
    }

    // MARK: Choosing

    private func toggle() {
        guard hardware.isAvailable else { return }
        if Self.choice == .off {
            choose(UserDefaults.standard.string(forKey: Self.lastOnKey).flatMap(Choice.init(rawValue:)) ?? .stock)
        } else {
            choose(.off)
        }
    }

    private func choose(_ choice: Choice) {
        let wasIdle = canUnload
        if choice != .off { UserDefaults.standard.set(choice.rawValue, forKey: Self.lastOnKey) }
        Self.choice = choice
        apply()
        if canUnload, !wasIdle { PanelModules.announceIdle() }
    }

    /// Puts the hardware in the chosen state (dark while paused for custom).
    private func apply() {
        update()
        let choice = Self.choice, percent = Self.percent
        let dark = paused || LogoHardware.isLidClosed
        let hardware = hardware
        hardware.queue.async {
            switch choice {
            case .stock: if hardware.mode != 2 { hardware.useStock() }
            case .off: if hardware.mode != 0 || hardware.pwmState()?.enabled == true { hardware.turnOff() }
            case .custom:
                if dark { hardware.turnOff() } else if !hardware.isShowing(percent: percent) {
                    hardware.setBrightness(percent: percent)
                }
            }
            debugLog("logo: \(choice.rawValue)\(choice == .custom ? " \(Int(percent))%" : "")\(dark ? " (dark)" : ""), mode \(hardware.mode ?? -1), pwm \(hardware.pwmState().map { "\($0.enabled) \($0.high)/\($0.low)" } ?? "-")")
        }
    }

    @objc private func pause() {
        paused = true
        if Self.choice == .custom { apply() }
    }

    /// After sleep, macOS may have taken the logo back; put it right again once the
    /// display is up.
    @objc private func resume() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            paused = false
            apply()
        }
    }

    /// Custom brightness needs SpeedDock running (it turns the logo off with the
    /// lid), so hand it back to macOS when SpeedDock quits. Off stays off.
    @objc private func appWillQuit() {
        guard Self.choice == .custom else { return }
        let hardware = hardware
        hardware.queue.sync { hardware.useStock() }
    }

    /// The lid closing doesn't put the display to sleep when an external display is
    /// in use, so it's watched on its own.
    private func watchLid() {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        defer { IOObjectRelease(root) }
        IONotificationPortSetDispatchQueue(port, .main)
        lidPort = port
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, _, type, argument in
            guard let refcon, type == 0xE003_4100 else { return } // kIOPMMessageClamshellStateChange
            let closed = UInt(bitPattern: argument) & 1 != 0 // kClamshellStateBit
            let module = Unmanaged<LogoLightModule>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                debugLog("logo: lid \(closed ? "closed" : "opened")")
                closed ? module.pause() : module.resume()
            }
        }, Unmanaged.passUnretained(self).toOpaque(), &lidNotifier)
    }

    // MARK: Look

    private func update() {
        guard hardware.isAvailable else { return }
        let choice = Self.choice
        button.symbolTint = choice == .off ? .tertiaryLabelColor : choice == .custom ? .controlAccentColor : .labelColor
        button.badgeText = choice == .custom ? "\(Int(Self.percent.rounded()))" : nil
        let state = switch choice {
        case .stock: "follows the display (macOS)"
        case .off: "off"
        case .custom: "\(Int(Self.percent.rounded())) %"
        }
        button.toolTip = "Logo light: \(state) — click to turn \(choice == .off ? "on" : "off"), right-click for brightness"
        button.setAccessibilityValue(state)
        slider?.doubleValue = Self.choice == .custom ? Self.percent : slider?.doubleValue ?? Self.percent
        valueLabel?.stringValue = choice == .custom ? "\(Int(Self.percent.rounded())) %" : choice == .off ? "Off" : "Stock"
        stockButton?.state = choice == .stock ? .on : .off
    }

    // MARK: Popup

    private func buildPopup() -> NSView {
        let title = NSTextField(labelWithString: "Logo")
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        value.textColor = .secondaryLabelColor
        valueLabel = value

        let slider = NSSlider(value: Self.percent, minValue: 0, maxValue: 100, target: self, action: #selector(slid(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        slider.controlSize = .regular
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.heightAnchor.constraint(equalToConstant: 150).isActive = true
        slider.setAccessibilityLabel("Logo brightness")
        self.slider = slider
        // In stock mode, start from what macOS shows now, so the first drag doesn't jump.
        if Self.choice == .stock {
            let hardware = hardware
            hardware.queue.async { [weak slider] in
                let current = hardware.currentPercent
                DispatchQueue.main.async { [weak slider] in if let current { slider?.doubleValue = current } }
            }
        }

        let stock = NSButton(title: "Stock", target: self, action: #selector(useStock))
        stock.setButtonType(.pushOnPushOff)
        stock.bezelStyle = .push
        stock.controlSize = .small
        stock.toolTip = "Stock behaviour: macOS follows the display brightness and turns the logo off with it"
        stockButton = stock

        let stack = NSStackView(views: [title, value, slider, stock])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(2, after: title)
        stack.setCustomSpacing(12, after: slider)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: 96).isActive = true
        update()
        return stack
    }

    @objc private func slid(_ sender: NSSlider) {
        Self.percent = sender.doubleValue
        choose(.custom)
    }

    @objc private func useStock() { choose(.stock) }
}
