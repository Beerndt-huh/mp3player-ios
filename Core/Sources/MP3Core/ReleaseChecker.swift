// Port of ReleaseChecker.java.
// Looks up each followed artist on Deezer's public API (no key needed) and announces releases that were not in the
// catalogue the last time we looked. Android posts the notifications itself; here `run` hands each release to the
// caller (the app posts it) and keeps the bookkeeping: what was seen, which artists Deezer knows, the last result.
//
// Android keeps its SharedPreferences "releases": "artists" (the followed names, written by ArtistStats), "state"
// ({"artist key": {id, seen:[album ids], missing}}) and "last" (the last result), all JSON strings. Here the same
// keys and values live in `<dir>/releases.json`.
import Foundation

public final class ReleaseChecker: @unchecked Sendable {

    public static let PREFS = "releases"

    static let API = "https://api.deezer.com/"
    static let RECENT_MS = 45 * 24 * 3600 * 1000
    static let MAX_PAGES = 5
    static let MAX_NOTIFICATIONS_PER_ARTIST = 3

    /// One release to announce. Tapping its notification opens `link` (on Deezer) when it is an https link.
    public struct Release {
        public let artist: String
        public let title: String
        public let albumId: Int
        public let link: String
    }

    public let file: URL
    /// Guards the preferences file (ArtistStats writes "artists" into it).
    static let prefsLock = NSRecursiveLock()
    /// `synchronized run` in Java: one check at a time.
    private static let runLock = NSLock()

    public init(_ dir: URL) {
        file = dir.appendingPathComponent(ReleaseChecker.PREFS + ".json", isDirectory: false)
    }

    private func getString(_ key: String, _ fallback: String) -> String {
        ReleaseChecker.prefsLock.lock()
        defer { ReleaseChecker.prefsLock.unlock() }
        return (try? Favourites.getString(file, key, fallback)) ?? fallback
    }

    private func putString(_ key: String, _ value: String) {
        ReleaseChecker.prefsLock.lock()
        defer { ReleaseChecker.prefsLock.unlock() }
        Favourites.putString(file, key, value)
    }

    /// Checks every followed artist. canNotify: notifications are allowed (without, new releases stay "unseen" so
    /// they still alert later). notify gets each new release. stop (iOS only: a background run must end in time)
    /// is asked before each artist; the artists checked so far are saved.
    /// Returns a small JSON summary: {"time":..,"posted":n,"checked":n,"failed":n} (Java's text, in that order).
    @discardableResult
    public func run(canNotify: Bool, notify: (Release) -> Void, stop: () -> Bool = { false }) -> String {
        ReleaseChecker.runLock.lock()
        defer { ReleaseChecker.runLock.unlock() }
        if Net.offline { return "{\"time\":\(Library.nowMs()),\"offline\":true}" }   // try again next time
        var posted = 0, checked = 0, failed = 0
        do {
            let artists = try Library.parseArray(getString("artists", "[]"))
            guard var state = try JSONSerialization.jsonObject(with: Data(getString("state", "{}").utf8)) as? [String: Any]
            else { throw Id3.IOError("state is not an object") }
            for item in artists {
                if stop() { break }
                let name = Id3.jtrim(Library.jsonString(item) ?? "")
                if name.isEmpty { continue }
                checked += 1
                do {
                    posted += try checkArtist(canNotify, notify, &state, name)
                } catch {
                    failed += 1
                    Logs.w("release check failed for " + name, error)
                }
            }
            putString("state", Library.jsonText(state) ?? "{}")
        } catch {
            Logs.w("release check", error)
        }
        let res = "{\"time\":\(Library.nowMs()),\"posted\":\(posted),\"checked\":\(checked),\"failed\":\(failed)}"
        putString("last", res)
        Logs.i("release check: " + res)
        return res
    }

    private func checkArtist(_ canNotify: Bool, _ notify: (Release) -> Void, _ state: inout [String: Any],
                             _ name: String) throws -> Int {
        let key = name.lowercased()
        var st = state[key] as? [String: Any] ?? [:]
        state[key] = st
        var id = Library.optLong(st, "id", 0)
        if id == 0 {
            id = try ReleaseChecker.findArtist(name)
            if id == 0 {            // no exact name match: better silent than wrong
                st["missing"] = true
                state[key] = st
                Logs.i("release check: no Deezer artist named \"\(name)\"")
                return 0
            }
            st.removeValue(forKey: "missing")
            st["id"] = id
            state[key] = st
        }

        let albums = try ReleaseChecker.fetchAlbums(id)
        let seenArr = st["seen"] as? [Any]
        let first = seenArr == nil     // first look: just remember the catalogue, no alerts
        var seen = Set<Int>()
        if let seenArr {
            for x in seenArr {
                guard let n = ReleaseChecker.number(x) else { throw Id3.IOError("seen: not a number") }
                seen.insert(n)
            }
            // Without notification permission keep the releases "unseen" so they still alert later.
            if !canNotify { return 0 }
        }
        let fresh = ReleaseChecker.newReleases(albums, &seen, first, Library.nowMs())
        for a in fresh {
            notify(Release(artist: name, title: Library.optString(a, "title", "New release"),
                           albumId: Library.optLong(a, "id", 0), link: Library.optString(a, "link", "")))
        }
        st["seen"] = seen.sorted()
        state[key] = st
        return fresh.count
    }

