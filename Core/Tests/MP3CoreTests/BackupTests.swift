// Port of BackupTest.java, plus: a zip laid out exactly as Java's ZipOutputStream writes it (Backup.java on Android)
// restores here, a backup written here can be read entry by entry the way Android's ZipInputStream does, and a
// whole create → restore round trip through the library and the state files.
import XCTest
import ZIPFoundation
@testable import MP3Core

final class BackupTests: XCTestCase {

    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("BackupTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    private func folder(_ name: String) throws -> URL {
        let d = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func length(_ f: URL) -> Int { Library.length(f) }

    private func exists(_ f: URL) -> Bool { fm.fileExists(atPath: f.path) }

    // ------------------------------------------------------------ BackupTest.java

    func testPreferencesKeepTheirTypes() throws {
        let all: [String: Any] = [
            "listenlog": "{\"2026-12-01\":{\"ms\":60000}}",
            "follow": true,
            "count": 7,
            "last": 1764600000000,
            "speed": 1.25,
            "tags": ["a", "b"],
        ]
        // through text, like the file
        let text = try XCTUnwrap(Library.jsonText(Backup.prefsJson(all)))
        let typed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual("l", (typed["last"] as? [String: Any])?["t"] as? String)
        XCTAssertEqual("i", (typed["count"] as? [String: Any])?["t"] as? String)
        XCTAssertEqual("b", (typed["follow"] as? [String: Any])?["t"] as? String)
        XCTAssertEqual("f", (typed["speed"] as? [String: Any])?["t"] as? String)
        XCTAssertEqual("set", (typed["tags"] as? [String: Any])?["t"] as? String)
        let e = Backup.putPrefs(typed)
        XCTAssertNil(e["stale"], "replaces, not merges")
        XCTAssertEqual(all["listenlog"] as? String, e["listenlog"] as? String)
        XCTAssertEqual(true, e["follow"] as? Bool)
        XCTAssertEqual(7, e["count"] as? Int)
        XCTAssertEqual(1764600000000, e["last"] as? Int)
        XCTAssertEqual(1.25, try XCTUnwrap(e["speed"] as? Double), accuracy: 1e-6)
        XCTAssertEqual(Set(["a", "b"]), Set(try XCTUnwrap(e["tags"] as? [String])))
    }

    private func song(_ dir: URL, _ name: String, _ size: Int, _ fill: UInt8) throws -> URL {
        let f = dir.appendingPathComponent(name)
        try Data(repeating: fill, count: size).write(to: f)
        return f
    }

    private func backup(_ music: [URL]) throws -> URL {
        let manifest: [String: Any] = ["format": 1, "created": 5, "songs": music.count, "playlists": 1,
                                       "prefs": ["favourites": [String: Any]()]]
        let files = [(Backup.PLAYLISTS, Data("[{\"id\":\"p1\",\"name\":\"Run\",\"items\":[\"a.mp3\"]}]".utf8))]
        var steps: [String] = []
        let zip = root.appendingPathComponent("backup-\(UUID().uuidString).zip")
        try Backup.writeZip(zip, manifest, files, music) { done, total, name in steps.append("\(done)/\(total) \(name)") }
        XCTAssertEqual(music.count, steps.count)
        return zip
    }

    func testRoundTripAddsMissingSongsAndSkipsOnesAlreadyThere() throws {
        let from = try folder("from"), to = try folder("to")
        let a = try song(from, "a.mp3", 3000, 1), b = try song(from, "b.mp3", 2000, 2), c = try song(from, "c.mp3", 1000, 3)
        XCTAssertTrue(Library.setLastModified(a, 1700000000000))
        let zip = try backup([a, b, c])
        _ = try song(to, "b.mp3", 2000, 2)                 // already there
        _ = try song(to, "c.mp3", 10, 9)                   // another song with that name

        let peek = try Backup.readZip(zip, nil, nil)
        XCTAssertEqual(3, Library.optInt(try XCTUnwrap(peek.manifest), "songs", -1))
        XCTAssertTrue(peek.files.isEmpty, "peeking reads nothing else")
        XCTAssertFalse(exists(to.appendingPathComponent("a.mp3")))

        let r = try Backup.readZip(zip, to, nil)
        XCTAssertEqual(2, r.songsAdded)
        XCTAssertEqual(1, r.songsSkipped)
        XCTAssertEqual(try Data(contentsOf: a), try Data(contentsOf: to.appendingPathComponent("a.mp3")))
        XCTAssertEqual(1700000000000 / 2000, Library.lastModified(to.appendingPathComponent("a.mp3")) / 2000,
                       "file time kept (Recently added)")
        XCTAssertEqual(10, length(to.appendingPathComponent("c.mp3")))
        XCTAssertEqual(1000, length(to.appendingPathComponent("c (2).mp3")))
        XCTAssertEqual("[{\"id\":\"p1\",\"name\":\"Run\",\"items\":[\"a.mp3\"]}]",
                       String(decoding: try XCTUnwrap(r.files[Backup.PLAYLISTS]), as: UTF8.self))
        XCTAssertEqual(1, Library.optInt(try XCTUnwrap(r.manifest), "playlists", -1))
        for n in try fm.contentsOfDirectory(atPath: to.path) { XCTAssertFalse(n.hasSuffix(".part"), "no temp files") }
    }

    func testForeignZipsAndNewerFormatsAreRefused() throws {
        var z = JavaZip()
        z.add("photo.jpg", [1, 2, 3])
        let foreign = try z.write(root.appendingPathComponent("photo.zip"))
        XCTAssertThrowsError(try Backup.readZip(foreign, try folder("x"), nil)) { e in
            XCTAssertTrue("\(e)".contains("not a backup"), "\(e)")
        }
        let notZip = root.appendingPathComponent("notes.zip")
        try Data("hello".utf8).write(to: notZip)
        XCTAssertThrowsError(try Backup.readZip(notZip, nil, nil)) { e in
            XCTAssertTrue("\(e)".contains("not a backup"), "\(e)")
        }
        let newer = root.appendingPathComponent("newer.zip")
        try Backup.writeZip(newer, ["format": 99], [], [], nil)
        XCTAssertThrowsError(try Backup.readZip(newer, nil, nil)) { e in
            XCTAssertTrue("\(e)".contains("format 99"), "\(e)")
        }
    }

    func testSongNamesCannotEscapeTheMusicFolder() throws {
        var z = JavaZip()
        z.add(Backup.MANIFEST, Array("{\"format\":1,\"songs\":2}".utf8))
        z.add("music/../../evil.mp3", [7])
        z.add("music/run.sh", [7])
        let zip = try z.write(root.appendingPathComponent("evil.zip"))
        let top = try folder("root")
        let music = top.appendingPathComponent("music")
        try fm.createDirectory(at: music, withIntermediateDirectories: false)
        let r = try Backup.readZip(zip, music, nil)
        XCTAssertEqual(1, r.songsAdded)
        XCTAssertTrue(exists(music.appendingPathComponent("evil.mp3")))
        XCTAssertFalse(exists(top.appendingPathComponent("evil.mp3")))
        XCTAssertFalse(exists(root.appendingPathComponent("evil.mp3")))
        XCTAssertFalse(exists(music.appendingPathComponent("run.sh")), "only MP3s")
    }

    // ------------------------------------------------------------ between the platforms

    /// A backup as Android writes it: every entry DEFLATED with a data descriptor (sizes and CRC after the data,
    /// zeros in the local header), UTF-8 names, the songs deflated at level 0 (stored blocks), typed preferences.
    func testABackupWrittenByAndroidRestores() throws {
        let state = try folder("state"), lib = Library(musicDir: try folder("music"), stateDir: state)
        let prefs: [String: Any] = [
            "favourites": ["ids": ["t": "s", "v": "[\"Café.mp3\"]"]],
            "history": ["played": ["t": "s", "v": "[{\"id\":\"Café.mp3\",\"t\":1700000000000}]"]],
            "audio": ["fx": ["t": "s", "v": "{\"eq\":true}"]],
            "stats": ["listenlog": ["t": "s", "v": "{}"], "lastCheck": ["t": "l", "v": 1764600000000],
                      "seen": ["t": "set", "v": ["1", "2"]], "on": ["t": "b", "v": true], "f": ["t": "f", "v": 0.5],
                      "odd": ["t": "?", "v": 1]],
        ]
        let manifest: [String: Any] = ["format": 1, "app": "de.mp3player.app", "version": "2.3", "created": 1764600000000,
                                       "songs": 1, "librarySongs": 1, "playlists": 1, "favourites": 1, "prefs": prefs]
        let songBytes = (0..<70000).map { UInt8($0 % 251) }        // more than one stored block
        var z = JavaZip()
        z.add(Backup.MANIFEST, Array(try XCTUnwrap(Library.jsonText(manifest)).utf8))
        z.add(Backup.PLAYLISTS, Array("[{\"id\":\"p1\",\"name\":\"Mix\",\"items\":[\"Café.mp3\"]}]".utf8))
        z.add("music/Café.mp3", songBytes, level0: true, time: Date(timeIntervalSince1970: 1700000000))
        let zip = try z.write(root.appendingPathComponent("android.zip"))

        let peek = try Backup.peek(zip)
        XCTAssertNil(peek["prefs"], "the settings are not shown")
        XCTAssertEqual("2.3", peek["version"] as? String)

        var steps: [String] = []
        let r = try Backup.restore(lib, stateDir: state, src: zip) { d, t, n in steps.append("\(d)/\(t) \(n)") }
        XCTAssertEqual(["1/1 Café.mp3"], steps)
        XCTAssertEqual(1, r["songsAdded"] as? Int)
        XCTAssertEqual(1, r["playlists"] as? Int)
        XCTAssertEqual(songBytes, [UInt8](try Data(contentsOf: lib.musicDir().appendingPathComponent("Café.mp3"))))
        XCTAssertEqual(1700000000 / 2, Library.lastModified(lib.musicDir().appendingPathComponent("Café.mp3")) / 2000)
        XCTAssertEqual(["Café.mp3"], Favourites(state).list())
        XCTAssertTrue(History(state).json().contains("Café.mp3"))
        XCTAssertEqual(true, AudioFx(state).load()["eq"] as? Bool)
        let stats = Favourites.readPrefs(Backup.prefsFile(state, "stats"))
        XCTAssertEqual(1764600000000, (stats["lastCheck"] as? NSNumber)?.int64Value)
        XCTAssertEqual(["1", "2"], (stats["seen"] as? [String])?.sorted())
        XCTAssertEqual(true, stats["on"] as? Bool)
        XCTAssertEqual(0.5, (stats["f"] as? NSNumber)?.doubleValue)
        XCTAssertNil(stats["odd"], "unknown types are skipped")
        XCTAssertEqual(["Café.mp3"], lib.playlistTracks("p1").map(\.id))
    }

    /// Android reads a backup with ZipInputStream: entry after entry from the start, never the central directory.
    /// That only works when each local header knows its sizes (a STORED entry cannot have a data descriptor there).
    func testABackupWrittenHereReadsLikeAndroidsZipInputStream() throws {
        let from = try folder("from")
        let songs = [try song(from, "a.mp3", 5000, 1), try song(from, "b.mp3", 70000, 2)]
        let zip = try backup(songs)
        let b = [UInt8](try Data(contentsOf: zip))
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var names: [String] = [], methods: [Int] = []
        var at = 0
        while u32(at) == 0x04034b50 {
            let flags = u16(at + 6), method = u16(at + 8), csize = u32(at + 18), nlen = u16(at + 26), xlen = u16(at + 28)
            names.append(String(decoding: b[(at + 30)..<(at + 30 + nlen)], as: UTF8.self))
            methods.append(method)
            XCTAssertEqual(0, flags & 8, "sizes in the local header")
            at += 30 + nlen + xlen + csize
        }
        XCTAssertEqual(0x02014b50, u32(at), "the central directory follows the last entry")
        XCTAssertEqual([Backup.MANIFEST, Backup.PLAYLISTS, "music/a.mp3", "music/b.mp3"], names, "manifest first")
        XCTAssertEqual([8, 8, 0, 0], methods, "settings deflated, songs stored")
    }

    func testCreateAndRestoreThroughTheLibrary() throws {
        let state = try folder("state"), lib = Library(musicDir: try folder("music"), stateDir: state)
        _ = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "One").write(lib.musicDir().appendingPathComponent("one.mp3"), nil)
        _ = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Two").write(lib.musicDir().appendingPathComponent("two.mp3"), nil)
        lib.scan()
        lib.savePlaylists("[{\"id\":\"p1\",\"name\":\"Both\",\"items\":[\"two.mp3\",\"one.mp3\"]}]")
        Favourites(state).set("two.mp3", true)
        History(state).played("one.mp3")
        AudioFx(state).save("{\"eq\":true,\"bass\":3}")
        try Data("{\"tracks\":\"{}\",\"n\":3}".utf8).write(to: Backup.prefsFile(state, "stats"))
        try Data("{\"other\":\"x\"}".utf8).write(to: Backup.prefsFile(state, "scrobble"))     // not in backups

        let withMusic = root.appendingPathComponent("with.zip"), without = root.appendingPathComponent("without.zip")
        var steps = 0
        let w = try Backup.create(lib, stateDir: state, dest: withMusic, withMusic: true, app: "de.mp3player.ios",
                                  version: "0.1") { _, _, _ in steps += 1 }
        XCTAssertEqual(2, w["songs"] as? Int)
        XCTAssertEqual(1, w["playlists"] as? Int)
        XCTAssertEqual(2, steps)
        XCTAssertEqual(0, try Backup.create(lib, stateDir: state, dest: without, withMusic: false, app: "x", version: "y", nil)["songs"] as? Int)
        let m = try Backup.peek(withMusic)
        XCTAssertEqual(1, m["favourites"] as? Int)
        XCTAssertEqual(2, m["librarySongs"] as? Int)
        XCTAssertEqual("de.mp3player.ios", m["app"] as? String)

        // somewhere else: a new phone
        let state2 = try folder("state2"), lib2 = Library(musicDir: try folder("music2"), stateDir: state2)
        let r = try Backup.restore(lib2, stateDir: state2, src: withMusic, nil)
        XCTAssertEqual(2, r["songsAdded"] as? Int)
        XCTAssertEqual(["One", "Two"], lib2.tracks().map { $0.displayTitle() }.sorted())
        XCTAssertEqual(["two.mp3", "one.mp3"], lib2.playlistTracks("p1").map(\.id))
        XCTAssertEqual(["two.mp3"], Favourites(state2).list())
        XCTAssertTrue(History(state2).json().contains("one.mp3"))
        XCTAssertEqual(3, (AudioFx(state2).load()["bass"] as? NSNumber)?.intValue)
        let stats = Favourites.readPrefs(Backup.prefsFile(state2, "stats"))
        XCTAssertEqual("{}", stats["tracks"] as? String)
        XCTAssertEqual(3, (stats["n"] as? NSNumber)?.intValue)
        XCTAssertFalse(exists(Backup.prefsFile(state2, "scrobble")))

        // restoring again adds nothing and replaces the settings
        Favourites(state2).set("one.mp3", true)
        let again = try Backup.restore(lib2, stateDir: state2, src: without, nil)
        XCTAssertEqual(0, again["songsAdded"] as? Int)
        XCTAssertEqual(["two.mp3"], Favourites(state2).list())
    }

