// Port of Favourites.java.
// The songs the user liked (heart), oldest first. Android keeps them in the SharedPreferences file "favourites"
// under the key "ids", as a JSON array of file names written as a string. Here the same key and string value live in
// a JSON object file, `<dir>/favourites.json` ({"ids": "[\"a.mp3\",…]"}), so a backup can carry the values over.
import Foundation

public final class Favourites: @unchecked Sendable {
    public static let PREFS = "favourites"
    static let KEY = "ids"

    /// The preferences file: a JSON object of key → value, like SharedPreferences.getAll().
    public let file: URL
    /// `synchronized` in Java.
    private let lock = NSRecursiveLock()

    /// dir: the folder for the preferences file (created when the first value is saved).
    public init(_ dir: URL) {
        file = dir.appendingPathComponent(Favourites.PREFS + ".json", isDirectory: false)
    }

    public func list() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var out: [String] = []
        do {
            let a = try Library.parseArray(try Favourites.getString(file, Favourites.KEY, "[]"))
            for x in a { out.append(Library.jsonString(x) ?? "null") }
        } catch {
            Logs.w("favourites unreadable", error)
        }
        return out
    }

    public func json() -> String {
        lock.lock()
        defer { lock.unlock() }
        return Library.jsonText(list()) ?? "[]"
    }

    /// Likes or un-likes a song; liking an already liked song keeps its place.
    public func set(_ id: String, _ on: Bool) {
        lock.lock()
        defer { lock.unlock() }
        var l = list()
        let has = l.contains(id)
        if on == has { return }
        if on { l.append(id) } else if let i = l.firstIndex(of: id) { l.remove(at: i) }
        Favourites.putString(file, Favourites.KEY, Library.jsonText(l) ?? "[]")
    }

    // ------------------------------------------------------------ SharedPreferences as a JSON file

    /// The file's values; a missing file has none.
    static func readPrefs(_ f: URL) -> [String: Any] {
        guard FileManager.default.fileExists(atPath: f.path) else { return [:] }
        do {
            guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [String: Any] else {
                throw Id3.IOError("not a JSON object")
            }
            return o
        } catch {
            Logs.w("unreadable " + f.lastPathComponent, error)
            return [:]
        }
    }

    /// getString(key, fallback); throws like Android's ClassCastException when the value is not a string.
    static func getString(_ f: URL, _ key: String, _ fallback: String) throws -> String {
        guard let v = readPrefs(f)[key] else { return fallback }
        guard let s = v as? String else { throw Id3.IOError("\(key) is not a string") }
        return s
    }

    /// edit().putString(key, value).apply(): the other keys are kept.
    static func putString(_ f: URL, _ key: String, _ value: String) {
        var all = readPrefs(f)
        all[key] = value
        do {
            try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let s = Library.jsonText(all) else { throw Id3.IOError("not JSON") }
            try Data(s.utf8).write(to: f, options: .atomic)
        } catch {
            Logs.w("write failed: " + f.lastPathComponent, error)
        }
    }
}
