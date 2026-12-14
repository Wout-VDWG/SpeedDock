import AppKit

// MARK: - Module

/// Counts the days to a date you pick, or the days since it: "12 days left" before
/// the day, "Today" on it, "40 days ago" after it. The date can have a name
/// ("Holiday"), shown at Large and in the tooltip.
///
/// Click it to pick the date on a calendar; the date and name are options too.
/// Nothing runs on a timer: the count only changes when the day does, and macOS says
/// when that is (at midnight, after a wake, or when the clock or time zone changes).
final class DaysCounterModule: NSObject, PanelModule, NSMenuDelegate, NSTextFieldDelegate {
    /// The date as "2026-12-24", so it stays the same day whatever the time zone.
    static let dateKey = "daysCounterDate"
    static let nameKey = "daysCounterName"

    let view: NSView
    private let face = DaysCounterFace()
    private let popup = PopupController()
    private weak var calendarPicker: NSDatePicker?
    private weak var fieldPicker: NSDatePicker?
    private weak var popupStatus: NSTextField?
    private var observers: [NSObjectProtocol] = []

    override init() {
        view = face
        super.init()
        face.setAccessibilityLabel("Days counter")
        face.onClick = { [unowned self] in popup.toggle(from: face) }
        face.menu = NSMenu()
        face.menu?.delegate = self
        popup.buildContent = { [unowned self] in makePopupContent() }
        popup.keyboardFocus = { [weak self] in self?.calendarPicker }
        // Posted on whatever thread notices the change; handled on the main thread.
        for name: Notification.Name in [.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
                                         NSLocale.currentLocaleDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.daysCounter))
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        DebugHooks.shared.register("daysCounter", face)
        refresh()
    }

    func shutDown(_ reason: UnloadReason) {
        popup.close()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    // MARK: The date

    /// Dates are saved and read in the Gregorian calendar, whatever calendar the Mac
    /// uses, so the saved text always means the same day.
    private static var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    /// The start of the chosen day, or nil before one is chosen.
    static var date: Date? {
        guard let text = UserDefaults.standard.string(forKey: dateKey) else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func setDate(_ date: Date?) {
        if let date {
            let day = gregorian.dateComponents([.year, .month, .day], from: date)
            UserDefaults.standard.set(String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 1, day.day ?? 1),
                                      forKey: dateKey)
        } else {
            UserDefaults.standard.removeObject(forKey: dateKey)
        }
        ModuleOptions.changed(.daysCounter)
    }

    static var name: String {
        (UserDefaults.standard.string(forKey: nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Days from today to `date`: positive before it, 0 on the day, negative after.
    /// Counted in calendar days, so a day with a clock change still counts as one.
    static func days(to date: Date, from now: Date = Date()) -> Int {
        let calendar = Calendar.autoupdatingCurrent
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                       to: calendar.startOfDay(for: date)).day ?? 0
    }

    // MARK: Showing it

    @objc private func refresh() {
        let date = Self.date
        let name = Self.name
        var content = DaysCounterFace.Content()
        if let date {
            content.days = Self.days(to: date)
            // Abbreviations in some languages end in a full stop ("dec."): not on the page.
            content.month = date.formatted(.dateTime.month(.abbreviated)).replacingOccurrences(of: ".", with: "")
                .uppercased()
            content.day = date.formatted(.dateTime.day())
            content.date = date.formatted(.dateTime.day().month(.abbreviated).year()).uppercased()
            content.name = name.uppercased()
        }
        face.content = content

        let status = status
        let tooltip = "\(status.title)\n\(status.detail)"
        if face.toolTip != tooltip {
            face.toolTip = tooltip
            face.setAccessibilityValue("\(status.title), \(status.detail)")
        }
        popupStatus?.stringValue = status.title
        // Keep the popup's pickers in step with a date set elsewhere (the options sheet).
        if let date, calendarPicker?.dateValue != date {
            calendarPicker?.dateValue = date
            fieldPicker?.dateValue = date
        }
    }

    /// Where it stands, for the menu, the tooltip, the popup and VoiceOver.
    private var status: (title: String, detail: String) {
        guard let date = Self.date else { return ("No date chosen", "Click to choose one.") }
        let name = Self.name
        let days = Self.days(to: date)
        let count = "\(abs(days).formatted()) \(abs(days) == 1 ? "day" : "days")"
        let title = switch days {
        case 0: name.isEmpty ? "Today" : "\(name) is today"
        case 1...: name.isEmpty ? "\(count) left" : "\(count) until \(name)"
        default: name.isEmpty ? "\(count) ago" : "\(count) since \(name)"
        }
        return (title, date.formatted(date: .complete, time: .omitted))
    }

    // MARK: Popup

    /// A calendar to pick the day on, a field to type it (quicker for a day years
    /// away), the count, and the name.
    private func makePopupContent() -> NSView {
        let width: CGFloat = 260
        let container = PopupLayout.container(width: width)
        PopupLayout.header(ModuleID.daysCounter.title,
                           action: Self.date == nil ? nil : ("Clear", self, #selector(clear)), in: container)
        let shown = Self.date ?? Date()

        let calendar = CalendarPicker()
        calendar.datePickerStyle = .clockAndCalendar
        calendar.datePickerElements = .yearMonthDay
        calendar.isBezeled = false
        calendar.isBordered = false
        calendar.drawsBackground = false
        calendar.focusRingType = .none // it has the keyboard for arrow keys, but a ring around it is heavy
        calendar.dateValue = shown
        calendar.onDone = { [weak self] in self?.popup.close() }

        let field = NSDatePicker()
        field.datePickerStyle = .textFieldAndStepper
        field.datePickerElements = .yearMonthDay
        field.dateValue = shown

        OptionsUI.bind(calendar) { [weak calendar, weak field] in
            guard let date = calendar?.dateValue else { return }
            field?.dateValue = date
            Self.setDate(date)
        }
        OptionsUI.bind(field) { [weak calendar, weak field] in
            guard let date = field?.dateValue else { return }
            calendar?.dateValue = date
            Self.setDate(date)
        }
        calendarPicker = calendar
        fieldPicker = field

        let pickers = NSStackView(views: [field, calendar])
        pickers.orientation = .vertical
        pickers.alignment = .centerX
        pickers.spacing = 8
        PopupLayout.addFullWidth(pickers, to: container)

        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.alignment = .center
        status.lineBreakMode = .byTruncatingTail
        status.cell?.truncatesLastVisibleLine = true
        popupStatus = status
        PopupLayout.addFullWidth(status, to: container)

        let name = NSTextField(string: Self.name)
        name.placeholderString = "Name (optional)"
        name.delegate = self
        OptionsUI.onTextChange(name) { [weak name] in
            UserDefaults.standard.set(name?.stringValue ?? "", forKey: Self.nameKey)
            ModuleOptions.changed(.daysCounter)
        }
        PopupLayout.addFullWidth(name, to: container)
        container.setCustomSpacing(10, after: pickers)
        container.setCustomSpacing(10, after: status)

        status.stringValue = self.status.title
        return container
    }

    /// Escape or Return in the name field closes the popup.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:))
                || selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        popup.close()
        return true
    }

    @objc private func clear() {
        Self.setDate(nil)
        popup.reload() // without the Clear button
        if let calendarPicker { popup.focus(calendarPicker) }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        menu.autoenablesItems = false
        let status = status
        for line in [status.title, status.detail] {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(Self.date == nil ? "Choose Date…" : "Change Date…") { [unowned self] in
            popup.open(from: face)
        })
        menu.addItem(ActionMenuItem("Clear Date", enabled: Self.date != nil) { Self.setDate(nil) })
        menu.addItem(.separator())
        menu.addItem(ModuleSize.menuItem(for: .daysCounter))
        menu.addItem(optionsMenuItem(for: .daysCounter))
    }

    // MARK: Options

    static func makeOptionsView() -> NSView {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = date ?? Date()
        OptionsUI.bind(picker) { [weak picker] in
            if let date = picker?.dateValue { setDate(date) }
        }
        let name = NSTextField(string: name)
        name.placeholderString = "e.g. Holiday"
        name.widthAnchor.constraint(equalToConstant: 160).isActive = true
        OptionsUI.onTextChange(name) { [weak name] in
            UserDefaults.standard.set(name?.stringValue ?? "", forKey: nameKey)
            ModuleOptions.changed(.daysCounter)
        }
        return OptionsUI.group([
            OptionsUI.row("Date", detail: "Before it, the module counts the days left; after it, the days since.",
                          picker),
            OptionsUI.row("Name", detail: "Shown at Large and in the tooltip.", name),
        ])
    }
}

/// The popup's calendar: Escape or Return closes the popup.
private final class CalendarPicker: NSDatePicker {
    var onDone: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53, 36, 76: onDone?() // Escape, Return, Enter
        default: super.keyDown(with: event)
        }
    }
}

// MARK: - Face

/// The module in the panel. Small: the number of days, with LEFT or AGO under it.
/// Medium: a calendar page with the chosen day, and the count beside it. Large: the
/// page, and the count with what it counts to ("DAYS UNTIL HOLIDAY", or the date with
/// its year when the date has no name).
final class DaysCounterFace: WidgetView {
    struct Content: Equatable {
        /// Days from today to the date: positive before it, 0 on the day, negative
        /// after; nil before a date is chosen.
        var days: Int?
        /// For the calendar page: "DEC" and "24".
        var month = ""
        var day = ""
        /// "24 DEC 2027".
        var date = ""
        /// The date's name in capitals; empty without one.
        var name = ""
    }

    var content = Content() {
        didSet { if content != oldValue { needsDisplay = true } }
    }

    private typealias Line = (text: String, font: NSFont, color: NSColor)

    override func drawContent(in rect: NSRect, palette: WidgetPalette) {
        let accent = palette.onPlate ? NSColor.white : ModuleID.daysCounter.color
        switch size {
        case 1:
            drawCount(rect, size: 1, accent: accent, palette: palette)
        case 2:
            let parts = cells(rect, lengths: [1, 1])
            drawPage(parts[0], accent: accent, palette: palette)
            drawCount(parts[1], size: 2, accent: accent, palette: palette)
        default:
            let parts = cells(rect, lengths: [1, 2])
            drawPage(parts[0], accent: accent, palette: palette)
            drawCount(parts[1], size: 3, accent: accent, palette: palette)
        }
    }

    /// A tear-off calendar page: the month on a band in the module's colour, the day
    /// under it. Before a date is chosen, a calendar with a plus.
    private func drawPage(_ cell: NSRect, accent: NSColor, palette: WidgetPalette) {
        let side = min(cell.width - 6, cell.height - 4, 40)
        guard content.days != nil else {
            WidgetDrawing.symbol("calendar.badge.plus", center: NSPoint(x: cell.midX, y: cell.midY),
                                 pointSize: (side * 0.6).rounded(), bold: palette.bold, color: accent)
            return
        }
        let width = (side * 0.92).rounded()
        let page = NSRect(x: (cell.midX - width / 2).rounded(), y: (cell.midY - side / 2).rounded(),
                          width: width, height: side.rounded())
        let radius = (side * 0.2).rounded()
        let path = NSBezierPath(roundedRect: page, xRadius: radius, yRadius: radius)
        palette.track.setFill()
        path.fill()

        let bandHeight = (side * 0.34).rounded()
        let band = NSRect(x: page.minX, y: page.maxY - bandHeight, width: page.width, height: bandHeight)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        accent.setFill()
        band.fill()
        NSGraphicsContext.restoreGraphicsState()

        // On the Colored style's plate the band is white, so its text takes the plate's colour.
        let monthColor = palette.onPlate ? ModuleID.daysCounter.color : .white
        WidgetDrawing.text(content.month, centeredAt: NSPoint(x: band.midX, y: band.midY),
                           font: WidgetDrawing.fitted(content.month, size: (bandHeight * 0.62).rounded(),
                                                      width: page.width - 4, palette: palette, weight: .bold),
                           color: monthColor)
        let body = NSRect(x: page.minX, y: page.minY, width: page.width, height: page.height - bandHeight)
        WidgetDrawing.text(content.day, centeredAt: NSPoint(x: body.midX, y: body.midY + 0.5),
                           font: WidgetDrawing.fitted(content.day, size: (body.height * 0.66).rounded(),
                                                      width: page.width - 4, palette: palette),
                           color: palette.text)
    }

    /// The count and what it counts, stacked and centred in `cell`.
    private func drawCount(_ cell: NSRect, size: Int, accent: NSColor, palette: WidgetPalette) {
        let width = cell.width - 4
        let captionFont = palette.font(7, weight: .medium)
        let wide = size == 3 && !isColumn

        guard let days = content.days else {
            if size == 1 {
                WidgetDrawing.symbol("calendar.badge.plus", center: NSPoint(x: cell.midX, y: cell.midY),
                                     pointSize: 20, bold: palette.bold, color: accent)
                return
            }
            // The first way of breaking it into lines that fits.
            let options = size == 3
                ? [["CLICK TO CHOOSE A DATE"], ["CLICK TO", "CHOOSE A DATE"], ["CLICK TO", "CHOOSE", "A DATE"]]
                : [["CHOOSE A DATE"], ["CHOOSE", "A DATE"]]
            let font = palette.font(8, weight: .medium)
            let lines = options.first { $0.allSatisfy { $0.size(withAttributes: [.font: font]).width <= width } }
                ?? options[options.count - 1]
            drawLines(lines.map { ($0, font, palette.caption) }, in: cell)
            return
        }

        if days == 0 {
            let today = "TODAY"
            var lines: [Line] = [(today, WidgetDrawing.fitted(today, size: [1: 11, 2: 14][size] ?? 17,
                                                              width: width, palette: palette, weight: .bold), accent)]
            if size > 1 {
                let detail = content.name.isEmpty ? (size == 3 ? content.date : "") : content.name
                lines += captionLines(detail, width: width, maxLines: wide ? 1 : 2, palette: palette)
            }
            drawLines(lines, in: cell)
            return
        }

        let count = abs(days)
        let number = count.formatted()
        let unit = count == 1 ? "DAY" : "DAYS"
        let direction = days > 0 ? "LEFT" : "AGO"
        let relation = days > 0 ? "UNTIL" : "SINCE"
        let numberSize: CGFloat = switch size {
        case 1: 18
        case 2: 20
        default: wide ? 22 : 19
        }
        var lines: [Line] = [(number, WidgetDrawing.fitted(number, size: numberSize, width: width, palette: palette),
                              palette.text)]
        switch size {
        case 1:
            lines.append((direction, captionFont, palette.caption))
        case 2:
            lines.append((WidgetDrawing.first(["\(unit) \(direction)", direction], fitting: width, font: captionFont),
                          captionFont, palette.caption))
        case _ where wide:
            let target = content.name.isEmpty ? content.date : content.name
            let caption = WidgetDrawing.first(["\(unit) \(relation) \(target)", "\(relation) \(target)"],
                                              fitting: width, font: captionFont)
            let fits = caption.size(withAttributes: [.font: captionFont]).width <= width
            lines.append((fits ? caption : Self.truncated("\(relation) \(target)", width: width, font: captionFont),
                          captionFont, palette.caption))
        default:
            // A column: what it counts to on lines of its own.
            lines.append((WidgetDrawing.first(["\(unit) \(direction)", direction], fitting: width, font: captionFont),
                          captionFont, palette.caption))
            let target = content.name.isEmpty ? content.date : content.name
            lines += captionLines(target, width: width, maxLines: 2, palette: palette)
        }
        drawLines(lines, in: cell)
    }

    /// Lines stacked top to bottom, centred in `cell` together.
    private func drawLines(_ lines: [Line], in cell: NSRect) {
        // A line's height includes room under the baseline that digits and capitals
        // don't use: pull the lines a little closer.
        let spacing: CGFloat = -1.5
        let heights = lines.map { $0.text.size(withAttributes: [.font: $0.font]).height }
        var top = cell.midY + (heights.reduce(0, +) + spacing * CGFloat(lines.count - 1)) / 2
        for (line, height) in zip(lines, heights) {
            WidgetDrawing.text(line.text, centeredAt: NSPoint(x: cell.midX, y: top - height / 2),
                               font: line.font, color: line.color)
            top -= height + spacing
        }
    }

    /// A name or date as caption lines. In a narrow column the caption shrinks a
    /// little first, so a word like HOLIDAY fits whole rather than being cut short.
    private func captionLines(_ text: String, width: CGFloat, maxLines: Int, palette: WidgetPalette) -> [Line] {
        let words = text.split(separator: " ").map(String.init)
        let font = [7, 6.5, 6, 5.5].lazy.map { palette.font($0, weight: .medium) }.first { font in
            words.allSatisfy { $0.size(withAttributes: [.font: font]).width <= width }
        } ?? palette.font(5.5, weight: .medium)
        return Self.wrap(text, width: width, font: font, maxLines: maxLines).map { ($0, font, palette.caption) }
    }

    /// `text` broken into lines that fit `width`, at most `maxLines`; the last one
    /// cut short with "…" if the rest doesn't fit.
    private static func wrap(_ text: String, width: CGFloat, font: NSFont, maxLines: Int = 3) -> [String] {
        var lines: [String] = []
        var current = ""
        let words = text.split(separator: " ").map(String.init)
        for (index, word) in words.enumerated() {
            let candidate = current.isEmpty ? word : "\(current) \(word)"
            if candidate.size(withAttributes: [.font: font]).width <= width || current.isEmpty {
                current = candidate
                continue
            }
            if lines.count == maxLines - 1 {
                current = words[index...].reduce(current) { "\($0) \($1)" }
                break
            }
            lines.append(current)
            current = word
        }
        if !current.isEmpty { lines.append(current) }
        return lines.map { truncated($0, width: width, font: font) }
    }

    /// `text`, cut short with "…" if it doesn't fit `width`.
    private static func truncated(_ text: String, width: CGFloat, font: NSFont) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        guard text.size(withAttributes: attributes).width > width else { return text }
        var shortened = text
        while !shortened.isEmpty, "\(shortened)…".size(withAttributes: attributes).width > width {
            shortened.removeLast()
        }
        return shortened.trimmingCharacters(in: .whitespaces) + "…"
    }
}