    func testPlaylistCoversTravelWithTheBackup() throws {
        let jpg = Data([0xFF, 0xD8, 5, 0xFF, 0xD9])
        let files = [
            (Backup.PLAYLISTS, Data("[{\"id\":\"p1\",\"name\":\"Run\",\"items\":[],\"cover\":7}]".utf8)),
            (Backup.PLAYLIST_COVERS + "p1.jpg", jpg),
            (Backup.PLAYLIST_COVERS + "..%2Ftags.jpg", jpg),          // not a playlist id: never written
        ]
        let zip = root.appendingPathComponent("covers.zip")
        try Backup.writeZip(zip, ["format": 1, "songs": 0], files, [], nil)

        XCTAssertTrue(try Backup.readZip(zip, nil, nil).files.isEmpty, "peeking reads no covers")

        let lib = Library(filesDir: try folder("files"))
        lib.savePlaylists("[{\"id\":\"old\",\"name\":\"Old\",\"items\":[]}]")
        XCTAssertTrue(lib.setPlaylistCover("old", jpg))
        let r = try Backup.readZip(zip, lib.musicDir(), nil)
        lib.savePlaylists(String(decoding: try XCTUnwrap(r.files[Backup.PLAYLISTS]), as: UTF8.self))
        XCTAssertEqual(1, Backup.restorePlaylistCovers(lib, r.files))
        XCTAssertEqual(jpg, try Data(contentsOf: try XCTUnwrap(lib.playlistCover("p1"))))
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(lib.playlistCover("old")).path), "the replaced playlists' covers are gone")
    }
}

