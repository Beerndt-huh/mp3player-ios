// Port of AutoImport.java.
// Music folders the user picked (in the Files app; the app keeps a security-scoped bookmark for each): new MP3s in
// them (and their subfolders) are copied into the library when the app starts, now and then in the background and on
// "Scan now". A file is imported once: its key (path + size) is remembered, so a song deleted from the app does not
// come back, and a file that is already in the library (same name and size) is skipped. Playlist files (.m3u/.m3u8)
// become playlists, and "song.lrc" next to "song.mp3" gives the song its lyrics.
//
// Android's document ids are the file's path in its storage ("primary:Music/a.mp3"); here the id is the file's path.
// The state is Android's SharedPreferences "autoimport" as `<stateDir>/autoimport.json`, with the same keys and
// string values: folders ([{uri, name, bookmark}], bookmark: base64, iOS only), seen, last, playlists. Not part of
// backups. The folders' access (bookmarks, security scope) is the app's: it passes the resolved folders to `run`.
import Foundation

public final class AutoImport: @unchecked Sendable {

    public static let PREFS = "autoimport"
    static let MAX_DEPTH = 8

    /// A file found in a music folder.
    public final class Entry {
        public let docId: String
        public let name: String
        public let size: Int
        public let mime: String?
        public let uri: URL?
        /// The folder's id (to find the .lrc next to a song).
        public var parent = ""

        public init(_ docId: String, _ name: String, _ size: Int, _ mime: String?, _ uri: URL?) {
            self.docId = docId
            self.name = name
            self.size = size
            self.mime = mime
            self.uri = uri
        }

        public func key() -> String {
            docId + "|" + String(size)
        }
    }

    /// What a scan should do: copy these files, and only remember those (already in the library).
    public final class Plan {
        public var copy: [Entry] = []
        public var known: [Entry] = []
    }

    public typealias Progress = (_ done: Int, _ total: Int, _ name: String) -> Void

    public let file: URL
    /// `synchronized` in Java.
    private let lock = NSRecursiveLock()

    public init(_ stateDir: URL) {
        file = stateDir.appendingPathComponent(AutoImport.PREFS + ".json", isDirectory: false)
    }

    /// Decides per file: not an MP3 (by name or MIME type) → ignored; seen before → ignored; a library file
    /// with the same (safe) name and size exists → remembered only; otherwise copied.
    public static func plan(_ found: [Entry], _ seen: Set<String>, _ library: [String: Int]) -> Plan {
        let p = Plan()
        var inThisScan = Set<String>()
        for e in found {
            guard let name = Library.mp3Name(e.name, e.mime), e.size != 0 else { continue }
            if seen.contains(e.key()) || !inThisScan.insert(e.key()).inserted { continue }
            if let have = library[Library.safeFileName(name)], have == e.size { p.known.append(e) } else { p.copy.append(e) }
        }
        return p
    }

    /// The .lrc file with the same name in the same folder as a song, or nil.
    public static func lyricsFor(_ song: Entry, _ found: [Entry]) -> Entry? {
        var base = song.name
        if let dot = song.name.lastIndex(of: "."), dot != song.name.startIndex { base = String(song.name[..<dot]) }
        let want = base + ".lrc"
        for e in found {
            if e.parent == song.parent && Library.compareIgnoreCase(e.name, want) == 0 && e.size > 0 && e.size < 512 * 1024 {
                return e
            }
        }
        return nil
    }

    public static func isPlaylist(_ name: String?) -> Bool {
        let n = name ?? ""
        return Library.isAsciiSuffix(n, ".m3u") || Library.isAsciiSuffix(n, ".m3u8")
    }

    /// Text of a small file: UTF-8 when it is valid UTF-8, else Windows-1252 (old M3U and LRC files).
    public static func text(_ b: [UInt8]) -> String {
        var s = String.UnicodeScalarView()
        let failed = transcode(b.makeIterator(), from: UTF8.self, to: UTF32.self, stoppingOnError: true) { c in
            if let u = Unicode.Scalar(c) { s.append(u) }
        }
        if !failed { return String(s) }
        var w = String.UnicodeScalarView()
        for x in b {
            if x >= 0x80 && x <= 0x9F {
                w.append(Unicode.Scalar(cp1252[Int(x) - 0x80]) ?? "\u{FFFD}")
            } else {
                w.append(Unicode.Scalar(x))
            }
        }
        return String(w)
    }

    /// Windows-1252 for 0x80…0x9F (the rest is Latin-1); the five unassigned bytes become U+FFFD, as in Java.
    private static let cp1252: [UInt32] = [
        0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
        0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
    ]

