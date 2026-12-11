// Port of Scrobbler.java.
// Scrobbling to ListenBrainz (with the user's token) and Last.fm (with the user's own API key; the password is only
// used once to get a session key). A song counts after half its length or four minutes (songs under 30 s never),
// like Last.fm's rule. Listens wait in a queue per service until they are sent, so nothing is lost offline.
//
// Android keeps everything in the SharedPreferences file "scrobble". Here the queues ("q_lb", "q_lfm", JSON arrays
// written as strings) and the last attempt ("last") live in `<dir>/scrobble.json` with the same keys and values, but
// the accounts ("lb": {token, user}, "lfm": {key, secret, sk, user}, the same JSON text as on Android) are kept in a
// `SecretStore`: the Keychain in the app, so tokens and keys never sit in a plain file. Like on Android, none of it
// goes into backups.
import Foundation

/// Where the scrobbling accounts are kept (key: "lb" or "lfm", value: the account's JSON text).
public protocol SecretStore: AnyObject {
    func get(_ key: String) -> String?
    /// nil removes the value.
    func set(_ key: String, _ value: String?)
}

/// A SecretStore in memory, for tests.
public final class MemorySecrets: SecretStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func get(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    public func set(_ key: String, _ value: String?) {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
    }
}

public final class Scrobbler: @unchecked Sendable {

    public static let PREFS = "scrobble"
    public static let LB = "lb", LFM = "lfm"
    public static let LB_API = "https://api.listenbrainz.org/1/"
    public static let LFM_API = "https://ws.audioscrobbler.com/2.0/"
    public static let MAX_QUEUE = 2000
    private static let LB_BATCH = 100, LFM_BATCH = 50

    /// A listen: what played and when it started (unix seconds).
    public struct Listen: Sendable {
        public let artist, track, album, albumArtist: String
        public let trackNo: Int
        public let durationMs, startedAt: Int

        public init(_ artist: String, _ track: String, _ album: String, _ albumArtist: String, _ trackNo: Int,
                    _ durationMs: Int, _ startedAt: Int) {
            self.artist = artist
            self.track = track
            self.album = album
            self.albumArtist = albumArtist
            self.trackNo = trackNo
            self.durationMs = durationMs
            self.startedAt = startedAt
        }

        public func json() -> [String: Any] {
            ["a": artist, "t": track, "al": album, "aa": albumArtist, "n": trackNo, "d": durationMs, "ts": startedAt]
        }

        public static func of(_ o: [String: Any]) -> Listen {
            Listen(Library.optString(o, "a", ""), Library.optString(o, "t", ""), Library.optString(o, "al", ""),
                   Library.optString(o, "aa", ""), Library.optInt(o, "n", 0), Library.optLong(o, "d", 0),
                   Library.optLong(o, "ts", 0))
        }
    }

    /// An error with a message for the user (Java's `new Exception(message)`).
    public struct Failure: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// The preferences file: a JSON object of key → value, like SharedPreferences.getAll().
    public let file: URL
    public let secrets: SecretStore
    /// `synchronized` (on the class) in Java.
    private let lock = NSRecursiveLock()

    /// dir: the folder for the preferences file (created when the first value is saved).
    public init(_ dir: URL, secrets: SecretStore) {
        file = dir.appendingPathComponent(Scrobbler.PREFS + ".json", isDirectory: false)
        self.secrets = secrets
    }

    // ------------------------------------------------------------ rules and requests (pure, tested)

    /// Last.fm's rule: longer than 30 s, and played for half of it or for 4 minutes.
    public static func counts(_ durationMs: Int, _ listenedMs: Int) -> Bool {
        if durationMs > 0 && durationMs <= 30000 { return false }
        let need = durationMs > 0 ? min(durationMs / 2, 240000) : 240000
        return listenedMs >= need
    }

    /// The first artist of "A feat. B" (Last.fm and ListenBrainz match artists by name).
    public static func mainArtist(_ artist: String) -> String {
        Library.splitArtists(artist).first ?? Id3.jtrim(artist)
    }

    /// ListenBrainz submit-listens body: type "single", "import" (several) or "playing_now" (no time stamp).
    public static func lbBody(_ type: String, _ listens: [Listen], _ version: String) -> [String: Any] {
        var payload: [Any] = []
        for l in listens {
            var info: [String: Any] = ["submission_client": "MP3 Player", "submission_client_version": version,
                                       "media_player": "MP3 Player"]
            if l.durationMs > 0 { info["duration_ms"] = l.durationMs }
            if l.trackNo > 0 { info["tracknumber"] = l.trackNo }
            if !l.artist.isEmpty && mainArtist(l.artist) != l.artist { info["artist_names"] = Library.splitArtists(l.artist) }
            var meta: [String: Any] = ["artist_name": l.artist, "track_name": l.track, "additional_info": info]
            if !l.album.isEmpty { meta["release_name"] = l.album }
            var item: [String: Any] = ["track_metadata": meta]
            if type != "playing_now" { item["listened_at"] = l.startedAt }
            payload.append(item)
        }
        return ["listen_type": type, "payload": payload]
    }

