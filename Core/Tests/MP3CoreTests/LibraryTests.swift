// Port of LibraryTest.java, plus safeFileNames from DownloadLogicTest.java.
import XCTest
@testable import MP3Core

final class LibraryTests: XCTestCase {

    private var root: URL!
    private var filesDir: URL!
    private var lib: Library!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryTests-\(UUID().uuidString)")
        filesDir = root.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        lib = Library(filesDir: filesDir)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func song(_ file: String, _ title: String, _ artist: String, _ album: String, _ albumArtist: String,
                      _ track: Int, _ disc: Int) throws {
        let b = TagBuilder(3)
        if !title.isEmpty { b.text("TIT2", TagBuilder.LATIN1, title) }
        if !artist.isEmpty { b.text("TPE1", TagBuilder.LATIN1, artist) }
        if !album.isEmpty { b.text("TALB", TagBuilder.LATIN1, album) }
        if !albumArtist.isEmpty { b.text("TPE2", TagBuilder.LATIN1, albumArtist) }
        if track > 0 { b.text("TRCK", TagBuilder.LATIN1, String(track)) }
        if disc > 0 { b.text("TPOS", TagBuilder.LATIN1, "\(disc)/2") }
        try b.write(lib.musicDir().appendingPathComponent(file), nil)
    }

    private func titles(_ l: [Library.Track]) -> [String] {
        l.map { $0.displayTitle() }
    }

    private func exists(_ f: URL) -> Bool {
        FileManager.default.fileExists(atPath: f.path)
    }

    func testMultiDiscAlbumInDiscThenTrackOrder() throws {
        try song("a.mp3", "D2T1", "Boats", "Harbour", "", 1, 2)
        try song("b.mp3", "D1T2", "Boats", "Harbour", "", 2, 1)
        try song("c.mp3", "D1T1", "Boats", "Harbour", "", 1, 1)
        try song("d.mp3", "D2T2", "Boats", "Harbour", "", 2, 2)
        lib.scan()
        let a = lib.albums()[0]
        XCTAssertEqual(["D1T1", "D1T2", "D2T1", "D2T2"], titles(a.tracks))
    }

    func testFeaturingDoesNotMakeVariousArtists() throws {
        try song("1.mp3", "One", "Neon Hearts", "Afterglow", "", 1, 0)
        try song("2.mp3", "Two", "Neon Hearts ft. Grauton", "Afterglow", "", 2, 0)
        try song("3.mp3", "Three", "neon hearts feat. Kira", "Afterglow", "", 3, 0)
        lib.scan()
        XCTAssertEqual("Neon Hearts", lib.albums()[0].artist)
    }

    func testCompilationIsVariousArtistsUnlessTagged() throws {
        try song("1.mp3", "One", "Kira Sol", "Mix", "", 1, 0)
        try song("2.mp3", "Two", "Neon Hearts", "Mix", "", 2, 0)
        try song("3.mp3", "Three", "X", "Tagged", "Various Artists", 1, 0)
        try song("4.mp3", "Four", "Y", "Tagged", "Various Artists", 2, 0)
        lib.scan()
        let albums = lib.albums()
        XCTAssertEqual("Mix", albums[0].name)
        XCTAssertEqual(Library.VARIOUS, albums[0].artist)
        XCTAssertEqual("Various Artists", albums[1].artist)
    }

    func testAlbumArtistRules() {
        XCTAssertEqual("Tag", Library.albumArtist("Tag", ["A", "B"]))
        XCTAssertEqual("A", Library.albumArtist("", ["A", "a"]))
        XCTAssertEqual(Library.VARIOUS, Library.albumArtist("", ["A", "B"]))
        XCTAssertEqual("", Library.albumArtist("", []))
    }

