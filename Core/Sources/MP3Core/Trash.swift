// Port of Trash.java.
// Deleted songs wait here for `keepMs` before they are really removed, so a delete can be undone. Each entry
// remembers what the delete took away besides the file (favourite, last play, playlist positions) so a restore
// puts it back. Files are named "<time>-<file name>" (the same song can be deleted twice); the index is
// trash.json in the same folder (a JSON array of entry objects, the same file Android writes). Foundation only.
// Entries are JSON objects as `[String: Any]` (org.json's JSONObject); arrays are `[Any]`.
import Foundation

public final class Trash: @unchecked Sendable {

    public static let keepMs = 30 * 24 * 3600 * 1000
    public static let index = "trash.json"

    private let dir: URL
    /// `synchronized` in Java; recursive because newest() calls list().
    private let lock = NSRecursiveLock()
    private static let fm = FileManager.default

    public init(_ dir: URL) {
        self.dir = dir
    }

    /// Moves a song into the trash. extra: {fav, played, playlists: [{id, pos}]} (stored with the entry).
    /// Returns the entry's key, or nil when the file could not be moved.
    @discardableResult
    public func put(_ song: URL, _ now: Int, _ extra: [String: Any]?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if !Self.isFile(song) { return nil }
        try? Self.fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = song.lastPathComponent
        var key = "\(now)-\(name)"
        var dest = child(key)
        var n = 2
        while Self.exists(dest) {
            key = "\(now)-\(n)-\(name)"
            dest = child(key)
            n += 1
        }
        if !Self.move(song, dest) { return nil }
        var e = extra ?? [:]
        e["key"] = key
        e["id"] = name
        e["at"] = now
        e["size"] = Self.length(dest)
        var all = readIndex()
        all.append(e)
        save(all)
        return key
    }

