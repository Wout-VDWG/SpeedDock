import AppKit

// MARK: - Phases

/// The parts of a Pomodoro cycle: focus rounds with a short break after each, and a
/// long break instead after every few rounds.
enum PomodoroPhase: String {
    case focus, shortBreak, longBreak

    var title: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Break"
        case .longBreak: "Long break"
        }
    }

    /// For menu items ("Start Long Break").
    var menuTitle: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Break"
        case .longBreak: "Long Break"
        }
    }

    /// Its name on the face, longest first: the face uses the first that fits.
    var captions: [String] {
        switch self {
        case .focus: ["FOCUS"]
        case .shortBreak: ["BREAK"]
        case .longBreak: ["LONG BREAK", "BREAK"]
        }
    }

    var symbol: String {
        switch self {
        case .focus: "brain.head.profile.fill"
        case .shortBreak: "cup.and.saucer.fill"
        case .longBreak: "figure.walk"
        }
    }

    /// Red while you focus, green on a break, blue on the long break.
    var color: NSColor {
        switch self {
        case .focus: .systemRed
        case .shortBreak: .systemGreen
        case .longBreak: .systemBlue
        }
    }

    /// Where its length in minutes is saved, and the length before you change it.
    var key: String {
        switch self {
        case .focus: "pomodoroFocus"
        case .shortBreak: "pomodoroShortBreak"
        case .longBreak: "pomodoroLongBreak"
        }
    }

    var defaultMinutes: Int {
        switch self {
        case .focus: 25
        case .shortBreak: 5
        case .longBreak: 15
        }
    }
}

// MARK: - Module

/// A Pomodoro timer: 25 minutes of focus, a 5-minute break, and a 15-minute break
/// after every fourth round (all four numbers are options).
///
/// Click to start, pause and resume. When a segment's time is up, the module pulses
/// until you click it to start the next one. Right-click to pause, skip or reset.
///
/// Its state is saved, so a running segment keeps going while the module is out of
/// room and across restarts of SpeedDock (time runs on, as on a kitchen timer).
/// A timer only runs while a segment runs and the module is on screen, and only
/// wakes when what it shows changes: every second, or every minute at Small. The
/// pulse is a Core Animation animation, which runs outside the app.
final class PomodoroModule: NSObject, PanelModule, NSMenuDelegate {
    static let roundsKey = "pomodoroRounds"
    static let defaultRounds = 4
    static let minuteRange = 1...120
    static let roundRange = 1...12
    private static let stateKey = "pomodoroState"

    let view: NSView
    private let face = PomodoroFace()
    private var timer: Timer?

    private var phase = PomodoroPhase.focus
    /// The focus round the cycle is at, from 1. A break keeps the number of the
    /// round before it.
    private var round = 1
    /// The segment's length, fixed when it starts (a changed option applies from the
    /// next segment); nil until it starts.
    private var length: TimeInterval?
    /// Time it ran before `startedAt`, across pauses.
    private var elapsedBefore: TimeInterval = 0
    /// Set while it runs.
    private var startedAt: Date?
    /// The last segment's time ran out: the module pulses until the next one starts.
    private var alerting = false

    private var isRunning: Bool { startedAt != nil }
    private var elapsed: TimeInterval { elapsedBefore + (startedAt.map { Date().timeIntervalSince($0) } ?? 0) }
    /// The segment's length, or the one it will have when it starts.
    private var total: TimeInterval { length ?? Self.length(of: phase) }
    private var remaining: TimeInterval { max(total - elapsed, 0) }
    /// Nothing started, nothing waiting: as after Reset.
    private var isAtStart: Bool { phase == .focus && round == 1 && length == nil && !alerting }

    static var rounds: Int {
        let saved = UserDefaults.standard.object(forKey: roundsKey) as? Int ?? defaultRounds
        return min(max(saved, roundRange.lowerBound), roundRange.upperBound)
    }

    static func minutes(_ phase: PomodoroPhase) -> Int {
        let saved = UserDefaults.standard.object(forKey: phase.key) as? Int ?? phase.defaultMinutes
        return min(max(saved, minuteRange.lowerBound), minuteRange.upperBound)
    }

    private static func length(of phase: PomodoroPhase) -> TimeInterval { TimeInterval(minutes(phase) * 60) }