    func testUnknownAlbumSortsLast() throws {
        try song("1.mp3", "Loose", "Kira", "", "", 0, 0)
        try song("2.mp3", "Zed", "Kira", "Zzz", "", 1, 0)
        try song("3.mp3", "Aaa", "Kira", "Aaa", "", 1, 0)
        lib.scan()
        let albums = lib.albums()
        XCTAssertEqual("Aaa", albums[0].name)
        XCTAssertEqual("Zzz", albums[1].name)
        XCTAssertEqual(Library.UNKNOWN_ALBUM, albums[2].name)
    }

    func testArtistsSplitFeaturingAndSemicolon() throws {
        try song("1.mp3", "One", "A feat. B", "", "", 0, 0)
        try song("2.mp3", "Two", "B; C", "", "", 0, 0)
        try song("3.mp3", "Three", "c / D", "", "", 0, 0)
        lib.scan()
        let names = lib.artists().map { "\($0.name):\($0.tracks.count)" }
        XCTAssertEqual(["A:1", "B:2", "C:2", "D:1"], names)
        XCTAssertNotNil(lib.artist(lib.artists()[1].id))
    }

    func testSongsByTitleUsesTagTitleNotFileName() throws {
        try song("01 zzz.mp3", "Alpha", "x", "", "", 0, 0)
        try song("02 aaa.mp3", "Beta", "x", "", "", 0, 0)
        try song("no tags.mp3", "", "", "", "", 0, 0)
        lib.scan()
        XCTAssertEqual(["Alpha", "Beta", "no tags"], titles(lib.songsByTitle()))
    }

    func testFindForgetAndCacheInvalidation() throws {
        try song("1.mp3", "One", "A", "Al", "", 1, 0)
        try song("2.mp3", "Two", "A", "Al", "", 2, 0)
        lib.scan()
        XCTAssertEqual(2, lib.albums()[0].tracks.count)
        XCTAssertNotNil(lib.find("1.mp3"))
        lib.forget("1.mp3")
        XCTAssertNil(lib.find("1.mp3"))
        XCTAssertEqual(1, lib.albums()[0].tracks.count)
        XCTAssertEqual(1, lib.artists()[0].tracks.count)
    }

    func testTagCacheIsReusedAndRefreshedOnChange() throws {
        try song("1.mp3", "Old", "A", "", "", 0, 0)
        lib.scan()
        XCTAssertTrue(exists(filesDir.appendingPathComponent("tags.json")))
        let again = Library(filesDir: filesDir)
        XCTAssertEqual("Old", again.find("1.mp3")?.title)
        try song("1.mp3", "New title", "A", "", "", 0, 0)
        let f = again.musicDir().appendingPathComponent("1.mp3")
        XCTAssertTrue(Library.setLastModified(f, Library.lastModified(f) + 5000))
        again.scan()
        XCTAssertEqual("New title", again.find("1.mp3")?.title)
    }

    func testPlaylistsKeepOrderAndSkipMissingSongs() throws {
        try song("1.mp3", "One", "A", "", "", 0, 0)
        try song("2.mp3", "Two", "A", "", "", 0, 0)
        lib.scan()
        lib.savePlaylists("[{\"id\":\"p1\",\"name\":\"Mine\",\"items\":[\"2.mp3\",\"gone.mp3\",\"1.mp3\"]}]")
        XCTAssertEqual(["Two", "One"], titles(lib.playlistTracks("p1")))
        lib.savePlaylists("not json")      // rejected, old data kept
        XCTAssertEqual(1, lib.playlists().count)
    }

    func testAlbumOfFindsTheTracksAlbum() throws {
        try song("1.mp3", "One", "A", "Al", "", 1, 0)
        try song("2.mp3", "Two", "A", "Al", "", 2, 0)
        lib.scan()
        let a = try XCTUnwrap(lib.albumOf(try XCTUnwrap(lib.find("2.mp3"))))
        XCTAssertEqual("Al", a.name)
        XCTAssertEqual(2, a.tracks.count)
    }

    // ------------------------------------------------------------ voice search

