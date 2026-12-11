// Port of Mp3Info.java.
// Bitrate, sample rate, channels and length of an MP3, from the first frame header and its Xing / Info / VBRI header
// (variable bitrate) or the file size (constant bitrate). Foundation only: tested on Linux too.
import Foundation

public struct Mp3Info {

    /// Average bitrate in kbit/s (0 = not an MP3 we can read).
    public var bitrate = 0
    public var sampleRate = 0
    public var channels = 0
    /// Length in milliseconds.
    public var ms = 0
    public var vbr = false

    // Gapless playback (iOS only, not in Mp3Info.java): from the Xing / Info header and the LAME tag after it.
    // MP3 encoders put silence before the music (encoder delay) and after it (padding, to fill the last frame), and
    // the decoder adds its own delay of DECODER_DELAY samples. All counts are samples per channel.
    /// Frames of audio from the Xing / Info header (the header frame itself not counted); 0 = no such header.
    public var frames = 0
    /// Samples per channel in one frame: 1152 (MPEG-1) or 576 (MPEG-2 / 2.5); 0 = not an MP3.
    public var samplesPerFrame = 0
    /// A LAME tag ("LAME", "Lavc" or "Lavf" after the Xing / Info header) gave encoderDelay and encoderPadding.
    public var hasGapless = false
    /// Encoder delay and padding from the LAME tag (12 bits each); 0 without one.
    public var encoderDelay = 0
    public var encoderPadding = 0

    /// The usual decoder delay of MP3 decoders (the synthesis filter bank), on top of the encoder delay.
    public static let DECODER_DELAY = 529

    /// All samples the decoder puts out: frames × samplesPerFrame (0 when the frame count is unknown).
    public var totalSamples: Int { frames * samplesPerFrame }
    /// Samples to drop at the start of the decoded audio: encoderDelay + 529 (0 without a LAME tag).
    public var trimStart: Int { hasGapless ? encoderDelay + Mp3Info.DECODER_DELAY : 0 }
    /// Samples to drop at the end of the decoded audio: encoderPadding − 529, at least 0 (0 without a LAME tag).
    public var trimEnd: Int { hasGapless ? max(0, encoderPadding - Mp3Info.DECODER_DELAY) : 0 }
    /// The music without delay and padding: totalSamples − encoderDelay − encoderPadding; 0 when unknown (no LAME
    /// tag or no frame count).
    public var playableSamples: Int {
        hasGapless && frames > 0 ? max(0, totalSamples - encoderDelay - encoderPadding) : 0
    }

    private static let BR_V1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    private static let BR_V2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    private static let SR: [[Int]?] = [[11025, 12000, 8000], nil, [22050, 24000, 16000], [44100, 48000, 32000]]

    init() {}

    public static func read(_ f: URL) -> Mp3Info {
        var m = Mp3Info()
        do {
            let r = try FileHandle(forReadingFrom: f)
            defer { try? r.close() }
            let len = try r.seekToEnd()
            var start: UInt64 = 0
            while start + 10 <= len {                           // skip ID3v2 tags (there can be several)
                try r.seek(toOffset: start)
                let h = try readFully(r, 10)
                if h[0] != 0x49 || h[1] != 0x44 || h[2] != 0x33 { break }   // "ID3"
                let size = (UInt64(h[6] & 0x7f) << 21) | (UInt64(h[7] & 0x7f) << 14)
                    | (UInt64(h[8] & 0x7f) << 7) | UInt64(h[9] & 0x7f)
                start += 10 + size + ((h[5] & 0x10) != 0 ? 10 : 0)
            }
            var end = len
            if len >= 128 {
                try r.seek(toOffset: len - 128)
                let t = try readFully(r, 3)
                if t[0] == 0x54 && t[1] == 0x41 && t[2] == 0x47 { end -= 128 }   // "TAG"
            }
            if start >= end { return m }
            try r.seek(toOffset: start)
            let b = try readFully(r, Int(min(64 * 1024, end - start)))
            parse(b, Int(end - start), &m)
        } catch {
            Logs.w("MP3 header unreadable: " + f.lastPathComponent, error)
        }
        return m
    }

    private struct EOFError: Error, CustomStringConvertible {
        var description: String { "EOF" }
    }

    /// Exactly n bytes (Java's RandomAccessFile.readFully: fails at the end of the file).
    private static func readFully(_ fh: FileHandle, _ n: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        while out.count < n {
            guard let d = try fh.read(upToCount: n - out.count), !d.isEmpty else { throw EOFError() }
            out.append(contentsOf: d)
        }
        return out
    }

