import AppKit
import Darwin

// MARK: - Readings

/// CPU and memory figures straight from the kernel (Mach host statistics and two
/// sysctls), the same numbers Activity Monitor shows. Nothing is started, and only
/// the previous CPU counters are kept. A reading takes microseconds.
struct SystemStats {
    struct CPU {
        /// Shares of the time since the previous reading (0–1).
        var user: Double
        var system: Double
        var busy: Double { user + system }
    }

    struct Memory {
        var total: UInt64
        var app: UInt64
        var wired: UInt64
        var compressed: UInt64
        /// Files kept in memory that macOS drops as soon as it needs the room.
        var cached: UInt64
        var swapUsed: UInt64
        var pressure: Pressure
        /// What Activity Monitor calls Memory Used.
        var used: UInt64 { app + wired + compressed }
        var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    /// The kernel's memory pressure, as in Activity Monitor's graph.
    enum Pressure: Int32 {
        case normal = 1, warning = 2, critical = 4

        var title: String {
            switch self {
            case .normal: "Normal"
            case .warning: "High"
            case .critical: "Critical"
            }
        }
    }

    /// One host port for the whole app: every `mach_host_self()` call adds a reference.
    private static let host = mach_host_self()
    private static let pageSize: UInt64 = {
        var size: vm_size_t = 0
        return host_page_size(host, &size) == KERN_SUCCESS ? UInt64(size) : 16384
    }()

    /// The CPU counters at the previous reading: user, system, idle, nice.
    private var previous: [UInt32]?

    /// CPU use since the previous reading; nil on the first.
    mutating func cpu() -> CPU? {
        guard let now = Self.ticks() else { return nil }
        defer { previous = now }
        guard let previous else { return nil }
        let delta = zip(now, previous).map { Double($0 &- $1) } // the counters wrap around
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return CPU(user: (delta[0] + delta[3]) / total, system: delta[1] / total)
    }

    /// Starts measuring CPU use from now.
    mutating func restartCPU() {
        previous = Self.ticks()
    }

    private static func ticks() -> [UInt32]? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride
                                           / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks // CPU_STATE_USER, _SYSTEM, _IDLE, _NICE
        return [ticks.0, ticks.1, ticks.2, ticks.3]
    }

    static func memory() -> Memory? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride
                                           / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let anonymous = UInt64(stats.internal_page_count)
        let purgeable = min(UInt64(stats.purgeable_count), anonymous)

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0
        var level: Int32 = 1
        var levelSize = MemoryLayout<Int32>.size
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &levelSize, nil, 0)

        return Memory(total: ProcessInfo.processInfo.physicalMemory,
                      app: (anonymous - purgeable) * pageSize,
                      wired: UInt64(stats.wire_count) * pageSize,
                      compressed: UInt64(stats.compressor_page_count) * pageSize,
                      cached: (UInt64(stats.external_page_count) + purgeable) * pageSize,
                      swapUsed: swapUsed,
                      pressure: Pressure(rawValue: level) ?? .normal)
    }

    /// The 1, 5 and 15 minute load averages.
    static func load() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }
}

extension SystemStats.CPU {
    var level: WidgetPalette.Level { busy < 0.7 ? .normal : busy < 0.9 ? .high : .critical }
}

extension SystemStats.Memory {
    var level: WidgetPalette.Level {
        switch pressure {
        case .normal: .normal
        case .warning: .high
        case .critical: .critical
        }
    }
}

// MARK: - Widget

/// How busy the processor and memory are. Small: two bars. Medium: two rings.
/// Large: a CPU graph and a memory ring. Click for details, right-click for the
/// size and Activity Monitor.
///
/// Updates every few seconds while it's on screen; the CPU history behind the graph
/// only exists while the widget is loaded.
final class ResourcesWidget: NSObject, PanelModule, NSMenuDelegate {
    static let intervalKey = "resourcesInterval"
    static let defaultInterval = 2
    /// The CPU history the graphs show: two minutes at the default interval.
    static let historyLength = 60

    let view: NSView
    private let face = ResourcesFace()
    private let popup = PopupController()
    private var stats = SystemStats()
    private var ticker: WidgetTicker?
    private var cpu: SystemStats.CPU?
    private var memory: SystemStats.Memory?
    private var history: [Double] = []
    private weak var details: ResourcesDetails?

    private static var interval: TimeInterval {
        TimeInterval(UserDefaults.standard.object(forKey: intervalKey) as? Int ?? defaultInterval)
    }

