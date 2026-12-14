import AppKit
import ObjectiveC

/// Building blocks for module options. Every control saves to UserDefaults as soon
/// as it changes and posts `ModuleOptions.didChange`, so there's nothing to "apply".
@MainActor
enum OptionsUI {
    static let width: CGFloat = 400

    /// Rows stacked top to bottom, separated by dividers, in a rounded group.
    /// `width` nil lets the group take whatever width it's given.
    static func group(_ rows: [NSView], width: CGFloat? = OptionsUI.width) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                let holder = NSStackView(views: [line])
                holder.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
                stack.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let box = GroupBox()
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        if let width { box.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return box
    }

    /// A label (with an optional explanation under it) and a control on the right.
    /// The explanation uses all the width the control leaves, so it only wraps when
    /// it has to.
    static func row(_ title: String, detail: String? = nil, _ control: NSView,
                    width: CGFloat = OptionsUI.width) -> NSView {
        let insets: CGFloat = 14
        let gap: CGFloat = 16
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        let text = NSStackView(views: [label])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let detail {
            let detailLabel = FittingLabel(wrappingLabelWithString: detail)
            detailLabel.font = .systemFont(ofSize: 11)
            detailLabel.textColor = .secondaryLabelColor
            // A first guess; the label corrects it once it knows the width it got.
            detailLabel.preferredMaxLayoutWidth = width - 2 * insets - gap - control.fittingSize.width
            text.addArrangedSubview(detailLabel)
        }
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [text, control])
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = gap
        row.edgeInsets = NSEdgeInsets(top: 12, left: insets, bottom: 12, right: insets)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        // Centred views don't get the stack's top and bottom insets as hard limits:
        // without these, a row with an explanation is squeezed to 48 pt and its text
        // runs into the edges.
        for view in [text, control] {
            view.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 12).isActive = true
            view.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor, constant: -12).isActive = true
        }
        return row
    }

    /// A label and explanation with a wide control (a text field) on its own line
    /// below, across the row.
    static func stackedRow(_ title: String, detail: String? = nil, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        let stack = NSStackView(views: [label])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        if let detail {
            let detailLabel = NSTextField(wrappingLabelWithString: detail)
            detailLabel.font = .systemFont(ofSize: 11)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.preferredMaxLayoutWidth = width - 28
            stack.addArrangedSubview(detailLabel)
        }
        stack.addArrangedSubview(control)
        stack.setCustomSpacing(8, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        control.widthAnchor.constraint(equalToConstant: width - 28).isActive = true
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
        return stack
    }

    /// A switch bound to a Bool in UserDefaults.
    static func toggle(_ key: String, default value: Bool, module: ModuleID) -> NSSwitch {
        let control = NSSwitch()
        control.controlSize = .regular
        control.state = bool(key, default: value) ? .on : .off
        bind(control) { [weak control] in
            UserDefaults.standard.set(control?.state == .on, forKey: key)
            ModuleOptions.changed(module)
        }
        return control
    }

    /// A pop-up menu bound to a String (or, with `asInt`, an Int) in UserDefaults.
    static func choice(_ key: String, _ items: [(title: String, value: String)], default value: String,
                       module: ModuleID, asInt: Bool = false) -> NSPopUpButton {
        let popup = NSPopUpButton()
        popup.controlSize = .regular
        for item in items {
            popup.addItem(withTitle: item.title)
            popup.lastItem?.representedObject = item.value
        }
        let current = UserDefaults.standard.object(forKey: key).map { "\($0)" } ?? value
        popup.selectItem(at: items.firstIndex { $0.value == current } ?? 0)
        bind(popup) { [weak popup] in
            guard let value = popup?.selectedItem?.representedObject as? String else { return }
            if asInt, let number = Int(value) {
                UserDefaults.standard.set(number, forKey: key)
            } else {
                UserDefaults.standard.set(value, forKey: key)
            }
            ModuleOptions.changed(module)
        }
        return popup
    }

    /// A time of day (hours and minutes) stored as minutes since midnight.
    static func time(_ key: String, default minutes: Int, module: ModuleID) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.controlSize = .regular
        let stored = UserDefaults.standard.object(forKey: key) as? Int ?? minutes
        picker.dateValue = Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(stored * 60))
        bind(picker) { [weak picker] in
            guard let date = picker?.dateValue else { return }
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            UserDefaults.standard.set((parts.hour ?? 0) * 60 + (parts.minute ?? 0), forKey: key)
            ModuleOptions.changed(module)
        }
        return picker
    }

    /// A whole number in `range`, stored as an Int: a small field with a stepper and
    /// a unit after it ("min").
    static func number(_ key: String, default value: Int, range: ClosedRange<Int>, unit: String,
                       module: ModuleID) -> NSView {
        NumberOption(key: key, default: value, range: range, unit: unit, module: module)
    }

    /// Runs `handler` on every edit of a text field (so nothing is lost if the sheet
    /// closes mid-edit).
    static func onTextChange(_ field: NSTextField, _ handler: @escaping () -> Void) {
        let target = ClosureTarget(handler)
        NotificationCenter.default.addObserver(target, selector: #selector(ClosureTarget.run),
                                               name: NSControl.textDidChangeNotification, object: field)
        objc_setAssociatedObject(field, &ClosureTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
    }

    static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    /// Runs `handler` when the control fires. The handler lives as long as the control.
    static func bind(_ control: NSControl, _ handler: @escaping () -> Void) {
        let target = ClosureTarget(handler)
        control.target = target
        control.action = #selector(ClosureTarget.run)
        objc_setAssociatedObject(control, &ClosureTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
    }
}

/// `OptionsUI.number`: saves as you type or step, so nothing is lost if the sheet
/// closes mid-edit. A number out of range waits until it's in range, and snaps into
/// it when you leave the field.
final class NumberOption: NSStackView, NSTextFieldDelegate {
    private let key: String
    private let range: ClosedRange<Int>
    private let module: ModuleID
    private let field = NSTextField()
    private let stepper = NSStepper()

    init(key: String, default value: Int, range: ClosedRange<Int>, unit: String, module: ModuleID) {
        self.key = key
        self.range = range
        self.module = module
        super.init(frame: .zero)
        let stored = (UserDefaults.standard.object(forKey: key) as? Int).map(clamp) ?? value
        field.stringValue = "\(stored)"
        field.alignment = .right
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 44).isActive = true
        stepper.minValue = Double(range.lowerBound)
        stepper.maxValue = Double(range.upperBound)
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.integerValue = stored
        stepper.target = self
        stepper.action = #selector(stepped)
        let label = NSTextField(labelWithString: unit)
        label.textColor = .secondaryLabelColor
        // The same width for every unit, so the fields of a group line up.
        label.widthAnchor.constraint(equalToConstant: 44).isActive = true
        for view in [field, stepper, label] { addArrangedSubview(view) }
        spacing = 2
        setCustomSpacing(6, after: stepper)
        // A stack view ignores content hugging: without these, a row may stretch it
        // and its controls drift away from the row's end.
        setHuggingPriority(.required, for: .horizontal)
        setClippingResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func clamp(_ number: Int) -> Int { min(max(number, range.lowerBound), range.upperBound) }

    private var typed: Int? { Int(field.stringValue.trimmingCharacters(in: .whitespaces)) }

    @objc private func stepped() {
        field.stringValue = "\(stepper.integerValue)"
        save(stepper.integerValue)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let number = typed, range.contains(number) else { return }
        stepper.integerValue = number
        save(number)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let number = clamp(typed ?? stepper.integerValue)
        field.stringValue = "\(number)"
        stepper.integerValue = number
        save(number)
    }

    private func save(_ number: Int) {
        guard UserDefaults.standard.object(forKey: key) as? Int != number else { return }
        UserDefaults.standard.set(number, forKey: key)
        ModuleOptions.changed(module)
    }
}

final class ClosureTarget: NSObject {
    nonisolated(unsafe) static var key = 0
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @MainActor @objc func run() { handler() }
}

/// A module's options in a sheet over the settings window.
@MainActor
enum ModuleOptionsSheet {
    static func present(_ id: ModuleID, over window: NSWindow) {
        guard let options = id.makeOptionsView() else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)

        let icon = SymbolTile(symbol: id.symbol, color: id.color, size: 36)
        let title = NSTextField(labelWithString: id.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let summary = NSTextField(labelWithString: id.summary)
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor
        let titles = NSStackView(views: [title, summary])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        let header = NSStackView(views: [icon, titles])
        header.spacing = 12

        let done = NSButton(title: "Done", target: nil, action: nil)
        done.keyEquivalent = "\r"
        done.controlSize = .large
        OptionsUI.bind(done) { [weak sheet, weak window] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }
        let buttons = NSStackView(views: [NSView(), done])

        let content = NSStackView(views: [header, options, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 18
        content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalToConstant: OptionsUI.width).isActive = true
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(equalToConstant: OptionsUI.width + 40).isActive = true

        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
        // Explanations beside a control only know their width after a layout pass,
        // and may then need another line: measure again once they've rewrapped.
        content.layoutSubtreeIfNeeded()
        sheet.setContentSize(content.fittingSize)
        window.beginSheet(sheet)
        debugLog("options sheet \(sheet.windowNumber) for \(id.rawValue)")
    }
}

/// A wrapping label that wraps at the width it's actually given. Beside a control,
/// that width is only known after layout (pop-ups end up wider than their fitting
/// size), and a label wrapping at a guessed width reports the wrong height, so its
/// text spills over the row's padding.
final class FittingLabel: NSTextField {
    override func layout() {
        super.layout()
        let width = bounds.width.rounded(.up)
        guard width > 0, preferredMaxLayoutWidth != width else { return }
        preferredMaxLayoutWidth = width
        invalidateIntrinsicContentSize()
    }
}