    override init() {
        view = face
        super.init()
        load()
        face.setAccessibilityLabel("Pomodoro")
        face.onClick = { [unowned self] in clicked() }
        face.menu = NSMenu()
        face.menu?.delegate = self
        face.onVisibilityChange = { [unowned self] visible in
            debugLog("pomodoro \(visible ? "in view" : "out of view")")
            face.updatePulse()
            if visible { tick() } else { stopTimer() }
        }
        face.onResize = { [unowned self] in scheduleTick() } // Small ticks less often
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.pomodoro))
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(tick),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        DebugHooks.shared.register("pomodoro", face)
        DebugHooks.shared.pomodoroEndIn = { [weak self] in self?.debugEnd(in: $0) }
        tick()
    }

    /// Turned off, it starts over next time; out of room, it carries on unseen.
    func shutDown(_ reason: UnloadReason) {
        stopTimer()
        face.onVisibilityChange = nil
        face.isAlerting = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if reason == .turnedOff { UserDefaults.standard.removeObject(forKey: Self.stateKey) }
    }

    // MARK: Actions

    private func clicked() {
        settle()
        if isRunning { pause() } else { start() }
    }

    /// Starts the segment, or resumes it.
    private func start() {
        alerting = false
        if length == nil { length = Self.length(of: phase) }
        startedAt = Date()
        changed()
    }

    private func pause() {
        guard let startedAt else { return }
        elapsedBefore += Date().timeIntervalSince(startedAt)
        self.startedAt = nil
        changed()
    }

    /// The phase and round after this segment.
    private var next: (phase: PomodoroPhase, round: Int) {
        switch phase {
        case .focus: (round >= Self.rounds ? .longBreak : .shortBreak, round)
        case .shortBreak: (.focus, round + 1)
        case .longBreak: (.focus, 1)
        }
    }

    /// On to the next segment, which waits for a click. `alert`: its time ran out,
    /// so the module pulses until then.
    private func advance(alert: Bool) {
        (phase, round) = next
        length = nil
        elapsedBefore = 0
        startedAt = nil
        alerting = alert
        debugLog("pomodoro: \(alert ? "time's up, " : "")next is \(phase.rawValue) round \(round)")
        changed()
    }

    /// Back to the first focus round, not started.
    private func reset() {
        phase = .focus
        round = 1
        length = nil
        elapsedBefore = 0
        startedAt = nil
        alerting = false
        changed()
    }

    /// Catches up with the clock: a segment whose time ran out (while the module was
    /// out of view, the Mac slept or SpeedDock wasn't running) moves on.
    private func settle() {
        if isRunning, let length, elapsed >= length { advance(alert: true) }
    }

    @objc private func optionsChanged() { refresh() }

    /// Debug only: makes the segment end in `seconds`, starting it if needed.
    private func debugEnd(in seconds: TimeInterval) {
        alerting = false
        length = total
        elapsedBefore = max(total - seconds, 0)
        startedAt = Date()
        changed()
    }

    // MARK: Showing it

    private func changed() {
        save()
        refresh()
    }

    @objc private func tick() {
        settle()
        refresh()
    }

    private func refresh() {
        let total = total
        let left = remaining
        face.content = PomodoroFace.Content(
            phase: phase,
            state: isRunning ? .running : length == nil ? .ready : .paused,
            remaining: Int(left.rounded(.up)),
            fraction: length == nil ? 0 : 1 - left / total,
            round: round,
            rounds: Self.rounds,
            endsAt: endText)
        face.isAlerting = alerting
        let status = status
        let tooltip = "\(status.title)\n\(status.tooltip)"
        if face.toolTip != tooltip {
            face.toolTip = tooltip
            face.setAccessibilityValue("\(status.title), \(status.tooltip)")
        }
        scheduleTick()
    }

    /// Wakes when what the face shows next changes: the next whole second left, or
    /// the next whole minute at Small (which shows minutes until the last one).
    private func scheduleTick() {
        stopTimer()
        guard isRunning, face.isOnScreen else { return }
        let left = remaining
        let step: TimeInterval = face.size == 1 && left > 60 ? 60 : 1
        let boundary = max((ceil(left / step) - 1) * step, 0)
        let timer = Timer(timeInterval: left - boundary + 0.005, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = step == 60 ? 0.5 : 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Where it stands, for the menu, the tooltip and VoiceOver.
    private var status: (title: String, detail: String, tooltip: String) {
        let rounds = Self.rounds
        let title = "\(phase.title) · round \(min(round, rounds)) of \(rounds)"
        let left = Int(remaining.rounded(.up))
        let minutesLeft = "\((left + 59) / 60) min"
        if alerting {
            let message = phase == .focus ? "Break's over" : "Time for a \(phase.title.lowercased())"
            return (title, message, "\(message). Click to start, right-click for more.")
        }
        if let end = endText {
            return (title, "\(PomodoroFace.clock(left)) left · until \(end)",
                    "\(minutesLeft) left, until \(end). Click to pause, right-click for more.")
        }
        if length != nil {
            return (title, "Paused · \(PomodoroFace.clock(left)) left",
                    "Paused, \(minutesLeft) left. Click to resume, right-click for more.")
        }
        return (title, "\(minutesLeft) · not started",
                "\(minutesLeft). Click to start, right-click for more.")
    }

    /// When the running segment ends ("14:35"), formatted once per run.
    private var endText: String? {
        guard let startedAt, let length else { return nil }
        let end = startedAt.addingTimeInterval(length - elapsedBefore)
        if end != formattedEnd?.date {
            formattedEnd = (end, end.formatted(date: .omitted, time: .shortened))
        }
        return formattedEnd?.text
    }

    private var formattedEnd: (date: Date, text: String)?

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        tick()
        menu.removeAllItems()
        menu.autoenablesItems = false
        let status = status
        for line in [status.title, status.detail] {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let primary = isRunning ? "Pause" : length != nil ? "Resume" : "Start \(phase.menuTitle)"
        menu.addItem(ActionMenuItem(primary) { [unowned self] in isRunning ? pause() : start() })
        menu.addItem(ActionMenuItem("Skip to \(next.phase.menuTitle)") { [unowned self] in advance(alert: false) })
        menu.addItem(ActionMenuItem("Reset", enabled: !isAtStart) { [unowned self] in reset() })
        menu.addItem(.separator())
        menu.addItem(ModuleSize.menuItem(for: .pomodoro))
        menu.addItem(optionsMenuItem(for: .pomodoro))
    }

    // MARK: Saving

    private func save() {
        guard !isAtStart else {
            UserDefaults.standard.removeObject(forKey: Self.stateKey)
            return
        }
        var state: [String: Any] = ["phase": phase.rawValue, "round": round, "elapsed": elapsedBefore,
                                    "alerting": alerting]
        if let length { state["length"] = length }
        if let startedAt { state["startedAt"] = startedAt.timeIntervalSince1970 }
        UserDefaults.standard.set(state, forKey: Self.stateKey)
    }

    private func load() {
        guard let state = UserDefaults.standard.dictionary(forKey: Self.stateKey) else { return }
        phase = (state["phase"] as? String).flatMap(PomodoroPhase.init(rawValue:)) ?? .focus
        round = max(state["round"] as? Int ?? 1, 1)
        length = state["length"] as? Double
        elapsedBefore = state["elapsed"] as? Double ?? 0
        startedAt = (state["startedAt"] as? Double).map(Date.init(timeIntervalSince1970:))
        alerting = state["alerting"] as? Bool ?? false
    }

    // MARK: Options

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Focus", detail: "New lengths apply from the next segment.",
                          OptionsUI.number(PomodoroPhase.focus.key, default: PomodoroPhase.focus.defaultMinutes,
                                           range: minuteRange, unit: "min", module: .pomodoro)),
            OptionsUI.row("Short break",
                          OptionsUI.number(PomodoroPhase.shortBreak.key, default: PomodoroPhase.shortBreak.defaultMinutes,
                                           range: minuteRange, unit: "min", module: .pomodoro)),
            OptionsUI.row("Long break",
                          OptionsUI.number(PomodoroPhase.longBreak.key, default: PomodoroPhase.longBreak.defaultMinutes,
                                           range: minuteRange, unit: "min", module: .pomodoro)),
            OptionsUI.row("Long break after",
                          OptionsUI.number(roundsKey, default: defaultRounds, range: roundRange,
                                           unit: "rounds", module: .pomodoro)),
        ])
    }
}

