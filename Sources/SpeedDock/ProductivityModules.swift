import AppKit

// MARK: - Day Progress

/// A ring that fills over your workday, with the percentage inside. Click for the
/// time left. Redraws once a minute; nothing else runs.
final class DayProgressModule: NSObject, PanelModule, NSMenuDelegate {
    static let startKey = "dayProgressStart"
    static let endKey = "dayProgressEnd"
    static let weekdaysKey = "dayProgressWeekdaysOnly"
    static let defaultStart = 9 * 60
    static let defaultEnd = 17 * 60

    let view: NSView
    private let button: IconButton
    private var timer: Timer?

    /// Where today stands.
    private enum State {
        case dayOff
        case before(start: Date)
        case during(fraction: Double, end: Date)
        case after
    }

    override init() {
        button = IconButton(symbol: ModuleID.dayProgress.symbol, accessibilityLabel: "Day progress")
        view = button
        super.init()
        button.menu = NSMenu()
        button.menu?.delegate = self
        button.onClick = { [unowned self] in button.popUp(button.menu!) }
        update()

        // On the minute, every minute.
        let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0),
                                             matchingPolicy: .nextTime) ?? Date().addingTimeInterval(60)
        let timer = Timer(fire: next, interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.dayProgress))
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(update),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: PanelPrefs.didChange, object: nil)
    }

    func shutDown(_ reason: UnloadReason) {
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private var state: State {
        let defaults = UserDefaults.standard
        let calendar = Calendar.current
        let now = Date()
        if OptionsUI.bool(Self.weekdaysKey, default: true), calendar.isDateInWeekend(now) { return .dayOff }
        let startMinutes = defaults.object(forKey: Self.startKey) as? Int ?? Self.defaultStart
        var endMinutes = defaults.object(forKey: Self.endKey) as? Int ?? Self.defaultEnd
        if endMinutes <= startMinutes { endMinutes += 24 * 60 } // a day that ends after midnight
        let midnight = calendar.startOfDay(for: now)
        let start = midnight.addingTimeInterval(TimeInterval(startMinutes * 60))
        let end = midnight.addingTimeInterval(TimeInterval(endMinutes * 60))
        if now < start { return .before(start: start) }
        if now >= end { return .after }
        return .during(fraction: now.timeIntervalSince(start) / end.timeIntervalSince(start), end: end)
    }

    @objc private func update() {
        let state = state
        let fraction: Double? = switch state {
        case .dayOff: nil
        case .before: 0
        case .during(let fraction, _): fraction
        case .after: 1
        }
        button.setImage(Self.ring(fraction))
        button.toolTip = Self.describe(state).joined(separator: "\n")
        button.setAccessibilityLabel("Day progress: " + Self.describe(state).joined(separator: ", "))
    }

    private static func describe(_ state: State) -> [String] {
        switch state {
        case .dayOff:
            return ["Not a workday"]
        case .before(let start):
            return ["Your workday starts at \(start.formatted(date: .omitted, time: .shortened))"]
        case .during(let fraction, let end):
            let left = Duration.seconds(end.timeIntervalSinceNow.rounded())
                .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
            return ["\(Int(fraction * 100))% of your workday done",
                    "\(left) left · ends at \(end.formatted(date: .omitted, time: .shortened))"]
        case .after:
            return ["Workday done"]
        }
    }

    /// A 28pt ring, filled clockwise from the top, with the percentage inside.
    /// Colours resolve when drawn, so it follows light and dark mode.
    private static func ring(_ fraction: Double?) -> NSImage {
        // White on the Colored style's coloured square; the usual colours otherwise.
        let onColor = PanelPrefs.moduleStyle == .colored
        let size: CGFloat = onColor ? 26 : 30
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = rect.width / 2 - 2.5
            let foreground: NSColor = onColor ? .white : .labelColor
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = 3
            foreground.withAlphaComponent(onColor ? 0.35 : 0.18).setStroke()
            track.stroke()

            if let fraction, fraction > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - 360 * CGFloat(fraction), clockwise: true)
                arc.lineWidth = 3
                arc.lineCapStyle = .round
                (onColor ? NSColor.white : fraction >= 1 ? NSColor.systemGreen : NSColor.controlAccentColor).setStroke()
                arc.stroke()
            }

            let text = fraction.map { $0 >= 1 ? "✓" : "\(Int($0 * 100))" } ?? "–"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: text.count > 2 ? 8 : 9.5, weight: .semibold),
                .foregroundColor: foreground,
            ]
            let size = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - size.height / 2),
                      withAttributes: attributes)
            return true
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for line in Self.describe(state) {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(optionsMenuItem(for: .dayProgress))
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Workday starts", OptionsUI.time(startKey, default: defaultStart, module: .dayProgress)),
            OptionsUI.row("Workday ends", OptionsUI.time(endKey, default: defaultEnd, module: .dayProgress)),
            OptionsUI.row("Weekdays only", detail: "On weekends the ring stays empty.",
                          OptionsUI.toggle(weekdaysKey, default: true, module: .dayProgress)),
        ])
    }
}

