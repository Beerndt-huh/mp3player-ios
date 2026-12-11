// Port of AutoImportTest.java, plus a whole scan of plain folders (the app resolves the picked ones).
import XCTest
@testable import MP3Core

final class AutoImportTests: XCTestCase {

    private func e(_ id: String, _ name: String, _ size: Int, _ mime: String?) -> AutoImport.Entry {
        AutoImport.Entry(id, name, size, mime, nil)
    }

    private func names(_ l: [AutoImport.Entry]) -> [String] {
        l.map(\.name)
    }

    func testNewMp3sAreCopiedSeenAndForeignFilesAreNot() {
        let found = [
            e("primary:Music/a.mp3", "a.mp3", 1000, "audio/mpeg"),
            e("primary:Music/B.MP3", "B.MP3", 2000, "audio/mpeg"),
            e("primary:Music/cover.jpg", "cover.jpg", 50, "image/jpeg"),
            e("primary:Music/notes.txt", "notes.txt", 10, "text/plain"),
            e("primary:Music/voice", "voice", 3000, "audio/mpeg"),            // no extension, but MP3 by type
            e("primary:Music/empty.mp3", "empty.mp3", 0, "audio/mpeg"),        // still being written
            e("primary:Music/old.mp3", "old.mp3", 4000, "audio/mpeg"),
        ]
        let seen: Set<String> = ["primary:Music/old.mp3|4000"]   // imported before, maybe deleted since
        let p = AutoImport.plan(found, seen, [:])
        XCTAssertEqual(["a.mp3", "B.MP3", "voice"], names(p.copy))
        XCTAssertEqual(0, p.known.count)
    }

    func testFilesAlreadyInTheLibraryAreOnlyRemembered() {
        let library = [
            "a.mp3": 1000,              // same name and size: imported by hand earlier
            "b.mp3": 999,               // same name, other file: copied (gets a " (2)" name)
            "What_ Why_.mp3": 500,      // the library stores safe names
        ]
        let p = AutoImport.plan([
            e("x/a.mp3", "a.mp3", 1000, nil),
            e("x/b.mp3", "b.mp3", 2000, nil),
            e("x/q.mp3", "What? Why?.mp3", 500, nil),
        ], [], library)
        XCTAssertEqual(["b.mp3"], names(p.copy))
        XCTAssertEqual(["a.mp3", "What? Why?.mp3"], names(p.known))
    }

    func testAChangedFileCountsAsNewAndTheSameFileTwiceOnlyOnce() {
        let seen: Set<String> = ["x/a.mp3|1000"]
        let p = AutoImport.plan([
            e("x/a.mp3", "a.mp3", 1200, nil),               // re-encoded: other size
            e("x/c.mp3", "c.mp3", 10, nil),
            e("x/c.mp3", "c.mp3", 10, nil),                 // two picked folders that overlap
        ], seen, [:])
        XCTAssertEqual(["a.mp3", "c.mp3"], names(p.copy))
        XCTAssertEqual("x/a.mp3|1200", p.copy[0].key())
    }

    func testLyricsFileNextToTheSong() {
        let song = AutoImport.Entry("d/1", "Song.mp3", 100, "audio/mpeg", nil)
        song.parent = "d"
        let lrc = AutoImport.Entry("d/2", "song.LRC", 50, "", nil)
        lrc.parent = "d"
        let elsewhere = AutoImport.Entry("e/2", "Song.lrc", 50, "", nil)
        elsewhere.parent = "e"
        XCTAssertTrue(lrc === AutoImport.lyricsFor(song, [elsewhere, lrc]))
        XCTAssertNil(AutoImport.lyricsFor(song, [elsewhere]))
        XCTAssertEqual(true, AutoImport.isPlaylist("Car.M3U8"))
        XCTAssertEqual(false, AutoImport.isPlaylist("car.mp3"))
        XCTAssertEqual("Café", AutoImport.text(Array("Café".utf8)))
        XCTAssertEqual("Café", AutoImport.text([0x43, 0x61, 0x66, 0xE9]))
        XCTAssertEqual("€", AutoImport.text([0x80]))
    }