/// Writes a zip the way java.util.zip.ZipOutputStream does with the default method (DEFLATED): general purpose
/// flags 0x0808 (data descriptor, UTF-8 names), zeros for CRC and sizes in the local header, then the data and a
/// signed data descriptor, then the central directory.
struct JavaZip {
    private var out: [UInt8] = []
    private var central: [UInt8] = []
    private var count = 0

    mutating func add(_ name: String, _ data: [UInt8], level0: Bool = false, time: Date = Date()) {
        let packed: [UInt8]
        if level0 {
            packed = JavaZip.storedBlocks(data)
        } else {
            var p: [UInt8] = []
            let d = Data(data)
            _ = try? Data.compress(size: Int64(d.count), bufferSize: 16 * 1024, provider: { pos, n in
                d.subdata(in: Int(pos)..<min(d.count, Int(pos) + n))
            }, consumer: { p.append(contentsOf: $0) })
            packed = p
        }
        let crc = Int(Data(data).crc32(checksum: 0))
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        let dosTime = (c.hour! << 11) | (c.minute! << 5) | (c.second! / 2)
        let dosDate = ((c.year! - 1980) << 9) | (c.month! << 5) | c.day!
        let n = Array(name.utf8), offset = out.count
        JavaZip.u32(&out, 0x04034b50)
        for v in [20, 0x0808, 8, dosTime, dosDate] { JavaZip.u16(&out, v) }
        for _ in 0..<3 { JavaZip.u32(&out, 0) }
        JavaZip.u16(&out, n.count)
        JavaZip.u16(&out, 0)
        out += n
        out += packed
        JavaZip.u32(&out, 0x08074b50)
        for v in [crc, packed.count, data.count] { JavaZip.u32(&out, v) }

        JavaZip.u32(&central, 0x02014b50)
        for v in [20, 20, 0x0808, 8, dosTime, dosDate] { JavaZip.u16(&central, v) }
        for v in [crc, packed.count, data.count] { JavaZip.u32(&central, v) }
        for v in [n.count, 0, 0, 0, 0] { JavaZip.u16(&central, v) }
        JavaZip.u32(&central, 0)
        JavaZip.u32(&central, offset)
        central += n
        count += 1
    }