// MARK: - Shortcuts

/// Runs the Shortcuts you choose in its options: with one, a click runs it; with
/// more, a click shows them in a menu.
final class ShortcutsModule: NSObject, PanelModule, NSMenuDelegate {
    static let selectedKey = "shortcutsSelected"
    private static let tool = URL(fileURLWithPath: "/usr/bin/shortcuts")

    let view: NSView
    private let button: IconButton
    private var running = 0 { didSet { button.isActive = running > 0 } }
    private var errorReset: DispatchWorkItem?

    private static var selected: [String] { UserDefaults.standard.stringArray(forKey: selectedKey) ?? [] }

    override init() {
        button = IconButton(symbol: ModuleID.shortcuts.symbol, accessibilityLabel: "Shortcuts")
        view = button
        super.init()
        button.menu = NSMenu()
        button.menu?.delegate = self
        button.onClick = { [unowned self] in clicked() }
        updateTooltip()
        NotificationCenter.default.addObserver(self, selector: #selector(updateTooltip),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.shortcuts))
    }

    func shutDown(_ reason: UnloadReason) { errorReset?.cancel() }

    private func clicked() {
        let chosen = Self.selected
        switch chosen.count {
        case 0: openOptions(for: .shortcuts)
        case 1: run(chosen[0])
        default: button.popUp(button.menu!)
        }
    }

    @objc private func updateTooltip() {
        let chosen = Self.selected
        button.toolTip = switch chosen.count {
        case 0: "Shortcuts — click to choose which to show"
        case 1: "Run “\(chosen[0])”"
        default: "Run a shortcut (\(chosen.count) chosen)"
        }
    }

    private func run(_ name: String) {
        running += 1
        button.badgeText = nil
        let process = Process()
        process.executableURL = Self.tool
        process.arguments = ["run", name]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finished(name, status: status, message: message) }
            }
        }
        do {
            try process.run()
        } catch {
            finished(name, status: -1, message: error.localizedDescription)
        }
    }

    private func finished(_ name: String, status: Int32, message: String) {
        running -= 1
        guard status != 0 else { return }
        // Show the failure on the icon for a while.
        let reason = message.trimmingCharacters(in: .whitespacesAndNewlines)
        button.badgeText = "!"
        button.toolTip = "“\(name)” failed" + (reason.isEmpty ? "" : ": \(reason)")
        speedDockLog.error("Shortcut \(name, privacy: .public) failed (\(status)): \(reason, privacy: .public)")
        errorReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.button.badgeText = nil
            self?.updateTooltip()
        }
        errorReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: reset)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for name in Self.selected {
            menu.addItem(ActionMenuItem(name) { [unowned self] in run(name) })
        }
        if !Self.selected.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ActionMenuItem("Choose Shortcuts…") { openOptions(for: .shortcuts) })
        menu.addItem(ActionMenuItem("Open Shortcuts") {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
        })
    }

    // MARK: Options

    /// A checkbox per shortcut in your library, loaded when the options open.
    static func makeOptionsView() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let loading = NSTextField(labelWithString: "Loading your shortcuts…")
        loading.textColor = .secondaryLabelColor
        stack.addArrangedSubview(loading)

        let document = FlippedView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let box = GroupBox()
        box.addSubview(scroll)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -2),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            box.widthAnchor.constraint(equalToConstant: OptionsUI.width),
            box.heightAnchor.constraint(equalToConstant: 240),
        ])

        loadLibrary { [weak stack, weak loading] names in
            guard let stack else { return }
            loading?.removeFromSuperview()
            if names.isEmpty {
                let empty = NSTextField(labelWithString: "No shortcuts found. Make one in the Shortcuts app.")
                empty.textColor = .secondaryLabelColor
                stack.addArrangedSubview(empty)
            }
            for name in names {
                let checkbox = NSButton(checkboxWithTitle: name, target: nil, action: nil)
                checkbox.state = selected.contains(name) ? .on : .off
                OptionsUI.bind(checkbox) { [weak checkbox] in
                    var chosen = selected.filter { $0 != name }
                    if checkbox?.state == .on {
                        // Keep the library's order.
                        chosen.append(name)
                        chosen.sort { (names.firstIndex(of: $0) ?? 0) < (names.firstIndex(of: $1) ?? 0) }
                    }
                    UserDefaults.standard.set(chosen, forKey: selectedKey)
                    ModuleOptions.changed(.shortcuts)
                }
                stack.addArrangedSubview(checkbox)
            }
        }

        let note = NSTextField(wrappingLabelWithString:
            "Choose the shortcuts to show. With one, a click runs it; with more, a click shows a menu.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = OptionsUI.width
        let all = NSStackView(views: [box, note])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 8
        return all
    }

    /// The names in your Shortcuts library, from the `shortcuts` command.
    private static func loadLibrary(_ completion: @escaping @MainActor ([String]) -> Void) {
        let process = Process()
        process.executableURL = tool
        process.arguments = ["list"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let names = text.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(names) } }
        }
        do { try process.run() } catch { completion([]) }
    }
}