    // ------------------------------------------------------------ a whole scan

    func testScanImportsOnceWithLyricsAndPlaylists() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AutoImportTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let state = root.appendingPathComponent("state")
        let lib = Library(musicDir: root.appendingPathComponent("music"), stateDir: state)
        let folder = root.appendingPathComponent("Picked"), sub = folder.appendingPathComponent("Album")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        _ = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "One").write(sub.appendingPathComponent("one.mp3"), nil)
        _ = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Two").write(folder.appendingPathComponent("two.mp3"), nil)
        _ = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Secret").write(folder.appendingPathComponent(".hidden/s.mp3"), nil)
        try Data("[00:01.00]Hello".utf8).write(to: sub.appendingPathComponent("ONE.lrc"))
        try Data("#EXTM3U\nAlbum/one.mp3\ntwo.mp3\n".utf8).write(to: folder.appendingPathComponent("Road trip.m3u8"))
        try Data().write(to: folder.appendingPathComponent(".three.mp3.icloud"))
        // a song that is in the library already (same name and size)
        try fm.copyItem(at: folder.appendingPathComponent("two.mp3"), to: lib.musicDir().appendingPathComponent("two.mp3"))
        lib.scan()

        let ai = AutoImport(state)
        XCTAssertTrue(ai.add("file:///Picked", "Picked", "Ym0="))
        XCTAssertFalse(ai.add("file:///Picked", "Picked", "Ym0="), "once")
        ai.add("file:///Gone", "Gone", "")
        var placeholders: [String] = []
        var steps: [String] = []
        let r = ai.run(lib, [("file:///Picked", folder), ("file:///Gone", nil)], { d, t, n in steps.append("\(d)/\(t) \(n)") },
                       placeholder: { placeholders.append($0.lastPathComponent) })
        XCTAssertEqual(1, r["added"] as? Int)
        XCTAssertEqual(1, r["lyrics"] as? Int)
        XCTAssertEqual(1, r["playlists"] as? Int)
        XCTAssertEqual(1, r["unreadable"] as? Int)
        XCTAssertEqual(0, r["failed"] as? Int)
        XCTAssertEqual(2, r["folders"] as? Int)
        XCTAssertEqual(["1/1 one.mp3"], steps)
        XCTAssertEqual(["three.mp3"], placeholders)
        XCTAssertEqual(["one.mp3", "two.mp3"], lib.tracks().map(\.id).sorted())
        XCTAssertEqual("[00:01.00]Hello", lib.lyrics("one.mp3"))
        let pl = try XCTUnwrap(lib.playlists().first as? [String: Any])
        XCTAssertEqual("Road trip", pl["name"] as? String)
        XCTAssertEqual(["one.mp3", "two.mp3"], lib.playlistTracks(pl["id"] as! String).map(\.id))

        let shown = ai.json { Library.optString($0, "uri", "") == "file:///Picked" }
        let fs = try XCTUnwrap(shown["folders"] as? [[String: Any]])
        XCTAssertEqual([true, false], fs.map { $0["ok"] as? Bool })
        XCTAssertEqual(1, ((shown["last"] as? [String: Any])?["added"] as? NSNumber)?.intValue)

        // deleted from the app: not imported again; a changed playlist file updates its playlist
        try fm.removeItem(at: lib.musicDir().appendingPathComponent("one.mp3"))
        lib.scan()
        try Data("two.mp3\n".utf8).write(to: folder.appendingPathComponent("Road trip.m3u8"))
        let again = ai.run(lib, [("file:///Picked", folder)], nil)
        XCTAssertEqual(0, again["added"] as? Int)
        XCTAssertEqual(0, again["playlists"] as? Int)
        XCTAssertEqual(1, lib.playlists().count)
        XCTAssertEqual(["two.mp3"], lib.playlistTracks(pl["id"] as! String).map(\.id))

        ai.remove("file:///Gone")
        XCTAssertEqual(["file:///Picked"], ai.folders().map { $0["uri"] as? String })
        ai.updateBookmark("file:///Picked", "bmV3")
        XCTAssertEqual("bmV3", ai.folders()[0]["bookmark"] as? String)
    }
}
