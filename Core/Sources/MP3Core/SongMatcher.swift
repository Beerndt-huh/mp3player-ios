// Port of SongMatcher.java.
// Turns what yt-dlp knows about a video into song tags: a cleaned-up artist / title guess, then matching tracks
// from Deezer's public API (album, track number, square cover) ranked by how well they fit. `norm` is also the
// name normalisation the library search and voice search use.
//
// JSON objects are `[String: Any]` and arrays `[Any]` (org.json's JSONObject / JSONArray), read with Android's
// org.json rules (a JSON null reads as the string "null", numbers as text where a string is asked for). The HTTP
// GET that Java takes from ReleaseChecker.get is passed in as `get` (URL in, response body out; throws on any
// status but 200). Regexes keep Java's meaning: `\s` and `\d` are ASCII only, `trim()` drops everything <= ' '.
import Foundation

public enum SongMatcher {

    /// What `lookup` / `albumSearch` need from ReleaseChecker.get: the body of an HTTP GET (Accept: JSON).
    public typealias Get = (_ url: String) async throws -> String

    private static let api = "https://api.deezer.com/"

    /// Java's `\s`: [ \t\n\x0B\f\r] (ICU's `\s` would also take Unicode spaces).
    private static let ws = "[ \\t\\n\\x{0B}\\f\\r]"

    /// "(Official Video)", "[Lyrics]", "(HD)", "(Visualizer)" …
    private static let noise = re(
        "\(ws)*[(\\[\\{](?:[^)\\]\\}]*?\\b(?:official|video|audio|lyrics?|visuali[sz]er|hd|hq|4k|mv|m/v|clip|"
            + "explicit|music\(ws)+video|full\(ws)+album|out\(ws)+now|remaster(?:ed)?(?:\(ws)+[0-9]{4})?)\\b[^)\\]\\}]*)[)\\]\\}]",
        caseInsensitive: true)
    private static let separator = re("\(ws)+[-–—~]\(ws)+|\(ws)*[|｜]\(ws)*")
    private static let colon = re("^([^:]{2,60}):\(ws)+(.+)$")
    private static let channelNoise = re(
        "\(ws)*(?:-\(ws)*topic|vevo|official(?:\(ws)+channel)?|music)\(ws)*$", caseInsensitive: true)
    private static let spaces = re("\(ws){2,}")
    private static let quotesAround = re("^[ \\t\\n\\x{0B}\\f\\r\"']+|[ \\t\\n\\x{0B}\\f\\r\"']+$")
    private static let marks = re("\\p{M}")
    private static let bracketed = re("[(\\[].*?[)\\]]")
    private static let notLetterOrDigit = re("[^\\p{L}\\p{N}]+")
    private static let leadingThe = re("^the ")
    private static let dashAndRest = re("-.*")

    /// Artist and title for a video. Uses yt-dlp's music fields when the site has them.
    public static func guess(_ videoTitle: String?, _ uploader: String?, _ artistField: String?,
                             _ trackField: String?) -> [String] {
        var artist = nz(artistField), title = nz(trackField)
        if !artist.isEmpty && !title.isEmpty { return [firstOfList(artist), title] }
        let channel = cleanChannel(nz(uploader))
        let t = cleanTitle(nz(videoTitle))
        let parts = split(t, separator, 3)
        if parts.count >= 2 && !trim(parts[0]).isEmpty && !trim(parts[1]).isEmpty {
            var a = trim(parts[0]), b = trim(parts[1])
            // "Title - Artist": the channel name tells which side is the artist
            if artist.isEmpty && similarity(b, channel) > similarity(a, channel) {
                swap(&a, &b)
            }
            return [artist.isEmpty ? a : firstOfList(artist), title.isEmpty ? b : title]
        }
        // "Artist: Title" – only when the part before the colon is the channel / artist
        if let m = wholeMatch(colon, t) {
            let a = trim(m[1])
            let ref = artist.isEmpty ? channel : artist
            if similarity(a, ref) >= 0.8 { return [a, title.isEmpty ? trim(m[2]) : title] }
        }
        if title.isEmpty { title = t }
        if artist.isEmpty { artist = channel }
        return [firstOfList(artist), title]
    }

    /// Removes "(Official Video)" and similar decorations; keeps "(feat. …)", "(Live)", "(Remix)".
    public static func cleanTitle(_ title: String) -> String {
        var t = title, prev: String
        repeat {
            prev = t
            t = replaceAll(noise, t, "")
        } while !same(t, prev)
        return trim(replaceAll(quotesAround, replaceAll(spaces, t, " "), ""))
    }