// MARK: - Face

/// The module in the panel. Small: a ring with the minutes left inside and the
/// rounds as dots under it. Medium: the ring with the phase's symbol, and the time
/// left beside it. Large: the same with room for when the segment ends.
///
/// The ring and the Colored style's plate take the phase's colour: red for focus,
/// green for a break, blue for the long break. A segment that hasn't started shows
/// a play symbol; a paused one is greyed out.
final class PomodoroFace: WidgetView {
    enum State: Equatable { case ready, running, paused }

    struct Content: Equatable {
        var phase = PomodoroPhase.focus
        var state = State.ready
        /// Whole seconds left, rounded up (the length, before it starts).
        var remaining = 0
        /// The share of the segment done.
        var fraction = 0.0
        var round = 1
        var rounds = 4
        /// When it ends ("14:35"), while it runs.
        var endsAt: String?
    }

    var content = Content() {
        didSet {
            guard content != oldValue else { return }
            needsDisplay = true
            if content.phase != oldValue.phase { updatePulse() }
        }
    }

    /// Pulses until the next segment starts.
    var isAlerting = false { didSet { if isAlerting != oldValue { updatePulse() } } }

    var onResize: (() -> Void)?

    /// The Colored style's plate follows the phase.
    override var moduleColor: NSColor? {
        get { content.phase.color }
        set { super.moduleColor = newValue }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        if isAlerting { updatePulse() } // the pulse scales around the middle
        onResize?()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePulse()
    }