    /// b = the first bytes of the audio, audioBytes = the whole audio length (without tags).
    public static func parse(_ b: [UInt8], _ audioBytes: Int, _ m: inout Mp3Info) {
        var i = 0
        while i + 4 <= b.count {
            defer { i += 1 }
            let len = frameLength(b, i)
            if len <= 0 { continue }
            let next = i + len
            if next + 4 <= b.count && frameLength(b, next) <= 0 { continue }   // a false sync inside other data
            let ver = Int(b[i + 1] >> 3) & 3, sr = SR[ver]![Int(b[i + 2] >> 2) & 3]
            let kbps = (ver == 3 ? BR_V1 : BR_V2)[Int(b[i + 2] >> 4) & 15]
            let mono = (Int(b[i + 3] >> 6) & 3) == 3
            let spf = ver == 3 ? 1152 : 576
            m.sampleRate = sr
            m.samplesPerFrame = spf
            m.channels = mono ? 1 : 2
            var frames = 0, bytes = audioBytes - i
            let side = ver == 3 ? (mono ? 17 : 32) : (mono ? 9 : 17)
            let x = i + 4 + side
            if x + 16 <= b.count && (tag(b, x, "Xing") || tag(b, x, "Info")) {
                let flags = be32(b, x + 4)
                var p = x + 8
                if (flags & 1) != 0 {
                    frames = be32(b, p)
                    p += 4
                }
                if (flags & 2) != 0 && p + 4 <= b.count {
                    let n = be32(b, p)
                    if n > 0 && n <= bytes { bytes = n }
                }
                m.vbr = tag(b, x, "Xing")
                gapless(b, x, flags, frames, &m)
            } else if i + 36 + 18 <= b.count && tag(b, i + 36, "VBRI") {
                let n = be32(b, i + 36 + 10)
                if n > 0 && n <= bytes { bytes = n }
                frames = be32(b, i + 36 + 14)
                m.vbr = true
            }
            if frames > 0 {
                m.ms = frames * spf * 1000 / sr
                m.bitrate = m.ms > 0 ? Int((Double(bytes) * 8.0 / Double(m.ms)).rounded(.toNearestOrAwayFromZero)) : kbps
            } else {
                m.bitrate = kbps
                m.ms = bytes * 8 / kbps
            }
            return
        }
    }

    /// The frame count and the LAME tag after a Xing / Info header at x (iOS only). The LAME tag follows the header's
    /// optional fields (frames, bytes, 100-byte TOC, quality); its bytes 21–23 hold the encoder delay (12 bits) and
    /// the padding (12 bits).
    private static func gapless(_ b: [UInt8], _ x: Int, _ flags: Int, _ frames: Int, _ m: inout Mp3Info) {
        m.frames = max(0, frames)
        var p = x + 8
        if (flags & 1) != 0 { p += 4 }
        if (flags & 2) != 0 { p += 4 }
        if (flags & 4) != 0 { p += 100 }
        if (flags & 8) != 0 { p += 4 }
        if p + 24 > b.count || !(tag(b, p, "LAME") || tag(b, p, "Lavc") || tag(b, p, "Lavf")) { return }
        m.hasGapless = true
        m.encoderDelay = (Int(b[p + 21]) << 4) | (Int(b[p + 22]) >> 4)
        m.encoderPadding = ((Int(b[p + 22]) & 0x0f) << 8) | Int(b[p + 23])
    }

    /// Length of the MPEG layer III frame starting at i, or 0 when there is no valid header.
    private static func frameLength(_ b: [UInt8], _ i: Int) -> Int {
        if i + 4 > b.count || b[i] != 0xff || (b[i + 1] & 0xe0) != 0xe0 { return 0 }
        let ver = Int(b[i + 1] >> 3) & 3, layer = Int(b[i + 1] >> 1) & 3
        let bri = Int(b[i + 2] >> 4) & 15, sri = Int(b[i + 2] >> 2) & 3, pad = Int(b[i + 2] >> 1) & 1
        if ver == 1 || layer != 1 || bri == 0 || bri == 15 || sri == 3 { return 0 }
        let kbps = (ver == 3 ? BR_V1 : BR_V2)[bri], sr = SR[ver]![sri]
        return (ver == 3 ? 144 : 72) * kbps * 1000 / sr + pad
    }

    private static func tag(_ b: [UInt8], _ i: Int, _ s: String) -> Bool {
        Array(s.utf8) == Array(b[i..<(i + 4)])
    }

    /// Big-endian 32 bits, unsigned (the Java code masks every use with 0xffffffffL except the flags).
    private static func be32(_ b: [UInt8], _ o: Int) -> Int {
        (Int(b[o]) << 24) | (Int(b[o + 1]) << 16) | (Int(b[o + 2]) << 8) | Int(b[o + 3])
    }
}