    private func searchLibrary() throws {
        try song("1.mp3", "Pulse", "Neon Hearts", "Afterglow", "", 1, 0)
        try song("2.mp3", "Afterglow", "Neon Hearts", "Afterglow", "", 2, 0)
        try song("3.mp3", "Highway Hymn", "Kira Sol", "Road Trip", "", 2, 0)
        try song("4.mp3", "Dust & Diesel", "The Paper Boats; Neon Hearts", "Road Trip", "", 1, 0)
        try song("5.mp3", "Straße zum Hafen", "Grauton", "Nachtzug", "", 1, 0)
        lib.scan()
    }

    private func assertSearch(_ kind: String, _ expected: [String], _ r: Library.SearchResult,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(kind, r.kind, file: file, line: line)
        XCTAssertEqual(expected, titles(r.tracks), file: file, line: line)
    }

    func testSearchByArtistIgnoresCaseAndLeadingThe() throws {
        try searchLibrary()
        assertSearch("artist", ["Afterglow", "Dust & Diesel", "Pulse"], lib.search("neon hearts", "", "", ""))
        assertSearch("artist", ["Dust & Diesel"], lib.search("Paper Boats", "", "", ""))
        assertSearch("artist", ["Dust & Diesel"], lib.search("the paper boats", "", "", ""))
    }

    func testSearchPrefersSongOverItsAlbum() throws {
        try searchLibrary()
        assertSearch("title", ["Afterglow"], lib.search("Afterglow", "", "", ""))
        assertSearch("title", ["Dust & Diesel"], lib.search("dust and diesel", "", "", ""))
        // a few words from the middle of a title are enough
        assertSearch("title", ["Straße zum Hafen"], lib.search("zum hafen", "", "", ""))
    }

    func testSearchByAlbumPlaysInTrackOrder() throws {
        try searchLibrary()
        assertSearch("album", ["Dust & Diesel", "Highway Hymn"], lib.search("road trip", "", "", ""))
    }

    func testSearchSongByArtist() throws {
        try searchLibrary()
        assertSearch("title", ["Pulse"], lib.search("pulse by neon hearts", "", "", ""))
        assertSearch("title", ["Highway Hymn"], lib.search("hymn", "", "", ""))
    }

    func testSearchUsesTheHintsAndroidRecognised() throws {
        try searchLibrary()
        assertSearch("artist", ["Highway Hymn"], lib.search("some words", "Kira Sol", "", ""))
        assertSearch("title", ["Pulse"], lib.search("whatever", "", "", "Pulse"))
        assertSearch("album", ["Dust & Diesel", "Highway Hymn"], lib.search("", "", "Road Trip", ""))
        // hints that match nothing fall back to the plain query
        assertSearch("artist", ["Highway Hymn"], lib.search("kira sol", "Nobody", "", ""))
    }

    func testSearchFindsNothingOrEverything() throws {
        try searchLibrary()
        assertSearch("none", [], lib.search("zzz qqq", "", "", ""))
        let all = lib.search("", "", "", "")
        XCTAssertEqual("any", all.kind)
        XCTAssertEqual(5, all.tracks.count)
        // words spread over title / artist / album: "glow" is in Afterglow, "hearts" in Neon Hearts
        assertSearch("any", ["Afterglow", "Pulse"], lib.search("glow hearts", "", "", ""))
    }

    // ------------------------------------------------------------ edit tags

    /// Bytes after the leading ID3v2 tag.
    private func audioLength(_ f: URL) throws -> Int {
        let all = [UInt8](try Data(contentsOf: f))
        XCTAssertGreaterThanOrEqual(all.count, 10)
        let h = Array(all.prefix(10))
        let tag = 10 + (Int(h[6] & 0x7f) << 21 | Int(h[7] & 0x7f) << 14 | Int(h[8] & 0x7f) << 7 | Int(h[9] & 0x7f))
        return all.count - tag
    }

