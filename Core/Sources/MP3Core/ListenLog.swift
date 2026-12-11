// Port of ListenLog.java.
// Listening history for the stats sheet: one entry per day with the time listened, and how often each song and
// artist was counted that day: {"2026-11-22": {"ms": 1234, "t": {"file.mp3": 2}, "a": {"Artist": 2}}}; days older
// than 800 are dropped. Android keeps it in the SharedPreferences file "stats" under the key "listenlog" (a JSON
// string); here the same key and string value live in `<dir>/stats.json`, next to ArtistStats' keys in that file.
// The summing logic is plain JSON in / JSON out (`summary`, `wrapped`) so it can be tested on its own.
import Foundation

public final class ListenLog: @unchecked Sendable {

    static let PREFS = "stats"
    static let KEY = "listenlog"
    static let KEEP_DAYS = 800      // two years: last year stays available for its review

    public let file: URL

    public init(_ dir: URL) {
        file = dir.appendingPathComponent(ListenLog.PREFS + ".json", isDirectory: false)
    }

    // ------------------------------------------------------------ pure logic

    /// yyyy-MM-dd in the phone's time zone.
    static func dayKey(_ millis: Int) -> String {
        let c = calendar().dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(millis) / 1000))
        return String(format: "%04ld-%02ld-%02ld", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func calendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        return c
    }

    /// First day (inclusive) of a period ending today: days = 1 is today only, 7 the last week, 0 = no limit.
    static func firstDay(_ now: Int, _ days: Int) -> String {
        if days <= 0 { return "" }
        let d = Date(timeIntervalSince1970: Double(now) / 1000)
        let back = calendar().date(byAdding: .day, value: -(days - 1), to: d) ?? d
        return dayKey(Int((back.timeIntervalSince1970 * 1000).rounded(.down)))
    }

    static func addTime(_ log: inout [String: Any], _ day: String, _ ms: Int) {
        if ms <= 0 { return }
        var d = log[day] as? [String: Any] ?? [:]
        d["ms"] = Library.optLong(d, "ms", 0) + ms
        log[day] = d
    }

    static func addPlay(_ log: inout [String: Any], _ day: String, _ id: String, _ artists: [String]) {
        var d = log[day] as? [String: Any] ?? [:]
        bump(&d, "t", id)
        for a in artists { bump(&d, "a", a) }
        log[day] = d
    }

    private static func bump(_ d: inout [String: Any], _ field: String, _ name: String) {
        if Id3.jtrim(name).isEmpty { return }
        var m = d[field] as? [String: Any] ?? [:]
        m[name] = Library.optInt(m, name, 0) + 1
        d[field] = m
    }

    /// Removes days before the cut-off (a yyyy-MM-dd key; day keys compare correctly as text).
    static func prune(_ log: inout [String: Any], _ oldestKept: String) {
        for k in Array(log.keys) where before(k, oldestKept) { log.removeValue(forKey: k) }
    }

    /// Drops a deleted song from the history so it does not linger in the top list.
    static func forget(_ log: inout [String: Any], _ id: String) {
        for k in Array(log.keys) {
            guard var d = log[k] as? [String: Any], var t = d["t"] as? [String: Any] else { continue }
            t.removeValue(forKey: id)
            d["t"] = t
            log[k] = d
        }
    }

    /// String.compareTo(...) < 0 (UTF-16 order, as Java).
    private static func before(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16)
    }

    /// Totals for all days from firstDay on (empty = everything):
    /// {minutes, plays, days, topTracks:[{id, plays}], topArtists:[{name, plays}]} with the top n of each.
    /// "days" counts the days with any listening.
    static func summary(_ log: [String: Any], _ firstDay: String, _ n: Int) -> [String: Any] {
        summaryRange(log, firstDay, "9999-99-99", n)
    }

    /// Like `summary` but only for the days from firstDay to lastDay (both inclusive).
    static func summaryRange(_ log: [String: Any], _ firstDay: String, _ lastDay: String, _ n: Int) -> [String: Any] {
        var ms = 0, plays = 0, days = 0
        var tracks: [String: Int] = [:], artists: [String: Int] = [:]
        for (k, v) in log {
            if before(k, firstDay) || before(lastDay, k) { continue }
            guard let d = v as? [String: Any] else { continue }
            let dms = Library.optLong(d, "ms", 0)
            let t = d["t"] as? [String: Any], a = d["a"] as? [String: Any]
            ms += dms
            if dms > 0 || t != nil { days += 1 }
            plays += sum(t, &tracks)
            _ = sum(a, &artists)
        }
        return [
            "minutes": round(Double(ms) / 60000),
            "plays": plays,
            "days": days,
            "topTracks": top(tracks, "id", n),
            "topArtists": top(artists, "name", n),
        ]
    }

    /// The year in review ("Wrapped") for one calendar year: the `summary` fields with the complete top lists, plus
    /// {songs, artists} (how many different ones), {busiest, busiestMinutes} (the day with the most listening, "" if
    /// none), {streak} (most days in a row with music), {months} (minutes per month, 12 numbers), {topMonth} (0-11,
    /// -1 if nothing was played) and {first} (first day with music this year – the history only starts when the app
    /// began recording).
    static func wrapped(_ log: [String: Any], _ year: Int) -> [String: Any] {
        let from = String(format: "%04ld-01-01", year)
        let to = String(format: "%04ld-12-31", year)
        var out = summaryRange(log, from, to, Int.max)
        var month = [Int](repeating: 0, count: 12)
        var active = Set<String>()
        var busiest = ""
        var busiestMs = 0
        for (k, v) in log {
            if before(k, from) || before(to, k) { continue }
            guard let d = v as? [String: Any] else { continue }
            let ms = Library.optLong(d, "ms", 0)
            if ms > 0 || d["t"] is [String: Any] { active.insert(k) }
            let u = Array(k.utf16)
            guard u.count >= 7, let mm = Int(String(decoding: u[5..<7], as: UTF16.self)) else { continue }
            let m = mm - 1
            if m >= 0 && m < 12 { month[m] += ms }
            // the earliest day wins a tie, so the result does not depend on the key order
            if ms > busiestMs || (ms == busiestMs && ms > 0 && before(k, busiest)) {
                busiestMs = ms
                busiest = k
            }
        }
        let sortedActive = active.sorted(by: before)
        var streak = 0, run = 0
        var prev: Int?
        for k in sortedActive {
            guard let d = epochDay(k) else { continue }
            run = prev != nil && d - prev! == 1 ? run + 1 : 1
            streak = max(streak, run)
            prev = d
        }
        var months: [Int] = []
        var top = -1
        var topMs = 0
        for m in 0..<12 {
            months.append(round(Double(month[m]) / 60000))
            if month[m] > topMs {
                topMs = month[m]
                top = m
            }
        }
        out["year"] = year
        out["songs"] = (out["topTracks"] as? [Any])?.count ?? 0
        out["artists"] = (out["topArtists"] as? [Any])?.count ?? 0
        out["busiest"] = busiest
        out["busiestMinutes"] = round(Double(busiestMs) / 60000)
        out["streak"] = streak
        out["months"] = months
        out["topMonth"] = top
        out["first"] = sortedActive.first ?? ""
        return out
    }

    /// LocalDate.parse(yyyy-MM-dd).toEpochDay(), nil for anything that is not a real date.
    static func epochDay(_ k: String) -> Int? {
        let u = Array(k.utf8)
        guard u.count == 10, u[4] == 0x2D, u[7] == 0x2D else { return nil }
        func num(_ r: Range<Int>) -> Int? {
            var n = 0
            for i in r {
                guard u[i] >= 0x30 && u[i] <= 0x39 else { return nil }
                n = n * 10 + Int(u[i] - 0x30)
            }
            return n
        }
        guard let y = num(0..<4), let m = num(5..<7), let d = num(8..<10), (1...12).contains(m) else { return nil }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard d >= 1 && d <= lengths[m - 1] else { return nil }
        // days from civil (Howard Hinnant's algorithm)
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// Math.round for the non-negative numbers here.
    private static func round(_ x: Double) -> Int {
        Int((x + 0.5).rounded(.down))
    }

    private static func sum(_ m: [String: Any]?, _ into: inout [String: Int]) -> Int {
        guard let m else { return 0 }
        var total = 0
        for k in m.keys {
            let v = Library.optInt(m, k, 0)
            total += v
            into[k, default: 0] += v
        }
        return total
    }

    private static func top(_ m: [String: Int], _ field: String, _ n: Int) -> [Any] {
        // most plays first; equal counts alphabetically so the order is stable
        let list = Library.sorted(Array(m)) { x, y in
            let c = y.value - x.value
            return c != 0 ? c : Library.compareIgnoreCase(x.key, y.key)
        }
        return list.prefix(n).map { [field: $0.key, "plays": $0.value] as [String: Any] }
    }

    // ------------------------------------------------------------ storage

    private func load() -> [String: Any] {
        do {
            let s = try Favourites.getString(file, ListenLog.KEY, "{}")
            return try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] ?? [:]
        } catch {
            return [:]
        }
    }

    private func save(_ log: [String: Any]) {
        var log = log
        ListenLog.prune(&log, ListenLog.firstDay(Library.nowMs(), ListenLog.KEEP_DAYS))
        guard let s = Library.jsonText(log) else { return }
        Favourites.putString(file, ListenLog.KEY, s)
    }

    /// Adds time listened (milliseconds of actual playback) to today.
    public func addTime(_ ms: Int) {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var log = load()
        ListenLog.addTime(&log, ListenLog.dayKey(Library.nowMs()), ms)
        save(log)
    }

    /// One counted listen of a song by these artists, today.
    public func addPlay(_ id: String, _ artists: [String]) {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var log = load()
        ListenLog.addPlay(&log, ListenLog.dayKey(Library.nowMs()), id, artists)
        save(log)
    }

    public func forget(_ id: String) {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        var log = load()
        ListenLog.forget(&log, id)
        save(log)
    }

    /// Stats for the last `days` days (0 = all time) as a JSON string, see `summary`.
    public func summaryJson(_ days: Int) -> String {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        return Library.jsonText(ListenLog.summary(load(), ListenLog.firstDay(Library.nowMs(), days), 20)) ?? "{}"
    }

    /// The year in review for a calendar year as a JSON string, see `wrapped`.
    public func wrappedJson(_ year: Int) -> String {
        StatsPrefs.lock.lock()
        defer { StatsPrefs.lock.unlock() }
        return Library.jsonText(ListenLog.wrapped(load(), year)) ?? "{}"
    }
}
