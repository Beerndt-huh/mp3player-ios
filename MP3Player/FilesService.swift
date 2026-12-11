// Files in and out (BRIDGE.md, "Library and files" and "Backup"): backup and restore, the weekly automatic backup,
// music folders (new MP3s in them are imported), playlists exported as folders, .m3u8 playlist files out and in
// (also "Open in MP3 Player" for playlist files). The logic is MP3Core's (Backup, AutoBackup, AutoImport,
// FolderExport, M3u), ported from the Android app; this file is the iOS part: the Files pickers, the folders'
// security-scoped bookmarks and the background tasks. Callbacks and their shapes are Android's (MainActivity.java).
//
// Folders picked in Files (music folders, the auto-backup folder) are kept as bookmarks; every use resolves the
// bookmark and holds startAccessingSecurityScopedResource around the work. A bookmark that no longer resolves
// (folder deleted, provider gone) shows as ok:false ("No access any more").
import UIKit
import UniformTypeIdentifiers
import BackgroundTasks
import MP3Core

@MainActor
final class FilesService: NSObject, UIDocumentPickerDelegate {
    nonisolated static let foldersTask = "de.mp3player.ios.folders"
    nonisolated static let backupTask = "de.mp3player.ios.backup"

    /// Songs were added or a backup restored: the library on disk changed. The page reloads the library itself
    /// (as on Android); this is for native state that caches it.
    var onLibraryChanged: (() -> Void)?
    /// A backup was restored: settings files (sound, favourites, history, stats, release alerts) were replaced.
    var onRestored: (() -> Void)?

    private let bridge: Bridge
    private let lib: Library
    private let autoImport = AutoImport(Store.state)
    private let autoBackup = AutoBackup(Store.state)
    /// Imports, backups and exports, one at a time (Android's importer executor).
    private let work = DispatchQueue(label: "files", qos: .userInitiated)

    /// What a picker on screen is for.
    private enum Pick {
        case backupSave(file: URL, result: [String: Any])
        case backupOpen
        case m3uSave(file: URL, songs: Int)
        case m3uOpen
        case exportFolder([FolderExport.Group])
        case musicFolder
        case autoBackupFolder
    }
    private var picks: [ObjectIdentifier: Pick] = [:]
    /// The backup picked for restoring (a copy in the app's temporary folder), until the page confirms.
    private var restoreFile: URL?

    init(bridge: Bridge, library: Library, importer: Importer) {
        self.bridge = bridge
        lib = library
        super.init()
        importer.openPlaylist = { [weak self] url in self?.importPlaylist(url) }
        register()
    }

    // MARK: bridge

    private func register() {
        let b = bridge
        b.on("createBackup") { [unowned self] a in createBackup(a.bool(0)); return nil }
        b.on("pickBackup") { [unowned self] _ in
            pick(.backupOpen, FilesService.opener([.zip], copy: true)) { [unowned self] in
                self.backupError("No file manager found", BridgeError(message: "no page"))
            }
            return nil
        }
        b.on("restoreBackup") { [unowned self] _ in restoreBackup(); return nil }
        b.on("getAutoBackup") { [unowned self] _ in json(autoBackup.info()) }
        b.on("chooseAutoBackupFolder") { [unowned self] _ in
            pick(.autoBackupFolder, FilesService.opener([.folder], copy: false)) { [unowned self] in
                self.backupError("No file manager found", BridgeError(message: "no page"))
            }
            return nil
        }
        b.on("stopAutoBackup") { [unowned self] _ in
            autoBackup.stop()
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: FilesService.backupTask)
            return nil
        }

        b.on("getMusicFolders") { [unowned self] _ in json(autoImport.json { FilesService.folderOK($0) }) }
        b.on("addMusicFolder") { [unowned self] _ in
            pick(.musicFolder, FilesService.opener([.folder], copy: false)) { [unowned self] in
                self.bridge.call("__autoImportDone", ["error": "No file manager found to pick a folder"])
            }
            return nil
        }
        b.on("removeMusicFolder") { [unowned self] a in
            autoImport.remove(a.str(0))
            FilesService.scheduleFolders(autoImport)
            return nil
        }
        b.on("scanMusicFolders") { [unowned self] _ in scanFolders(report: true); return nil }

