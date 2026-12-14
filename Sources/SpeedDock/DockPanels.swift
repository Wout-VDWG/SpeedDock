import AppKit
import QuartzCore

/// The two panels that fill the space beside the Dock: left and right of a bottom
/// Dock, above (the "left" panel) and below (the "right" one) a Dock on the side.
///
/// When the Dock hides automatically, the panels slide in and out with it. A panel
/// in use (the pointer on it, one of its popups open, a menu open) stays shown
/// after the Dock has gone, and slides away once it's no longer used.
@MainActor
final class DockPanels: NSObject {
    /// Panels shorter than this are hidden instead of drawn as slivers.
    private static let minLength: CGFloat = 40
    /// How long a panel takes to slide away when it's let go after the Dock hid.
    private static let releaseDuration: TimeInterval = 0.25

    private let left = SidePanel()
    private let right = SidePanel()

    /// Where widgets go: views added here are laid out inside the glass.
    var leftContent: PanelContentView { left.content }
    var rightContent: PanelContentView { right.content }

    /// Called when the Dock has moved to another edge, before the panels follow it.
    var onEdgeChange: ((DockEdge) -> Void)?
    /// Posted then too (Settings names the panels by where they are).
    static let edgeDidChange = Notification.Name("SpeedDockEdgeDidChange")
    private(set) var edge = DockEdge.bottom

    /// The layout the panels currently show (mid-animation while animating).
    private var shown: DockLayout?
    /// Where they're heading.
    private var target: DockLayout?

    private var displayLink: CADisplayLink?
    private var animationFrom: CGRect = .zero
    private var animationStart: CFTimeInterval = 0
    private var animationDuration: TimeInterval = 0

    /// How far each panel has slid out of view, and whether it's sliding away on its own.
    private struct Slide {
        var distance: CGFloat = 0
        /// Kept shown (in use) while the Dock hid.
        var held = false
        var releaseFrom: CGFloat?
        var releaseStart: CFTimeInterval = 0
    }
    private var slides: [PanelSide: Slide] = [.left: Slide(), .right: Slide()]
    /// Menus of SpeedDock's that are open (a module's menu or the panels' own).
    private var openMenus = 0

    override init() {
        super.init()
        for panel in [left, right] {
            panel.content.onMouseExit = { [weak self] in self?.refresh() }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshAfterPopup),
                           name: PopupController.didClose, object: nil)
        center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    func update(_ layout: DockLayout?, animation: TimeInterval) {
        guard let layout else {
            stopCatchUp()
            shown = nil
            target = nil
            left.orderOut(nil)
            right.orderOut(nil)
            return
        }
        guard layout != target else { return } // already there, or on the way
        target = layout
        if layout.edge != edge {
            edge = layout.edge
            left.edge = edge
            right.edge = edge
            onEdgeChange?(edge)
            NotificationCenter.default.post(name: Self.edgeDidChange, object: self)
        }

        guard animation > 0, let current = shown, current.screenFrame == layout.screenFrame,
              current.edge == layout.edge else {
            animationDuration = 0
            show(layout)
            return
        }
        animationFrom = current.dockFrame
        animationStart = CACurrentMediaTime()
        animationDuration = animation
        startDisplayLink()
    }

    // MARK: Animation

