import AppKit

/// A file parked on the shelf. Only a reference is kept, never the file's contents.
final class ShelfItem {
    private(set) var url: URL
    /// A bookmark keeps finding the file after it's renamed or moved.
    private(set) var bookmark: Data
    /// True when the shelf wrote this file itself (from a file promise, e.g. a Mail
    /// attachment), so it lives in the shelf's own folder.
    let ownsFile: Bool

    init(url: URL, bookmark: Data, ownsFile: Bool) {
        self.url = url
        self.bookmark = bookmark
        self.ownsFile = ownsFile
    }

    /// Follows the file if it moved; false when it's gone.
    func resolve() -> Bool {
        var stale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: resolved.path) else { return false }
        url = resolved
        if stale, let fresh = try? resolved.bookmarkData() { bookmark = fresh }
        return true
    }
}

/// Files parked for later. Holds references (bookmarks), saved in SpeedDock's
/// settings so the shelf survives a restart. Files that arrive as promises (the
/// source app writes them on drop) are written to disk in the shelf folder.
@MainActor
final class FileShelf {
    private static let defaultsKey = "shelfItems"

    /// Where promised files are written.
    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SpeedDock/Shelf", isDirectory: true)
    }()

    private(set) var items: [ShelfItem] = []
    var onChange: (() -> Void)?

    private let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init() {
        load()
        cleanUpLeftovers()
    }

    // MARK: Adding

    func add(_ urls: [URL], ownsFiles: Bool = false) {
        var added = false
        for url in urls where !items.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
            guard let bookmark = try? url.bookmarkData() else { continue }
            items.append(ShelfItem(url: url, bookmark: bookmark, ownsFile: ownsFiles))
            added = true
        }
        if added { changed() }
    }

    /// Asks the source apps to write their promised files into the shelf folder.
    /// Each drop gets its own subfolder so equal file names can't collide.
    func receive(_ promises: [NSFilePromiseReceiver]) {
        guard !promises.isEmpty else { return }
        let destination = Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            debugLog("shelf: can't create \(destination.path): \(error)")
            return
        }
        for promise in promises {
            promise.receivePromisedFiles(atDestination: destination, options: [:],
                                         operationQueue: promiseQueue) { [weak self] url, error in
                DispatchQueue.main.async {
                    if let error { debugLog("shelf: promise failed: \(error)") }
                    else { self?.add([url], ownsFiles: true) }
                }
            }
        }
    }

    // MARK: Removing

    /// Forgets the item. The user's own files are never touched; a file the shelf
    /// wrote itself goes to the Trash (not deleted outright), since it may be the only copy.
    func remove(_ item: ShelfItem) {
        items.removeAll { $0 === item }
        if item.ownsFile { trashOwnedFile(item.url) }
        changed()
    }

    func clear() {
        let owned = items.filter(\.ownsFile).map(\.url)
        items.removeAll()
        owned.forEach(trashOwnedFile)
        changed()
    }

    /// Picked up by dragging it somewhere: forget it. A file the shelf wrote itself is
    /// left in place for now, since the app it was dropped into may still be reading
    /// it; `cleanUpLeftovers()` trashes it at a later launch.
    func pickedUp(_ item: ShelfItem) {
        items.removeAll { $0 === item }
        changed()
    }

    /// Moves files the shelf saved but no longer lists, and older than a day, to the Trash.
    private func cleanUpLeftovers() {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.creationDateKey])
        else { return }
        let listed = Set(items.filter(\.ownsFile).map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        let dayAgo = Date().addingTimeInterval(-24 * 60 * 60)
        let leftovers = folders.filter { folder in
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            return created < dayAgo && !listed.contains(folder.standardizedFileURL.path)
        }
        if !leftovers.isEmpty { NSWorkspace.shared.recycle(leftovers) }
    }

    private func trashOwnedFile(_ url: URL) {
        guard url.standardizedFileURL.path.hasPrefix(Self.folder.standardizedFileURL.path),
              FileManager.default.fileExists(atPath: url.path) else { return }
        NSWorkspace.shared.recycle([url]) { _, _ in
            // Remove the now-empty per-drop folder.
            let folder = url.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    // MARK: Keeping up with the file system

    /// Follows moved files and drops ones that no longer exist (call before showing).
    func refresh() {
        let before = items.count
        items = items.filter { $0.resolve() }
        if items.count != before { changed() } else { save() }
    }

    // MARK: Persistence

    private func changed() {
        save()
        onChange?()
    }

    private func save() {
        let records = items.map { ["bookmark": $0.bookmark, "owned": $0.ownsFile] as [String: Any] }
        UserDefaults.standard.set(records, forKey: Self.defaultsKey)
    }

    private func load() {
        let records = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [[String: Any]] ?? []
        items = records.compactMap { record in
            guard let bookmark = record["bookmark"] as? Data else { return nil }
            let item = ShelfItem(url: URL(fileURLWithPath: "/"), bookmark: bookmark,
                                 ownsFile: record["owned"] as? Bool ?? false)
            return item.resolve() ? item : nil
        }
    }
}
