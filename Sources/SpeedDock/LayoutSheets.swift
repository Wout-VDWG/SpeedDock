import AppKit

/// Settings › New Layout…: a name, what it starts from, and the apps that use it.
@MainActor
enum NewLayoutSheet {
    private static let width: CGFloat = 440

    /// `apps` start ticked. `created` gets the new layout's id.
    static func present(over window: NSWindow, apps: [String] = [], created: @escaping (String) -> Void) {
        let settings = ModuleSettings.shared
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)

        let title = NSTextField(labelWithString: "New Layout")
        title.font = .systemFont(ofSize: 15, weight: .semibold)

        let name = NSTextField(string: settings.uniqueName("New Layout"))
        name.placeholderString = "Name"
        name.setAccessibilityLabel("Name")

        // A copy of Default, of each other layout, or empty panels.
        let sources: [(title: String, id: String?)] = settings.layouts.map { ("A copy of “\($0.name)”", $0.id) }
            + [("Empty panels", nil)]
        var source: String? = NamedLayout.defaultID
        var radios: [NSButton] = []
        for (index, item) in sources.enumerated() {
            let radio = NSButton(radioButtonWithTitle: item.title, target: nil, action: nil)
            radio.state = index == 0 ? .on : .off
            OptionsUI.bind(radio) { [unowned radio] in
                source = item.id
                for other in radios where other !== radio { other.state = .off }
                radio.state = .on
            }
            radios.append(radio)
        }
        let radioStack = NSStackView(views: radios)
        radioStack.orientation = .vertical
        radioStack.alignment = .leading
        radioStack.spacing = 6

        let chooser = AppChooser(target: nil, selected: Set(apps))

        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"
        let create = NSButton(title: "Create Layout", target: nil, action: nil)
        create.keyEquivalent = "\r"
        OptionsUI.bind(cancel) { [weak sheet, weak window] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }
        OptionsUI.bind(create) { [weak sheet, weak window] in
            guard let sheet else { return }
            let id = settings.addLayout(name: name.stringValue, from: source, apps: chooser.selectedInOrder)
            window?.endSheet(sheet)
            created(id)
        }
        OptionsUI.onTextChange(name) { [weak create] in
            create?.isEnabled = !name.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let buttons = NSStackView(views: [NSView(), cancel, create])

        let content = NSStackView(views: [
            title,
            label("Name"), name,
            label("Start from"), radioStack,
            label("Apps"), chooser,
            buttons,
        ])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.setCustomSpacing(16, after: title)
        content.setCustomSpacing(14, after: name)
        content.setCustomSpacing(16, after: radioStack)
        content.setCustomSpacing(18, after: chooser)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        for view in [name, chooser, buttons] {
            view.widthAnchor.constraint(equalToConstant: width - 44).isActive = true
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(equalToConstant: width).isActive = true

        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
        sheet.initialFirstResponder = name
        window.beginSheet(sheet)
        DebugHooks.shared.sheetConfirm = { [weak create] in create?.performClick(nil) }
        DebugHooks.shared.sheetCancel = { [weak cancel] in cancel?.performClick(nil) }
    }

    static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        return label
    }
}

/// Settings › Add App…: apps to give a layout. From a layout's page they go to that
/// layout; from Per-App Layouts you pick the layout too.
@MainActor
enum AddAppsSheet {
    private static let width: CGFloat = 440

    static func present(over window: NSWindow, target: String?) {
        let settings = ModuleSettings.shared
        guard let firstLayout = settings.named.first else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)

        let targetName = target.flatMap(settings.named)?.name
        let title = NSTextField(labelWithString: targetName.map { "Add Apps to “\($0)”" } ?? "Add Apps")
        title.font = .systemFont(ofSize: 15, weight: .semibold)

        var layoutID = target ?? firstLayout.id
        let chooser = AppChooser(target: layoutID, selected: [])
        var views: [NSView] = [title]
        if target == nil {
            let popup = NSPopUpButton()
            for layout in settings.named {
                popup.addItem(withTitle: layout.name)
                popup.lastItem?.representedObject = layout.id
            }
            popup.setAccessibilityLabel("Layout")
            OptionsUI.bind(popup) { [unowned popup] in
                layoutID = popup.selectedItem?.representedObject as? String ?? firstLayout.id
                chooser.target = layoutID
            }
            let row = NSStackView(views: [NewLayoutSheet.label("Layout"), popup])
            row.spacing = 10
            row.alignment = .centerY
            views.append(row)
        }
        views.append(NewLayoutSheet.label("Apps"))
        views.append(chooser)

        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        cancel.keyEquivalent = "\u{1b}"
        let add = NSButton(title: "Add", target: nil, action: nil)
        add.keyEquivalent = "\r"
        add.isEnabled = false
        chooser.onChange = { [weak add] in add?.isEnabled = !chooser.selected.isEmpty }
        OptionsUI.bind(cancel) { [weak sheet, weak window] in
            guard let sheet else { return }
            window?.endSheet(sheet)
        }
        OptionsUI.bind(add) { [weak sheet, weak window] in
            guard let sheet else { return }
            for app in chooser.selectedInOrder { settings.assign(app: app, to: layoutID) }
            window?.endSheet(sheet)
        }
        let buttons = NSStackView(views: [NSView(), cancel, add])
        views.append(buttons)