    override init() {
        view = face
        super.init()
        face.setAccessibilityLabel("CPU and memory")
        face.onClick = { [unowned self] in popup.toggle(from: face) }
        face.menu = NSMenu()
        face.menu?.delegate = self
        popup.buildContent = { [unowned self] in
            let details = ResourcesDetails(target: self, action: #selector(openActivityMonitor))
            self.details = details
            details.update(cpu: cpu, memory: memory, history: history)
            return details
        }
        ticker = WidgetTicker(face: face, interval: Self.interval) { [unowned self] resumed in
            update(resumed: resumed)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(optionsChanged),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.resources))
        DebugHooks.shared.register("resourcesWidget", face)
    }

    func shutDown(_ reason: UnloadReason) {
        ticker?.stop()
        popup.close()
    }

    @objc private func optionsChanged() {
        ticker?.interval = Self.interval
    }

    /// Takes a reading and shows it. Back in view, CPU use is measured over the next
    /// half second rather than over all the time the widget was out of view.
    private func update(resumed: Bool) {
        memory = SystemStats.memory()
        if resumed {
            stats.restartCPU()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.update(resumed: false) }
        } else if let reading = stats.cpu() {
            cpu = reading
            history.append(reading.busy)
            if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }
        }
        face.show(cpu: cpu, memory: memory, history: history)
        details?.update(cpu: cpu, memory: memory, history: history)
        let summary = summary
        if face.toolTip != summary.joined(separator: "\n") {
            face.toolTip = summary.joined(separator: "\n")
            face.setAccessibilityValue(summary.joined(separator: ", "))
        }
    }

    private var summary: [String] {
        [cpu.map { "CPU \(percent($0.busy))" } ?? "CPU",
         memory.map { "Memory \(bytes($0.used)) of \(bytes($0.total))" } ?? "Memory"]
    }

    @objc private func openActivityMonitor() {
        popup.close()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        for line in summary {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Open Activity Monitor") { [unowned self] in openActivityMonitor() })
        menu.addItem(ModuleSize.menuItem(for: .resources))
        menu.addItem(optionsMenuItem(for: .resources))
    }

    static func makeOptionsView() -> NSView {
        OptionsUI.group([
            OptionsUI.row("Update every", detail: "Nothing is measured while it's out of view.",
                          OptionsUI.choice(intervalKey, [1, 2, 5, 10].map { ("\($0) s", "\($0)") },
                                           default: "\(defaultInterval)", module: .resources, asInt: true)),
        ])
    }
}

private func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

/// "24.5 GB", "48 GB", "43 MB" (in the user's own number format).
private func bytes(_ count: UInt64) -> String {
    let gigabytes = Double(count) / 1_073_741_824
    if gigabytes < 1 {
        return (Double(count) / 1_048_576).formatted(.number.precision(.fractionLength(0))) + " MB"
    }
    let whole = gigabytes >= 100 || abs(gigabytes - gigabytes.rounded()) < 0.05
    return gigabytes.formatted(.number.precision(.fractionLength(whole ? 0 : 1))) + " GB"
}

// MARK: - Face

/// The widget in the panel.
final class ResourcesFace: WidgetView {
    private var cpu: SystemStats.CPU?
    private var memory: SystemStats.Memory?
    private var history: [Double] = []

    /// Redraws only when something it shows changed: the whole percentages and their
    /// colours, and at Large the graph.
    func show(cpu: SystemStats.CPU?, memory: SystemStats.Memory?, history: [Double]) {
        let changed = Self.shown(cpu?.busy) != Self.shown(self.cpu?.busy)
            || Self.shown(memory?.fraction) != Self.shown(self.memory?.fraction)
            || cpu?.level != self.cpu?.level || memory?.level != self.memory?.level
            || (size >= 3 && history != self.history)
        self.cpu = cpu
        self.memory = memory
        self.history = history
        if changed { needsDisplay = true }
    }

    private static func shown(_ fraction: Double?) -> Int? { fraction.map { Int(($0 * 100).rounded()) } }

    override func drawContent(in rect: NSRect, palette: WidgetPalette) {
        switch size {
        case 1:
            let half = rect.width / 2
            drawBar(NSRect(x: rect.minX, y: rect.minY, width: half, height: rect.height), caption: "CPU",
                    fraction: cpu?.busy, level: cpu?.level, palette: palette)
            drawBar(NSRect(x: rect.minX + half, y: rect.minY, width: half, height: rect.height), caption: "MEM",
                    fraction: memory?.fraction, level: memory?.level, palette: palette)
        case 2:
            let parts = cells(rect, lengths: [1, 1])
            drawRing(parts[0], caption: "CPU", fraction: cpu?.busy, level: cpu?.level, palette: palette)
            drawRing(parts[1], caption: "MEM", fraction: memory?.fraction, level: memory?.level, palette: palette)
        default:
            let parts = cells(rect, lengths: [2, 1])
            drawGraph(parts[0], palette: palette)
            drawRing(parts[1], caption: "MEM", fraction: memory?.fraction, level: memory?.level, palette: palette)
        }
    }