    override func styleDidChange() {
        super.styleDidChange()
        updatePulse() // its colour is resolved for light or dark
    }

    // MARK: Pulse

    private static let pulseKey = "pomodoroPulse"

    /// A glow in the phase's colour that swells and fades, with the face growing a
    /// little with it; just the glow, slower, with Reduce Motion on. Core Animation
    /// runs it in the window server at up to 30 frames a second, so the app itself
    /// does nothing while it pulses. Only while the face is on screen.
    func updatePulse() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.pulseKey)
        guard isAlerting, window != nil, isOnScreen else { return }
        var color = CGColor(gray: 0, alpha: 0)
        effectiveAppearance.performAsCurrentDrawingAppearance { color = content.phase.color.cgColor }

        let glow = CABasicAnimation(keyPath: "backgroundColor")
        glow.fromValue = color.copy(alpha: 0.06)
        glow.toValue = color.copy(alpha: 0.5)
        var animations: [CAAnimation] = [glow]
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduceMotion {
            // Scales around the middle, wherever AppKit put the layer's anchor point.
            let bounds = layer.bounds
            let dx = bounds.midX - layer.anchorPoint.x * bounds.width
            let dy = bounds.midY - layer.anchorPoint.y * bounds.height
            var grown = CATransform3DMakeTranslation(dx, dy, 0)
            grown = CATransform3DScale(grown, 1.07, 1.07, 1)
            grown = CATransform3DTranslate(grown, -dx, -dy, 0)
            let grow = CABasicAnimation(keyPath: "transform")
            grow.fromValue = CATransform3DIdentity
            grow.toValue = grown
            animations.append(grow)
        }
        let pulse = CAAnimationGroup()
        pulse.animations = animations
        pulse.duration = reduceMotion ? 1.6 : 0.85
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        layer.add(pulse, forKey: Self.pulseKey)
    }

    // MARK: Drawing

    override func drawContent(in rect: NSRect, palette: WidgetPalette) {
        let accent = palette.onPlate ? NSColor.white : content.phase.color
        switch size {
        case 1:
            drawRing(rect, small: true, accent: accent, palette: palette)
        case 2:
            let parts = cells(rect, lengths: [1, 1])
            let center = drawRing(parts[0], small: false, accent: accent, palette: palette)
            drawInfo(parts[1], ringCenter: center, large: false, palette: palette)
        default:
            let parts = cells(rect, lengths: [1, 2])
            let center = drawRing(parts[0], small: false, accent: accent, palette: palette)
            drawInfo(parts[1], ringCenter: center, large: true, palette: palette)
        }
    }

    /// The ring with the minutes left (Small) or a symbol inside, and the rounds as
    /// dots under it. Returns the ring's middle.
    @discardableResult
    private func drawRing(_ cell: NSRect, small: Bool, accent: NSColor, palette: WidgetPalette) -> NSPoint {
        let dotsHeight: CGFloat = 10
        let lineWidth: CGFloat = palette.bold ? 3.5 : 3
        let diameter = min(cell.width, cell.height - dotsHeight - 1)
        let radius = diameter / 2 - lineWidth / 2
        let center = NSPoint(x: cell.midX, y: cell.maxY - diameter / 2)
        let paused = content.state == .paused
        WidgetDrawing.ring(center: center, radius: radius, fraction: content.state == .ready ? nil : content.fraction,
                           width: lineWidth, track: palette.track, fill: paused ? palette.caption : accent)
        if small, content.state != .ready {
            let text = Self.short(content.remaining)
            WidgetDrawing.text(text, centeredAt: center, font: palette.font(text.count > 2 ? 8 : 9.5),
                               color: paused ? palette.caption : palette.text)
        } else {
            let symbol = switch content.state {
            case .ready: "play.fill"
            case .paused: "pause.fill"
            case .running: content.phase.symbol
            }
            WidgetDrawing.symbol(symbol, center: center, pointSize: (diameter * 0.34).rounded(), bold: palette.bold,
                       color: paused ? palette.caption : accent)
        }
        drawDots(in: cell, y: cell.minY + 4.5, accent: accent, palette: palette)
        return center
    }

    /// A dot per focus round in the cycle: filled when done, a ring for the one
    /// under way.
    private func drawDots(in cell: NSRect, y: CGFloat, accent: NSColor, palette: WidgetPalette) {
        let count = max(content.rounds, 1)
        let round = min(content.round, count)
        let done = content.phase == .focus ? round - 1 : round
        let current = content.phase == .focus && content.state != .ready ? round : nil
        let width = min(cell.width - 4, CGFloat(count) * 7)
        let pitch = width / CGFloat(count)
        let diameter = min(4, pitch * 0.62)
        for index in 1...count {
            let x = cell.midX - width / 2 + pitch * (CGFloat(index) - 0.5)
            let dot = NSRect(x: x - diameter / 2, y: y - diameter / 2, width: diameter, height: diameter)
            if index == current {
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.5, dy: 0.5))
                ring.lineWidth = 1
                accent.setStroke()
                ring.stroke()
            } else {
                (index <= done ? accent : palette.track).setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
        }
    }

    /// The time left, with the phase under it (and at Large, when it ends). Beside
    /// the ring, the time is level with the ring's middle and the phase with the dots.
    private func drawInfo(_ cell: NSRect, ringCenter: NSPoint, large: Bool, palette: WidgetPalette) {
        let paused = content.state == .paused
        let time = Self.clock(content.remaining)
        let timeColor = paused ? palette.caption : palette.text
        let captions = content.phase.captions
        let main = captions[0]
        let detail: [String]
        switch content.state {
        case .running: detail = content.endsAt.map { ["UNTIL \($0.uppercased())", $0.uppercased()] } ?? []
        case .paused: detail = ["PAUSED"]
        case .ready: detail = ["CLICK TO START", "START"]
        }
        let captionFont = palette.font(7, weight: .medium)
        let width = cell.width - 4

        if isColumn {
            // Stacked lines, centred in the cell.
            var lines: [(text: String, font: NSFont, color: NSColor)] = [
                (time, WidgetDrawing.fitted(time, size: large ? 14 : 12, width: width, palette: palette), timeColor),
            ]
            if paused, !large {
                lines.append(("PAUSED", captionFont, palette.caption))
            } else {
                lines.append((WidgetDrawing.first(captions, fitting: width, font: captionFont), captionFont, palette.caption))
            }
            if large, !detail.isEmpty {
                lines.append((WidgetDrawing.first(detail, fitting: width, font: captionFont), captionFont, palette.caption))
            }
            let heights = lines.map { $0.text.size(withAttributes: [.font: $0.font]).height }
            let spacing: CGFloat = 1
            var top = cell.midY + (heights.reduce(0, +) + spacing * CGFloat(lines.count - 1)) / 2
            for (line, height) in zip(lines, heights) {
                WidgetDrawing.text(line.text, centeredAt: NSPoint(x: cell.midX, y: top - height / 2),
                                   font: line.font, color: line.color)
                top -= height + spacing
            }
            return
        }

        let timeFont = WidgetDrawing.fitted(time, size: large ? 19 : 13, width: width, palette: palette)
        WidgetDrawing.text(time, centeredAt: NSPoint(x: cell.midX, y: ringCenter.y), font: timeFont, color: timeColor)
        let caption: String
        if large {
            let combined = detail.map { "\(main) · \($0)" }
            caption = WidgetDrawing.first(combined + [paused ? "PAUSED" : main] + captions.dropFirst(),
                                          fitting: width, font: captionFont)
        } else {
            caption = paused ? "PAUSED" : WidgetDrawing.first(captions, fitting: width, font: captionFont)
        }
        WidgetDrawing.text(caption, centeredAt: NSPoint(x: cell.midX, y: cell.minY + 4.5), font: captionFont,
                           color: palette.caption)
    }

    // MARK: Helpers

    /// "24:59", or "1:05:00" from an hour.
    static func clock(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Small's ring: whole minutes ("25"), then the seconds in the last minute ("0:45").
    static func short(_ seconds: Int) -> String {
        seconds > 60 ? "\((seconds + 59) / 60)" : clock(seconds)
    }
}
