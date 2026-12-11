// Tests of Mp3Info's gapless information (iOS only, not in Mp3InfoTest.java): the frame count of the Xing / Info
// header and the encoder delay and padding of the LAME tag, on hand-built frames.
import XCTest
@testable import MP3Core

final class Mp3InfoGaplessTests: XCTestCase {

    /// n frames of one kind: MPEG-1 128 kbit/s 44.1 kHz stereo (417 bytes) or MPEG-2 64 kbit/s 22.05 kHz mono
    /// (208 bytes).
    private static func frames(_ n: Int, mpeg2: Bool) -> [UInt8] {
        var o: [UInt8] = []
        for _ in 0..<n {
            var f = [UInt8](repeating: 0, count: mpeg2 ? 208 : 417)
            f[0] = 0xFF
            f[1] = mpeg2 ? 0xF3 : 0xFB
            f[2] = mpeg2 ? 0x80 : 0x90
            f[3] = mpeg2 ? 0xC0 : 0x00
            o += f
        }
        return o
    }

    private static func be32(_ n: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8),
         UInt8(truncatingIfNeeded: n)]
    }

    /// A Xing / Info header with the given flags (frames, bytes, TOC, quality) and optionally a LAME tag after it.
    private static func header(_ name: String, _ flags: Int, _ frameCount: Int, _ encoder: String?, _ delay: Int,
                               _ padding: Int) -> [UInt8] {
        var h = Array(name.utf8) + be32(flags)
        if (flags & 1) != 0 { h += be32(frameCount) }
        if (flags & 2) != 0 { h += be32(frameCount * 417) }
        if (flags & 4) != 0 { h += [UInt8](repeating: 7, count: 100) }
        if (flags & 8) != 0 { h += be32(57) }
        if let encoder = encoder {
            var lame = [UInt8](repeating: 0, count: 36)
            let e = Array(encoder.utf8)
            lame.replaceSubrange(0..<e.count, with: e)
            lame[21] = UInt8((delay >> 4) & 0xff)
            lame[22] = UInt8(((delay & 0x0f) << 4) | ((padding >> 8) & 0x0f))
            lame[23] = UInt8(padding & 0xff)
            h += lame
        }
        return h
    }

    private static func parse(_ audio: [UInt8]) -> Mp3Info {
        var m = Mp3Info()
        Mp3Info.parse(audio, audio.count, &m)
        return m
    }

    func testLameTagGivesDelayAndPadding() {
        var a = Self.frames(20, mpeg2: false)
        let x = 4 + 32                                            // stereo: 32 bytes of side info
        let h = Self.header("Info", 15, 100, "LAME3.100", 576, 1260)
        a.replaceSubrange(x..<(x + h.count), with: h)
        let m = Self.parse(a)
        XCTAssertEqual(100, m.frames)
        XCTAssertEqual(1152, m.samplesPerFrame)
        XCTAssertEqual(115_200, m.totalSamples)
        XCTAssertTrue(m.hasGapless)
        XCTAssertEqual(576, m.encoderDelay)
        XCTAssertEqual(1260, m.encoderPadding)
        XCTAssertEqual(576 + 529, m.trimStart)
        XCTAssertEqual(1260 - 529, m.trimEnd)
        XCTAssertEqual(115_200 - 576 - 1260, m.playableSamples)
        XCTAssertEqual(115_200 - m.trimStart - m.trimEnd, m.playableSamples, "trimming leaves exactly the music")
        // what Mp3Info.java reads is unchanged
        XCTAssertEqual(100 * 1152 * 1000 / 44100, m.ms)
        XCTAssertEqual(false, m.vbr)
        XCTAssertEqual(2, m.channels)
    }

    func testFfmpegTagAfterAShortHeaderAndSmallPadding() {
        var a = Self.frames(20, mpeg2: true)
        let x = 4 + 9                                             // MPEG-2 mono: 9 bytes of side info
        let h = Self.header("Xing", 1, 50, "Lavc58.91", 1105, 300)
        a.replaceSubrange(x..<(x + h.count), with: h)
        let m = Self.parse(a)
        XCTAssertEqual(576, m.samplesPerFrame)
        XCTAssertEqual(50, m.frames)
        XCTAssertEqual(28_800, m.totalSamples)
        XCTAssertTrue(m.hasGapless)
        XCTAssertEqual(1105, m.encoderDelay)
        XCTAssertEqual(300, m.encoderPadding)
        XCTAssertEqual(1634, m.trimStart)
        XCTAssertEqual(0, m.trimEnd, "padding shorter than the decoder delay: nothing to cut at the end")
        XCTAssertEqual(true, m.vbr)
        XCTAssertEqual(22050, m.sampleRate)
    }

    func testMaximumValuesUseAllTwelveBits() {
        var a = Self.frames(20, mpeg2: false)
        let h = Self.header("Info", 1, 10, "Lavf", 4095, 4095)
        a.replaceSubrange(36..<(36 + h.count), with: h)
        let m = Self.parse(a)
        XCTAssertEqual(4095, m.encoderDelay)
        XCTAssertEqual(4095, m.encoderPadding)
    }

    func testNoLameTagNoTrimming() {
        var a = Self.frames(20, mpeg2: false)
        let h = Self.header("Info", 3, 100, "GOGO", 576, 1260)  // an encoder without the LAME layout
        a.replaceSubrange(36..<(36 + h.count), with: h)
        let m = Self.parse(a)
        XCTAssertEqual(100, m.frames)
        XCTAssertEqual(115_200, m.totalSamples)
        XCTAssertFalse(m.hasGapless)
        XCTAssertEqual(0, m.encoderDelay)
        XCTAssertEqual(0, m.trimStart)
        XCTAssertEqual(0, m.trimEnd)
        XCTAssertEqual(0, m.playableSamples)

        let plain = Self.parse(Self.frames(20, mpeg2: false))   // constant bitrate without any header
        XCTAssertEqual(0, plain.frames)
        XCTAssertEqual(1152, plain.samplesPerFrame)
        XCTAssertEqual(0, plain.totalSamples)
        XCTAssertFalse(plain.hasGapless)
        XCTAssertEqual(0, Mp3Info().samplesPerFrame, "not an MP3")
    }

    func testReadFindsTheTagBehindId3() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Mp3InfoGaplessTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var a = Self.frames(20, mpeg2: false)
        let h = Self.header("Info", 15, 100, "LAME3.99r", 576, 1000)
        a.replaceSubrange(36..<(36 + h.count), with: h)
        var t = Id3.Tags()
        t.title = "x"
        let f = dir.appendingPathComponent("a.mp3")
        try Data(Id3.build(t) + a).write(to: f)
        let m = Mp3Info.read(f)
        XCTAssertEqual(576, m.encoderDelay)
        XCTAssertEqual(1000, m.encoderPadding)
        XCTAssertEqual(100, m.frames)
    }
}