    /// The number, a bar under it and the caption at the bottom.
    private func drawBar(_ cell: NSRect, caption: String, fraction: Double?, level: WidgetPalette.Level?,
                         palette: WidgetPalette) {
        let captionFont = palette.font(7, weight: .medium)
        WidgetDrawing.text(caption, centeredAt: NSPoint(x: cell.midX, y: cell.minY + 4.5), font: captionFont,
                           color: palette.caption)
        let value = fraction.map { "\(Int(($0 * 100).rounded()))" } ?? "–"
        WidgetDrawing.text(value, centeredAt: NSPoint(x: cell.midX, y: cell.maxY - 5.5),
                           font: palette.font(value.count > 2 ? 8 : 9.5), color: palette.text)
        let barWidth: CGFloat = 6
        let bar = NSRect(x: (cell.midX - barWidth / 2).rounded(), y: cell.minY + 11,
                         width: barWidth, height: max(4, cell.height - 11 - 13))
        WidgetDrawing.bar(bar, fraction: fraction, vertical: true, track: palette.track,
                          fill: palette.fill(level ?? .normal))
    }

    /// A ring with the number inside and the caption under it.
    private func drawRing(_ cell: NSRect, caption: String, fraction: Double?, level: WidgetPalette.Level?,
                          palette: WidgetPalette) {
        let captionHeight: CGFloat = 10
        let lineWidth: CGFloat = palette.bold ? 3.5 : 3
        let diameter = min(cell.width, cell.height - captionHeight - 1)
        let radius = diameter / 2 - lineWidth / 2
        let center = NSPoint(x: cell.midX, y: cell.maxY - diameter / 2)
        WidgetDrawing.ring(center: center, radius: radius, fraction: fraction, width: lineWidth,
                           track: palette.track, fill: palette.fill(level ?? .normal))
        let value = fraction.map { "\(Int(($0 * 100).rounded()))" } ?? "–"
        let size: CGFloat = diameter < 28 ? 8 : 9.5
        WidgetDrawing.text(value, centeredAt: center, font: palette.font(value.count > 2 ? size - 1.5 : size),
                           color: palette.text)
        WidgetDrawing.text(caption, centeredAt: NSPoint(x: cell.midX, y: cell.minY + 4.5),
                           font: palette.font(7, weight: .medium), color: palette.caption)
    }