    private func startDisplayLink() {
        guard displayLink == nil, let screen = left.screen ?? right.screen ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard var layout = target else { stopCatchUp(); return }
        if animationDuration > 0 {
            let t = min(1, (CACurrentMediaTime() - animationStart) / animationDuration)
            layout.dockFrame = Self.interpolate(animationFrom, layout.dockFrame, CGFloat(Self.ease(t)))
            if t >= 1 { animationDuration = 0 }
        }
        show(layout)
        if animationDuration == 0 && !slides.values.contains(where: { $0.releaseFrom != nil }) {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    private func stopCatchUp() {
        animationDuration = 0
        for side in [PanelSide.left, .right] { slides[side]?.releaseFrom = nil }
        displayLink?.invalidate()
        displayLink = nil
    }

    private static func ease(_ t: Double) -> Double { t * t * (3 - 2 * t) } // ease in-out, like the Dock

    private static func interpolate(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t,
               y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t,
               height: a.height + (b.height - a.height) * t)
    }

    // MARK: Layout

    private func show(_ layout: DockLayout) {
        shown = layout
        let rest = Self.restingFrames(layout)
        place(left, .left, in: rest.left, layout: layout, on: leftOn)
        place(right, .right, in: rest.right, layout: layout, on: rightOn)
    }

    /// Where the panels go while the Dock is shown. The Dock's own distance from the
    /// screen edge is the spacing around the panels, so the three shapes look like
    /// one evenly spaced row (or column).
    private static func restingFrames(_ layout: DockLayout) -> (left: CGRect, right: CGRect) {
        let screen = layout.screenFrame
        let inset = max(layout.gap, 4)
        var dock = layout.dockFrame
        switch layout.edge {
        case .bottom:
            dock.origin.y = screen.minY + layout.gap
            return (CGRect(x: screen.minX + inset, y: dock.minY,
                           width: dock.minX - inset - (screen.minX + inset), height: dock.height),
                    CGRect(x: dock.maxX + inset, y: dock.minY,
                           width: screen.maxX - inset - (dock.maxX + inset), height: dock.height))
        case .left, .right:
            dock.origin.x = layout.edge == .left ? screen.minX + layout.gap : screen.maxX - layout.gap - dock.width
            return (CGRect(x: dock.minX, y: dock.maxY + inset,
                           width: dock.width, height: layout.usableTop - inset - (dock.maxY + inset)),
                    CGRect(x: dock.minX, y: screen.minY + inset,
                           width: dock.width, height: dock.minY - inset - (screen.minY + inset)))
        }
    }

    /// Panels switched off in Settings › Panels stay hidden.
    var leftOn = true { didSet { if leftOn != oldValue { refresh() } } }
    var rightOn = true { didSet { if rightOn != oldValue { refresh() } } }

    private func refresh() {
        if let shown { show(shown) }
    }

    @objc private func refreshAfterPopup() { refresh() }

    @objc private func menuOpened() { openMenus += 1 }

    @objc private func menuClosed() {
        openMenus = max(0, openMenus - 1)
        // The menu may have covered the panel when the pointer left it.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// Debug only: takes both panels off screen for a while, as when the Dock hides,
    /// then puts them back.
    func debugHide(for seconds: TimeInterval) {
        left.orderOut(nil)
        right.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.refresh() }
    }

    /// Re-reads the background from Settings › General.
    func applyBackground() {
        left.applyBackground()
        right.applyBackground()
    }

    private func place(_ panel: SidePanel, _ side: PanelSide, in rest: CGRect, layout: DockLayout, on: Bool) {
        let length = layout.edge.isVertical ? rest.height : rest.width
        guard on, length >= Self.minLength else {
            slides[side] = Slide(distance: layout.slide)
            panel.orderOut(nil)
            return
        }
        let distance = slideDistance(side, panel: panel, layout: layout)
        var frame = rest
        switch layout.edge {
        case .bottom: frame.origin.y -= distance
        case .left: frame.origin.x -= distance
        case .right: frame.origin.x += distance
        }
        let aligned = panel.backingAlignedRect(frame, options: .alignAllEdgesNearest)
        if panel.frame != aligned {
            panel.setFrame(aligned, display: true)
            panel.cornerRadius = min(aligned.width, aligned.height) * 0.35
            // AppKit lays out a window that's off screen only once it's shown.
            if !panel.isVisible {
                panel.layoutIfNeeded()
                debugLog("\(side) panel laid out while hidden: \(aligned) content \(panel.content.frame)")
            }
        }
        // Sized even while out of view, so the modules are laid out (and loaded)
        // before the Dock first slides in, not in the middle of its slide.
        guard distance < layout.thickness + layout.gap else {
            panel.orderOut(nil) // slid out of view with the Dock
            return
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// How far a panel is slid: as far as the Dock, unless it's in use (then it stays
    /// shown) or sliding away after being let go.
    private func slideDistance(_ side: PanelSide, panel: SidePanel, layout: DockLayout) -> CGFloat {
        var slide = slides[side] ?? Slide()
        defer { slides[side] = slide }
        let dock = layout.slide
        if dock <= slide.distance || !panel.isVisible {
            // The Dock is coming back (or the panel isn't up): go with it.
            slide = Slide(distance: dock)
        } else if isInUse(panel) {
            slide = Slide(distance: slide.distance, held: true)
        } else if !slide.held {
            slide.distance = dock // hiding along with the Dock
        } else {
            // Let go after the Dock went: slide away on its own.
            if slide.releaseFrom == nil {
                slide.releaseFrom = slide.distance
                slide.releaseStart = CACurrentMediaTime()
                startDisplayLink()
            }
            let from = slide.releaseFrom ?? 0
            let t = min(1, (CACurrentMediaTime() - slide.releaseStart) / Self.releaseDuration)
            let away = from + (layout.thickness + layout.gap - from) * CGFloat(Self.ease(t))
            slide.distance = min(dock, away)
            if t >= 1 || slide.distance >= dock { slide = Slide(distance: dock) }
        }
        return slide.distance
    }

    /// The pointer is on it, or one of its popups or a menu is open.
    private func isInUse(_ panel: SidePanel) -> Bool {
        openMenus > 0 || PopupController.isOpen(over: panel)
            || panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }
}

/// A borderless, non-activating panel that sits at Dock level on every Space: Liquid
/// Glass (clear, frosted or tinted) or a solid colour, as set in Settings › General.
final class SidePanel: NSPanel {
    private let glass = NSGlassEffectView()
    private let solid = NSView()
    let content = PanelContentView()
    /// The Dock's bright edge, for Dock Glass.
    private let rim = RimView()
    /// The edge the Dock is on; popups open towards the middle of the screen.
    var edge = DockEdge.bottom

    var cornerRadius: CGFloat = 0 {
        didSet {
            glass.cornerRadius = cornerRadius
            solid.layer?.cornerRadius = cornerRadius
            rim.cornerRadius = cornerRadius
            content.makeSolidForPointer(cornerRadius: cornerRadius) // see makeSolidForPointer
        }
    }

    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        // Every Space, but not full-screen ones: the Dock hides there, so do we.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        let menu = PanelMenu.shared.makeMenu()
        glass.menu = menu
        solid.menu = menu
        solid.wantsLayer = true
        solid.layer?.cornerCurve = .continuous
        glass.contentView = content
        contentView = glass
        rim.frame = content.bounds
        rim.autoresizingMask = [.width, .height]
        content.addSubview(rim)
        applyBackground()
    }

    func applyBackground() {
        if ProcessInfo.processInfo.environment["SPEEDDOCK_DEBUG_TINT"] != nil {
            // Solid colour so the panel edges are easy to find in screen recordings.
            glass.tintColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
            return
        }
        let background = PanelPrefs.background
        rim.isHidden = background != .dockGlass
        if background == .solid || background == .none {
            if contentView !== solid {
                glass.contentView = nil
                contentView = solid
                // The glass sized the content with constraints, which went with it;
                // here it follows the solid view's frame instead.
                content.translatesAutoresizingMaskIntoConstraints = true
                content.autoresizingMask = [.width, .height]
                content.frame = solid.bounds
                solid.addSubview(content)
            }
            // Always opaque; the colour's opacity is for Tinted Glass. None draws
            // nothing (the content's 1% fill still catches clicks between buttons).
            solid.layer?.backgroundColor = background == .none
                ? nil : PanelPrefs.color.withAlphaComponent(1).cgColor
        } else {
            if contentView !== glass {
                content.removeFromSuperview()
                glass.contentView = content
                contentView = glass
            }
            glass.style = background == .frostedGlass ? .regular : .clear
            glass.tintColor = background == .tintedGlass ? PanelPrefs.color : nil
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panels' right-click menu.
@MainActor
final class PanelMenu: NSObject {
    static let shared = PanelMenu()

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        addLayoutItems(to: menu)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit SpeedDock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return menu
    }

    @objc private func openSettings() {
        SettingsWindowController.show()
    }

    /// Which layout is showing (once there's more than Default), a submenu to give the
    /// app in front a layout (panels don't take focus, so it's still in front), and a
    /// way to edit the layout showing.
    private func addLayoutItems(to menu: NSMenu) {
        let settings = ModuleSettings.shared
        let active = settings.active
        if !settings.named.isEmpty {
            let showing = NSMenuItem(title: "Showing: \(active.name)", action: nil, keyEquivalent: "")
            showing.isEnabled = false
            menu.addItem(showing)
        }
        if let app = LayoutSwitcher.shared.frontApp, let bundleID = app.bundleIdentifier {
            let name = app.localizedName ?? bundleID
            let current = settings.layoutID(forApp: bundleID) ?? NamedLayout.defaultID
            let submenu = NSMenu()
            for layout in settings.layouts {
                submenu.addItem(ActionMenuItem(layout.name, checked: layout.id == current) {
                    settings.assign(app: bundleID, to: layout.isDefault ? nil : layout.id)
                })
            }
            submenu.addItem(.separator())
            submenu.addItem(ActionMenuItem("New Layout…") {
                SettingsWindowController.showNewLayout(apps: [bundleID])
            })
            let item = NSMenuItem(title: "Layout for \(name)", action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
        menu.addItem(ActionMenuItem("Edit “\(active.name)”…") {
            SettingsWindowController.show(pane: .layout(active.id))
        })
        menu.addItem(.separator())
    }
}

/// The bright hairline the Dock has along its edges: strongest along the top and
/// bottom, following the corners round, and fading out down the sides (a Dock on
/// the left or right is lit the same way: bright at its short top and bottom ends).
/// Measured on the Dock: about 45% white on its outermost pixel, 25% on the next,
/// a trace on the third. Drawn as three one-pixel rings over Clear Glass.
final class RimView: NSView {
    var cornerRadius: CGFloat = 0 { didSet { needsLayout = true } }

    private static let ringOpacities: [Float] = [0.45, 0.25, 0.07]
    private let rings = RimView.ringOpacities.map { _ in CALayer() }
    private let holder = CALayer()
    private let fade = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (ring, opacity) in zip(rings, Self.ringOpacities) {
            ring.borderColor = NSColor.white.cgColor
            ring.opacity = opacity
            ring.cornerCurve = .continuous
            holder.addSublayer(ring)
        }
        // Full strength along the top and bottom, almost gone mid-height.
        fade.colors = [1, 0.45, 0.05, 0.45, 1].map { NSColor.white.withAlphaComponent($0).cgColor }
        holder.mask = fade
        layer?.addSublayer(holder)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the buttons

    override func layout() {
        super.layout()
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.frame = bounds
        fade.frame = bounds
        // Fades over the same 11 pt as on the Dock, however tall the panel is.
        let end = NSNumber(value: Double(min(0.5, 11 / max(bounds.height, 1))))
        fade.locations = [0, end, 0.5, NSNumber(value: 1 - end.doubleValue), 1]
        for (index, ring) in rings.enumerated() {
            let inset = pixel * CGFloat(index)
            ring.frame = bounds.insetBy(dx: inset, dy: inset)
            ring.cornerRadius = max(0, cornerRadius - inset)
            ring.borderWidth = pixel
        }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }
}
