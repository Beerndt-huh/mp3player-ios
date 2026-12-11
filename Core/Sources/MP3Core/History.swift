// Port of History.java.
// The songs played last (when a listen counts, like the stats): newest first, each song once, at most `MAX`. Shown
// as the "Recently played" smart playlist. Android keeps them in the SharedPreferences file "history" under the key
// "played", as a JSON array [{id, t}] written as a string; here the same key and string value live in
// `<dir>/history.json` ({"played": "[{\"id\":\"a.mp3\",\"t\":1700000000000},…]"}). t is milliseconds since 1970.
import Foundation

public final class History: @unchecked Sendable {

    public static let PREFS = "history"
    static let KEY = "played"
    public static let MAX = 100

    /// The preferences file: a JSON object of key → value, like SharedPreferences.getAll().
    public let file: URL
    /// `synchronized` in Java.
    private let lock = NSRecursiveLock()

    /// dir: the folder for the preferences file (created when the first value is saved).
    public init(_ dir: URL) {
        file = dir.appendingPathComponent(History.PREFS + ".json", isDirectory: false)
    }

    /// Puts a song at the front (moving it if it was there already) and keeps the newest MAX.
    public static func add(_ list: [Any], _ id: String, _ time: Int) -> [Any] {
        var out: [Any] = [["id": id, "t": time] as [String: Any]]
        for item in list where out.count < MAX {
            if let o = item as? [String: Any], id != Library.optString(o, "id", "") { out.append(o) }
        }
        return out
    }

    /// Puts a song back at the place its time gives it (newest first); no-op if it is there already.
    public static func insert(_ list: [Any], _ id: String, _ time: Int) -> [Any] {
        var out: [Any] = []
        var placed = false
        for item in list {
            guard let o = item as? [String: Any] else { continue }
            if id == Library.optString(o, "id", "") { return list }
            if !placed && Library.optLong(o, "t", 0) < time {
                out.append(["id": id, "t": time] as [String: Any])
                placed = true
            }
            out.append(o)
        }
        if !placed { out.append(["id": id, "t": time] as [String: Any]) }
        return Array(out.prefix(MAX))
    }

    public static func without(_ list: [Any], _ id: String) -> [Any] {
        list.filter { item in
            guard let o = item as? [String: Any] else { return false }
            return id != Library.optString(o, "id", "")
        }
    }

    private func load() -> [Any] {
        do {
            return try Library.parseArray(try Favourites.getString(file, History.KEY, "[]"))
        } catch {
            Logs.w("history unreadable", error)
            return []
        }
    }

    private func save(_ list: [Any]) {
        guard let s = Library.jsonText(list) else {
            Logs.w("history: not JSON")
            return
        }
        Favourites.putString(file, History.KEY, s)
    }

    /// [{id, t}] newest first.
    public func json() -> String {
        lock.lock()
        defer { lock.unlock() }
        return Library.jsonText(load()) ?? "[]"
    }

    public func played(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        save(History.add(load(), id, Library.nowMs()))
    }

    /// When the song was last played (from the list), 0 if not in it.
    public func time(_ id: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        for item in load() {
            if let o = item as? [String: Any], id == Library.optString(o, "id", "") { return Library.optLong(o, "t", 0) }
        }
        return 0
    }

    public func putBack(_ id: String, _ time: Int) {
        lock.lock()
        defer { lock.unlock() }
        save(History.insert(load(), id, time))
    }

    public func forget(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        save(History.without(load(), id))
    }
}
