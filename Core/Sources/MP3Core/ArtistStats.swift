// Port of ArtistStats.java.
// Which artists you listen to, and how often each song was played. Counted natively (the page may be asleep while
// music plays), and the followed artists are handed to ReleaseChecker.
//
// Android keeps them in the SharedPreferences file "stats": key "stats" is {"key": {"name": "...", "plays": n,
// "follow": true|false}} ("follow" is absent until decided), key "tracks" is {fileName: plays}; both JSON strings.
// Here the same keys and string values live in `<dir>/stats.json` (ListenLog's "listenlog" is in there too).
// Android starts a release check itself when the followed set changes; here the changing methods return true then
// and the app starts the check (it posts the notifications).
import Foundation

/// The "stats" file is shared by ArtistStats and ListenLog: one lock, so a write of one never drops the other's key.
enum StatsPrefs {
    static let lock = NSRecursiveLock()
}

public final class ArtistStats: @unchecked Sendable {

    static let PREFS = "stats"
    static let AUTO_FOLLOW_PLAYS = 3

    public let file: URL
    /// ReleaseChecker's preferences, where the followed artists go.
    let releases: URL

    public init(_ dir: URL) {
        file = dir.appendingPathComponent(ArtistStats.PREFS + ".json", isDirectory: false)
        releases = dir.appendingPathComponent(ReleaseChecker.PREFS + ".json", isDirectory: false)
    }

    /// "A feat. B", "A ft B", "A featuring B", "A; B" and "A / B" name several artists.
    public static func split(_ s: String?) -> [String] {
        Library.splitArtists(s)
    }

    private static func key(_ name: String) -> String {
        Id3.jtrim(name).lowercased()
    }

    private func load() -> [String: Any] {
        object("stats")
    }

    private func loadTracks() -> [String: Any] {
        object("tracks")
    }

    private func object(_ key: String) -> [String: Any] {
        do {
            let s = try Favourites.getString(file, key, "{}")
            return try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] ?? [:]
        } catch {
            return [:]
        }
    }

    public func json() -> String {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        return Library.jsonText(load()) ?? "{}"
    }

    /// Counts one listen for each of these artists; three listens make an artist followed (unless the user decided).
    /// True when the followed artists changed.
    @discardableResult
    public func countPlay(_ names: [String]) -> Bool {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var s = load()
        for n in names {
            let k = ArtistStats.key(n)
            var a = s[k] as? [String: Any] ?? ["name": Id3.jtrim(n), "plays": 0]
            let plays = Library.optInt(a, "plays", 0) + 1
            a["plays"] = plays
            if a["follow"] == nil && plays >= ArtistStats.AUTO_FOLLOW_PLAYS { a["follow"] = true }
            s[k] = a
        }
        return save(s)
    }

    /// Counts one listen of a song (file name) for the "most played" lists.
    public func countTrack(_ id: String) {
        if id.isEmpty { return }
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var o = loadTracks()
        o[id] = Library.optInt(o, id, 0) + 1
        Favourites.putString(file, "tracks", Library.jsonText(o) ?? "{}")
    }

    /// Drops the play count of a deleted song so a later file with the same name starts at zero.
    public func forgetTrack(_ id: String) {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var o = loadTracks()
        if o.removeValue(forKey: id) != nil { Favourites.putString(file, "tracks", Library.jsonText(o) ?? "{}") }
    }

    /// JSON object {fileName: plays}.
    public func tracksJson() -> String {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        return Library.jsonText(loadTracks()) ?? "{}"
    }

    public func trackPlays() -> [String: Int] {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        let o = loadTracks()
        var m: [String: Int] = [:]
        for k in o.keys { m[k] = Library.optInt(o, k, 0) }
        return m
    }

    /// How often one song was played (0 if never).
    public func plays(_ id: String) -> Int {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        return Library.optInt(loadTracks(), id, 0)
    }

    /// True when the followed artists changed.
    @discardableResult
    public func setFollow(_ k: String, _ follow: Bool) -> Bool {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var s = load()
        guard var a = s[k] as? [String: Any] else { return false }
        a["follow"] = follow
        s[k] = a
        return save(s)
    }

    /// Adds an artist by hand (followed). True when the followed artists changed.
    @discardableResult
    public func add(_ name: String?) -> Bool {
        let n = Id3.jtrim(name ?? "")
        if n.isEmpty { return false }
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var s = load()
        let k = ArtistStats.key(n)
        var a = s[k] as? [String: Any] ?? ["name": n, "plays": 0]
        a["follow"] = true
        s[k] = a
        return save(s)
    }

    /// True when the followed artists changed.
    @discardableResult
    public func remove(_ k: String) -> Bool {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var s = load()
        s.removeValue(forKey: k)
        return save(s)
    }

    private func save(_ s: [String: Any]) -> Bool {
        Favourites.putString(file, "stats", Library.jsonText(s) ?? "{}")
        return publish(s)
    }

    /// Hands the followed artists to the release checker; true when the set changed (the app then checks right away).
    private func publish(_ s: [String: Any]) -> Bool {
        var followed: [String] = []
        for v in s.values {
            if let a = v as? [String: Any], Library.optBoolean(a, "follow", false) {
                followed.append(Library.optString(a, "name", ""))
            }
        }
        followed.sort { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        let j = Library.jsonText(followed) ?? "[]"
        ReleaseChecker.prefsLock.lock()
        defer { ReleaseChecker.prefsLock.unlock() }
        if j == ((try? Favourites.getString(releases, "artists", "[]")) ?? "[]") { return false }
        Favourites.putString(releases, "artists", j)
        Logs.i("followed artists changed: \(followed.count)")
        return true
    }
}
