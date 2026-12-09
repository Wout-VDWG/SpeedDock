import AppKit

/// The clipboard history popup: up to ten entries; clicking one puts it back on
/// the clipboard, ready to paste.
@MainActor
final class ClipboardPopup: NSObject {
    private let history: ClipboardHistory
    private let popup = PopupController()

    init(history: ClipboardHistory) {
        self.history = history
        super.init()
        popup.buildContent = { [unowned self] in buildContent() }
        history.onChange = { [weak self] in
            guard let self, self.popup.isOpen else { return }
            self.popup.reload()
        }
    }

    func toggle(from button: IconButton) {
        if !popup.isOpen { history.check() } // pick up anything copied without a click or shortcut
        popup.toggle(from: button)
    }

    func close() { popup.close() }

    private func buildContent() -> NSView {
        let content = PopupLayout.container()
        PopupLayout.header("Clipboard",
                           action: history.entries.isEmpty ? nil : ("Clear", self, #selector(clearHistory)),
                           in: content)
        if !history.canReadInBackground {
            content.addArrangedSubview(permissionNotice())
        }
        let rows = history.entries.map { entry -> HoverRow in
            let row = ClipRow(entry: entry)
            row.onClick = { [weak self] in
                self?.history.restore(entry)
                self?.popup.close()
            }
            return row
        }
        PopupLayout.addFullWidth(PopupList(rows: rows, emptyText: "Nothing copied yet"), to: content)
        return content
    }

    private func permissionNotice() -> NSView {
        let label = NSTextField(wrappingLabelWithString:
            "To keep a history, set SpeedDock to “Always Allow” under Privacy & Security › Paste from Other Apps.")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = PopupLayout.width - 32
        let button = NSButton(title: "Open Settings", target: self, action: #selector(openPrivacySettings))
        button.controlSize = .small
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
        return stack
    }

    @objc private func openPrivacySettings() {
        // A user-initiated read makes macOS list SpeedDock in the settings pane.
        history.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(url)
        }
        popup.close()
    }

    @objc private func clearHistory() {
        history.clear()
    }
}

/// One history entry: app icon or thumbnail, first line of the content, source and age.
final class ClipRow: HoverRow {
    private static let ageFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        // Match the app's own (English) text instead of mixing in the system language.
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return formatter
    }()

    private static func age(of date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : ageFormatter.localizedString(for: date, relativeTo: Date())
    }

    init(entry: ClipEntry) {
        let icon: NSImage?
        if let thumbnail = entry.thumbnail {
            icon = thumbnail
        } else if let first = entry.fileURLs.first {
            icon = SmallIcon.forFile(first.path)
        } else if let app = entry.sourceAppURL {
            icon = SmallIcon.forFile(app.path)
        } else {
            icon = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
        }
        let detail = [entry.sourceAppName, Self.age(of: entry.date)].compactMap { $0 }.joined(separator: " · ")
        super.init(title: entry.title, detail: detail, icon: icon)
        if entry.thumbnail != nil {
            iconView.wantsLayer = true
            iconView.layer?.cornerRadius = 4
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
