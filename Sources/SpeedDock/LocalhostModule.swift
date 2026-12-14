import AppKit
import Darwin

/// A server listening on a TCP port on this Mac.
struct LocalServer: Hashable, Sendable {
    let port: Int
    let pid: pid_t
    /// The process, or its app's name ("Docker" rather than "com.docker.backend").
    let name: String
    let path: String
    /// The folder it runs in ("my-app"), when that says something.
    let folder: String?

    var address: String { "http://localhost:\(port)" }
}

/// Finds listening TCP ports by asking the kernel about each of your processes'
/// sockets (libproc), without starting `lsof`. Takes a few milliseconds.
enum PortScanner {
    /// Apple's own services, never dev servers.
    private static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"]

    static func scan(hideTemporaryPorts: Bool, hiddenNames: Set<String>) -> [LocalServer] {
        let me = getpid()
        let user = getuid()
        let capacity = proc_listallpids(nil, 0) + 64
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let count = proc_listallpids(&pids, capacity * Int32(MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }

        var found = Set<LocalServer>()
        for pid in pids.prefix(Int(count)) where pid > 0 && pid != me {
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize, bsd.pbi_uid == user else { continue }

            let ports = listeningPorts(of: pid)
                .filter { !hideTemporaryPorts || $0 < 49152 }
            guard !ports.isEmpty else { continue }
            let path = executablePath(of: pid)
            guard !systemPrefixes.contains(where: path.hasPrefix) else { continue }
            let name = displayName(path: path, fallback: bsd)
            guard !hiddenNames.contains(name.lowercased()) else { continue }
            let folder = workingFolder(of: pid, path: path)
            for port in ports {
                found.insert(LocalServer(port: port, pid: pid, name: name, path: path, folder: folder))
            }
        }
        return found.sorted { $0.port < $1.port }
    }

    private static func listeningPorts(of pid: pid_t) -> Set<Int> {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bytes)
        guard filled > 0 else { return [] }

        var ports = Set<Int>()
        for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            let raw = UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            ports.insert(Int(UInt16(bigEndian: raw)))
        }
        return ports
    }

    private static func executablePath(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func displayName(path: String, fallback bsd: proc_bsdinfo) -> String {
        // Inside an app bundle: the app's name.
        if let range = path.range(of: ".app/") {
            return URL(fileURLWithPath: String(path[..<range.lowerBound])).lastPathComponent
        }
        if !path.isEmpty { return URL(fileURLWithPath: path).lastPathComponent }
        var bsd = bsd
        return withUnsafeBytes(of: &bsd.pbi_name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    /// The process's current folder, for command-line servers (node, python, …).
    private static func workingFolder(of pid: pid_t, path: String) -> String? {
        guard !path.contains(".app/") else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let folder = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        guard folder != "/", folder != NSHomeDirectory() else { return nil }
        return folder
    }
}

/// Dev servers on this Mac: the badge counts them, the popup lists them; click one
/// to open it in your browser.
final class LocalhostModule: NSObject, PanelModule {
    static let hideTemporaryKey = "localhostHideTemporaryPorts"
    static let hiddenNamesKey = "localhostHiddenProcesses"
    static let defaultHidden = ["rapportd", "ControlCenter", "Spotify"]
    /// How often the badge refreshes, and how often the open popup does.
    private static let badgeInterval: TimeInterval = 10
    private static let popupInterval: TimeInterval = 3

    let view: NSView
    private let button: IconButton
    private let popup = PopupController()
    private var servers: [LocalServer] = []
    private var timer: Timer?
    private var scanning = false

    override init() {
        button = IconButton(symbol: ModuleID.localhost.symbol, accessibilityLabel: "Local servers")
        view = button
        super.init()
        button.toolTip = "Local servers"
        popup.buildContent = { [unowned self] in buildContent() }
        popup.onClose = { [weak self] in self?.schedule(every: Self.badgeInterval) }
        button.onClick = { [unowned self, unowned button] in
            if popup.isOpen {
                popup.close()
            } else {
                popup.open(from: button)
                refresh()
                schedule(every: Self.popupInterval)
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: ModuleOptions.didChange,
                                               object: ModuleOptions.object(.localhost))
        DebugHooks.shared.register("localhostButton", button)
        DebugHooks.shared.scanPorts = { [weak self] in self?.refresh() }
        refresh()
        schedule(every: Self.badgeInterval)
    }

    func shutDown(_ reason: UnloadReason) {
        timer?.invalidate()
        timer = nil
        popup.close()
    }

    private func schedule(every interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Scans off the main thread, then updates the badge (and the popup if open).
    @objc private func refresh() {
        guard !scanning else { return }
        scanning = true
        let hideTemporary = OptionsUI.bool(Self.hideTemporaryKey, default: true)
        let hidden = Set(Self.hiddenNames.map { $0.lowercased() })
        DispatchQueue.global(qos: .utility).async {
            let found = PortScanner.scan(hideTemporaryPorts: hideTemporary, hiddenNames: hidden)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in self?.show(found) }
            }
        }
    }

    private func show(_ found: [LocalServer]) {
        scanning = false
        debugLog("localhost: " + found.map { "\($0.port) \($0.name)\($0.folder.map { " (\($0))" } ?? "")" }
            .joined(separator: ", "))
        guard found != servers else { return }
        servers = found
        button.badgeCount = found.count
        button.toolTip = found.isEmpty ? "No local servers running" : "\(found.count) local server\(found.count == 1 ? "" : "s")"
        if popup.isOpen { popup.reload() }
    }

    static var hiddenNames: [String] {
        UserDefaults.standard.stringArray(forKey: hiddenNamesKey) ?? defaultHidden
    }

    private func buildContent() -> NSView {
        let content = PopupLayout.container()
        PopupLayout.header("Local Servers", action: nil, in: content)
        let rows = servers.map { server -> HoverRow in
            let row = ServerRow(server: server)
            row.onClick = { [weak self] in
                NSWorkspace.shared.open(URL(string: server.address)!)
                self?.popup.close()
            }
            row.onHide = { [weak self] in
                UserDefaults.standard.set(Self.hiddenNames + [server.name], forKey: Self.hiddenNamesKey)
                self?.refresh()
            }
            row.onStop = { [weak self] in
                kill(server.pid, SIGTERM)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.refresh() }
            }
            return row
        }
        PopupLayout.addFullWidth(PopupList(rows: rows, emptyText: "No local servers running"), to: content)
        return content
    }

    static func makeOptionsView() -> NSView {
        let names = NSTextField(string: hiddenNames.joined(separator: ", "))
        names.placeholderString = "e.g. Spotify, rapportd"
        OptionsUI.onTextChange(names) { [weak names] in
            let list = (names?.stringValue ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            UserDefaults.standard.set(list, forKey: hiddenNamesKey)
            ModuleOptions.changed(.localhost)
        }
        return OptionsUI.group([
            OptionsUI.row("Hide temporary ports", detail: "Ports 49152 and up, which apps open for themselves.",
                          OptionsUI.toggle(hideTemporaryKey, default: true, module: .localhost)),
            OptionsUI.stackedRow("Hidden processes", detail: "Names to leave out, separated by commas.", names),
        ])
    }
}

/// A server in the popup: ":3000  node", with its folder and process.
final class ServerRow: HoverRow {
    var onHide: (() -> Void)?
    var onStop: (() -> Void)?
    private let server: LocalServer

    init(server: LocalServer) {
        self.server = server
        let detail = [server.folder.map { URL(fileURLWithPath: $0).lastPathComponent }, "pid \(server.pid)"]
            .compactMap { $0 }.joined(separator: " · ")
        let icon = server.path.isEmpty ? nil : SmallIcon.forFile(server.path)
        super.init(title: ":\(server.port)  \(server.name)", detail: detail, icon: icon)
        toolTip = "Open \(server.address)"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Open in Browser") { [weak self] in self?.onClick?() })
        menu.addItem(ActionMenuItem("Copy Address") { [server] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(server.address, forType: .string)
        })
        if let folder = server.folder {
            menu.addItem(ActionMenuItem("Show Folder in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
            })
        }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Hide “\(server.name)”") { [weak self] in self?.onHide?() })
        menu.addItem(ActionMenuItem("Stop Process") { [weak self] in self?.onStop?() })
        return menu
    }
}