    /// Entries newest first; entries whose file is gone are dropped.
    public func list() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        let all = readIndex()
        var l: [[String: Any]] = []
        for item in all {
            if let e = item as? [String: Any], Self.isFile(child(Self.optString(e, "key", "?"))) { l.append(e) }
        }
        if l.count != all.count { save(l) }
        // stable, like Collections.sort
        return l.enumerated().sorted { a, b in
            let x = Self.optLong(a.element, "at"), y = Self.optLong(b.element, "at")
            return x != y ? x > y : a.offset < b.offset
        }.map { $0.element }
    }

    public func file(_ key: String) -> URL {
        let name = Self.fileName(key)
        return name.isEmpty ? dir : child(name)
    }

    /// The newest entry for a song id, or nil.
    public func newest(_ id: String) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        for e in list() where id == Self.optString(e, "id") { return e }
        return nil
    }

    /// Moves an entry back into musicDir and removes it from the trash. A song with the same name that was added in
    /// the meantime is kept: the restored one gets a " (2)" name. Returns the entry with "id" set to the name it got,
    /// or nil when there is no such entry. Throws when the file cannot be moved back.
    public func restore(_ key: String, _ musicDir: URL) throws -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        let all = readIndex()
        var rest: [Any] = []
        var found: [String: Any]?
        for item in all {
            guard let e = item as? [String: Any] else { continue }
            if found == nil && key == Self.optString(e, "key") { found = e } else { rest.append(e) }
        }
        guard var entry = found else { return nil }
        let src = file(key)
        if !Self.isFile(src) {
            save(rest)
            return nil
        }
        let dest = Self.unique(musicDir, Self.optString(entry, "id"))
        if !Self.move(src, dest) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "could not move \(key) back"])
        }
        save(rest)
        entry["id"] = dest.lastPathComponent
        return entry
    }

    /// Removes entries older than keepMs (all of them with all = true). Returns the song ids that were removed.
    public func purge(_ now: Int, _ all: Bool) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let l = readIndex()
        var keep: [[String: Any]] = []
        var gone: [String] = []
        for item in l {
            guard let e = item as? [String: Any] else { continue }
            if all || now - Self.optLong(e, "at") > Self.keepMs {
                Self.delete(file(Self.optString(e, "key", "?")))
                gone.append(Self.optString(e, "id"))
            } else {
                keep.append(e)
            }
        }
        // files without an entry (an interrupted delete) go too, once they are old enough
        if let files = try? Self.fm.contentsOfDirectory(atPath: dir.path) {
            let known = Set(keep.map { Self.optString($0, "key") })
            for name in files {
                if name == Self.index || known.contains(name) { continue }
                let f = child(name)
                if all || now - Self.lastModified(f) > Self.keepMs { Self.delete(f) }
            }
        }
        if !gone.isEmpty || l.count != keep.count { save(keep) }
        return gone
    }

    /// items with id inserted at pos (clamped); unchanged when it is there already.
    public static func insertAt(_ items: [Any], _ id: String, _ pos: Int) -> [Any] {
        for item in items where id == (jsonString(item) ?? "") { return items }
        var out: [Any] = []
        let at = max(0, min(pos, items.count))
        for (i, item) in items.enumerated() {
            if i == at { out.append(id) }
            out.append(item)
        }
        if at == items.count { out.append(id) }
        return out
    }

    public static func unique(_ dir: URL, _ name: String) -> URL {
        var f = dir.appendingPathComponent(name, isDirectory: false)
        if !exists(f) { return f }
        let u = Array(name.utf16)
        let dot = u.lastIndex(of: 0x2e) ?? -1                    // '.'
        let base = dot > 0 ? String(decoding: u[..<dot], as: UTF16.self) : name
        let ext = dot > 0 ? String(decoding: u[dot...], as: UTF16.self) : ""
        var n = 2
        while true {
            f = dir.appendingPathComponent(base + " (\(n))" + ext, isDirectory: false)
            if !exists(f) { return f }
            n += 1
        }
    }

    // ------------------------------------------------------------ files

    private func child(_ name: String) -> URL {
        dir.appendingPathComponent(name, isDirectory: false)
    }

    private func readIndex() -> [Any] {
        let f = child(Self.index)
        if !Self.isFile(f) { return [] }
        do {
            guard let a = try JSONSerialization.jsonObject(with: Data(contentsOf: f)) as? [Any] else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "not a JSON array"])
            }
            return a
        } catch {
            Logs.w("trash index unreadable", error)
            return []
        }
    }

    /// Writes the index through a temporary file, so a crash never leaves half an index.
    private func save(_ all: [Any]) {
        try? Self.fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            guard JSONSerialization.isValidJSONObject(all) else {
                throw CocoaError(.fileWriteInapplicableStringEncoding,
                                 userInfo: [NSLocalizedDescriptionKey: "entry is not JSON"])
            }
            let data = try JSONSerialization.data(withJSONObject: all, options: [.withoutEscapingSlashes])
            try data.write(to: child(Self.index), options: .atomic)
        } catch {
            Logs.w("trash index not saved", error)
        }
    }

    /// Rename, or copy + delete when that fails (another file system). Keeps the file time.
    private static func move(_ from: URL, _ to: URL) -> Bool {
        let m = (try? fm.attributesOfItem(atPath: from.path))?[.modificationDate] as? Date
        if (try? fm.moveItem(at: from, to: to)) != nil { return true }
        do {
            try Data(contentsOf: from).write(to: to)
        } catch {
            try? fm.removeItem(at: to)
            return false
        }
        if let m = m { try? fm.setAttributes([.modificationDate: m], ofItemAtPath: to.path) }
        return (try? fm.removeItem(at: from)) != nil
    }

    /// Like java.io.File.delete(): a file, or a directory only when it is empty.
    private static func delete(_ f: URL) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: f.path, isDirectory: &isDir) else { return }
        if isDir.boolValue && !((try? fm.contentsOfDirectory(atPath: f.path))?.isEmpty ?? false) { return }
        try? fm.removeItem(at: f)
    }

    private static func isFile(_ f: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: f.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private static func exists(_ f: URL) -> Bool {
        fm.fileExists(atPath: f.path)
    }

    private static func length(_ f: URL) -> Int {
        ((try? fm.attributesOfItem(atPath: f.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Milliseconds since 1970, 0 when unknown (File.lastModified()).
    private static func lastModified(_ f: URL) -> Int {
        guard let d = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date else { return 0 }
        return Int(d.timeIntervalSince1970 * 1000)
    }

    /// new File(key).getName(): the part after the last '/'.
    private static func fileName(_ path: String) -> String {
        var p = Substring(path)
        while p.count > 1 && p.hasSuffix("/") { p = p.dropLast() }
        if let slash = p.lastIndex(of: "/") { return String(p[p.index(after: slash)...]) }
        return String(p)
    }

    // ------------------------------------------------------------ org.json (Android) semantics

    /// JSONObject.optString: strings as they are, JSON null as "null", numbers / booleans as text.
    private static func jsonString(_ v: Any?) -> String? {
        switch v {
        case .none: return nil
        case let s as String: return s
        case is NSNull: return "null"
        case let x?: return "\(x)"
        }
    }

    private static func optString(_ o: [String: Any], _ key: String, _ fallback: String = "") -> String {
        jsonString(o[key]) ?? fallback
    }

    /// JSONObject.optLong: numbers (doubles cut off), numeric strings, else the fallback.
    private static func optLong(_ o: [String: Any], _ key: String, _ fallback: Int = 0) -> Int {
        switch o[key] {
        case let i as Int: return i
        case let d as Double: return javaLong(d)
        case let n as NSNumber: return javaLong(n.doubleValue)
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces)).map(javaLong) ?? fallback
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