    public static func cleanChannel(_ channel: String) -> String {
        var c = channel, prev: String
        repeat {
            prev = c
            c = replaceAll(channelNoise, c, "")
        } while !same(c, prev) && !c.isEmpty
        return trim(c)
    }

    /// yt-dlp lists several artists as "A, B": the main one is the first.
    private static func firstOfList(_ artists: String) -> String {
        let u = Array(artists.utf16)
        let i = indexOf(u, Array(", ".utf16))
        return i > 0 ? String(decoding: u[..<i], as: UTF16.self) : artists
    }

    private static func nz(_ s: String?) -> String {
        guard let s = s, s != "null", s != "NA" else { return "" }
        return trim(s)
    }

    // ------------------------------------------------------------ ranking

    /// The page's view of a yt-dlp --flat-playlist result: {title, count, items:[{url, title, channel,
    /// duration, thumb}]}. Private / deleted videos (no usable title) are left out.
    public static func playlistFrom(_ o: [String: Any], _ sourceUrl: String) -> [String: Any] {
        var items: [Any] = []
        var skipped = 0
        if let entries = o["entries"] as? [Any] {
            for entry in entries {
                guard let e = entry as? [String: Any] else { continue }
                let title = optString(e, "title")
                if title.isEmpty || title == "null" || title == "[Private video]" || title == "[Deleted video]" {
                    skipped += 1
                    continue
                }
                var url = optString(e, "url")
                if !url.hasPrefix("http") {
                    let id = optString(e, "id")
                    if id.isEmpty {
                        skipped += 1
                        continue
                    }
                    url = "https://www.youtube.com/watch?v=" + id
                }
                var r: [String: Any] = [:]
                r["url"] = url
                r["title"] = title
                var ch = optString(e, "channel")
                if ch.isEmpty || ch == "null" { ch = optString(e, "uploader") }
                r["channel"] = ch == "null" ? "" : ch
                r["duration"] = optLong(e, "duration")
                let ts = e["thumbnails"] as? [Any]
                let th: String
                if let ts = ts, let last = ts.last as? [String: Any] {
                    th = optString(last, "url")
                } else {
                    th = optString(e, "thumbnail")
                }
                r["thumb"] = th == "null" ? "" : th
                items.append(r)
            }
        }
        let name = optString(o, "title")
        return ["url": sourceUrl, "title": name == "null" ? "" : name, "count": items.count, "skipped": skipped,
                "items": items]
    }

    /// Lower case, no accents, no punctuation, no bracketed parts – for comparing names.
    public static func norm(_ s: String?) -> String {
        var n = nz(s).lowercased().decomposedStringWithCanonicalMapping
        n = replaceAll(marks, n, "")
        n = replaceAll(bracketed, n, " ")
        n = n.replacingOccurrences(of: "&", with: " and ")
        n = trim(replaceAll(notLetterOrDigit, n, " "))
        return replaceAll(leadingThe, n, "")
    }

    private static func similarity(_ a: String, _ b: String) -> Double {
        let a = norm(a), b = norm(b)
        if a.isEmpty || b.isEmpty { return 0 }
        if same(a, b) { return 1 }
        let ua = Array(a.utf16), ub = Array(b.utf16)
        if indexOf(ua, ub) >= 0 || indexOf(ub, ua) >= 0 { return 0.8 }
        let ta = Set(words(a)), tb = Set(words(b))
        var common = 0
        for w in ta where tb.contains(w) { common += 1 }
        return Double(common) / Double(max(ta.count, tb.count))
    }

    /// Score of a Deezer search hit for the guessed artist / title and the video length.
    /// Roughly: 6+ is a confident match, below 3 is probably a different song.
    public static func score(_ hit: [String: Any], _ artist: String, _ title: String, _ durationSec: Int) -> Double {
        let ar = hit["artist"] as? [String: Any]
        var s = 3 * similarity(ar == nil ? "" : optString(ar!, "name"), artist) + 3 * titleSimilarity(hit, title)
        let d = optLong(hit, "duration")
        if durationSec > 0 && d > 0 {
            let diff = abs(d - durationSec)
            s += diff <= 3 ? 1.5 : diff <= 10 ? 0.75 : diff > 45 ? -2 : 0
        }
        return s
    }

