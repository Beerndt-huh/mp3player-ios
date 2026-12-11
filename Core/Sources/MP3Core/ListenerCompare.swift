// Port of ListenerCompare.java.
// "How you compare" in the year in review: where the user's plays of their top artists rank among real listeners.
//
// The numbers come from ListenBrainz' public artist statistics (/1/stats/artist/{mbid}/listeners): for a calendar
// range they give how many people listened to the artist, how many listens they had together, and the play counts
// of the top listeners. The artist's MusicBrainz id comes from the user's ListenBrainz account (when scrobbling is
// connected: its token is passed in) or from a MusicBrainz name search. Only artist names (and one song title per
// artist for the ListenBrainz lookup) leave the phone – nothing about the user.
//
// Below the listed top listeners the rank is estimated: per-artist play counts are close to log-normal, and the two
// known facts (the average, and the biggest fan as the 1-in-N value) fix that curve. Above the smallest listed count
// the rank is exact.
//
// Android caches in the SharedPreferences "compare" (keys "id:<name>" and "r:<year>:<range>", JSON strings); here
// the same keys and values live in `<dir>/compare.json`.
import Foundation

public final class ListenerCompare: @unchecked Sendable {

    static let LB = "https://api.listenbrainz.org/1/"
    static let MB = "https://musicbrainz.org/ws/2/"
    private static let UA = Net.userAgent + "/1.0"
    /// Results are kept this long, so opening the review again costs nothing.
    static let CACHE_MS = 24 * 60 * 60 * 1000
    /// Artist ids rarely change: kept for 90 days ("" = MusicBrainz knows no such artist).
    static let ID_CACHE_MS = 90 * 24 * 60 * 60 * 1000
    static let MAX_ARTISTS = 5

    public let file: URL
    private static let lock = NSRecursiveLock()

    public init(_ dir: URL) {
        file = dir.appendingPathComponent("compare.json", isDirectory: false)
    }

    // ------------------------------------------------------------ maths (pure, tested)

    /// Standard normal cumulative distribution (Abramowitz–Stegun 7.1.26 erf, error below 1.5e-7).
    static func phi(_ x: Double) -> Double {
        let z = abs(x) / 2.0.squareRoot()
        let t = 1 / (1 + 0.3275911 * z)
        let poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t
        let erf = 1 - poly * exp(-z * z)
        return x >= 0 ? 0.5 * (1 + erf) : 0.5 * (1 - erf)
    }