    /// The recent CPU history, in the same band as a ring beside it, with "CPU" and
    /// the number in the caption row under it.
    private func drawGraph(_ cell: NSRect, palette: WidgetPalette) {
        let caption = NSMutableAttributedString(string: "CPU  ", attributes: [
            .font: palette.font(7, weight: .medium), .foregroundColor: palette.caption,
        ])
        caption.append(NSAttributedString(string: cpu.map { percent($0.busy) } ?? "–", attributes: [
            .font: palette.font(8), .foregroundColor: palette.text,
        ]))
        let size = caption.size()
        caption.draw(at: NSPoint(x: cell.midX - size.width / 2, y: cell.minY + 4.5 - size.height / 2))

        let area = NSRect(x: cell.minX + 2, y: cell.minY + 11, width: cell.width - 4, height: cell.height - 11)
        let background = NSBezierPath(roundedRect: area, xRadius: 6, yRadius: 6)
        palette.track.withAlphaComponent(palette.track.alphaComponent * 0.5).setFill()
        background.fill()
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        // As many recent readings as fit about 2 pt apart: fewer in a narrow column.
        let capacity = min(ResourcesWidget.historyLength, max(10, Int(area.width / 1.8)))
        WidgetDrawing.graph(area.insetBy(dx: 0, dy: 2), values: history, capacity: capacity,
                            line: palette.fill(cpu?.level ?? .normal))
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Details

/// The popup: CPU use with its recent history and the load, memory with what it's
/// used for, the pressure and swap.
final class ResourcesDetails: NSStackView {
    private let cpuValue = ResourcesDetails.valueLabel()
    private let cpuGraph = HistoryGraph()
    private let cpuSplit = ResourcesDetails.detailLabel()
    private let cpuLoad = ResourcesDetails.detailLabel()
    private let memoryValue = ResourcesDetails.valueLabel()
    private let memoryBar = SegmentBar()
    private let legend: [NSTextField] = (0..<4).map { _ in ResourcesDetails.detailLabel() }
    private let memoryStatus = ResourcesDetails.detailLabel()

    private static let segments: [(title: String, color: NSColor)] = [
        ("App", .systemBlue), ("Wired", .systemOrange), ("Compressed", .systemPurple), ("Cached", .systemGray),
    ]

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        let container = PopupLayout.container()
        PopupLayout.header("CPU & Memory", action: ("Activity Monitor", target, action), in: container)
        container.setCustomSpacing(10, after: container.arrangedSubviews[0])

        let cpu = Self.block([Self.titleRow("CPU", cpuValue), cpuGraph, cpuSplit, cpuLoad])
        PopupLayout.addFullWidth(cpu, to: container)
        container.setCustomSpacing(16, after: cpu)

        let grid = NSGridView(views: [[legend[0], legend[1]], [legend[2], legend[3]]])
        grid.rowSpacing = 2
        grid.columnSpacing = 18
        let memory = Self.block([Self.titleRow("Memory", memoryValue), memoryBar, grid, memoryStatus])
        PopupLayout.addFullWidth(memory, to: container)

        orientation = .vertical
        addArrangedSubview(container)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(cpu: SystemStats.CPU?, memory: SystemStats.Memory?, history: [Double]) {
        cpuValue.stringValue = cpu.map { percent($0.busy) } ?? "–"
        cpuGraph.values = history
        cpuGraph.color = WidgetPalette.panel.fill(cpu?.level ?? .normal)
        if let cpu {
            cpuSplit.stringValue = "User \(percent(cpu.user)) · System \(percent(cpu.system)) · Idle \(percent(1 - cpu.busy))"
        } else {
            cpuSplit.stringValue = "Measuring…"
        }
        let load = SystemStats.load().map { String(format: "%.2f", $0) }.joined(separator: ", ")
        let cores = ProcessInfo.processInfo.activeProcessorCount
        cpuLoad.stringValue = load.isEmpty ? "\(cores) cores" : "Load \(load) · \(cores) cores"

        guard let memory else { return }
        memoryValue.stringValue = "\(bytes(memory.used)) of \(bytes(memory.total))"
        let parts = [memory.app, memory.wired, memory.compressed, memory.cached]
        memoryBar.segments = zip(parts, Self.segments).map {
            (Double($0) / Double(max(memory.total, 1)), $1.color)
        }
        for (label, (amount, segment)) in zip(legend, zip(parts, Self.segments)) {
            let text = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: segment.color])
            text.append(NSAttributedString(string: "\(segment.title) \(bytes(amount))",
                                           attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            text.addAttribute(.font, value: NSFont.systemFont(ofSize: 11), range: NSRange(location: 0, length: text.length))
            label.attributedStringValue = text
        }
        let pressureColor: NSColor = switch memory.pressure {
        case .normal: .systemGreen
        case .warning: .systemOrange
        case .critical: .systemRed
        }
        let status = NSMutableAttributedString(string: "Pressure ", attributes: [.foregroundColor: NSColor.secondaryLabelColor])
        status.append(NSAttributedString(string: memory.pressure.title, attributes: [.foregroundColor: pressureColor]))
        status.append(NSAttributedString(string: " · Swap \(bytes(memory.swapUsed)) used",
                                         attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        status.addAttribute(.font, value: NSFont.systemFont(ofSize: 11), range: NSRange(location: 0, length: status.length))
        memoryStatus.attributedStringValue = status
    }

    /// A part of the popup, indented like the header's title.
    private static func block(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        for view in views {
            stack.addArrangedSubview(view)
            if view is HistoryGraph || view is SegmentBar || view is NSStackView {
                view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
            }
        }
        return stack
    }

    private static func titleRow(_ title: String, _ value: NSTextField) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let row = NSStackView(views: [label, NSView(), value])
        row.orientation = .horizontal
        return row
    }

    private static func valueLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "–")
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private static func detailLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        return label
    }
}

extension WidgetPalette {
    /// The usual colours, for drawing in a popup.
    static var panel: WidgetPalette { WidgetPalette(text: .labelColor, caption: .secondaryLabelColor,
                                     track: .labelColor.withAlphaComponent(0.1), onPlate: false, bold: false) }
}

/// A larger CPU graph for the popup, on a faint background.
final class HistoryGraph: NSView {
    var values: [Double] = [] { didSet { needsDisplay = true } }
    var color: NSColor = .controlAccentColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 64).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        background.fill()
        // A faint line at 50%.
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSRect(x: bounds.minX + 6, y: bounds.midY.rounded(), width: bounds.width - 12, height: 1).fill()
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        WidgetDrawing.graph(bounds.insetBy(dx: 0, dy: 4), values: values,
                            capacity: ResourcesWidget.historyLength, line: color)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A rounded bar split into coloured parts (shares of the whole).
final class SegmentBar: NSView {
    var segments: [(share: Double, color: NSColor)] = [] { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 10).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        path.fill()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        var x = bounds.minX
        for segment in segments {
            let width = bounds.width * CGFloat(max(segment.share, 0))
            segment.color.setFill()
            NSRect(x: x, y: bounds.minY, width: width, height: bounds.height).fill()
            x += width
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
