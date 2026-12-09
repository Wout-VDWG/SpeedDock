import AppKit
import ScreenCaptureKit

/// Click to show a round loupe that follows the pointer; click again or press
/// Escape to close it. Needs Screen Recording permission (asked the first time).
final class MagnifierModule: PanelModule {
    static let zoomKey = "magnifierZoom"
    static let sizeKey = "magnifierSize"

    let view: NSView
    private let button: IconButton
    private var loupe: Loupe?

    init() {
        button = IconButton(symbol: ModuleID.magnifier.symbol, accessibilityLabel: "Magnifier")
        view = button
        button.toolTip = "Magnifier — click to show, Escape to close"
        button.onClick = { [unowned self] in loupe == nil ? open() : close() }
        let menu = NSMenu()
        menu.addItem(optionsMenuItem(for: .magnifier))
        button.menu = menu
    }

    /// Stays loaded while the loupe is open.
    var canUnload: Bool { loupe == nil }

    func shutDown(_ reason: UnloadReason) { close() }

    private func open() {
        guard CGPreflightScreenCaptureAccess() else {
            // Shows macOS's request the first time; after that, the setting has to be
            // turned on in System Settings.
            if !CGRequestScreenCaptureAccess() {
                NSWorkspace.shared.open(URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            }
            button.toolTip = "Magnifier needs Screen Recording permission (System Settings › Privacy & Security)"
            return
        }
        let zoom = UserDefaults.standard.object(forKey: Self.zoomKey) as? Int ?? 3
        let size = UserDefaults.standard.object(forKey: Self.sizeKey) as? Int ?? 240
        let loupe = Loupe(zoom: CGFloat(zoom), diameter: CGFloat(size))
        loupe.onClose = { [weak self] in self?.closed() }
        self.loupe = loupe
        button.isActive = true
        button.symbolTint = .controlAccentColor
        loupe.start()
    }

    private func close() { loupe?.stop() }

    private func closed() {
        loupe = nil
        PanelModules.announceIdle()
        button.isActive = false
        button.symbolTint = .labelColor
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Zoom", OptionsUI.choice(zoomKey, [2, 3, 4, 6, 8].map { ("\($0)×", "\($0)") },
                                                   default: "3", module: .magnifier, asInt: true)),
            OptionsUI.row("Size", OptionsUI.choice(sizeKey, [("Small", "160"), ("Medium", "240"), ("Large", "320")],
                                                   default: "240", module: .magnifier, asInt: true)),
        ])
    }
}

/// The loupe: a round window that follows the pointer, filled with a live capture
/// of the small area under it. Only that area is captured (a few hundred pixels, a
/// few hundred KB), and only while the loupe is open.
@MainActor
final class Loupe: NSObject, SCStreamOutput, SCStreamDelegate {
    var onClose: (() -> Void)?

    private let zoom: CGFloat
    private let diameter: CGFloat
    private let window: NSPanel
    private let imageLayer = CALayer()
    private var displayLink: CADisplayLink?
    private var keyMonitors: [Any] = []

    private var content: SCShareableContent?
    private var stream: SCStream?
    private var streamScreen: NSScreen?
    private var region: CGRect = .zero
    private var updatingRegion = false
    private var stopped = false

    init(zoom: CGFloat, diameter: CGFloat) {
        self.zoom = zoom
        self.diameter = diameter
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: diameter, height: diameter),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isReleasedWhenClosed = false

        let view = NSView(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        view.wantsLayer = true
        let root = view.layer!
        root.cornerRadius = diameter / 2
        root.masksToBounds = true
        root.borderWidth = 3
        root.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        root.backgroundColor = NSColor.black.cgColor
        imageLayer.frame = view.bounds
        imageLayer.magnificationFilter = .nearest // crisp pixels
        imageLayer.contentsGravity = .resize
        root.addSublayer(imageLayer)
        // A small crosshair marking the pointer.
        for horizontal in [true, false] {
            let line = CALayer()
            line.backgroundColor = NSColor.systemRed.withAlphaComponent(0.8).cgColor
            line.frame = horizontal
                ? CGRect(x: diameter / 2 - 6, y: diameter / 2 - 0.5, width: 12, height: 1)
                : CGRect(x: diameter / 2 - 0.5, y: diameter / 2 - 6, width: 1, height: 12)
            root.addSublayer(line)
        }
        window.contentView = view
    }

    func start() {
        follow()
        window.orderFrontRegardless()
        let link = window.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link

        // Escape closes it, wherever the keyboard is.
        let escape: (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.stop() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: escape) {
            keyMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            escape(event)
            return event
        }) { keyMonitors.append(local) }

        Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                self?.content = content
                self?.restartStream()
            } catch {
                speedDockLog.error("Magnifier: no screen access: \(error.localizedDescription, privacy: .public)")
                self?.stop()
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        displayLink?.invalidate()
        displayLink = nil
        keyMonitors.forEach(NSEvent.removeMonitor)
        keyMonitors.removeAll()
        window.orderOut(nil)
        if let stream {
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        onClose?()
    }

    // MARK: Following the pointer

    @objc private func frame(_ link: CADisplayLink) {
        follow()
        guard content != nil, let screen = screenUnderPointer() else { return }
        if screen != streamScreen {
            restartStream()
        } else if let stream, !updatingRegion {
            let next = captureRegion(on: screen)
            guard next != region else { return }
            region = next
            updatingRegion = true
            let configuration = configuration(for: screen)
            Task { [weak self] in
                try? await stream.updateConfiguration(configuration)
                self?.updatingRegion = false
            }
        }
    }

    /// Centres the loupe on the pointer.
    private func follow() {
        let mouse = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: mouse.x - diameter / 2, y: mouse.y - diameter / 2))
    }

    private func screenUnderPointer() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    /// The area to capture, in the display's points from its top-left corner,
    /// kept inside the display.
    private func captureRegion(on screen: NSScreen) -> CGRect {
        let mouse = NSEvent.mouseLocation
        let side = (diameter / zoom).rounded()
        let frame = screen.frame
        let x = min(max(mouse.x - frame.minX - side / 2, 0), frame.width - side)
        let y = min(max(frame.maxY - mouse.y - side / 2, 0), frame.height - side)
        return CGRect(x: x.rounded(), y: y.rounded(), width: side, height: side)
    }

    private func configuration(for screen: NSScreen) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = region
        configuration.width = Int(region.width * screen.backingScaleFactor)
        configuration.height = Int(region.height * screen.backingScaleFactor)
        configuration.showsCursor = false
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 3
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        return configuration
    }

    private func restartStream() {
        guard !stopped, let content, let screen = screenUnderPointer(),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { return }
        if let old = stream { Task { try? await old.stopCapture() } }
        streamScreen = screen
        region = captureRegion(on: screen)

        // Leave the loupe itself out of the picture.
        let own = content.windows.filter { $0.windowID == CGWindowID(window.windowNumber) }
        let filter = SCContentFilter(display: display, excludingWindows: own)
        let stream = SCStream(filter: filter, configuration: configuration(for: screen), delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        } catch {
            speedDockLog.error("Magnifier: \(error.localizedDescription, privacy: .public)")
            return stop()
        }
        self.stream = stream
        Task { [weak self] in
            do {
                try await stream.startCapture()
            } catch {
                speedDockLog.error("Magnifier: capture failed: \(error.localizedDescription, privacy: .public)")
                self?.stop()
            }
        }
    }

    // MARK: Frames

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen, let pixels = sampleBuffer.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return }
        nonisolated(unsafe) let frame = surface
        MainActor.assumeIsolated { imageLayer.contents = frame }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.stop() }
        }
    }
}