    /// getLong: a number (or numeric text), else nil.
    private static func number(_ v: Any) -> Int? {
        let o = ["v": v]
        let n = Library.optLong(o, "v", Int.min)
        return n == Int.min ? nil : n
    }

    /// The releases to announce: not seen before, released within the last weeks (old catalogue that just got
    /// added stays quiet), at most a few per artist. Adds every album id to `seen`. On the first look of an artist
    /// nothing is announced.
    static func newReleases(_ albums: [Any], _ seen: inout Set<Int>, _ first: Bool, _ now: Int) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for item in albums {
            guard let a = item as? [String: Any], a["id"] != nil else { continue }
            let aid = Library.optLong(a, "id", 0)
            if !seen.insert(aid).inserted || first { continue }
            let released = releaseTime(Library.optString(a, "release_date", "")) ?? now   // no / odd date: treat as new
            if released < now - RECENT_MS { continue }
            if out.count >= MAX_NOTIFICATIONS_PER_ARTIST { continue }
            out.append(a)
        }
        return out
    }

    /// SimpleDateFormat("yyyy-MM-dd").parse: local midnight, lenient (Deezer's "0000-00-00" becomes a day long ago,
    /// extra text after the date is ignored); nil when the text does not start with a date.
    static func releaseTime(_ s: String) -> Int? {
        let u = Array(s.utf8)
        var i = 0
        func num() -> Int? {
            var n = 0, digits = 0
            while i < u.count, u[i] >= 0x30, u[i] <= 0x39, digits < 9 {
                n = n * 10 + Int(u[i] - 0x30)
                i += 1
                digits += 1
            }
            return digits > 0 ? n : nil
        }
        guard let y = num(), i < u.count, u[i] == 0x2D else { return nil }
        i += 1
        guard let m = num(), i < u.count, u[i] == 0x2D else { return nil }
        i += 1
        guard let d = num() else { return nil }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        var dc = DateComponents()
        dc.year = y
        dc.month = m
        dc.day = d
        guard let date = c.date(from: dc) else { return nil }
        return Int((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    /// {"artist key": "found" | "missing"} for the alerts list (artists never checked are absent).
    public func lookupState() -> String {
        var out: [String: Any] = [:]
        do {
            guard let state = try JSONSerialization.jsonObject(with: Data(getString("state", "{}").utf8)) as? [String: Any]
            else { throw Id3.IOError("state is not an object") }
            for (k, v) in state {
                guard let st = v as? [String: Any] else { continue }
                if Library.optLong(st, "id", 0) != 0 { out[k] = "found" }
                else if Library.optBoolean(st, "missing", false) { out[k] = "missing" }
            }
        } catch {
            Logs.w("release state", error)
        }
        return Library.jsonText(out) ?? "{}"
    }

    /// The last result of `run` ({time, checked, failed, posted}), "{}" before the first check.
    public func last() -> String {
        getString("last", "{}")
    }

    private static func findArtist(_ name: String) throws -> Int {
        let o = try object(get(API + "search/artist?limit=10&q=" + Net.encode(name)))
        if o["error"] != nil { throw Id3.IOError("service error") }
        guard let d = o["data"] as? [Any] else { return 0 }
        for item in d {
            guard let a = item as? [String: Any] else { throw Id3.IOError("not an object") }
            if Library.compareIgnoreCase(name, Id3.jtrim(Library.optString(a, "name", ""))) == 0 {
                guard let id = a["id"].flatMap(number) else { throw Id3.IOError("no id") }
                return id
            }
        }
        return 0
    }

    private static func fetchAlbums(_ artistId: Int) throws -> [Any] {
        var all: [Any] = []
        var url: String? = API + "artist/\(artistId)/albums?limit=100"
        var page = 0
        while page < MAX_PAGES, let u = url {
            let o = try object(get(u))
            if o["error"] != nil { throw Id3.IOError("service error") }
            if let d = o["data"] as? [Any] {
                for x in d {
                    guard x is [String: Any] else { throw Id3.IOError("not an object") }
                    all.append(x)
                }
            }
            let next = Library.optString(o, "next", "")
            url = next.hasPrefix(API) ? next : nil
            page += 1
        }
        return all
    }

    private static func object(_ s: String) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else {
            throw Id3.IOError("not a JSON object")
        }
        return o
    }

    /// GET a URL and return the body (HTTP 200 only). Also what SongMatcher's look-ups need.
    public static func get(_ u: String) throws -> String {
        let r = try Net.get(u, headers: ["Accept": "application/json"])
        if r.status != 200 { throw Net.HTTPError(status: r.status, text: r.text) }
        return r.text
    }
}