// MARK: - Quick Note

/// A scratchpad in a popup: type, close, and it's still there next time. Saved to
/// a text file in SpeedDock's Application Support folder as you type.
final class QuickNoteModule: NSObject, PanelModule, NSTextViewDelegate {
    static let file: URL = FileShelf.folder.deletingLastPathComponent().appendingPathComponent("QuickNote.txt")

    let view: NSView
    private let button: IconButton
    private let popup = PopupController()
    private weak var textView: NSTextView?
    private var pendingSave: DispatchWorkItem?

    override init() {
        button = IconButton(symbol: ModuleID.quickNote.symbol, accessibilityLabel: "Quick note")
        view = button
        super.init()
        button.toolTip = "Quick note"
        popup.buildContent = { [unowned self] in buildContent() }
        popup.keyboardFocus = { [weak self] in self?.textView }
        popup.onClose = { [weak self] in self?.saveNow() }
        button.onClick = { [unowned self, unowned button] in popup.toggle(from: button) }
        DebugHooks.shared.register("quickNoteButton", button)
    }

    func shutDown(_ reason: UnloadReason) {
        saveNow()
        popup.close()
    }

    private func buildContent() -> NSView {
        let content = PopupLayout.container()
        PopupLayout.header("Quick Note", action: ("Clear", self, #selector(clear)), in: content)

        let textView = NoteTextView()
        textView.string = (try? String(contentsOf: Self.file, encoding: .utf8)) ?? ""
        textView.font = .systemFont(ofSize: 13)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.delegate = self
        textView.onEscape = { [weak self] in self?.popup.close() }
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        self.textView = textView

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = textView
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        PopupLayout.addFullWidth(scroll, to: content)
        return content
    }

    @objc private func clear() {
        textView?.string = ""
        saveNow()
    }

    func textDidChange(_ notification: Notification) {
        pendingSave?.cancel()
        let save = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    private func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let text = textView?.string else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? text.write(to: Self.file, atomically: true, encoding: .utf8)
    }
}

/// Escape closes the note (a text view would otherwise use it for completions).
final class NoteTextView: NSTextView {
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}
