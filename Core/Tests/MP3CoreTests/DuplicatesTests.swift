// Port of DuplicatesTest.java.
import XCTest
@testable import MP3Core

final class DuplicatesTests: XCTestCase {

    private var root: URL!
    private var lib: Library!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("DuplicatesTests-\(UUID().uuidString)")
        let files = root.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        lib = Library(filesDir: files)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func song(_ file: String, _ title: String, _ artist: String, _ album: String) throws -> URL {
        let b = TagBuilder(3)
        if !title.isEmpty { b.text("TIT2", TagBuilder.LATIN1, title) }
        if !artist.isEmpty { b.text("TPE1", TagBuilder.LATIN1, artist) }
        if !album.isEmpty { b.text("TALB", TagBuilder.LATIN1, album) }
        return try b.write(lib.musicDir().appendingPathComponent(file), nil)
    }

    private func copy(_ a: URL, _ name: String) throws {
        try FileManager.default.copyItem(at: a, to: lib.musicDir().appendingPathComponent(name))
    }

    func testSameTitleAndArtistIgnoringCaseAccentsAndThe() throws {
        try song("a.mp3", "Café Noir", "The Paper Boats", "")
        try song("b.mp3", "cafe noir", "paper boats", "Harbour Songs")
        try song("c.mp3", "Other", "Paper Boats", "")
        lib.scan()
        let g = Duplicates.find(lib.tracks())
        XCTAssertEqual(1, g.count)
        XCTAssertEqual(2, g[0].tracks.count)
        XCTAssertFalse(g[0].identical)
    }

    func testLiveAndRemasteredVersionsAreNotDuplicates() throws {
        try song("a.mp3", "Pulse", "Neon Hearts", "")
        try song("b.mp3", "Pulse (Live)", "Neon Hearts", "")
        try song("c.mp3", "Pulse", "Grauton", "")
        lib.scan()
        XCTAssertTrue(Duplicates.find(lib.tracks()).isEmpty)
    }

    func testKeepsTheLargestFileThenTheShortestName() throws {
        try song("Pulse (2).mp3", "Pulse", "Neon Hearts", "")
        try song("Pulse.mp3", "Pulse", "Neon Hearts", "A longer album tag makes this file bigger")
        try song("Pulse copy.mp3", "Pulse", "Neon Hearts", "")
        lib.scan()
        let g = Duplicates.find(lib.tracks())[0]
        XCTAssertEqual("Pulse.mp3", g.keep().id)
        XCTAssertEqual(3, g.tracks.count)
    }

    func testIdenticalCopiesAreMarkedAsIdentical() throws {
        let a = try song("one.mp3", "Pulse", "Neon Hearts", "")
        try copy(a, "Pulse (2).mp3")
        try song("other.mp3", "Pulse", "Neon Hearts", "A longer album tag makes this file differ")
        lib.scan()
        var g = Duplicates.find(lib.tracks())
        XCTAssertEqual(1, g.count)
        XCTAssertEqual(3, g[0].tracks.count)
        XCTAssertFalse(g[0].identical, "not all three are the same bytes")

        // only the two real copies
        XCTAssertNoThrow(try FileManager.default.removeItem(at: lib.musicDir().appendingPathComponent("other.mp3")))
        lib.scan()
        g = Duplicates.find(lib.tracks())
        XCTAssertEqual(1, g.count)
        XCTAssertTrue(g[0].identical)
    }

    func testUntaggedFilesWithDifferentNamesButTheSameBytesAreFound() throws {
        let a = try song("first.mp3", "", "", "")
        try copy(a, "second.mp3")
        try song("third.mp3", "", "", "")                                  // same size but only because it is untagged too
        lib.scan()
        let g = Duplicates.find(lib.tracks())
        XCTAssertEqual(1, g.count)
        XCTAssertTrue(g[0].identical)
        XCTAssertEqual(3, g[0].tracks.count)
    }

    func testUntaggedFilesUseTheNameWithoutCopySuffix() throws {
        try song("Voice memo.mp3", "", "", "")
        try song("Voice memo (2).mp3", "", "", "")
        lib.scan()
        XCTAssertEqual(1, Duplicates.find(lib.tracks()).count)
        XCTAssertEqual("Voice memo", Duplicates.stem("Voice memo (2).mp3"))
        XCTAssertEqual("a (b)", Duplicates.stem("a (b).mp3"))
    }
}
