// Port of Logs.java: keeps the last entries in memory for the diagnostics sheet. The app adds os_log output
// through `Logs.sink`; the core itself only needs Foundation.
import Foundation

public enum Logs {
    static let keep = 80
    private static let lock = NSLock()
    private static var entries: [String] = []

    /// Extra output for every entry (the app sets it to os_log). Called outside the lock.
    nonisolated(unsafe) public static var sink: ((_ warning: Bool, _ line: String) -> Void)?

    public static func i(_ msg: String) { log(false, msg, nil) }

    public static func w(_ msg: String, _ error: Error? = nil) { log(true, msg, error) }

    private static func log(_ warning: Bool, _ msg: String, _ error: Error?) {
        let line = error.map { "\(msg): \($0)" } ?? msg
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        let entry = f.string(from: Date()) + (warning ? " W " : " I ") + line
        lock.lock()
        entries.append(entry)
        if entries.count > keep { entries.removeFirst(entries.count - keep) }
        lock.unlock()
        sink?(warning, line)
    }

    /// The last entries, oldest first.
    public static func recent() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }
}
