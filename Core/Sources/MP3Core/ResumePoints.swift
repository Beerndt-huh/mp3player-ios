// Port of ResumePoints.java.
// Where you stopped in long songs (audiobooks, DJ mixes, live recordings over 20 minutes): playing one of them again
// continues there. Kept for the last `MAX` such songs; a song heard to (nearly) the end starts over next time.
// Android keeps them in the SharedPreferences file "resume" under the key "points", as a JSON array
// [[id, ms], …] (oldest first) written as a string; here the same key and string value live in `<dir>/resume.json`
// ({"points": "[[\"book.mp3\",600000],…]"}). Lists are `[Any]` (org.json's JSONArray).
import Foundation

public final class ResumePoints: @unchecked Sendable {

    public static let PREFS = "resume"
    static let KEY = "points"
    public static let LONG_MS = 20 * 60_000
    public static let MARGIN_MS = 60_000
    public static let MAX = 50

    /// The preferences file: a JSON object of key → value, like SharedPreferences.getAll().
    public let file: URL
    /// `synchronized` in Java.
    private let lock = NSRecursiveLock()

    /// dir: the folder for the preferences file (created when the first position is saved).
    public init(_ dir: URL) {
        file = dir.appendingPathComponent(ResumePoints.PREFS + ".json", isDirectory: false)
    }

    /// 1: keep this position; -1: forget the song's position (finished); 0: leave as it is.
    public static func decide(_ durationMs: Int, _ positionMs: Int) -> Int {
        if durationMs < LONG_MS { return 0 }
        if positionMs >= durationMs - MARGIN_MS { return -1 }
        return positionMs >= MARGIN_MS ? 1 : 0
    }

    /// Puts or removes a song's position in [[id, ms], …] (oldest first); the oldest go beyond MAX.
    public static func update(_ list: [Any], _ id: String, _ durationMs: Int, _ positionMs: Int) -> [Any] {
        let d = decide(durationMs, positionMs)
        if d == 0 { return list }
        var out: [Any] = []
        for item in list {
            if let e = item as? [Any], id != entryId(e) { out.append(e) }
        }
        if d > 0 { out.append([id, positionMs] as [Any]) }
        if out.count <= MAX { return out }
        return Array(out.suffix(MAX))
    }

    public static func find(_ list: [Any], _ id: String) -> Int {
        for item in list {
            if let e = item as? [Any], id == entryId(e) {
                return e.count > 1 ? Library.optLong(["v": e[1]], "v", 0) : 0      // optLong(1, 0)
            }
        }
        return 0
    }

    /// optString(0): the first value as text, "" when there is none.
    private static func entryId(_ e: [Any]) -> String {
        e.isEmpty ? "" : Library.jsonString(e[0]) ?? ""
    }

    private func load() -> [Any] {
        do {
            return try Library.parseArray(try Favourites.getString(file, ResumePoints.KEY, "[]"))
        } catch {
            return []
        }
    }

    public func save(_ id: String, _ durationMs: Int, _ positionMs: Int) {
        lock.lock()
        defer { lock.unlock() }
        if ResumePoints.decide(durationMs, positionMs) == 0 { return }
        guard let s = Library.jsonText(ResumePoints.update(load(), id, durationMs, positionMs)) else {
            Logs.w("resume point: not JSON")
            return
        }
        Favourites.putString(file, ResumePoints.KEY, s)
    }

    /// The position to continue a song at, 0 if none.
    public func get(_ id: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return ResumePoints.find(load(), id)
    }
}