        let content = NSStackView(views: views)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.setCustomSpacing(16, after: title)
        if target == nil { content.setCustomSpacing(14, after: views[1]) }
        content.setCustomSpacing(18, after: chooser)
        content.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 20, right: 22)
        for view in [chooser, buttons] {
            view.widthAnchor.constraint(equalToConstant: width - 44).isActive = true
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        content.widthAnchor.constraint(equalToConstant: width).isActive = true

        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
        window.beginSheet(sheet)
        DebugHooks.shared.sheetConfirm = { [weak add] in add?.performClick(nil) }
        DebugHooks.shared.sheetCancel = { [weak cancel] in cancel?.performClick(nil) }
    }
}

/// A search field and a list of apps with a checkbox each. Apps in another layout say
/// which one (ticking one moves it); apps already in `target` are ticked and fixed.
final class AppChooser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var onChange: (() -> Void)?
    /// The layout the apps are for; nil for a layout that doesn't exist yet.
    var target: String? { didSet { table.reloadData() } }
    /// For a plain list of apps instead of a layout: apps already in it are ticked
    /// and fixed, and rows don't say which layout an app has.
    var alreadyIn: Set<String>? { didSet { table.reloadData() } }
    private(set) var selected: Set<String>
    /// Ticked apps in the order they were ticked.
    private(set) var selectedInOrder: [String]

    private var all = AppInfo.catalog()
    private var shown: [AppInfo]
    private let search = NSSearchField()
    private let table = NSTableView()

    init(target: String?, selected: Set<String>) {
        self.target = target
        self.selected = selected
        selectedInOrder = Array(selected)
        shown = all
        super.init(frame: .zero)
        // Apps ticked from the start come first (the app in front, from the panel's menu).
        if !selected.isEmpty {
            let ticked = selected.map { id in all.first { $0.bundleID == id } ?? AppInfo.lookUp(id) }
            all = ticked + all.filter { !selected.contains($0.bundleID) }
            shown = all
        }

        search.placeholderString = "Search Apps"
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false

        table.addTableColumn(NSTableColumn(identifier: .init("app")))
        table.headerView = nil
        table.rowHeight = 28
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let box = GroupBox()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)

        addSubview(search)
        addSubview(box)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor),
            search.leadingAnchor.constraint(equalTo: leadingAnchor),
            search.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.heightAnchor.constraint(equalToConstant: 6 * 28 + 8),
            scroll.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func controlTextDidChange(_ obj: Notification) {
        let text = search.stringValue.trimmingCharacters(in: .whitespaces)
        shown = text.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(text) }
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let app = shown[row]
        let settings = ModuleSettings.shared
        let current = alreadyIn == nil ? settings.layoutID(forApp: app.bundleID) : nil
        let inTarget = isFixed(app.bundleID)

        let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        check.state = inTarget || selected.contains(app.bundleID) ? .on : .off
        check.isEnabled = !inTarget
        check.setAccessibilityLabel(app.name)
        OptionsUI.bind(check) { [unowned self, unowned check] in toggle(app.bundleID, on: check.state == .on) }

        let icon = NSImageView(image: app.icon)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let name = NSTextField(labelWithString: app.name)
        name.font = .systemFont(ofSize: 13)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Ticking an app that has a layout moves it, so say which one it has.
        let note = NSTextField(labelWithString: current.flatMap(settings.named).map { "In \($0.name)" } ?? "")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [check, icon, name, NSView(), note])
        stack.spacing = 8
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        return stack
    }

    /// A click anywhere on a row ticks it.
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        let app = shown[row]
        if !isFixed(app.bundleID) {
            toggle(app.bundleID, on: !selected.contains(app.bundleID))
            tableView.reloadData(forRowIndexes: [row], columnIndexes: [0])
        }
        return false
    }

    /// Already in the layout (or list): ticked, and can't be unticked here.
    private func isFixed(_ id: String) -> Bool {
        if let alreadyIn { return alreadyIn.contains(id) }
        let current = ModuleSettings.shared.layoutID(forApp: id)
        return current != nil && current == target
    }

    private func toggle(_ id: String, on: Bool) {
        if on, selected.insert(id).inserted { selectedInOrder.append(id) }
        if !on, selected.remove(id) != nil { selectedInOrder.removeAll { $0 == id } }
        onChange?()
    }
}