    /// The keys in TreeMap order (String.compareTo: UTF-16 code units).
    static func sortedKeys(_ p: [String: String]) -> [String] {
        p.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
    }

    /// Last.fm's api_sig: md5 of the parameters sorted by name, names and values joined, plus the secret.
    public static func lfmSignature(_ params: [String: String], _ secret: String) -> String {
        var sb = ""
        for k in sortedKeys(params) where k != "format" && k != "callback" {
            sb += k + params[k]!
        }
        sb += secret
        return MD5.hex(sb)
    }

    /// track.scrobble parameters for a batch (artist[0], track[0], timestamp[0], …), signature included.
    public static func lfmScrobbleParams(_ listens: [Listen], _ key: String, _ secret: String, _ sk: String) -> [String: String] {
        var p: [String: String] = ["method": "track.scrobble", "api_key": key, "sk": sk]
        for (i, l) in listens.enumerated() {
            p["artist[\(i)]"] = mainArtist(l.artist)
            p["track[\(i)]"] = l.track
            p["timestamp[\(i)]"] = String(l.startedAt)
            if !l.album.isEmpty { p["album[\(i)]"] = l.album }
            if !l.albumArtist.isEmpty { p["albumArtist[\(i)]"] = l.albumArtist }
            if l.trackNo > 0 { p["trackNumber[\(i)]"] = String(l.trackNo) }
            if l.durationMs > 0 { p["duration[\(i)]"] = String(l.durationMs / 1000) }
        }
        p["api_sig"] = lfmSignature(p, secret)
        p["format"] = "json"
        return p
    }

    /// Keeps the newest MAX_QUEUE listens.
    public static func trim(_ q: [Any]) -> [Any] {
        q.count <= MAX_QUEUE ? q : Array(q.suffix(MAX_QUEUE))
    }

    /// Last.fm errors that mean "log in again" (bad session / key) rather than "try later".
    public static func lfmAuthError(_ code: Int) -> Bool {
        code == 4 || code == 9 || code == 10 || code == 14 || code == 26
    }