    func testEditTagsRewritesTagsAndKeepsAudioAndCover() throws {
        let cover: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]
        let b = TagBuilder(3)
        b.text("TIT2", TagBuilder.LATIN1, "Old title")
        b.text("TPE1", TagBuilder.LATIN1, "Old artist")
        b.text("TALB", TagBuilder.LATIN1, "Old album")
        b.picture(3, "", cover)
        try b.write(lib.musicDir().appendingPathComponent("x.mp3"), nil)
        lib.scan()
        let f = try XCTUnwrap(lib.find("x.mp3")).file
        let audioBefore = try audioLength(f)

        XCTAssertEqual(nil, lib.editTags("x.mp3", " New title ", "Kira Sol", "Road Trip", "Kira Sol", 4, 1))

        let t = try XCTUnwrap(lib.find("x.mp3"))
        XCTAssertEqual("New title", t.title)
        XCTAssertEqual("Kira Sol", t.artist)
        XCTAssertEqual("Road Trip", t.album)
        XCTAssertEqual(4, t.trackNo)
        XCTAssertEqual(1, t.discNo)
        XCTAssertTrue(Id3.readCover(t.file) != nil && Id3.readCover(t.file)!.count == cover.count, "cover kept")
        XCTAssertEqual(1, lib.tracks().count)
        XCTAssertTrue(exists(lib.musicDir().appendingPathComponent("x.mp3.tmp")) == false, "no temp file left")
        // the audio is copied unchanged: the file ends with the same 2048 fake audio bytes
        XCTAssertEqual(2048, try audioLength(t.file))
        XCTAssertTrue(audioBefore > 0)
    }

    func testEditTagsSurvivesAReloadAndHandlesProblems() throws {
        try song("a.mp3", "One", "A", "Al", "", 1, 0)
        lib.scan()
        XCTAssertEqual(nil, lib.editTags("a.mp3", "", "", "", "", 0, 0))      // clearing every field is allowed
        XCTAssertEqual("", Library(filesDir: filesDir).find("a.mp3")?.title)
        XCTAssertEqual("a", lib.find("a.mp3")?.displayTitle())
        XCTAssertEqual("Song not found", lib.editTags("nope.mp3", "x", "", "", "", 0, 0))
    }

    func testEditTagsManyChangesOnlyTheGivenFields() throws {
        try song("a.mp3", "One", "Kira Sol", "Old", "", 7, 0)
        try song("b.mp3", "Two", "Kira Sol feat. Grauton", "Other", "Someone", 0, 2)
        lib.scan()
        let changes: [Any] = [
            ["id": "a.mp3", "album": " Road Trip ", "albumArtist": "Kira Sol", "track": 1] as [String: Any],
            ["id": "b.mp3", "album": "Road Trip", "albumArtist": "Kira Sol", "track": 2] as [String: Any],
            ["id": "gone.mp3", "album": "Road Trip"] as [String: Any],
        ]
        let r = lib.editTagsMany(changes)
        XCTAssertEqual(2, r.saved)
        XCTAssertEqual(1, r.errors.count)
        XCTAssertTrue(r.errors[0].hasPrefix("gone.mp3: "))

        let a = try XCTUnwrap(lib.find("a.mp3")), b = try XCTUnwrap(lib.find("b.mp3"))
        XCTAssertEqual("One", a.title)                       // untouched
        XCTAssertEqual("Kira Sol", a.artist)
        XCTAssertEqual("Road Trip", a.album)
        XCTAssertEqual(1, a.trackNo)
        XCTAssertEqual("Two", b.title)
        XCTAssertEqual("Kira Sol feat. Grauton", b.artist)
        XCTAssertEqual(2, b.trackNo)
        XCTAssertEqual(2, b.discNo)                          // not in the change: kept
        XCTAssertEqual(1, lib.albums().count, "both are one album now")
        XCTAssertEqual(["One", "Two"], titles(lib.albums()[0].tracks))
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(r.json().utf8)) as? [String: Any])
        XCTAssertEqual(2, (j["saved"] as? NSNumber)?.intValue)
        XCTAssertEqual("gone.mp3: Song not found", (j["errors"] as? [Any])?.first as? String)
    }

    // ------------------------------------------------------------ lyrics

    private func uslt(_ enc: Int, _ lang: String, _ descriptor: String, _ text: String) -> [UInt8] {
        func bytes(_ s: String) -> [UInt8] {
            enc == 0 ? TagBuilder.latin1(s) : enc == 1 ? TagBuilder.utf16(s) : Array(s.utf8)
        }
        let d = bytes(descriptor), t = bytes(text)
        let term = enc == 1 ? 2 : 1
        return [UInt8(enc)] + Array(TagBuilder.latin1(lang).prefix(3)) + d + [UInt8](repeating: 0, count: term) + t
    }

    func testReadsLyricsFromUsltFramesInSeveralEncodings() throws {
        for enc in [0, 1, 3] {
            let f = lib.musicDir().appendingPathComponent("l\(enc).mp3")
            let b = TagBuilder(3)
            b.text("TIT2", TagBuilder.LATIN1, "Song \(enc)")
            b.frame("USLT", uslt(enc, "eng", "desc", "[00:12.50]Hello Wörld\r\n[00:20.00]Second line"), 0)
            try b.write(f, nil)
            XCTAssertEqual("[00:12.50]Hello Wörld\n[00:20.00]Second line", Id3.readFull(f).lyrics)
            XCTAssertEqual("", Id3.read(f).lyrics)                  // the cheap read used for scanning skips it
        }
    }

    func testSaveLyricsRoundTripsKeepsTagsAndCoverAndEditTagsKeepsLyrics() throws {
        let cover: [UInt8] = [0xFF, 0xD8, 9, 9, 0xFF, 0xD9]
        let b = TagBuilder(3)
        b.text("TIT2", TagBuilder.LATIN1, "Pulse")
        b.text("TPE1", TagBuilder.LATIN1, "Neon Hearts")
        b.picture(3, "", cover)
        try b.write(lib.musicDir().appendingPathComponent("p.mp3"), nil)
        lib.scan()
        XCTAssertEqual("", lib.lyrics("p.mp3"))

        let text = "Zeile eins\nZeile zwei \u{2013} \u{65e5}\u{672c}\u{8a9e}"
        XCTAssertEqual(nil, lib.saveLyrics("p.mp3", text))
        XCTAssertEqual(text, lib.lyrics("p.mp3"))
        XCTAssertEqual("Pulse", lib.find("p.mp3")?.title)
        XCTAssertEqual("Neon Hearts", lib.find("p.mp3")?.artist)
        XCTAssertEqual(cover.count, Id3.readCover(try XCTUnwrap(lib.find("p.mp3")).file)?.count)

        XCTAssertEqual(nil, lib.editTags("p.mp3", "Pulse 2", "Neon Hearts", "", "", 0, 0))
        XCTAssertEqual(text, lib.lyrics("p.mp3"))
        XCTAssertEqual("Pulse 2", lib.find("p.mp3")?.title)

        XCTAssertEqual(nil, lib.saveLyrics("p.mp3", "   "))         // empty removes them
        XCTAssertEqual("", lib.lyrics("p.mp3"))
        XCTAssertEqual("Song not found", lib.saveLyrics("nope.mp3", "x"))
        XCTAssertEqual("", lib.lyrics("nope.mp3"))
    }

    func testGenresGroupSongsWithoutCaseAndSplitSeveral() {
        let songs = [["b.mp3", "Rock", "B"], ["a.mp3", "rock; Pop", "A"], ["c.mp3", "", "C"], ["d.mp3", "Pop/Rock", "D"]]
        var l: [Library.Track] = []
        for x in songs {
            var t = Library.Track(URL(fileURLWithPath: x[0]))
            t.genre = x[1]
            t.title = x[2]
            l.append(t)
        }
        let g = Library.byGenre(l)
        XCTAssertEqual(["Pop", "Rock"], g.keys)
        XCTAssertEqual(["A", "B", "D"], g["Rock"]?.map { $0.title }, "by title, once each")
        XCTAssertEqual(2, g["pop"]?.count)
    }

    // ------------------------------------------------------------ DownloadLogicTest

    func testSafeFileNames() {
        XCTAssertEqual("AC_DC - Back in Black.mp3", Library.safeFileName("AC/DC - Back in Black.mp3"))
        XCTAssertEqual("What_ Why_", Library.safeFileName("What? Why*"))
    }

    func testSetCoversPutsThePictureInAndTakesItOutKeepingTheTags() throws {
        let old: [UInt8] = [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]
        let b = TagBuilder(3)
        b.text("TIT2", TagBuilder.LATIN1, "Ice Road")
        b.text("TALB", TagBuilder.LATIN1, "Polar Nights")
        b.picture(3, "", old)
        try b.write(lib.musicDir().appendingPathComponent("a.mp3"), nil)
        try song("b.mp3", "Snowblind", "Aurora Fields", "Polar Nights", "", 4, 0)
        lib.scan()
        XCTAssertFalse(try XCTUnwrap(lib.find("b.mp3")).hasCover)

        let picked: [UInt8] = [0xFF, 0xD8, 9, 9, 9, 9, 0xFF, 0xD9]
        let r = lib.setCovers(["a.mp3", "b.mp3", "gone.mp3"], picked)
        XCTAssertEqual(2, r.saved)
        XCTAssertEqual(["gone.mp3: Song not found"], r.errors)
        for id in ["a.mp3", "b.mp3"] {
            let t = try XCTUnwrap(lib.find(id))
            XCTAssertEqual(picked, Id3.readCover(t.file), "the picked picture replaces the old one")
            XCTAssertTrue(t.hasCover, "rescanned")
        }
        XCTAssertEqual("Ice Road", lib.find("a.mp3")?.title)
        XCTAssertEqual("Aurora Fields", lib.find("b.mp3")?.artist)
        XCTAssertEqual(4, lib.find("b.mp3")?.trackNo)

        XCTAssertEqual(1, lib.setCovers(["a.mp3"], nil).saved)
        let a = try XCTUnwrap(lib.find("a.mp3"))
        XCTAssertNil(Id3.readCover(a.file), "removed")
        XCTAssertFalse(a.hasCover)
        XCTAssertEqual("Polar Nights", a.album)
        XCTAssertEqual(2048, try audioLength(a.file))
    }

    func testPlaylistCoversAreKeptPerPlaylistAndDroppedWithIt() throws {
        let jpg = Data([0xFF, 0xD8, 7, 0xFF, 0xD9])
        lib.savePlaylists("[{\"id\":\"p1\",\"name\":\"Run\",\"items\":[]},{\"id\":\"p2\",\"name\":\"Calm\",\"items\":[]}]")
        XCTAssertTrue(lib.setPlaylistCover("p1", jpg))
        XCTAssertTrue(lib.setPlaylistCover("p2", jpg))
        XCTAssertEqual(jpg, try Data(contentsOf: try XCTUnwrap(lib.playlistCover("p1"))))
        XCTAssertNil(lib.playlistCover("../tags"), "not a plain id")
        XCTAssertFalse(lib.setPlaylistCover("../tags", jpg))

        lib.savePlaylists("[{\"id\":\"p1\",\"name\":\"Run\",\"items\":[]}]")      // "Calm" deleted
        XCTAssertTrue(exists(try XCTUnwrap(lib.playlistCover("p1"))))
        XCTAssertFalse(exists(try XCTUnwrap(lib.playlistCover("p2"))), "its cover goes with it")

        XCTAssertTrue(lib.setPlaylistCover("p1", nil))
        XCTAssertFalse(exists(try XCTUnwrap(lib.playlistCover("p1"))))
        XCTAssertTrue(lib.setPlaylistCover("p1", nil), "removing a cover that is not there is fine")
        lib.savePlaylists("not json")
        XCTAssertEqual(1, lib.playlists().count, "invalid lists are refused")
    }
}
