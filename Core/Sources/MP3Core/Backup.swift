// Port of Backup.java.
// Backup file (a zip): backup.json first (format, date, counts and the stored settings: listening stats,
// favourites, release alerts, sound, history), then playlists.json, the covers picked for playlists
// (playlist-covers/) and, if asked for, the songs under music/.
// Restoring replaces those settings and the playlists and adds the songs that are not in the library yet.
// Not included: the play queue, music folder permissions (they belong to this phone) and caches.
//
// The file is the same on both platforms, so a backup moves between Android and iOS. Android's SharedPreferences
// "<name>" are `<stateDir>/<name>.json` here (a JSON object of key → value); in backup.json each value is stored
// with its Java type ({"t": "s"|"b"|"i"|"l"|"f"|"set", "v": value}) so Android gets back exactly what it wrote.
// The zip is written and read with ZIPFoundation; like Java's ZipOutputStream, the manifest and playlists are
// deflated and the songs are not compressed (MP3s do not shrink).
import Foundation
import ZIPFoundation

public enum Backup {

    public static let FORMAT = 1
    public static let MANIFEST = "backup.json"
    public static let PLAYLISTS = "playlists.json"
    public static let MUSIC = "music/"
    /// Covers picked for playlists: playlist-covers/<id>.jpg (older backups have none; older apps skip them).
    public static let PLAYLIST_COVERS = Library.PLAYLIST_COVERS + "/"
    /// Preferences files that go into a backup (ListenLog and ArtistStats share "stats"; "releases" is
    /// ReleaseChecker's, then AudioFx.PREFS and History.PREFS).
    public static let PREFS = ["stats", "favourites", "releases", AudioFx.PREFS, History.PREFS]

    /// (done, total, name) for each song written or read.
    public typealias Progress = (_ done: Int, _ total: Int, _ name: String) -> Void

    // ------------------------------------------------------------ preferences as typed JSON

    /// {key: {"t": "s"|"b"|"i"|"l"|"f"|"set", "v": value}} so the types survive the round trip. Java knows each
    /// value's type; here it is read from the JSON: booleans "b", whole numbers "i" (or "l" when they do not fit in
    /// an int), other numbers "f", arrays "set" (of strings), strings "s". Other values are skipped.
    public static func prefsJson(_ all: [String: Any]) -> [String: Any] {
        var o: [String: Any] = [:]
        for (k, v) in all {
            let t: String
            var out: Any = v
            if let s = v as? String {
                t = "s"
                out = s
            } else if let n = v as? NSNumber {
                // JSON booleans are NSNumbers too: their type code is "c" on every platform
                let code = String(cString: n.objCType)
                if code == "c" {
                    t = "b"
                    out = n.boolValue
                } else if code != "d" && code != "f" {
                    let x = n.int64Value
                    t = x >= Int64(Int32.min) && x <= Int64(Int32.max) ? "i" : "l"
                    out = Int(x)
                } else {
                    t = "f"
                    out = n.doubleValue
                }
            } else if let a = v as? [Any] {
                t = "set"
                out = a.map { Library.jsonString($0) ?? "null" }
            } else {
                continue
            }
            o[k] = ["t": t, "v": out] as [String: Any]
        }
        return o
    }

    /// The values to store from typed ones (what putPrefs writes into the cleared editor; unknown types skipped).
    public static func putPrefs(_ typed: [String: Any]) -> [String: Any] {
        var e: [String: Any] = [:]
        for (k, x) in typed {
            guard let x = x as? [String: Any] else { continue }
            switch Library.optString(x, "t", "") {
            case "s": e[k] = Library.optString(x, "v", "")
            case "b": e[k] = Library.optBoolean(x, "v", false)
            case "i", "l": e[k] = Library.optLong(x, "v", 0)
            case "f": e[k] = Double(Float(Library.optDouble(x, "v", .nan)))
            case "set":
                var set: [String] = []
                for item in x["v"] as? [Any] ?? [] {
                    let s = Library.jsonString(item) ?? ""
                    if !set.contains(s) { set.append(s) }
                }
                e[k] = set
            default: break
            }
        }
        return e
    }

    /// `<dir>/<name>.json`: the preferences file of that name.
    public static func prefsFile(_ dir: URL, _ name: String) -> URL {
        dir.appendingPathComponent(name + ".json", isDirectory: false)
    }

    // ------------------------------------------------------------ the zip