        b.on("exportFolders") { [unowned self] a in
            var groups: [FolderExport.Group] = []
            for item in a.json(0) as? [Any] ?? [] {
                guard let o = item as? [String: Any], let files = o["files"] as? [Any] else { continue }
                groups.append(FolderExport.Group(o["name"] as? String ?? "", files.map { $0 as? String ?? "\($0)" }))
            }
            if groups.isEmpty {
                Logs.w("exportFolders: bad json")
                return nil
            }
            pick(.exportFolder(groups), FilesService.opener([.folder], copy: false)) { [unowned self] in
                self.bridge.call("__nativeExportDone", 0, 0, 0, 0, "nopicker")
            }
            return nil
        }
        b.on("exportM3u") { [unowned self] a in
            guard let ids = a.json(1) as? [Any] else { return nil }
            exportM3u(a.str(0), ids.map { $0 as? String ?? "\($0)" })
            return nil
        }
        b.on("importM3u") { [unowned self] _ in
            pick(.m3uOpen, FilesService.opener(FilesService.playlistTypes, copy: true)) { [unowned self] in
                self.bridge.call("__m3u", ["type": "error", "error": "No file manager found"])
            }
            return nil
        }
    }

    // MARK: pickers

    private static func opener(_ types: [UTType], copy: Bool) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: copy)
    }

    /// .m3u and .m3u8 (whatever types the system knows them by), and plain text as on Android.
    private static var playlistTypes: [UTType] {
        var t: [UTType] = [.m3uPlaylist]
        for ext in ["m3u", "m3u8"] {
            if let x = UTType(filenameExtension: ext), !t.contains(x) { t.append(x) }
        }
        t.append(.plainText)
        return t
    }

    /// Shows a picker from the page; `failed` answers the page when there is no page to show it from.
    private func pick(_ what: Pick, _ picker: UIDocumentPickerViewController, failed: () -> Void) {
        guard let host = bridge.page else {
            failed()
            return
        }
        picker.delegate = self
        picks[ObjectIdentifier(picker)] = what
        // a sheet may already be up (rare): present from the top one
        var top: UIViewController = host
        while let p = top.presentedViewController { top = p }
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let what = picks.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        guard let url = urls.first else {
            cancelled(what)
            return
        }
        switch what {
        case .backupSave(_, let result):
            var r = result
            r["type"] = "written"
            backupEvent(r)
        case .backupOpen: peekBackup(url)
        case .m3uSave(_, let songs): bridge.call("__m3u", ["type": "exported", "songs": songs])
        case .m3uOpen: importPlaylist(url)
        case .exportFolder(let groups): exportTo(url, groups)
        case .musicFolder: addMusicFolder(url)
        case .autoBackupFolder: setAutoBackupFolder(url)
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let what = picks.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        cancelled(what)
    }

    /// As on Android: the backup sheet hears about it; the other pickers end silently.
    private func cancelled(_ what: Pick) {
        switch what {
        case .backupSave(let file, _):
            try? Store.fm.removeItem(at: file)
            backupEvent(["type": "cancelled"])
        case .backupOpen: backupEvent(["type": "cancelled"])
        case .m3uSave(let file, _): try? Store.fm.removeItem(at: file)
        default: break
        }
    }

    /// A new, empty folder in the app's temporary folder for a file the export picker will move away.
    private nonisolated static func outbox() -> URL {
        let dir = Store.fm.temporaryDirectory.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        try? Store.fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: backup and restore
    // Events for the page: window.__backup({type: progress|written|info|restored|error|cancelled, …})

    private func backupEvent(_ o: [String: Any]) {
        bridge.call("__backup", o)
    }

    private func backupError(_ what: String, _ e: Error) {
        Logs.w(what, e)
        backupEvent(["type": "error", "message": what + ": " + FilesService.message(e)])
    }

    nonisolated private static func message(_ e: Error) -> String {
        if let e = e as? Id3.IOError { return e.description }
        return e.localizedDescription
    }

    /// Runs on the main queue from the work queue.
    nonisolated private static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }

    /// Android asks where to save first and then writes; the iOS export picker needs the file first. So the backup
    /// is written into a temporary folder (with progress), then the picker moves it where the user wants it.
    private func createBackup(_ withMusic: Bool) {
        let lib = lib, version = FilesService.version
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let file = FilesService.outbox().appendingPathComponent("MP3 Player backup \(day.string(from: Date())).zip")
        work.async { [weak self] in
            do {
                let r = try Backup.create(lib, stateDir: Store.state, dest: file, withMusic: withMusic, app: FilesService.appId,
                                          version: version) { done, total, name in
                    FilesService.onMain { self?.backupEvent(["type": "progress", "done": done, "total": total, "name": name]) }
                }
                FilesService.onMain {
                    guard let self else { return }
                    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: false)
                    self.pick(.backupSave(file: file, result: r), picker) {
                        try? Store.fm.removeItem(at: file)
                        self.backupError("No file manager found", BridgeError(message: "no page"))
                    }
                }
            } catch {
                try? Store.fm.removeItem(at: file)
                FilesService.onMain { self?.backupError("Backup failed", error) }
            }
        }
    }

    /// The picked file is a copy in the app's temporary folder: it stays there until restored (or replaced).
    private func peekBackup(_ url: URL) {
        if let old = restoreFile, old != url { try? Store.fm.removeItem(at: old) }
        restoreFile = nil
        work.async { [weak self] in
            do {
                var m = try Backup.peek(url)
                m["type"] = "info"
                FilesService.onMain {
                    self?.restoreFile = url
                    self?.backupEvent(m)
                }
            } catch {
                FilesService.onMain { self?.backupError("This is not a backup of this app", error) }
            }
        }
    }

    private func restoreBackup() {
        guard let src = restoreFile else { return }
        restoreFile = nil
        let lib = lib
        work.async { [weak self] in
            do {
                var r = try Backup.restore(lib, stateDir: Store.state, src: src) { done, total, name in
                    FilesService.onMain { self?.backupEvent(["type": "progress", "done": done, "total": total, "name": name]) }
                }
                r["type"] = "restored"
                FilesService.onMain {
                    guard let self else { return }
                    self.onRestored?()
                    self.onLibraryChanged?()
                    self.backupEvent(r)
                }
            } catch {
                FilesService.onMain { self?.backupError("Restore failed", error) }
            }
            try? Store.fm.removeItem(at: src)
        }
    }

    // MARK: automatic backup

    private func setAutoBackupFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let mark = FilesService.bookmark(url) else {
            Logs.w("auto-backup folder not usable")
            bridge.call("__autoBackup", autoBackup.info())
            return
        }
        autoBackup.setFolder(mark, url.lastPathComponent)
        FilesService.scheduleBackup(autoBackup)
        let ab = autoBackup, lib = lib
        work.async { [weak self] in
            FilesService.runAutoBackup(ab, lib, force: true)
            FilesService.onMain { self?.bridge.call("__autoBackup", ab.info()) }
        }
    }

    /// Writes the weekly backup when it is due (force: now). Blocks: call it on a background queue.
    @discardableResult
    nonisolated private static func runAutoBackup(_ ab: AutoBackup, _ lib: Library, force: Bool) -> Bool {
        let tree = ab.tree()
        if tree.isEmpty { return false }
        guard let folder = resolve(tree, refreshed: { ab.updateTree($0) }) else {
            ab.fail("The backup folder cannot be opened any more")
            return false
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return ab.run(folder, force, lib, stateDir: Store.state, app: appId, version: version)
    }

    // MARK: music folders

    private func addMusicFolder(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let mark = FilesService.bookmark(url) else {
            Logs.w("music folder not added")
            bridge.call("__autoImportDone", ["error": "This folder cannot be used"])
            return
        }
        autoImport.add(url.absoluteString, url.lastPathComponent, mark)
        FilesService.scheduleFolders(autoImport)
        scanFolders(report: true)
    }

    /// Copies new songs from the music folders; the page shows progress like an import and reloads the library.
    private func scanFolders(report: Bool) {
        let ai = autoImport, lib = lib
        work.async { [weak self] in
            var r = FilesService.importFromFolders(ai, lib) { done, total, name in
                FilesService.onMain { self?.bridge.call("__nativeImport", done, total, name) }
            }
            r["report"] = report
            FilesService.onMain {
                guard let self else { return }
                if (r["added"] as? Int ?? 0) > 0 || (r["playlists"] as? Int ?? 0) > 0 { self.onLibraryChanged?() }
                self.bridge.call("__autoImportDone", r)
            }
        }
    }

    /// Resolves every folder, holds access while AutoImport copies, and asks iCloud for files not on the phone yet.
    nonisolated private static func importFromFolders(_ ai: AutoImport, _ lib: Library,
                                                      _ progress: AutoImport.Progress?) -> [String: Any] {
        var list: [(uri: String, dir: URL?)] = []
        var open: [URL] = []
        for f in ai.folders() {
            let uri = f["uri"] as? String ?? ""
            let dir = resolve(f["bookmark"] as? String ?? "", refreshed: { ai.updateBookmark(uri, $0) })
            if let dir, dir.startAccessingSecurityScopedResource() { open.append(dir) }
            list.append((uri, dir))
        }
        defer { open.forEach { $0.stopAccessingSecurityScopedResource() } }
        return ai.run(lib, list, progress, placeholder: { url in
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        })
    }

    /// Whether a stored folder can still be opened (its bookmark resolves and the folder is there).
    nonisolated private static func folderOK(_ f: [String: Any]) -> Bool {
        guard let dir = resolve(f["bookmark"] as? String ?? "", refreshed: nil) else { return false }
        let scoped = dir.startAccessingSecurityScopedResource()
        defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
        return (try? dir.checkResourceIsReachable()) ?? false
    }

    /// Called at app start (after the library service exists): looks for new songs once, like Android, and writes
    /// the weekly backup if one is due (the background task is only best effort on iOS).
    func scanAtStart() {
        FilesService.scheduleFolders(autoImport)
        FilesService.scheduleBackup(autoBackup)
        if !autoImport.folders().isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated { self?.scanFolders(report: false) }
            }
        }
        if autoBackup.on() {
            let ab = autoBackup, lib = lib
            work.asyncAfter(deadline: .now() + 5) { FilesService.runAutoBackup(ab, lib, force: false) }
        }
    }

    // MARK: export

    private func exportTo(_ root: URL, _ groups: [FolderExport.Group]) {
        let lib = lib
        work.async { [weak self] in
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            let r = FolderExport.run(lib, root, groups) { done, total, name in
                FilesService.onMain { self?.bridge.call("__nativeExport", done, total, name) }
            }
            FilesService.onMain { self?.bridge.call("__nativeExportDone", r.folders, r.files, r.failed, r.missing) }
        }
    }

    /// Writes the playlist file first (the export picker needs it), then lets the user choose where it goes.
    private func exportM3u(_ name: String, _ ids: [String]) {
        let lib = lib
        let file = FilesService.outbox()
            .appendingPathComponent(Library.safeFileName(name.isEmpty ? "Playlist" : name) + ".m3u8")
        work.async { [weak self] in
            let l = ids.compactMap { lib.find($0) }
            do {
                try Data(M3u.write(l).utf8).write(to: file)
                FilesService.onMain {
                    guard let self else { return }
                    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: false)
                    self.pick(.m3uSave(file: file, songs: l.count), picker) {
                        try? Store.fm.removeItem(at: file)
                        self.bridge.call("__m3u", ["type": "error", "error": "No file manager found"])
                    }
                }
            } catch {
                Logs.w("M3U export", error)
                FilesService.onMain { self?.bridge.call("__m3u", ["type": "error", "error": "Could not write the playlist file"]) }
            }
        }
    }

    /// Makes a playlist from an .m3u / .m3u8 file (picked, or opened from Files, Mail, AirDrop): songs matched to the
    /// library. Answers with window.__m3u(…).
    func importPlaylist(_ url: URL) {
        let lib = lib
        work.async { [weak self] in
            var r: [String: Any]
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let h = try FileHandle(forReadingFrom: url)
                defer { try? h.close() }
                let b = try h.read(upToCount: 1 << 20) ?? Data()
                let name = Library.playlistName(url.lastPathComponent)
                let m = M3u.match(M3u.parse(AutoImport.text([UInt8](b))), lib.tracks(), nil)
                r = ["name": name, "found": m.ids.count, "missing": m.missing]
                if m.ids.isEmpty {
                    r["type"] = "error"
                    r["error"] = m.missing == 0 ? "The file has no songs" : "None of its \(m.missing) songs are in the library"
                } else {
                    lib.addPlaylist(name, m.ids)
                    r["type"] = "imported"
                }
            } catch {
                Logs.w("M3U import", error)
                r = ["type": "error", "error": "Could not read the playlist file"]
            }
            // our own copies (picker copy, the system's Inbox copy) are not needed any more
            if url.path.hasPrefix(Store.fm.temporaryDirectory.path) || url.path.contains("/Inbox/") {
                try? Store.fm.removeItem(at: url)
            }
            let result = r
            FilesService.onMain { self?.bridge.call("__m3u", result) }
        }
    }

    // MARK: bookmarks

    /// A bookmark for a picked folder (call while its security scope is open), as base64 text for the state files.
    nonisolated private static func bookmark(_ url: URL) -> String? {
        do {
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil).base64EncodedString()
        } catch {
            Logs.w("bookmark \(url.lastPathComponent)", error)
            return nil
        }
    }

    /// The folder a bookmark points to, nil when it does not resolve. A stale bookmark (the folder moved) is made
    /// again and handed to `refreshed`; if that fails the folder counts as gone.
    nonisolated private static func resolve(_ mark: String, refreshed: ((String) -> Void)?) -> URL? {
        guard !mark.isEmpty, let data = Data(base64Encoded: mark) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let fresh = bookmark(url) else { return nil }
            refreshed?(fresh)
        }
        return url
    }

    // MARK: background tasks

    nonisolated static let appId = Bundle.main.bundleIdentifier ?? "de.mp3player.ios"
    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

    /// Registers the background work: new songs in the music folders now and then, and the weekly backup (both
    /// best effort: iOS decides when, mostly while the phone charges). Must run before the app finishes launching
    /// (MP3PlayerApp.init). service: the running service, made on demand when iOS starts the app for a task.
    nonisolated static func registerBackgroundTasks(_ service: @escaping @MainActor () -> FilesService) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: foldersTask, using: nil) { task in
            run(task) { done in
                let s = service()
                FilesService.scheduleFolders(s.autoImport)
                let ai = s.autoImport, lib = s.lib
                s.work.async {
                    let r = FilesService.importFromFolders(ai, lib, nil)
                    Logs.i("background folder scan: \(r["added"] ?? 0) added")
                    FilesService.onMain {
                        if (r["added"] as? Int ?? 0) > 0 || (r["playlists"] as? Int ?? 0) > 0 { s.onLibraryChanged?() }
                        done(true)
                    }
                }
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backupTask, using: nil) { task in
            run(task) { done in
                let s = service()
                let ab = s.autoBackup, lib = s.lib
                s.work.async {
                    FilesService.runAutoBackup(ab, lib, force: false)
                    FilesService.onMain {
                        FilesService.scheduleBackup(ab)
                        done(ab.info()["error"] as? String == "")
                    }
                }
            }
        }
    }

    /// Runs a task's work on the main actor and completes the task once (when done, or when iOS ends it early:
    /// the copies go through ".part" files, so stopping halfway leaves nothing broken).
    nonisolated private static func run(_ task: BGTask, _ body: @escaping @MainActor (_ done: @escaping @MainActor (Bool) -> Void) -> Void) {
        let once = Once()
        task.expirationHandler = {
            if once.take() { task.setTaskCompleted(success: false) }
        }
        onMain {
            body { ok in
                if once.take() { task.setTaskCompleted(success: ok) }
            }
        }
    }

    /// The next folder scan in a few hours (none without folders).
    nonisolated private static func scheduleFolders(_ ai: AutoImport) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: foldersTask)
        if ai.folders().isEmpty { return }
        let r = BGProcessingTaskRequest(identifier: foldersTask)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        submit(r)
    }

    /// The next weekly backup (none when it is off).
    nonisolated private static func scheduleBackup(_ ab: AutoBackup) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backupTask)
        if !ab.on() { return }
        let last = ab.info()["last"] as? Int ?? 0
        let due = Double(last + AutoBackup.EVERY_MS) / 1000
        let r = BGProcessingTaskRequest(identifier: backupTask)
        r.earliestBeginDate = Date(timeIntervalSince1970: max(due, Date().timeIntervalSince1970 + 3600))
        submit(r)
    }

    nonisolated private static func submit(_ r: BGTaskRequest) {
        do {
            try BGTaskScheduler.shared.submit(r)
        } catch {
            // the simulator and some setups refuse background tasks: the start-up check still covers the work
            Logs.i("background task \(r.identifier) not scheduled: \(error.localizedDescription)")
        }
    }
}

/// True for the first caller only (completing a background task twice is an error).
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}