    private static func titleSimilarity(_ hit: [String: Any], _ title: String) -> Double {
        max(similarity(optString(hit, "title"), title), similarity(optString(hit, "title_short"), title))
    }

    /// The search hits as candidate tags, best first, without weak ones.
    public static func rank(_ hits: [Any], _ artist: String, _ title: String, _ durationSec: Int,
                            _ max: Int) -> [[String: Any]] {
        var scored: [(score: Double, c: [String: Any])] = []
        var seen = Set<String>()
        for hit in hits {
            guard let h = hit as? [String: Any] else { continue }
            let sc = score(h, artist, title, durationSec)
            // other songs by the same artist are not candidates: the title has to fit too
            if sc < 3 || titleSimilarity(h, title) < 0.5 { continue }
            let al = h["album"] as? [String: Any]
            let ar = h["artist"] as? [String: Any]
            let key = norm(optString(h, "title")) + "|" + (al == nil ? "" : String(optLong(al!, "id")))
            if !seen.insert(key).inserted { continue }
            let rounded = Double(javaRound(sc * 10)) / 10.0
            let c: [String: Any] = [
                "deezerId": optLong(h, "id"),
                "title": optString(h, "title"),
                "artist": ar == nil ? "" : optString(ar!, "name"),
                "album": al == nil ? "" : optString(al!, "title"),
                "albumId": al == nil ? 0 : optLong(al!, "id"),
                "cover": al == nil ? "" : optString(al!, "cover_xl"),
                "coverSmall": al == nil ? "" : optString(al!, "cover_medium"),
                "duration": optLong(h, "duration"),
                "score": rounded,
            ]
            scored.append((rounded, c))
        }
        // stable, like Collections.sort: equal scores keep the search order
        let sorted = scored.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }
        return sorted.prefix(Swift.max(0, max)).map { $0.element.c }
    }

    // ------------------------------------------------------------ Deezer

    /// Best Deezer matches (with track / disc number and album artist filled in), best first.
    public static func lookup(_ artist: String, _ title: String, _ durationSec: Int, _ max: Int,
                              get: Get) async -> [[String: Any]] {
        var hits: [Any] = []
        do {
            let strict = "artist:\"" + artist.replacingOccurrences(of: "\"", with: "") + "\" track:\""
                + cleanTitle(title).replacingOccurrences(of: "\"", with: "") + "\""
            hits += try await search(strict, get)
            if hits.count < 3 { hits += try await search(artist + " " + title, get) }
        } catch {
            Logs.w("Deezer search failed", error)
            return []
        }
        var out = rank(hits, artist, title, durationSec, max)
        for i in out.indices {
            do {
                let t = try object(await get(api + "track/\(optLong(out[i], "deezerId"))"))
                out[i]["track"] = optLong(t, "track_position")
                out[i]["disc"] = optLong(t, "disk_number")
                out[i]["year"] = replaceAll(dashAndRest, optString(t, "release_date"), "")
                let al = try object(await get(api + "album/\(optLong(out[i], "albumId"))"))
                if let aa = al["artist"] as? [String: Any] { out[i]["albumArtist"] = optString(aa, "name") }
            } catch {
                Logs.w("Deezer details failed for " + optString(out[i], "title"), error)
            }
        }
        return out
    }

    /// Albums on Deezer for a free-text query: [{album, artist, cover, coverSmall, tracks}] (cover = large image).
    public static func albumSearch(_ query: String, _ max: Int, get: Get) async -> [[String: Any]] {
        do {
            let o = try object(await get(api + "search/album?limit=\(max)&q=" + urlEncode(query)))
            return albumsFrom(o, max)
        } catch {
            Logs.w("Deezer album search failed", error)
            return []
        }
    }

    public static func albumsFrom(_ o: [String: Any], _ max: Int) -> [[String: Any]] {
        var out: [[String: Any]] = []
        guard let d = o["data"] as? [Any] else { return out }
        for item in d where out.count < max {
            guard let a = item as? [String: Any], !optString(a, "title").isEmpty else { continue }
            var big = optString(a, "cover_xl")
            let small = optString(a, "cover_medium")
            if big.isEmpty { big = optString(a, "cover_big", small) }
            if big.isEmpty || big == "null" { continue }                    // no artwork: nothing to offer
            let artist = a["artist"] as? [String: Any]
            out.append(["album": optString(a, "title"), "artist": artist == nil ? "" : optString(artist!, "name"),
                        "cover": big, "coverSmall": small.isEmpty || small == "null" ? big : small,
                        "tracks": optLong(a, "nb_tracks")])
        }
        return out
    }

    private static func search(_ q: String, _ get: Get) async throws -> [Any] {
        let o = try object(await get(api + "search?limit=15&q=" + urlEncode(q)))
        return o["data"] as? [Any] ?? []
    }

    // ------------------------------------------------------------ Java string and regex semantics

    private static func re(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // the patterns are constants: a mistake in one shows up in the first test run
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func replaceAll(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: s.utf16.count),
                                    withTemplate: NSRegularExpression.escapedTemplate(for: with))
    }

    /// Matcher.matches(): the groups when the whole string matches, else nil.
    private static func wholeMatch(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = NSString(string: s)
        guard let m = re.firstMatch(in: s, options: [.anchored], range: NSRange(location: 0, length: ns.length)),
              m.range.location == 0, m.range.length == ns.length else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    /// Pattern.split(s, limit) with limit > 0: at most limit parts, empty parts kept.
    private static func split(_ s: String, _ re: NSRegularExpression, _ limit: Int) -> [String] {
        let ns = NSString(string: s)
        var parts: [String] = []
        var start = 0
        for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
            if parts.count == limit - 1 { break }
            if m.range.length == 0 && m.range.location == 0 { continue }
            parts.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        parts.append(ns.substring(from: start))
        return parts
    }

    /// String.split(" ") on a normalised name: trailing empty parts dropped.
    private static func words(_ s: String) -> [String] {
        var w = s.components(separatedBy: " ")
        while let last = w.last, last.isEmpty, w.count > 1 { w.removeLast() }
        return w
    }

    /// String.trim(): drops characters <= ' ' at both ends.
    private static func trim(_ s: String) -> String {
        let u = s.unicodeScalars
        guard let first = u.firstIndex(where: { $0.value > 0x20 }) else { return "" }
        let last = u.lastIndex(where: { $0.value > 0x20 })!
        return String(u[first...last])
    }

    /// String.equals: the same UTF-16 code units (Swift's == would also take canonically equal strings).
    private static func same(_ a: String, _ b: String) -> Bool {
        a.utf16.elementsEqual(b.utf16)
    }

    /// String.indexOf on UTF-16 code units, -1 when absent.
    private static func indexOf(_ s: [UInt16], _ sub: [UInt16]) -> Int {
        if sub.isEmpty { return 0 }
        if sub.count > s.count { return -1 }
        for i in 0...(s.count - sub.count) where s[i] == sub[0] {
            if Array(s[i..<(i + sub.count)]) == sub { return i }
        }
        return -1
    }

    /// URLEncoder.encode(s, "UTF-8"): form encoding, space as '+'.
    private static func urlEncode(_ s: String) -> String {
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

    /// Math.round(double).
    private static func javaRound(_ d: Double) -> Int {
        javaLong((d + 0.5).rounded(.down))
    }

    // ------------------------------------------------------------ org.json (Android) semantics

    private struct NotAnObject: Error, CustomStringConvertible {
        var description: String { "response is not a JSON object" }
    }

    /// new JSONObject(text).
    private static func object(_ text: String) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw NotAnObject()
        }
        return o
    }

    /// JSONObject.optString: strings as they are, JSON null as "null", numbers / booleans as text.
    private static func optString(_ o: [String: Any], _ key: String, _ fallback: String = "") -> String {
        switch o[key] {
        case .none: return fallback
        case let s as String: return s
        case is NSNull: return "null"
        case let x?: return "\(x)"
        }
    }

    /// JSONObject.optLong / optInt: numbers (doubles cut off), numeric strings, else the fallback.
    private static func optLong(_ o: [String: Any], _ key: String, _ fallback: Int = 0) -> Int {
        switch o[key] {
        case let i as Int: return i
        case let d as Double: return javaLong(d)
        case let n as NSNumber: return javaLong(n.doubleValue)
        case let s as String: return Double(trim(s)).map(javaLong) ?? fallback
        default: return fallback
        }
    }

    /// Java's (long) cast of a double: NaN is 0, out of range clamps.
    private static func javaLong(_ d: Double) -> Int {
        if d.isNaN { return 0 }
        if d >= 9.223372036854775807e18 { return Int.max }
        if d <= -9.223372036854775808e18 { return Int.min }
        return Int(d)
    }
}
