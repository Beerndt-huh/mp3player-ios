// Port of LyricsFinder.java.
// Lyrics from LRCLIB (lrclib.net: free, no key, many of them time-synced in the [mm:ss.xx] format the player already
// follows). Exact lookup by artist, title, album and length first, then a search whose hits are checked against the
// song so a different song with a similar name is not taken. Hits are org.json-style `[String: Any]` (a JSON null
// reads as the string "null", which `result` treats as empty, like Java).
import Foundation

public enum LyricsFinder {

    public static let API = "https://lrclib.net/api/"
    public static let MIN_SCORE = 4.5

    /// {synced, text, instrumental} for a hit, or nil if it has no lyrics.
    public static func result(_ hit: [String: Any]?) -> [String: Any]? {
        guard let hit else { return nil }
        var synced = Library.optString(hit, "syncedLyrics", ""), plain = Library.optString(hit, "plainLyrics", "")
        if synced == "null" { synced = "" }
        if plain == "null" { plain = "" }
        if Library.optBoolean(hit, "instrumental", false) { return ["synced": false, "text": "", "instrumental": true] }
        if !Id3.jtrim(synced).isEmpty { return ["synced": true, "text": Id3.jtrim(synced), "instrumental": false] }
        if !Id3.jtrim(plain).isEmpty { return ["synced": false, "text": Id3.jtrim(plain), "instrumental": false] }
        return nil
    }

    private static func nameScore(_ a: String, _ b: String) -> Double {
        let x = SongMatcher.norm(a), y = SongMatcher.norm(b)
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 3 }
        return (" " + x + " ").contains(" " + y + " ") || (" " + y + " ").contains(" " + x + " ") ? 1.5 : 0
    }

    /// How well a search hit fits the song; hits far off in length are out (-infinity).
    public static func score(_ hit: [String: Any], _ artist: String, _ title: String, _ seconds: Int) -> Double {
        var s = nameScore(Library.optString(hit, "trackName", ""), title)
            + nameScore(Library.optString(hit, "artistName", ""), Scrobbler.mainArtist(artist))
        let d = javaRound(Library.optDouble(hit, "duration", 0))
        if seconds > 0 && d > 0 {
            let diff = abs(d - seconds)
            if diff > 15 { return -Double.infinity }
            s += diff <= 2 ? 2 : diff <= 5 ? 1 : 0
        }
        let synced = Library.optString(hit, "syncedLyrics", "")
        if !synced.isEmpty && synced != "null" { s += 0.5 }
        return s
    }

    /// The best search hit with lyrics and a good enough score, or nil.
    public static func pick(_ hits: [Any]?, _ artist: String, _ title: String, _ seconds: Int) -> [String: Any]? {
        var best: [String: Any]?
        var bestScore = MIN_SCORE
        for item in hits ?? [] {
            guard let h = item as? [String: Any], result(h) != nil else { continue }
            let sc = score(h, artist, title, seconds)
            if sc >= bestScore {
                best = h
                bestScore = sc
            }
        }
        return best
    }

    /// The body of a GET; nil for 404 (nothing there).
    private static func get(_ url: String) throws -> String? {
        let r = try Net.get(url)
        if r.status == 404 { return nil }
        if r.status != 200 { throw Scrobbler.Failure("LRCLIB HTTP \(r.status)") }
        return r.text
    }

    private static func q(_ s: String?) -> String {
        Scrobbler.urlEncode(s ?? "")
    }

    /// Lyrics for a song: {synced, text, instrumental}, or nil when nothing fitting was found.
    public static func find(_ artist: String, _ title: String, _ album: String, _ seconds: Int) throws -> [String: Any]? {
        let main = Scrobbler.mainArtist(artist)
        if !main.isEmpty && !title.isEmpty {
            let u = API + "get?artist_name=" + q(main) + "&track_name=" + q(title)
                + (album.isEmpty ? "" : "&album_name=" + q(album)) + (seconds > 0 ? "&duration=\(seconds)" : "")
            if let body = try get(u), let r = result(try object(body)) { return r }
        }
        guard let body = try get(API + "search?track_name=" + q(title) + (main.isEmpty ? "" : "&artist_name=" + q(main)))
        else { return nil }
        guard let hits = Scrobbler.parse(body) as? [Any] else { throw Scrobbler.Failure("LRCLIB: not a JSON array") }
        return result(pick(hits, artist, title, seconds))
    }

    /// new JSONObject(text).
    private static func object(_ s: String) throws -> [String: Any] {
        guard let o = Scrobbler.parse(s) as? [String: Any] else { throw Scrobbler.Failure("LRCLIB: not a JSON object") }
        return o
    }

    /// Math.round(double).
    private static func javaRound(_ d: Double) -> Int {
        let r = (d + 0.5).rounded(.down)
        if r.isNaN { return 0 }
        if r >= 9.2e18 { return Int.max }
        if r <= -9.2e18 { return Int.min }
        return Int(r)
    }
}