    func write(_ f: URL) throws -> URL {
        var b = out
        let cdStart = b.count
        b += central
        JavaZip.u32(&b, 0x06054b50)
        for v in [0, 0, count, count] { JavaZip.u16(&b, v) }
        JavaZip.u32(&b, central.count)
        JavaZip.u32(&b, cdStart)
        JavaZip.u16(&b, 0)
        try Data(b).write(to: f)
        return f
    }

    /// Deflate at level 0: stored blocks of at most 65535 bytes, the last one marked final.
    static func storedBlocks(_ data: [UInt8]) -> [UInt8] {
        var b: [UInt8] = []
        var at = 0
        repeat {
            let n = min(65535, data.count - at)
            b.append(at + n == data.count ? 1 : 0)
            u16(&b, n)
            u16(&b, n ^ 0xFFFF)
            b += data[at..<(at + n)]
            at += n
        } while at < data.count
        return b
    }

    static func u16(_ b: inout [UInt8], _ v: Int) {
        b.append(UInt8(v & 0xFF))
        b.append(UInt8((v >> 8) & 0xFF))
    }

    static func u32(_ b: inout [UInt8], _ v: Int) {
        u16(&b, v & 0xFFFF)
        u16(&b, (v >> 16) & 0xFFFF)
    }
}