    /// URLEncoder.encode(s, "UTF-8"): form encoding, space as '+'.
    static func urlEncode(_ s: String) -> String {
        var out = ""
        for byte in s.utf8 {
            switch byte {
            case 0x61...0x7a, 0x41...0x5a, 0x30...0x39, 0x2e, 0x2d, 0x2a, 0x5f: out.append(Character(Unicode.Scalar(byte)))
            case 0x20: out.append("+")
            default: out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// The parameters as a form body, in TreeMap order.
    static func form(_ p: [String: String]) -> String {
        sortedKeys(p).map { urlEncode($0) + "=" + urlEncode(p[$0]!) }.joined(separator: "&")
    }

    // ------------------------------------------------------------ stored state

    private func prefs() -> [String: Any] { Favourites.readPrefs(file) }

    /// edit()…commit(): changes some keys, keeps the others, written at once.
    private func edit(_ change: (inout [String: Any]) -> Void) {
        var all = prefs()
        change(&all)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let s = Library.jsonText(all) else { throw Failure("not JSON") }
            try Data(s.utf8).write(to: file, options: .atomic)
        } catch {
            Logs.w("write failed: " + file.lastPathComponent, error)
        }
    }

    private func account(_ service: String) -> [String: Any] {
        guard let s = secrets.get(service), let o = Scrobbler.parse(s) as? [String: Any] else { return [:] }
        return o
    }

    private func setAccount(_ service: String, _ a: [String: Any]) {
        secrets.set(service, Library.jsonText(a))
    }

    /// The connected ListenBrainz token, or "" (also used for its metadata lookups).
    public func lbToken() -> String {
        Library.optString(account(Scrobbler.LB), "token", "")
    }

    /// The connected ListenBrainz user name, or "".
    public func lbUser() -> String {
        Library.optString(account(Scrobbler.LB), "user", "")
    }

    public func connected(_ service: String) -> Bool {
        let a = account(service)
        return Scrobbler.LB == service ? !Library.optString(a, "token", "").isEmpty : !Library.optString(a, "sk", "").isEmpty
    }

    public func any() -> Bool {
        connected(Scrobbler.LB) || connected(Scrobbler.LFM)
    }

    func queue(_ service: String) -> [Any] {
        lock.lock(); defer { lock.unlock() }
        guard let s = prefs()["q_" + service] as? String, let a = Scrobbler.parse(s) as? [Any] else { return [] }
        return a
    }

    /// Listens waiting in the queues of the connected services.
    public func waiting() -> Int {
        lock.lock(); defer { lock.unlock() }
        return [Scrobbler.LB, Scrobbler.LFM].filter(connected).map { queue($0).count }.reduce(0, +)
    }

    /// {lb:{connected, user, waiting}, lfm:{…}, last:{time, error}} – no tokens.
    public func json() -> String {
        lock.lock(); defer { lock.unlock() }
        var o: [String: Any] = [:]
        for s in [Scrobbler.LB, Scrobbler.LFM] {
            let a = account(s)
            o[s] = ["connected": connected(s), "user": Library.optString(a, "user", ""), "waiting": queue(s).count] as [String: Any]
        }
        let last = (prefs()["last"] as? String).flatMap { Scrobbler.parse($0) as? [String: Any] } ?? [:]
        o["last"] = last
        return Library.jsonText(o) ?? "{}"
    }

    public func disconnect(_ service: String) {
        lock.lock(); defer { lock.unlock() }
        secrets.set(service, nil)
        edit { $0.removeValue(forKey: "q_" + service) }
        Logs.i("scrobbling: " + service + " disconnected")
    }

    /// Adds a listen to the queue of every connected service (written at once: the app may be killed any moment).
    public func add(_ l: Listen) {
        lock.lock(); defer { lock.unlock() }
        var queues: [String: String] = [:]
        for s in [Scrobbler.LB, Scrobbler.LFM] where connected(s) {
            var q = queue(s)
            q.append(l.json())
            queues["q_" + s] = Library.jsonText(Scrobbler.trim(q)) ?? "[]"
        }
        edit { all in for (k, v) in queues { all[k] = v } }
    }

    /// Removes sent listens, written at once so they are never sent twice (runs in the background).
    private func drop(_ service: String, _ n: Int) {
        lock.lock(); defer { lock.unlock() }
        let rest = Array(queue(service).dropFirst(n))
        edit { $0["q_" + service] = Library.jsonText(rest) ?? "[]" }
    }

    private func last(_ error: String) {
        let o: [String: Any] = ["time": Library.nowMs(), "error": error]
        edit { $0["last"] = Library.jsonText(o) ?? "{}" }
    }

    // ------------------------------------------------------------ network

    private static func http(_ method: String, _ url: String, _ contentType: String?, _ body: String?,
                             _ auth: String?) throws -> Net.Response {
        var headers: [String: String] = [:]
        if let auth { headers["Authorization"] = auth }
        if body != nil, let contentType { headers["Content-Type"] = contentType }
        return try Net.request(method, url, headers: headers, body: body.map { Data($0.utf8) })
    }

    /// The answer as a JSON object ("" counts as {}); throws when it is something else, like org.json.
    private static func object(_ r: Net.Response) throws -> [String: Any] {
        if r.body.isEmpty { return [:] }
        guard let o = r.json as? [String: Any] else { throw Failure("Unexpected answer (HTTP \(r.status))") }
        return o
    }

    static func parse(_ s: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])
    }

    private static func message(_ e: Error) -> String {
        e.localizedDescription
    }

    /// Checks a ListenBrainz token and keeps it. Returns the user name; throws with a message for the user.
    public func connectListenBrainz(_ rawToken: String) throws -> String {
        let token = Id3.jtrim(rawToken)
        let r = try Scrobbler.http("GET", Scrobbler.LB_API + "validate-token", nil, nil, "Token " + token)
        let o = try Scrobbler.object(r)
        if r.status != 200 || !Library.optBoolean(o, "valid", false) {
            throw Failure("ListenBrainz did not accept this token")
        }
        let user = Library.optString(o, "user_name", "")
        setAccount(Scrobbler.LB, ["token": token, "user": user])
        Logs.i("scrobbling: ListenBrainz connected as " + user)
        return user
    }

    /// Logs in to Last.fm once (auth.getMobileSession) and keeps the session key, not the password.
    public func connectLastfm(_ key: String, _ secret: String, _ user: String, _ password: String) throws -> String {
        var p: [String: String] = ["method": "auth.getMobileSession", "username": Id3.jtrim(user), "password": password,
                                   "api_key": Id3.jtrim(key)]
        p["api_sig"] = Scrobbler.lfmSignature(p, Id3.jtrim(secret))
        p["format"] = "json"
        let r = try Scrobbler.http("POST", Scrobbler.LFM_API, "application/x-www-form-urlencoded", Scrobbler.form(p), nil)
        let o = try Scrobbler.object(r)
        let s = o["session"] as? [String: Any]
        guard let s, !Library.optString(s, "key", "").isEmpty else {
            throw Failure(Library.optString(o, "message", "Last.fm did not accept the login (HTTP \(r.status))"))
        }
        setAccount(Scrobbler.LFM, ["key": Id3.jtrim(key), "secret": Id3.jtrim(secret), "sk": Library.optString(s, "key", ""),
                                   "user": Library.optString(s, "name", Id3.jtrim(user))])
        Logs.i("scrobbling: Last.fm connected as " + Library.optString(s, "name", ""))
        return Library.optString(s, "name", user)
    }

