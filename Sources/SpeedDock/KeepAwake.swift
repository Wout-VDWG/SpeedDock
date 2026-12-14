import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac (and by default the display) from going to sleep, like `caffeinate`.
///
/// Uses a macOS power assertion: nothing runs while it's on, except a 30-second
/// badge refresh when a timer is set. macOS drops the assertion automatically if
/// SpeedDock quits, so the Mac can never get stuck awake. Closing the lid still
/// sleeps the Mac.
///
/// Click toggles it; right-click offers timers and "Allow display to sleep".
@MainActor
final class KeepAwake: NSObject {
    static let allowDisplaySleepKey = "keepAwakeAllowDisplaySleep"
    private static let durations: [(title: String, minutes: Int)] = [
        ("15 Minutes", 15), ("30 Minutes", 30), ("1 Hour", 60), ("2 Hours", 120),
    ]

    private let button: IconButton
    private var assertion: IOPMAssertionID = 0
    private var endDate: Date?
    private var endTimer: Timer?
    private var badgeTimer: Timer?

    var isOn: Bool { assertion != 0 }
    /// Called after it turns on or off.
    var onChange: (() -> Void)?

    private var allowDisplaySleep: Bool {
        get { UserDefaults.standard.bool(forKey: Self.allowDisplaySleepKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.allowDisplaySleepKey) }
    }

    init(button: IconButton) {
        self.button = button
        super.init()
        button.onClick = { [unowned self] in isOn ? turnOff() : turnOn(for: nil) }
        button.menu = NSMenu()
        button.menu?.delegate = self
        updateButton()
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged(_:)),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.keepAwake))
    }

    /// The display-sleep setting changed in Settings: re-create the assertion.
    @objc private func optionsChanged(_ note: Notification) {
        if isOn { turnOn(for: endDate.map { max(1, $0.timeIntervalSinceNow) }) }
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Allow display to sleep", detail: "Keeps the Mac awake but lets the screen turn off.",
                          OptionsUI.toggle(allowDisplaySleepKey, default: false, module: .keepAwake)),
        ])
    }

    // MARK: Switching

    /// `duration` nil means until turned off.
    func turnOn(for duration: TimeInterval?) {
        releaseAssertion()
        // Display sleep prevention also prevents system sleep.
        let type = allowDisplaySleep ? "PreventUserIdleSystemSleep" : "PreventUserIdleDisplaySleep"
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "SpeedDock: Keep awake" as CFString, &id)
        guard result == kIOReturnSuccess else {
            debugLog("keep awake: assertion failed (\(result))")
            return
        }
        assertion = id
        endTimer?.invalidate()
        endTimer = nil
        endDate = duration.map { Date().addingTimeInterval($0) }
        if let endDate {
            let timer = Timer(fire: endDate, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.turnOff() }
            }
            RunLoop.main.add(timer, forMode: .common)
            endTimer = timer
        }
        debugLog("keep awake: on (\(type)), \(duration.map { "\(Int($0))s" } ?? "indefinitely")")
        updateButton()
    }

    func turnOff() {
        releaseAssertion()
        endTimer?.invalidate()
        endTimer = nil
        endDate = nil
        debugLog("keep awake: off")
        updateButton()
    }

    private func releaseAssertion() {
        if assertion != 0 { IOPMAssertionRelease(assertion) }
        assertion = 0
    }

    // MARK: Button

    private func updateButton() {
        defer { onChange?() }
        button.setSymbol(isOn ? "cup.and.saucer.fill" : "cup.and.saucer", accessibilityLabel: "Keep awake")
        button.symbolTint = isOn ? .controlAccentColor : .labelColor
        button.badgeText = remainingText()
        button.toolTip = statusText() + " — right-click for timers"

        // Refresh the remaining time only while a timer runs.
        if endDate != nil, badgeTimer == nil {
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.button.badgeText = self?.remainingText() }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            badgeTimer = timer
        } else if endDate == nil {
            badgeTimer?.invalidate()
            badgeTimer = nil
        }
    }

    /// "45m", "2h", or nil without a timer.
    private func remainingText() -> String? {
        guard let endDate else { return nil }
        let minutes = max(1, Int((endDate.timeIntervalSinceNow / 60).rounded(.up)))
        return minutes < 60 ? "\(minutes)m" : "\(Int((Double(minutes) / 60).rounded()))h"
    }

    private func statusText() -> String {
        guard isOn else { return "Keep awake: off" }
        guard let endDate else { return "Keeping awake until turned off" }
        return "Keeping awake until \(endDate.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: Menu actions

    @objc private func chooseDuration(_ item: NSMenuItem) {
        turnOn(for: item.tag > 0 ? TimeInterval(item.tag * 60) : nil)
    }

    @objc private func toggleDisplaySleep(_ item: NSMenuItem) {
        allowDisplaySleep.toggle()
        if isOn {
            // Re-create the assertion with the new type, keeping the same end time.
            turnOn(for: endDate.map { max(1, $0.timeIntervalSinceNow) })
        }
    }

    @objc private func turnOffFromMenu(_ item: NSMenuItem) {
        turnOff()
    }
}

extension KeepAwake: NSMenuDelegate {
    /// Built when it opens, so the status line and checkmarks are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: statusText(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let forever = NSMenuItem(title: "Until Turned Off", action: #selector(chooseDuration(_:)), keyEquivalent: "")
        forever.target = self
        forever.tag = 0
        forever.state = isOn && endDate == nil ? .on : .off
        menu.addItem(forever)
        for (title, minutes) in Self.durations {
            let item = NSMenuItem(title: title, action: #selector(chooseDuration(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let display = NSMenuItem(title: "Allow Display to Sleep", action: #selector(toggleDisplaySleep(_:)),
                                 keyEquivalent: "")
        display.target = self
        display.state = allowDisplaySleep ? .on : .off
        menu.addItem(display)

        if isOn {
            menu.addItem(.separator())
            let off = NSMenuItem(title: "Turn Off", action: #selector(turnOffFromMenu(_:)), keyEquivalent: "")
            off.target = self
            menu.addItem(off)
        }
    }
}
