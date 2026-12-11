// Port of AutoBackup.java.
// Weekly backup (playlists, favourites, stats and settings; no songs) into a folder the user picked, keeping the last
// `KEEP`. The app runs it in the background (a BGProcessingTask, best effort) and at start; it only writes when the
// last one is a week old. The file names sort by date, so the oldest ones are found by name.
//
// Android keeps the state in the SharedPreferences file "autobackup" ({tree, name, last, error}); here it is
// `<stateDir>/autobackup.json` with the same keys. "tree" holds the folder's security-scoped bookmark (base64)
// instead of a document tree URI: the app resolves it and passes the folder in. Not part of backups.
import Foundation

public final class AutoBackup: @unchecked Sendable {

    public static let KEEP = 3
    public static let EVERY_MS = 7 * 24 * 3600 * 1000
    public static let PREFIX = "MP3 Player auto-backup "
    static let PREFS = "autobackup"

    public let file: URL
    /// `synchronized` in Java.
    private let lock = NSRecursiveLock()

    public init(_ stateDir: URL) {
        file = stateDir.appendingPathComponent(AutoBackup.PREFS + ".json", isDirectory: false)
    }

    // ------------------------------------------------------------ pure

    public static func fileName(_ now: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HHmm"
        return PREFIX + f.string(from: Date(timeIntervalSince1970: Double(now) / 1000)) + ".zip"
    }

    /// Whether the last backup is old enough (an hour early is fine: the job does not run on the minute).
    public static func due(_ last: Int, _ now: Int) -> Bool {
        last <= 0 || now - last >= EVERY_MS - 3600 * 1000 || now < last
    }

    /// The auto-backups among the names that go: all but the newest keep. Other files in the folder are left alone.
    public static func toDelete(_ names: [String?], _ keep: Int) -> [String] {
        var ours: [String] = []
        for n in names {
            if let n = n, n.hasPrefix(PREFIX), n.hasSuffix(".zip") { ours.append(n) }
        }
        // String.compareTo: UTF-16 code units
        ours.sort { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        return Array(ours.prefix(max(0, ours.count - keep)))
    }

    // ------------------------------------------------------------ stored state

    private func prefs() -> [String: Any] { Favourites.readPrefs(file) }

    private func save(_ all: [String: Any]) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let s = Library.jsonText(all) else { throw Id3.IOError("not JSON") }
            try Data(s.utf8).write(to: file, options: .atomic)
        } catch {
            Logs.w("write failed: " + file.lastPathComponent, error)
        }
    }

    private func edit(_ change: (inout [String: Any]) -> Void) {
        var p = prefs()
        change(&p)
        save(p)
    }

    /// {folder: display name or "", last: ms, error: ""}.
    public func info() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let p = prefs()
        return ["folder": Library.optString(p, "name", ""), "last": Library.optLong(p, "last", 0),
                "error": Library.optString(p, "error", "")]
    }

    public func on() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !Library.optString(prefs(), "tree", "").isEmpty
    }

    /// The picked folder's bookmark (base64), "" when off.
    public func tree() -> String {
        lock.lock()
        defer { lock.unlock() }
        return Library.optString(prefs(), "tree", "")
    }

    /// Remembers the picked folder (its bookmark) and makes the first backup soon.
    public func setFolder(_ tree: String, _ name: String?) {
        lock.lock()
        defer { lock.unlock() }
        let n = name.map(Id3.jtrim) ?? ""
        save(["tree": tree, "name": n.isEmpty ? "the chosen folder" : n, "last": 0, "error": ""])
    }

    /// A refreshed bookmark for the same folder (the old one went stale).
    public func updateTree(_ tree: String) {
        lock.lock()
        defer { lock.unlock() }
        edit { $0["tree"] = tree }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        save([:])
    }

    /// Records a failure the app found before it could run (the folder cannot be opened any more).
    public func fail(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        edit { $0["error"] = message }
    }

    /// Writes a backup into the folder when one is due (force: now). The app resolves the folder from `tree()` and
    /// keeps access to it while this runs. Returns true when one was written.
    @discardableResult
    public func run(_ folder: URL, _ force: Bool, _ lib: Library, stateDir: URL, app: String, version: String,
                    now: Int? = nil) -> Bool {
        let now = now ?? Library.nowMs()
        lock.lock()
        defer { lock.unlock() }
        let p = prefs()
        if Library.optString(p, "tree", "").isEmpty || (!force && !AutoBackup.due(Library.optLong(p, "last", 0), now)) {
            return false
        }
        let fm = FileManager.default
        do {
            let dest = folder.appendingPathComponent(AutoBackup.fileName(now), isDirectory: false)
            try Backup.create(lib, stateDir: stateDir, dest: dest, withMusic: false, app: app, version: version, nil)
            // older auto-backups go
            let names = try fm.contentsOfDirectory(atPath: folder.path)
            for gone in AutoBackup.toDelete(names, AutoBackup.KEEP) {
                do {
                    try fm.removeItem(at: folder.appendingPathComponent(gone, isDirectory: false))
                } catch {
                    Logs.i("old auto-backup not deleted: " + gone)
                }
            }
            edit {
                $0["last"] = now
                $0["error"] = ""
            }
            Logs.i("auto-backup written")
            return true
        } catch {
            Logs.w("auto-backup failed", error)
            let m = (error as? Id3.IOError)?.description ?? error.localizedDescription
            edit { $0["error"] = m.isEmpty ? "The backup could not be written" : m }
            return false
        }
    }
}
