import AppKit
import IOKit

/// The touch display's on/off switch: System Settings › Accessibility › Touch ›
/// Ignore Touch Gestures, which makes the Mac ignore all touches.
///
/// It's `SidecarTouchInputDisabled` in `com.apple.universalaccess`. macOS protects
/// that domain: only apps with Full Disk Access may change it. Saving it isn't
/// enough either; see `manager` and `restartTouchBlocker()`.
@MainActor
enum TouchScreen {
    nonisolated static let domain = "com.apple.universalaccess"
    nonisolated static let key = "SidecarTouchInputDisabled"
    /// What Settings posts after changing it.
    static let changed = Notification.Name("UniversalAccessDomainSidecarSettingsDidChangeNotification")

    /// A built-in touch display (a digitizer reporting the HID "Touch Screen" usage).
    static let isAvailable: Bool = {
        let matching = ["IOPropertyMatch": ["PrimaryUsagePage": 0x0D, "PrimaryUsage": 0x04]] as CFDictionary
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        defer { if service != 0 { IOObjectRelease(service) } }
        return service != 0
    }()

    static var isDisabled: Bool {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Bool ?? false
    }

    /// Settings' own switch (private, in UniversalAccessCore). Besides saving the
    /// setting it tells the touch system; saving the setting alone does nothing.
    private static let manager: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/UniversalAccess.framework/UniversalAccess", RTLD_LAZY)
        let shared = NSSelectorFromString("sharedInstance")
        guard let type = NSClassFromString("UASidecarTouchDisableManager") as? NSObject.Type,
              type.responds(to: shared) else { return nil }
        return type.perform(shared)?.takeUnretainedValue() as? NSObject
    }()

    /// False when macOS refused the change (no Full Disk Access).
    @discardableResult
    static func setDisabled(_ disabled: Bool) -> Bool {
        guard let manager else {
            debugLog("touch: UASidecarTouchDisableManager not found")
            return false
        }
        manager.setValue(disabled, forKey: "sidecarTouchInputDisabled")
        // The manager doesn't say whether saving worked: check what's saved.
        guard isDisabled == disabled else {
            debugLog("touch: saving \(domain) refused (no Full Disk Access?)")
            return false
        }
        debugLog("touch: \(disabled ? "ignoring touches" : "touch on")")
        if !disabled { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { restartTouchBlocker() } }
        return true
    }

    /// Turning touch off, universalaccessd has AXVisualSupportAgent block touches.
    /// Turning it back on, only System Settings may tell the agent (it refuses other
    /// apps), so the block would stay. Restarting the agent clears it; launchd starts
    /// it again right away.
    private static func restartTouchBlocker() {
        for agent in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.accessibility.AXVisualSupportAgent") {
            debugLog("touch: restarting AXVisualSupportAgent (pid \(agent.processIdentifier))")
            kill(agent.processIdentifier, SIGTERM) // a signal, not a quit event: no Automation prompt
        }
    }

    static func openTouchSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")!)
    }
}

/// Click to turn the touch display on or off. Right-click for more.
final class TouchScreenModule: NSObject, PanelModule, NSMenuDelegate {
    let view: NSView
    private let button: IconButton
    private let watched = UserDefaults(suiteName: TouchScreen.domain)

    override init() {
        button = IconButton(symbol: ModuleID.touchScreen.symbol, accessibilityLabel: "Touch screen")
        view = button
        super.init()
        button.onClick = { [unowned self] in toggle() }
        button.menu = NSMenu()
        button.menu?.delegate = self
        // Changes from Settings (or another app).
        watched?.addObserver(self, forKeyPath: TouchScreen.key, context: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(update),
                                                            name: TouchScreen.changed, object: nil)
        DebugHooks.shared.register("touchScreenButton", button)
        DebugHooks.shared.touchScreenClick = { [weak self] in self?.button.onClick?() }
        update()
    }

    func shutDown(_ reason: UnloadReason) {
        watched?.removeObserver(self, forKeyPath: TouchScreen.key)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in self?.update() }
    }

    private func toggle() {
        guard TouchScreen.isAvailable else { return }
        if !TouchScreen.setDisabled(!TouchScreen.isDisabled) { ModulePermissions.request(for: .touchScreen) }
        update()
    }

    @objc private func update() {
        let disabled = TouchScreen.isDisabled
        let state = !TouchScreen.isAvailable ? "not available on this Mac" : disabled ? "off" : "on"
        button.setSymbol(disabled ? "hand.raised.slash" : ModuleID.touchScreen.symbol,
                         accessibilityLabel: "Touch screen")
        button.symbolTint = TouchScreen.isAvailable ? .labelColor : .tertiaryLabelColor
        button.setAccessibilityValue(state)
        button.toolTip = "Touch screen: \(state)" + (TouchScreen.isAvailable ? " — click to turn \(disabled ? "on" : "off")" : "")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        update()
        menu.removeAllItems()
        menu.autoenablesItems = false
        let disabled = TouchScreen.isDisabled
        let status = NSMenuItem(title: disabled ? "Touch Is Off" : "Touch Is On", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(disabled ? "Turn Touch On" : "Turn Touch Off", enabled: TouchScreen.isAvailable) {
            [weak self] in self?.toggle()
        })
        menu.addItem(ActionMenuItem("Touch Settings…") { TouchScreen.openTouchSettings() })
    }
}