    /// "Now playing" on the profile pages (best effort, never queued).
    public func nowPlaying(_ l: Listen, _ version: String) {
        do {
            if connected(Scrobbler.LB) {
                _ = try Scrobbler.http("POST", Scrobbler.LB_API + "submit-listens", "application/json",
                                       Library.jsonText(Scrobbler.lbBody("playing_now", [l], version)),
                                       "Token " + Library.optString(account(Scrobbler.LB), "token", ""))
            }
            if connected(Scrobbler.LFM) {
                let a = account(Scrobbler.LFM)
                var p: [String: String] = ["method": "track.updateNowPlaying", "artist": Scrobbler.mainArtist(l.artist),
                                           "track": l.track]
                if !l.album.isEmpty { p["album"] = l.album }
                if l.durationMs > 0 { p["duration"] = String(l.durationMs / 1000) }
                p["api_key"] = Library.optString(a, "key", "")
                p["sk"] = Library.optString(a, "sk", "")
                p["api_sig"] = Scrobbler.lfmSignature(p, Library.optString(a, "secret", ""))
                p["format"] = "json"
                _ = try Scrobbler.http("POST", Scrobbler.LFM_API, "application/x-www-form-urlencoded", Scrobbler.form(p), nil)
            }
        } catch {
            Logs.w("now playing not sent", error)
        }
    }

    /// Sends what is waiting. Returns true when every queue is empty afterwards (false: try again later, e.g. when
    /// there is a network).
    @discardableResult
    public func flush(_ version: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var ok = true
        var error = ""
        if connected(Scrobbler.LB) {
            do {
                while true {
                    let q = queue(Scrobbler.LB)
                    if q.isEmpty { break }
                    let batch = q.prefix(Scrobbler.LB_BATCH).map { Listen.of($0 as? [String: Any] ?? [:]) }
                    let r = try Scrobbler.http("POST", Scrobbler.LB_API + "submit-listens", "application/json",
                                               Library.jsonText(Scrobbler.lbBody(batch.count == 1 ? "single" : "import", batch, version)),
                                               "Token " + Library.optString(account(Scrobbler.LB), "token", ""))
                    if r.status == 401 {
                        error = "ListenBrainz: the token is no longer valid – connect again"
                        disconnect(Scrobbler.LB)
                        break
                    }
                    if r.status != 200 { throw Failure("ListenBrainz HTTP \(r.status)") }
                    drop(Scrobbler.LB, batch.count)
                }
            } catch let e {
                ok = false
                error = Scrobbler.message(e)
                Logs.w("ListenBrainz scrobbles not sent", e)
            }
        }
        if connected(Scrobbler.LFM) {
            do {
                let a = account(Scrobbler.LFM)
                while true {
                    let q = queue(Scrobbler.LFM)
                    if q.isEmpty { break }
                    let batch = q.prefix(Scrobbler.LFM_BATCH).map { Listen.of($0 as? [String: Any] ?? [:]) }
                    let params = Scrobbler.lfmScrobbleParams(batch, Library.optString(a, "key", ""),
                                                             Library.optString(a, "secret", ""), Library.optString(a, "sk", ""))
                    let r = try Scrobbler.http("POST", Scrobbler.LFM_API, "application/x-www-form-urlencoded",
                                               Scrobbler.form(params), nil)
                    let o = try Scrobbler.object(r)
                    if o["error"] != nil {
                        if Scrobbler.lfmAuthError(Library.optInt(o, "error", 0)) {
                            error = "Last.fm: " + Library.optString(o, "message", "") + " – connect again"
                            disconnect(Scrobbler.LFM)
                            break
                        }
                        throw Failure("Last.fm: " + Library.optString(o, "message", ""))
                    }
                    if r.status != 200 { throw Failure("Last.fm HTTP \(r.status)") }
                    drop(Scrobbler.LFM, batch.count)       // accepted or ignored (too old, filtered): either way done
                }
            } catch let e {
                ok = false
                error = Scrobbler.message(e)
                Logs.w("Last.fm scrobbles not sent", e)
            }
        }
        last(error)
        return ok
    }
}
