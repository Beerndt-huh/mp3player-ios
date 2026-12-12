// The queue for a voice command ("play Neon Hearts", "play some music") and the artist / album name matching.
import XCTest
@testable import MP3Core

final class VoiceQueueTests: XCTestCase {
    private var root: URL!
    private var lib: Library!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceQueueTests-\(UUID().uuidString)")
        let files = root.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        lib = Library(filesDir: files)
        try song("1.mp3", "Pulse", "Neon Hearts", "Afterglow")
        try song("2.mp3", "Afterglow", "Neon Hearts", "Afterglow")
        try song("3.mp3", "Highway Hymn", "Kira Sol", "Road Trip")
        try song("4.mp3", "Dust & Diesel", "The Paper Boats; Neon Hearts", "Road Trip")
        lib.scan()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func song(_ file: String, _ title: String, _ artist: String, _ album: String) throws {
        let b = TagBuilder(3)
        b.text("TIT2", TagBuilder.LATIN1, title)
        b.text("TPE1", TagBuilder.LATIN1, artist)
        b.text("TALB", TagBuilder.LATIN1, album)
        try b.write(lib.musicDir().appendingPathComponent(file), nil)
    }

    func testArtistComesMostPlayedFirst() {
        let plays = ["4.mp3": 7, "1.mp3": 2]
        let q = VoiceQueue.make(lib, "Neon Hearts", plays: { plays[$0] ?? 0 })
        XCTAssertEqual(q, VoiceQueue.Queue(kind: "artist", ids: ["4.mp3", "1.mp3", "2.mp3"], start: 0))
    }

    func testSongByArtistAndAlbum() {
        XCTAssertEqual(VoiceQueue.make(lib, "pulse by neon hearts", plays: { _ in 0 })?.ids, ["1.mp3"])
        let album = VoiceQueue.make(lib, "Road Trip", plays: { _ in 0 })
        XCTAssertEqual(album?.kind, "album")
        XCTAssertEqual(Set(album?.ids ?? []), ["3.mp3", "4.mp3"])
    }

    func testSomeMusicStartsAtARandomSong() {
        let q = VoiceQueue.make(lib, "", plays: { _ in 0 }, random: { n in XCTAssertEqual(n, 4); return 3 })
        XCTAssertEqual(q?.kind, "any")
        XCTAssertEqual(q?.ids.count, 4)
        XCTAssertEqual(q?.start, 3)
        XCTAssertEqual(VoiceQueue.make(lib, nil, plays: { _ in 0 }, random: { _ in 1 })?.start, 1)
    }

    func testNothingMatches() {
        XCTAssertNil(VoiceQueue.make(lib, "polka marathon", plays: { _ in 0 }))
    }

    func testNamesExactFirstThenParts() {
        let names = ["Neon Hearts", "The Paper Boats", "Hearts of Neon", "Kira Sol"]
        XCTAssertEqual(VoiceQueue.names(names, "neon hearts", name: { $0 }), ["Neon Hearts"])
        XCTAssertEqual(VoiceQueue.names(names, "paper boats", name: { $0 }), ["The Paper Boats"])
        XCTAssertEqual(VoiceQueue.names(names, "hearts", name: { $0 }), ["Neon Hearts", "Hearts of Neon"])
        XCTAssertEqual(VoiceQueue.names(names, "", name: { $0 }), names)
    }
}