    /// Writes the backup to a new file: manifest, the extra files (name → content) and the songs (not compressed).
    /// The file must not exist yet.
    public static func writeZip(_ dest: URL, _ manifest: [String: Any], _ files: [(String, Data)], _ music: [URL],
                                _ p: Progress?) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        do {
            let z = try Archive(url: dest, accessMode: .create)
            guard let m = Library.jsonText(manifest) else { throw Id3.IOError("the backup data is not JSON") }
            try put(z, MANIFEST, Data(m.utf8))
            for (name, data) in files { try put(z, name, data) }
            for (i, f) in music.enumerated() {
                let name = f.lastPathComponent
                p?(i + 1, music.count, name)
                let h = try FileHandle(forReadingFrom: f)
                defer { try? h.close() }
                let size = Int64(Library.length(f))
                let time = toZipTime(Date(timeIntervalSince1970: Double(Library.lastModified(f)) / 1000))
                try z.addEntry(with: MUSIC + name, type: .file, uncompressedSize: size, modificationDate: time,
                               compressionMethod: .none) { pos, n in
                    try h.seek(toOffset: UInt64(pos))
                    return try h.read(upToCount: n) ?? Data()
                }
            }
        } catch {
            try? fm.removeItem(at: dest)        // no half-written backup
            throw error
        }
    }

    // Zip entry times are MS-DOS date and time fields without a time zone. Java writes and reads them in local
    // time; ZIPFoundation in UTC. These two shift the time so the fields hold local time, as on Android.

    static func toZipTime(_ d: Date) -> Date {
        d.addingTimeInterval(Double(TimeZone.current.secondsFromGMT(for: d)))
    }

    static func fromZipTime(_ d: Date) -> Date {
        let guess = d.addingTimeInterval(-Double(TimeZone.current.secondsFromGMT(for: d)))
        return d.addingTimeInterval(-Double(TimeZone.current.secondsFromGMT(for: guess)))
    }

    private static func put(_ z: Archive, _ name: String, _ data: Data) throws {
        try z.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), modificationDate: toZipTime(Date()),
                       compressionMethod: .deflate) { pos, n in
            data.subdata(in: Int(pos)..<min(data.count, Int(pos) + n))
        }
    }

    /// What a restore found and did.
    public final class Restored {
        public var manifest: [String: Any]?
        public var files: [String: Data] = [:]
        public var songsAdded = 0, songsSkipped = 0
    }

    /// Reads a backup. With musicDir == nil only the manifest is read (to show what is in the file); otherwise the
    /// other files are collected and the songs are copied into musicDir, skipping those already there with the same
    /// name and size (a different file with the same name gets a " (2)" name). Throws if it is not a backup.
    public static func readZip(_ src: URL, _ musicDir: URL?, _ p: Progress?) throws -> Restored {
        let r = Restored()
        var songs = 0
        let z: Archive
        do {
            z = try Archive(url: src, accessMode: .read)
        } catch {
            throw Id3.IOError("not a backup of this app")
        }
        let fm = FileManager.default
        for e in z {
            let name = e.path
            if e.type == .directory { continue }
            if name == MANIFEST {
                let text = String(decoding: try readAll(z, e, 1 << 20), as: UTF8.self)
                guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    throw Id3.IOError("not a backup of this app")
                }
                r.manifest = m
                let format = Library.optInt(m, "format", 0)
                if format < 1 || format > FORMAT { throw Id3.IOError("unsupported backup format \(format)") }
                songs = Library.optInt(m, "songs", 0)
                if musicDir == nil { return r }
                continue
            }
            guard r.manifest != nil, let musicDir = musicDir else { throw Id3.IOError("not a backup of this app") }
            if name.hasPrefix(MUSIC) {
                let file = Library.safeFileName(Library.fileName(name))
                if file.isEmpty || !Library.endsWithMp3(file.lowercased()) { continue }
                p?(r.songsAdded + r.songsSkipped + 1, songs, file)
                let tmp = musicDir.appendingPathComponent(file + ".part", isDirectory: false)
                do {
                    _ = fm.createFile(atPath: tmp.path, contents: nil)
                    let out = try FileHandle(forWritingTo: tmp)
                    defer { try? out.close() }
                    _ = try z.extract(e, consumer: { data in try out.write(contentsOf: data) })
                } catch {
                    try? fm.removeItem(at: tmp)
                    throw error
                }
                var dest = musicDir.appendingPathComponent(file, isDirectory: false)
                if fm.fileExists(atPath: dest.path) && Library.length(dest) == Library.length(tmp) {
                    try? fm.removeItem(at: tmp)
                    r.songsSkipped += 1
                    continue
                }
                if fm.fileExists(atPath: dest.path) { dest = unique(musicDir, file) }
                do {
                    try fm.moveItem(at: tmp, to: dest)
                } catch {
                    try? fm.removeItem(at: tmp)
                    throw Id3.IOError("could not store \(file)")
                }
                if let z = e.fileAttributes[.modificationDate] as? Date, case let t = fromZipTime(z), t.timeIntervalSince1970 > 0 {
                    // keeps "Recently added" in the original order
                    Library.setLastModified(dest, Int(t.timeIntervalSince1970 * 1000))
                }
                r.songsAdded += 1
            } else if name == PLAYLISTS {
                r.files[name] = try readAll(z, e, 16 << 20)
            } else if name.hasPrefix(PLAYLIST_COVERS) && name.hasSuffix(".jpg") {
                r.files[name] = try readAll(z, e, 8 << 20)
            }
        }
        if r.manifest == nil { throw Id3.IOError("not a backup of this app") }
        return r
    }

    private static func unique(_ dir: URL, _ name: String) -> URL {
        var base = name, ext = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            base = String(name[..<dot])
            ext = String(name[dot...])
        }
        var n = 2
        while true {
            let f = dir.appendingPathComponent("\(base) (\(n))\(ext)", isDirectory: false)
            if !FileManager.default.fileExists(atPath: f.path) { return f }
            n += 1
        }
    }

    private struct TooLarge: Error {}

    private static func readAll(_ z: Archive, _ e: Entry, _ max: Int) throws -> Data {
        var out = Data()
        do {
            _ = try z.extract(e, consumer: { data in
                out.append(data)
                if out.count > max { throw TooLarge() }
            })
        } catch is TooLarge {
            throw Id3.IOError("entry too large")
        }
        return out
    }

    // ------------------------------------------------------------ on the phone

    /// Writes a backup to a new file. app: the app's id, version: its version (both only for people reading the
    /// manifest). Returns {songs, playlists}.
    @discardableResult
    public static func create(_ lib: Library, stateDir: URL, dest: URL, withMusic: Bool, app: String,
                              version: String, _ p: Progress?) throws -> [String: Any] {
        let tracks = lib.tracks()
        var prefs: [String: Any] = [:]
        for name in PREFS { prefs[name] = prefsJson(Favourites.readPrefs(prefsFile(stateDir, name))) }
        let music = withMusic ? tracks.map(\.file) : []
        let pls = lib.playlists()
        let manifest: [String: Any] = [
            "format": FORMAT, "app": app, "version": version, "created": Library.nowMs(),
            "songs": music.count, "librarySongs": tracks.count, "playlists": pls.count,
            "favourites": Favourites(stateDir).list().count, "prefs": prefs,
        ]
        var files = [(PLAYLISTS, Data(lib.playlistsJson().utf8))]
        for case let pl as [String: Any] in pls {
            let id = Library.optString(pl, "id", "")
            if let f = lib.playlistCover(id), let d = try? Data(contentsOf: f) { files.append((PLAYLIST_COVERS + id + ".jpg", d)) }
        }
        try writeZip(dest, manifest, files, music, p)
        Logs.i("backup written: \(music.count) songs")
        return ["songs": music.count, "playlists": pls.count]
    }

    /// The manifest of a picked file without the settings (for the "restore this?" question).
    public static func peek(_ src: URL) throws -> [String: Any] {
        guard var m = try readZip(src, nil, nil).manifest else { throw Id3.IOError("not a backup of this app") }
        m.removeValue(forKey: "prefs")
        return m
    }

    /// Puts the playlist covers of a backup in place (names that are not a plain playlist id are skipped).
    @discardableResult
    public static func restorePlaylistCovers(_ lib: Library, _ files: [String: Data]) -> Int {
        var n = 0
        for (name, data) in files where name.hasPrefix(PLAYLIST_COVERS) && name.hasSuffix(".jpg") {
            let id = String(name.dropFirst(PLAYLIST_COVERS.count).dropLast(4))
            if lib.setPlaylistCover(id, data) { n += 1 }
        }
        return n
    }

    /// Restores a backup into this app: songs into the library's folder, the settings into stateDir, the playlists.
    /// Returns {songsAdded, songsSkipped, playlists}.
    @discardableResult
    public static func restore(_ lib: Library, stateDir: URL, src: URL, _ p: Progress?) throws -> [String: Any] {
        let r = try readZip(src, lib.musicDir(), p)
        let prefs = r.manifest?["prefs"] as? [String: Any]
        for name in PREFS {
            guard let typed = prefs?[name] as? [String: Any] else { continue }
            let f = prefsFile(stateDir, name)
            try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            guard let s = Library.jsonText(putPrefs(typed)) else { continue }
            try Data(s.utf8).write(to: f, options: .atomic)
        }
        if let pl = r.files[PLAYLISTS] {
            lib.savePlaylists(String(decoding: pl, as: UTF8.self))     // also drops covers of playlists not kept
            restorePlaylistCovers(lib, r.files)
        }
        lib.scan()
        Logs.i("backup restored: \(r.songsAdded) songs added, \(r.songsSkipped) already there")
        return ["songsAdded": r.songsAdded, "songsSkipped": r.songsSkipped, "playlists": lib.playlists().count]
    }
}