    private static func read(_ u: URL?, _ max: Int) -> String? {
        guard let u = u else { return nil }
        do {
            if Library.length(u) > max { return nil }
            let d = try Data(contentsOf: u)
            if d.count > max { return nil }
            return text([UInt8](d))
        } catch {
            Logs.w("auto-import: cannot read \(u.lastPathComponent)", error)
            return nil
        }
    }

    // ------------------------------------------------------------ stored state

    private func prefs() -> [String: Any] { Favourites.readPrefs(file) }

    private func put(_ values: [String: String]) {
        var all = prefs()
        for (k, v) in values { all[k] = v }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let s = Library.jsonText(all) else { throw Id3.IOError("not JSON") }
            try Data(s.utf8).write(to: file, options: .atomic)
        } catch {
            Logs.w("write failed: " + file.lastPathComponent, error)
        }
    }

    private func array(_ key: String) -> [Any] {
        do {
            return try Library.parseArray(Library.optString(prefs(), key, "[]"))
        } catch {
            Logs.w("auto-import state unreadable", error)
            return []
        }
    }

    private func object(_ key: String) -> [String: Any] {
        let s = Library.optString(prefs(), key, "{}")
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    /// [{uri, name, bookmark}]
    public func folders() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return array("folders").compactMap { $0 as? [String: Any] }
    }

    private func saveFolders(_ fs: [[String: Any]]) {
        put(["folders": Library.jsonText(fs) ?? "[]"])
    }

    private func seen() -> Set<String> {
        Set(array("seen").compactMap { Library.jsonString($0) })
    }

    /// Folders with whether the app may still read them, and the last scan: {folders:[{uri,name,ok}], last:{…}}.
    public func json(_ ok: (_ folder: [String: Any]) -> Bool) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        var out: [Any] = []
        for f in folders() {
            out.append(["uri": Library.optString(f, "uri", ""), "name": Library.optString(f, "name", ""), "ok": ok(f)])
        }
        return ["folders": out, "last": object("last")]
    }

    /// Adds a picked folder to the list (once). Returns false when it is there already.
    @discardableResult
    public func add(_ uri: String, _ name: String, _ bookmark: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var fs = folders()
        if fs.contains(where: { Library.optString($0, "uri", "") == uri }) { return false }
        fs.append(["uri": uri, "name": name, "bookmark": bookmark])
        saveFolders(fs)
        Logs.i("music folder added: " + uri)
        return true
    }

    /// A refreshed bookmark for a folder (the old one went stale).
    public func updateBookmark(_ uri: String, _ bookmark: String) {
        lock.lock()
        defer { lock.unlock() }
        saveFolders(folders().map { f in
            var f = f
            if Library.optString(f, "uri", "") == uri { f["bookmark"] = bookmark }
            return f
        })
    }

    public func remove(_ uri: String) {
        lock.lock()
        defer { lock.unlock() }
        saveFolders(folders().filter { Library.optString($0, "uri", "") != uri })
        Logs.i("music folder removed: " + uri)
    }

    // ------------------------------------------------------------ scanning

    /// Lists the files below a folder (subfolders up to MAX_DEPTH deep; hidden folders are skipped). iCloud files
    /// that are not on the phone yet show up as ".name.icloud": `placeholder` gets the real file's URL for them, so
    /// the app can ask for the download (they are imported by a later scan).
    public static func walk(_ dir: URL, _ depth: Int, _ out: inout [Entry], _ placeholder: ((URL) -> Void)? = nil) {
        let fm = FileManager.default
        var dirs: [URL] = []
        do {
            let names = try fm.contentsOfDirectory(atPath: dir.path).sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
            for name in names {
                let u = dir.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    if !name.hasPrefix(".") { dirs.append(u) }
                    continue
                }
                if name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > 8 {
                    placeholder?(dir.appendingPathComponent(String(name.dropFirst().dropLast(7))))
                    continue
                }
                let e = Entry(u.path, name, Library.length(u), nil, u)
                e.parent = dir.path
                out.append(e)
            }
        } catch {
            Logs.w("music folder unreadable: \(dir.lastPathComponent)", error)
        }
        if depth < MAX_DEPTH { for d in dirs { walk(d, depth + 1, &out, placeholder) } }
    }

    /// Copies new MP3s from all music folders into the library (blocks: run it in the background).
    /// folders: each stored folder's uri and its resolved folder (nil: no access any more); the app keeps access to
    /// them while this runs. Returns {time, folders, added, lyrics, playlists, skipped, failed, unreadable}.
    @discardableResult
    public func run(_ lib: Library, _ folders: [(uri: String, dir: URL?)], _ progress: Progress?,
                    placeholder: ((URL) -> Void)? = nil) -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        let t0 = Library.nowMs()
        var found: [Entry] = []
        var unreadable = 0
        for f in folders {
            guard let dir = f.dir else {
                unreadable += 1
                continue
            }
            AutoImport.walk(dir, 0, &found, placeholder)
        }
        var have: [String: Int] = [:]
        for t in lib.tracks() { have[t.id] = t.size }
        var seen = seen()
        let plan = AutoImport.plan(found, seen, have)
        for e in plan.known { seen.insert(e.key()) }

        var added = 0, failed = 0, lyrics = 0, playlists = 0
        var renamed: [String: String] = [:]          // file name in the folder → name in the library
        for e in plan.known { renamed[e.name] = Library.safeFileName(Library.mp3Name(e.name, e.mime) ?? e.name) }
        var lrc: [(URL, Entry)] = []
        for (i, e) in plan.copy.enumerated() {
            let name = Library.safeFileName(Library.mp3Name(e.name, e.mime) ?? e.name)
            progress?(i + 1, plan.copy.count, name)
            var dest = lib.musicDir().appendingPathComponent(name, isDirectory: false)
            if FileManager.default.fileExists(atPath: dest.path) { dest = lib.uniqueFile(name) }
            if AutoImport.copy(e.uri, dest) {
                added += 1
                seen.insert(e.key())
                renamed[e.name] = dest.lastPathComponent
                if let l = AutoImport.lyricsFor(e, found) { lrc.append((dest, l)) }
            } else {
                failed += 1
            }
        }
        if added > 0 { lib.scan() }
        // lyrics from "song.lrc" next to "song.mp3" (only for songs without lyrics of their own)
        for (song, l) in lrc {
            guard let text = AutoImport.read(l.uri, 512 * 1024), !Id3.jtrim(text).isEmpty,
                  lib.lyrics(song.lastPathComponent).isEmpty else { continue }
            if lib.setTags(song.lastPathComponent, ["lyrics": Id3.jtrim(text)], nil, false) == nil { lyrics += 1 }
        }
        if lyrics > 0 { lib.scan() }
        // playlist files: a new one becomes a playlist; a changed one updates the playlist it made (if still there)
        var made = object("playlists")
        for e in found {
            if !AutoImport.isPlaylist(e.name) || seen.contains(e.key()) { continue }
            guard let text = AutoImport.read(e.uri, 1 << 20) else { continue }
            seen.insert(e.key())
            let m = M3u.match(M3u.parse(text), lib.tracks(), renamed)
            if m.ids.isEmpty { continue }
            let pid = Library.optString(made, e.docId, "")
            if pid.isEmpty {
                if let id = lib.addPlaylist(Library.playlistName(e.name), m.ids) { made[e.docId] = id }
                playlists += 1
            } else {
                let all: [Any] = lib.playlists().map { item in
                    guard var p = item as? [String: Any], Library.optString(p, "id", "") == pid else { return item }
                    p["items"] = m.ids
                    return p
                }
                if let s = Library.jsonText(all) { lib.savePlaylists(s) }
            }
        }
        let res: [String: Any] = [
            "time": Library.nowMs(), "folders": folders.count, "added": added, "lyrics": lyrics, "playlists": playlists,
            "skipped": found.count - plan.copy.count, "failed": failed, "unreadable": unreadable,
        ]
        let seenList = seen.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        put(["seen": Library.jsonText(seenList) ?? "[]", "last": Library.jsonText(res) ?? "{}",
             "playlists": Library.jsonText(made) ?? "{}"])
        Logs.i("auto-import: \(found.count) files in \(folders.count) folders, \(added) added, \(failed) failed, "
               + "\(Library.nowMs() - t0) ms")
        return res
    }

    /// Copies through a ".part" file, so a half-copied song never shows up in the library. The copy gets the
    /// time of the import (as on Android: "Recently added" shows it first).
    private static func copy(_ from: URL?, _ dest: URL) -> Bool {
        let fm = FileManager.default
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(dest.lastPathComponent + ".part")
        do {
            guard let from = from else { throw Id3.IOError("no file") }
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: from, to: tmp)
            try fm.moveItem(at: tmp, to: dest)
            Library.setLastModified(dest, Library.nowMs())
            return true
        } catch {
            Logs.w("auto-import failed: " + dest.lastPathComponent, error)
            try? fm.removeItem(at: tmp)
            return false
        }
    }
}