    /// The x with phi(x) = p (bisection; 0 < p < 1).
    static func phiInv(_ p: Double) -> Double {
        var lo = -10.0, hi = 10.0
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if phi(mid) < p { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    /// Log-normal (mu, sigma) for play counts with the given number of listeners, total plays and biggest fan.
    /// The mean fixes mu + sigma²/2, the biggest fan is taken as the 1-in-(2·users) value. Nil if there is too
    /// little to go on.
    static func fit(_ users: Int, _ total: Int, _ top: Int) -> (mu: Double, sigma: Double)? {
        if users < 2 || total <= 0 || top <= 0 { return nil }
        let mean = Double(total) / Double(users)
        let z = phiInv(1 - 1.0 / (2 * Double(users)))
        let d = log(Double(top) / mean)
        var sigma: Double
        if d <= 0 {
            sigma = 0.05
        } else {
            let disc = z * z - 2 * d
            sigma = disc <= 0 ? z : z - disc.squareRoot()
        }
        sigma = max(0.05, sigma)
        return (log(mean) - sigma * sigma / 2, sigma)
    }

    /// Where `mine` plays rank among an artist's listeners. topCounts: play counts of the listed top listeners,
    /// biggest first. Returns {top: share of listeners with at least as many plays, in percent (the user counted as
    /// one of them), rank: exact place when it is inside the listed top listeners (else 0), typical: plays of the
    /// middle listener}, or nil when there is too little data.
    static func place(_ mine: Int, _ users: Int, _ total: Int, _ topCounts: [Int]) -> [String: Any]? {
        if mine <= 0 || users <= 0 || total <= 0 { return nil }
        let top = topCounts.first ?? 0
        let f = fit(users, total, max(top, 1))
        var above: Double
        var rank = 0
        let smallest = topCounts.last ?? Int.max
        if !topCounts.isEmpty && mine >= smallest {
            let more = topCounts.filter { $0 > mine }.count
            rank = more + 1
            above = Double(more)
        } else if let f {
            // listeners with more plays: the curve's tail, but never fewer than the listed top listeners
            above = max(Double(topCounts.count), Double(users) * (1 - phi((log(Double(mine)) - f.mu) / f.sigma)))
        } else {
            above = Double(mine) >= Double(total) / Double(users) ? 0 : Double(users) / 2.0
        }
        let pct = 100 * (above + 1) / (Double(users) + 1)
        let typical = f == nil ? round(Double(total) / Double(users)) : max(1, round(exp(f!.mu)))
        return ["top": min(100, max(0.01, pct)), "rank": rank, "typical": typical]
    }

    /// Math.round.
    private static func round(_ x: Double) -> Int {
        Int((x + 0.5).rounded(.down))
    }

    /// ListenBrainz' stats range for a calendar year, or nil when it keeps none for that year.
    static func range(_ year: Int, _ thisYear: Int) -> String? {
        if year == thisYear { return "this_year" }
        if year == thisYear - 1 { return "year" }
        return nil
    }

    /// Lower case without accents and punctuation, for matching artist names.
    static func norm(_ s: String?) -> String {
        var marksGone = String.UnicodeScalarView()
        for c in (s ?? "").decomposedStringWithCanonicalMapping.unicodeScalars where !isMark(c) { marksGone.append(c) }
        let lower = String(marksGone).lowercased().replacingOccurrences(of: "&", with: "and")
        var out = String.UnicodeScalarView()
        for c in lower.unicodeScalars where isLetterOrNumber(c) { out.append(c) }
        return String(out)
    }

    private static func isMark(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    private static func isLetterOrNumber(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// The best artist id in a MusicBrainz artist search answer: an exact name (or alias) with a high score.
    static func pickArtist(_ search: [String: Any], _ name: String) -> String {
        guard let a = search["artists"] as? [Any] else { return "" }
        let want = norm(name)
        for item in a {
            guard let o = item as? [String: Any], Library.optInt(o, "score", 0) >= 90 else { continue }
            if norm(Library.optString(o, "name", "")) == want { return Library.optString(o, "id", "") }
            for x in o["aliases"] as? [Any] ?? [] {
                if let x = x as? [String: Any], norm(Library.optString(x, "name", "")) == want {
                    return Library.optString(o, "id", "")
                }
            }
        }
        return ""
    }

    /// The artist id from a ListenBrainz metadata lookup answer whose credit matches the name ("" if none).
    static func pickLookup(_ lookup: [String: Any], _ name: String) -> String {
        guard let ids = lookup["artist_mbids"] as? [Any], !ids.isEmpty else { return "" }
        let credit = norm(Library.optString(lookup, "artist_credit_name", ""))
        if ids.count == 1 && (credit == norm(name) || credit.hasPrefix(norm(name))) {
            return Library.jsonString(ids[0]) ?? ""
        }
        return ""
    }

    /// The comparison for one artist from a ListenBrainz listeners answer (payload), or nil.
    static func fromStats(_ name: String, _ mine: Int, _ payload: [String: Any]?) -> [String: Any]? {
        guard let payload else { return nil }
        let users = Library.optLong(payload, "total_user_count", 0), total = Library.optLong(payload, "total_listen_count", 0)
        let l = payload["listeners"] as? [Any] ?? []
        var counts: [Int] = []
        for x in l {
            guard let o = x as? [String: Any] else { return nil }      // (strip keeps objects only)
            counts.append(Library.optLong(o, "listen_count", 0))
        }
        counts.sort(by: >)
        guard var p = place(mine, users, total, counts) else { return nil }
        p["name"] = name
        p["plays"] = mine
        p["listeners"] = users
        return p
    }

    /// Only the counts of a listeners answer: other people's user names are dropped before anything is kept.
    static func strip(_ p: [String: Any]) -> [String: Any] {
        var counts: [Any] = []
        for x in p["listeners"] as? [Any] ?? [] {
            if let o = x as? [String: Any] { counts.append(["listen_count": Library.optLong(o, "listen_count", 0)]) }
        }
        return [
            "total_user_count": Library.optLong(p, "total_user_count", 0),
            "total_listen_count": Library.optLong(p, "total_listen_count", 0),
            "listeners": counts,
        ]
    }

    // ------------------------------------------------------------ network

    /// The body, nil for 204 / 404 (nothing known); throws for other errors.
    private static func get(_ url: String, _ auth: String?) throws -> String? {
        var headers = ["User-Agent": UA, "Accept": "application/json"]
        if let auth { headers["Authorization"] = auth }
        let r = try Net.get(url, headers: headers)
        if r.status == 204 || r.status == 404 { return nil }
        if r.status != 200 { throw Id3.IOError((URL(string: url)?.host ?? "") + " HTTP \(r.status)") }
        return r.text
    }

    private static func object(_ s: String) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else {
            throw Id3.IOError("not a JSON object")
        }
        return o
    }

    private static let mbLock = NSLock()
    nonisolated(unsafe) private static var lastMb = 0

    /// MusicBrainz allows one request a second.
    private static func mbPause() {
        mbLock.lock()
        defer { mbLock.unlock() }
        let wait = lastMb + 1100 - Library.nowMs()
        if wait > 0 { Thread.sleep(forTimeInterval: Double(wait) / 1000) }
        lastMb = Library.nowMs()
    }

    private func pref(_ key: String) -> [String: Any] {
        ListenerCompare.lock.lock()
        defer { ListenerCompare.lock.unlock() }
        guard let s = try? Favourites.getString(file, key, "{}"),
              let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return [:] }
        return o
    }

    private func putPref(_ key: String, _ value: [String: Any]) {
        ListenerCompare.lock.lock()
        defer { ListenerCompare.lock.unlock() }
        Favourites.putString(file, key, Library.jsonText(value) ?? "{}")
    }

    /// The artist's MusicBrainz id ("" if unknown), cached. lbToken: the user's ListenBrainz token, "" if none.
    func artistId(_ name: String, _ title: String?, _ lbToken: String) throws -> String {
        let key = "id:" + ListenerCompare.norm(name)
        let hit = pref(key)
        if hit["id"] != nil && Library.nowMs() - Library.optLong(hit, "t", 0) < ListenerCompare.ID_CACHE_MS {
            return Library.optString(hit, "id", "")
        }
        var id = ""
        if !lbToken.isEmpty, let title, !title.isEmpty {
            do {
                let url = ListenerCompare.LB + "metadata/lookup/?artist_name=" + Net.encode(name) + "&recording_name="
                    + Net.encode(title)
                if let body = try ListenerCompare.get(url, "Token " + lbToken) {
                    id = ListenerCompare.pickLookup(try ListenerCompare.object(body), name)
                }
            } catch let e as Net.OfflineError {
                throw e
            } catch {
                Logs.w("ListenBrainz lookup " + name, error)
            }
        }
        if id.isEmpty {
            ListenerCompare.mbPause()
            let esc = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let url = ListenerCompare.MB + "artist/?fmt=json&limit=5&query=" + Net.encode("artist:\"" + esc + "\"")
            if let body = try ListenerCompare.get(url, nil) {
                id = ListenerCompare.pickArtist(try ListenerCompare.object(body), name)
            }
        }
        putPref(key, ["id": id, "t": Library.nowMs()])
        return id
    }

    /// Compares the user's top artists of a year with ListenBrainz listeners.
    /// artists: [{name, plays, title}] – the user's top artists, biggest first; title is one of their songs.
    /// lbToken: the ListenBrainz token when scrobbling there is connected, else "".
    /// Returns {year, range, artists:[{name, plays, listeners, top, rank, typical}], missing:[names]} or {error}
    /// (or {offline: true}).
    public func run(_ year: Int, _ thisYear: Int, _ artists: [Any], lbToken: String = "") -> [String: Any] {
        var out: [String: Any] = ["year": year]
        do {
            guard let range = ListenerCompare.range(year, thisYear) else {
                out["error"] = "ListenBrainz only keeps listener numbers for this year and last year"
                return out
            }
            out["range"] = range
            let cacheKey = "r:\(year):\(range)"
            var cache = pref(cacheKey)
            if Library.nowMs() - Library.optLong(cache, "t", 0) > ListenerCompare.CACHE_MS { cache = [:] }
            var seen = cache["a"] as? [String: Any] ?? [:]
            var res: [Any] = [], missing: [Any] = []
            for i in 0..<min(artists.count, ListenerCompare.MAX_ARTISTS) {
                guard let a = artists[i] as? [String: Any] else { throw Id3.IOError("not an object") }
                let name = Library.optString(a, "name", "")
                let plays = Library.optLong(a, "plays", 0)
                if name.isEmpty || plays <= 0 { continue }
                let k = ListenerCompare.norm(name)
                var payload = seen[k] as? [String: Any]
                if payload == nil && seen[k] == nil {
                    let id = try artistId(name, Library.optString(a, "title", ""), lbToken)
                    let body = id.isEmpty ? nil
                        : try ListenerCompare.get(ListenerCompare.LB + "stats/artist/" + Net.encode(id) + "/listeners?range=" + range, nil)
                    var p: [String: Any]?
                    if let body, let q = try ListenerCompare.object(body)["payload"] as? [String: Any] {
                        p = ListenerCompare.strip(q)    // other people's user names are never kept
                    }
                    seen[k] = p ?? NSNull()
                    payload = p
                }
                if let r = ListenerCompare.fromStats(name, plays, payload) { res.append(r) } else { missing.append(name) }
            }
            let t0 = Library.optLong(cache, "t", 0)
            putPref(cacheKey, ["t": t0 > 0 ? t0 : Library.nowMs(), "a": seen])
            out["artists"] = res
            out["missing"] = missing
            return out
        } catch is Net.OfflineError {
            out["offline"] = true
            return out
        } catch {
            Logs.w("listener comparison", error)
            out["error"] = "Could not reach ListenBrainz"
            return out
        }
    }
}
