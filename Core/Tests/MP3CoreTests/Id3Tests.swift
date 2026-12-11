// Port of Id3Test.java.
import XCTest
@testable import MP3Core

final class Id3Tests: XCTestCase {

    private var tmp: URL!
    private var counter = 0

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Id3Tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// JUnit's TemporaryFolder.newFile(): a new empty file.
    private func newFile() -> URL {
        counter += 1
        let f = tmp.appendingPathComponent("junit\(counter).tmp")
        _ = FileManager.default.createFile(atPath: f.path, contents: Data())
        return f
    }

    private static let IMG: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0, 0xD9]

    private func file(_ b: TagBuilder) throws -> URL {
        try b.write(newFile(), nil)
    }

    private func bytes(_ f: URL) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: f))
    }

    private func length(_ f: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: f.path)[.size] as? NSNumber)?.intValue ?? -1
    }

    /// Java's indexOf on a Latin-1 string of the bytes.
    private func indexOf(_ raw: [UInt8], _ s: String) -> Int {
        let n = TagBuilder.latin1(s)
        if n.count > raw.count { return -1 }
        for i in 0...(raw.count - n.count) where raw[i..<(i + n.count)].elementsEqual(n) { return i }
        return -1
    }

    private func lastIndexOf(_ raw: [UInt8], _ s: String) -> Int {
        let n = TagBuilder.latin1(s)
        if n.count > raw.count { return -1 }
        for i in (0...(raw.count - n.count)).reversed() where raw[i..<(i + n.count)].elementsEqual(n) { return i }
        return -1
    }

    private func contains(_ raw: [UInt8], _ s: String) -> Bool { indexOf(raw, s) >= 0 }

    func testV23Latin1() throws {
        let t = Id3.read(try file(TagBuilder(3)
            .text("TIT2", TagBuilder.LATIN1, "Café")
            .text("TPE1", TagBuilder.LATIN1, "Artist")
            .text("TALB", TagBuilder.LATIN1, "Album")
            .text("TPE2", TagBuilder.LATIN1, "Band")
            .text("TRCK", TagBuilder.LATIN1, "7/12")
            .text("TPOS", TagBuilder.LATIN1, "2/3")))
        XCTAssertEqual("Café", t.title)
        XCTAssertEqual("Artist", t.artist)
        XCTAssertEqual("Album", t.album)
        XCTAssertEqual("Band", t.albumArtist)
        XCTAssertEqual(7, t.track)
        XCTAssertEqual(2, t.disc)
    }

    func testV24Utf8AndMultipleValues() throws {
        let t = Id3.read(try file(TagBuilder(4)
            .text("TIT2", TagBuilder.UTF8, "Straße über Köln")
            .text("TPE1", TagBuilder.UTF8, "A\u{0000}B\u{0000}")))
        XCTAssertEqual("Straße über Köln", t.title)
        XCTAssertEqual("A;B", t.artist)
    }

    func testV23Utf16WithBom() throws {
        let t = Id3.read(try file(TagBuilder(3)
            .text("TIT2", TagBuilder.UTF16, "Schnee über Köln")
            .text("TPE1", TagBuilder.UTF16BE, "Grauton")))
        XCTAssertEqual("Schnee über Köln", t.title)
        XCTAssertEqual("Grauton", t.artist)
    }

    func testV22ThreeLetterFrames() throws {
        let t = Id3.read(try file(TagBuilder(2)
            .text("TT2", TagBuilder.LATIN1, "Pulse")
            .text("TP1", TagBuilder.LATIN1, "Neon Hearts")
            .text("TAL", TagBuilder.LATIN1, "Afterglow")
            .text("TRK", TagBuilder.LATIN1, "1")
            .text("TPA", TagBuilder.LATIN1, "1")))
        XCTAssertEqual("Pulse", t.title)
        XCTAssertEqual("Neon Hearts", t.artist)
        XCTAssertEqual("Afterglow", t.album)
        XCTAssertEqual(1, t.track)
        XCTAssertEqual(1, t.disc)
    }

    func testLatin1ThatIsReallyUtf8() throws {
        let utf8 = Array("Über".utf8)
        let payload: [UInt8] = [0] + utf8
        let t = Id3.read(try file(TagBuilder(3).frame("TIT2", payload, 0)))
        XCTAssertEqual("Über", t.title)
    }

    func testWholeTagUnsynchronisedV23() throws {
        let t = Id3.read(try file(TagBuilder(3)
            .text("TIT2", TagBuilder.UTF16, "ÿÿ title")         // UTF-16 'ÿ' = FF 00 → needs unsync
            .text("TPE1", TagBuilder.LATIN1, "Artist")
            .headerFlags(0x80)))
        XCTAssertEqual("ÿÿ title", t.title)
        XCTAssertEqual("Artist", t.artist)
    }

    func testV24FrameUnsyncAndDataLengthIndicator() throws {
        let raw = TagBuilder.textPayload(TagBuilder.LATIN1, "ÿÿ")      // FF FF
        let unsynced = TagBuilder.unsync(raw)
        let withDli = TagBuilder.synchsafe(raw.count) + unsynced
        let t = Id3.read(try file(TagBuilder(4)
            .frame("TIT2", withDli, 0x03)
            .text("TPE1", TagBuilder.UTF8, "After")))
        XCTAssertEqual("ÿÿ", t.title)
        XCTAssertEqual("After", t.artist)
    }

    func testExtendedHeaderIsSkipped() throws {
        let t = Id3.read(try file(TagBuilder(3).extendedHeaderV23()
            .text("TIT2", TagBuilder.LATIN1, "Title")))
        XCTAssertEqual("Title", t.title)
    }

    func testV1FillsOnlyMissingFields() throws {
        let f = try TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "From v2")
            .write(newFile(), TagBuilder.v1("From v1", "V1 Artist", "V1 Album", 5))
        let t = Id3.read(f)
        XCTAssertEqual("From v2", t.title)
        XCTAssertEqual("V1 Artist", t.artist)
        XCTAssertEqual("V1 Album", t.album)
        XCTAssertEqual(5, t.track)      // the v2 tag had no track number either
    }

    func testV1Only() throws {
        let f = try TagBuilder.writeFile(newFile(), nil, TagBuilder.v1("Cassette Tape", "Mono Club", "Rewind", 5))
        let t = Id3.read(f)
        XCTAssertEqual("Cassette Tape", t.title)
        XCTAssertEqual("Mono Club", t.artist)
        XCTAssertEqual("Rewind", t.album)
        XCTAssertEqual(5, t.track)
    }

    func testUntaggedFile() throws {
        let t = Id3.read(try TagBuilder.writeFile(newFile(), nil, nil))
        XCTAssertEqual("", t.title)
        XCTAssertEqual("", t.artist)
        XCTAssertNil(Id3.readCover(try TagBuilder.writeFile(newFile(), nil, nil)))
    }

    func testTruncatedTagDoesNotCrash() throws {
        let full = TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "A long enough title").build()
        let cut = Array(full.prefix(20))
        let t = Id3.read(try TagBuilder.writeFile(newFile(), cut, nil))
        XCTAssertEqual("", t.artist)
    }

    func testCoverPrefersFrontCover() throws {
        let other: [UInt8] = [1, 2, 3, 4]
        let f = try file(TagBuilder(3)
            .text("TIT2", TagBuilder.LATIN1, "x")
            .picture(0, "other", other)
            .picture(3, "front", Id3Tests.IMG))
        XCTAssertEqual(Id3Tests.IMG, Id3.readCover(f))
        XCTAssertNil(Id3.read(f).cover)             // plain read skips pictures
    }

    func testCoverFirstPictureWhenNoFrontCover() throws {
        let a: [UInt8] = [9, 9, 9]
        let f = try file(TagBuilder(4).picture(0, "", a).picture(4, "back", Id3Tests.IMG))
        XCTAssertEqual(a, Id3.readCover(f))
    }

    func testCoverV22() throws {
        XCTAssertEqual(Id3Tests.IMG, Id3.readCover(try file(TagBuilder(2).picture(3, "", Id3Tests.IMG))))
    }

    func testCoverInUnsynchronisedV23Tag() throws {
        let f = try file(TagBuilder(3).picture(3, "", Id3Tests.IMG).headerFlags(0x80))
        XCTAssertEqual(Id3Tests.IMG, Id3.readCover(f))
    }

    private static func txxx(_ enc: Int, _ desc: String, _ value: String) -> [UInt8] {
        let d = enc == 0 ? TagBuilder.latin1(desc) : TagBuilder.utf16(desc)
        let v = enc == 0 ? TagBuilder.latin1(value) : TagBuilder.utf16(value)
        let term = enc == 0 ? 1 : 2
        return [UInt8(enc)] + d + [UInt8](repeating: 0, count: term) + v
    }

    func testCheapReadNoticesACoverAndReadsReplayGain() throws {
        let f = try file(TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Song")
            .frame("TXXX", Id3Tests.txxx(0, "replaygain_track_gain", "-7.25 dB"), 0)
            .frame("TXXX", Id3Tests.txxx(1, "REPLAYGAIN_ALBUM_GAIN", "+1,5 dB"), 0)
            .frame("TXXX", Id3Tests.txxx(0, "SOMETHING_ELSE", "3 dB"), 0)
            .picture(3, "", Id3Tests.IMG))
        let t = Id3.read(f)
        XCTAssertEqual(true, t.hasCover)
        XCTAssertNil(t.cover, "the cheap read does not load the picture")
        XCTAssertEqual(-7.25, t.rgTrack, accuracy: 1e-9)
        XCTAssertEqual(1.5, t.rgAlbum, accuracy: 1e-9)
        let none = Id3.read(try file(TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Plain")))
        XCTAssertEqual(false, none.hasCover)
        XCTAssertEqual(true, none.rgTrack.isNaN)
        XCTAssertEqual(true, Id3.gain("loud").isNaN)
        XCTAssertEqual(true, Id3.gain("-99 dB").isNaN)
    }

    func testRewritingKeepsReplayGain() throws {
        let f = try file(TagBuilder(4).text("TIT2", TagBuilder.UTF8, "Song")
            .frame("TXXX", Id3Tests.txxx(0, "REPLAYGAIN_TRACK_GAIN", "-3.10 dB"), 0))
        var t = Id3.readFull(f)
        t.title = "New"
        let out = newFile()
        try Id3.retag(f, out, t)
        let again = Id3.read(out)
        XCTAssertEqual("New", again.title)
        XCTAssertEqual(-3.1, again.rgTrack, accuracy: 1e-9)
        XCTAssertEqual(true, again.rgAlbum.isNaN)
    }

    private static func comm(_ enc: Int, _ desc: String, _ text: String) -> [UInt8] {
        func enc8(_ s: String) -> [UInt8] {
            enc == 0 ? TagBuilder.latin1(s) : enc == 3 ? Array(s.utf8) : TagBuilder.utf16(s)
        }
        let d = enc8(desc), v = enc8(text)
        let term = enc == 1 || enc == 2 ? 2 : 1
        return [UInt8(enc), 0x65, 0x6E, 0x67] + d + [UInt8](repeating: 0, count: term) + v   // "eng"
    }

    func testYearGenreAndComment() throws {
        let t = Id3.read(try file(TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Song")
            .text("TYER", TagBuilder.LATIN1, "1987")
            .text("TCON", TagBuilder.LATIN1, "(17)")
            .frame("COMM", Id3Tests.comm(0, "iTunNORM", " 0000 0001"), 0)
            .frame("COMM", Id3Tests.comm(1, "", "Live in Köln"), 0)))
        XCTAssertEqual(1987, t.year)
        XCTAssertEqual("Rock", t.genre)
        XCTAssertEqual("Live in Köln", t.comment, "the comment without a description")
        let v4 = Id3.read(try file(TagBuilder(4).text("TDRC", TagBuilder.UTF8, "2003-05-12")
            .text("TCON", TagBuilder.UTF8, "Synthwave")))
        XCTAssertEqual(2003, v4.year)
        XCTAssertEqual("Synthwave", v4.genre)
        XCTAssertEqual("Remix", Id3.genre("(RX)"))
        XCTAssertEqual("Pop rock", Id3.genre("(13)Pop rock"))
        XCTAssertEqual("Hard Rock", Id3.genre("79"))
        XCTAssertEqual("", Id3.genre("(250)"))
        XCTAssertEqual(0, Id3.year("unknown"))
    }

    func testRewritingKeepsEveryOtherFrame() throws {
        let priv: [UInt8] = [0x61, 0x70, 0x70, 0, 1, 2, 3]     // "app\0" …
        let f = try file(TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Old")
            .text("TYER", TagBuilder.LATIN1, "1999")
            .text("TCON", TagBuilder.LATIN1, "Jazz")
            .text("TSOP", TagBuilder.LATIN1, "Beatles, The")
            .frame("COMM", Id3Tests.comm(0, "", "a comment"), 0)
            .frame("COMM", Id3Tests.comm(0, "iTunSMPB", " 00000000 00000210"), 0)
            .frame("TXXX", Id3Tests.txxx(0, "MusicBrainz Album Id", "abc-123"), 0)
            .frame("PRIV", priv, 0)
            .picture(3, "", Id3Tests.IMG))
        var t = Id3.readFull(f)
        t.title = "New"
        t.genre = "Bebop"
        let out = newFile()
        try Id3.retag(f, out, t)
        let again = Id3.readFull(out)
        XCTAssertEqual("New", again.title)
        XCTAssertEqual(1999, again.year)
        XCTAssertEqual("Bebop", again.genre)
        XCTAssertEqual("a comment", again.comment)
        XCTAssertEqual(Id3Tests.IMG, again.cover)
        let raw = try bytes(out)
        XCTAssertEqual(true, contains(raw, "TSOP") && contains(raw, "Beatles, The"), "sort name kept")
        XCTAssertEqual(true, contains(raw, "iTunSMPB"), "gapless info kept")
        XCTAssertEqual(true, contains(raw, "MusicBrainz Album Id") && contains(raw, "abc-123"), "other TXXX kept")
        XCTAssertEqual(true, contains(raw, "PRIV"), "private frame kept")
        XCTAssertEqual(indexOf(raw, "a comment"), lastIndexOf(raw, "a comment"), "one comment frame without a description")
        // a second rewrite does not duplicate anything
        let out2 = newFile()
        try Id3.retag(out, out2, Id3.readFull(out))
        XCTAssertEqual(try length(out), try length(out2))
    }

    func testV24FramesBecomeValidV23() throws {
        let f = try file(TagBuilder(4).text("TIT2", TagBuilder.UTF8, "Song")
            .text("TSOA", TagBuilder.UTF8, "Straße")
            .text("TMOO", TagBuilder.UTF8, "calm")                // v2.4 only: not kept
            .frame("TXXX", [3, 0x4B, 0, 0xC3, 0xA4], 0))          // UTF-8 "K" = "ä"
        let t = Id3.readFull(f)
        let out = newFile()
        try Id3.retag(f, out, t)
        let b = try bytes(out)
        XCTAssertEqual(3, b[3])
        XCTAssertEqual(false, contains(b, "TMOO"))
        let i = indexOf(b, "TSOA")
        XCTAssertEqual(1, b[i + 10], "UTF-16 with BOM")
        XCTAssertEqual("Straße", Id3Tests.utf16String(Array(b[(i + 11)..<(i + 11 + 14)])))
        let x = indexOf(b, "TXXX")
        XCTAssertEqual(1, b[x + 10])
        XCTAssertEqual([1, 0xFE, 0xFF, 0, 0x4B, 0, 0, 0xFE, 0xFF, 0, 0xE4], Array(b[(x + 10)..<(x + 21)]))
    }

    /// Java's new String(b, UTF_16): byte order mark, else big-endian.
    private static func utf16String(_ b: [UInt8]) -> String {
        var i = 0
        var little = false
        if b.count >= 2 && b[0] == 0xFE && b[1] == 0xFF { i = 2 }
        else if b.count >= 2 && b[0] == 0xFF && b[1] == 0xFE { i = 2; little = true }
        var units: [UInt16] = []
        while i + 1 < b.count {
            units.append(little ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i]) << 8 | UInt16(b[i + 1]))
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    func testSyncedLyricsBecomeTimedLines() throws {
        var p: [UInt8] = []
        p.append(0)
        p += [0x65, 0x6E, 0x67]                                // "eng"
        p.append(2)                                             // milliseconds
        p.append(1)                                             // lyrics
        p.append(0)                                             // empty description
        for (text, ms) in [("First line", 1500), ("Second", 65250)] {
            p += TagBuilder.latin1(text)
            p.append(0)
            p += [UInt8(truncatingIfNeeded: ms >> 24), UInt8(truncatingIfNeeded: ms >> 16),
                  UInt8(truncatingIfNeeded: ms >> 8), UInt8(truncatingIfNeeded: ms)]
        }
        let f = try file(TagBuilder(3).text("TIT2", TagBuilder.LATIN1, "Song").frame("SYLT", p, 0))
        let t = Id3.readFull(f)
        XCTAssertEqual("[00:01.50] First line\n[01:05.25] Second", t.lyrics)
        let out = newFile()
        try Id3.retag(f, out, t)
        let raw = try bytes(out)
        XCTAssertEqual(false, contains(raw, "SYLT"), "written once, as USLT")
        XCTAssertEqual(t.lyrics, Id3.readFull(out).lyrics)
    }
}
