// Port of CrashLog.java (the parts that are not Android's): the stored crash report and its one-time "new" mark.
// Keeps the report of the last crash in a file, so it can be read in the diagnostics sheet (and copied into a bug
// report) after the next start. The app fills it from an uncaught Objective-C exception (NSSetUncaughtExceptionHandler)
// and from the crash reports iOS delivers on the next launch (MetricKit); iOS's own crash handling still runs.
import Foundation

public enum CrashLog {

    public static let FILE = "last-crash.txt"
    static let NEW = "last-crash.new"
    public static let MAX = 16 * 1024

    /// The text that is stored: when, which version and thread, then the trace (cut at MAX characters).
    /// trace: what Java's printStackTrace gives, here the exception's name and reason and its call stack.
    public static func report(_ thread: String, _ time: Int, _ version: String, _ trace: String) -> String {
        var t = trace
        if t.utf16.count > MAX {
            var u = Array(t.utf16.prefix(MAX))
            if let last = u.last, UTF16.isLeadSurrogate(last) { u.removeLast() }
            t = String(decoding: u, as: UTF16.self) + "\n…"
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date(timeIntervalSince1970: Double(time) / 1000))
            + " · version " + version + " · thread " + thread + "\n" + t
    }

    /// Stores a report and marks it new (for the one-time hint in the page). Safe to call while the app dies:
    /// plain writes, no locks. markNew false: more detail for a crash the page was told about already.
    public static func write(_ dir: URL, _ text: String, markNew: Bool = true) {
        try? Data(text.utf8).write(to: dir.appendingPathComponent(FILE, isDirectory: false))
        if markNew { try? Data("1".utf8).write(to: dir.appendingPathComponent(NEW, isDirectory: false)) }
    }

    /// When the stored report was written, nil when there is none.
    public static func written(_ dir: URL) -> Date? {
        let a = try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(FILE, isDirectory: false).path)
        return a?[.modificationDate] as? Date
    }

    /// The stored report, or "".
    public static func last(_ dir: URL) -> String {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(FILE, isDirectory: false)) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    /// True once after a crash (for a one-time hint in the page).
    public static func takeNew(_ dir: URL) -> Bool {
        let f = dir.appendingPathComponent(NEW, isDirectory: false)
        guard FileManager.default.fileExists(atPath: f.path) else { return false }
        return (try? FileManager.default.removeItem(at: f)) != nil
    }

    public static func clear(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(FILE, isDirectory: false))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(NEW, isDirectory: false))
    }
}
