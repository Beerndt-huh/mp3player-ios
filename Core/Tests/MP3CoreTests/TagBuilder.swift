// Port of TagBuilder.java.
// Builds ID3v2 tags byte by byte for the tests.
import Foundation

final class TagBuilder {

    static let LATIN1 = 0, UTF16 = 1, UTF16BE = 2, UTF8 = 3

    private let ver: Int
    private var frames: [UInt8] = []
    private var headerFlags = 0
    private var extHeader: [UInt8] = []

    init(_ ver: Int) {
        self.ver = ver
    }

    @discardableResult
    func text(_ id: String, _ enc: Int, _ value: String) -> TagBuilder {
        frame(id, TagBuilder.textPayload(enc, value), 0)
    }

    @discardableResult
    func frame(_ id: String, _ payload: [UInt8], _ formatFlags: Int) -> TagBuilder {
        frames += TagBuilder.latin1(id)
        let n = payload.count
        if ver == 2 {
            frames.append(UInt8(truncatingIfNeeded: n >> 16))
            frames.append(UInt8(truncatingIfNeeded: n >> 8))
            frames.append(UInt8(truncatingIfNeeded: n))
        } else {
            frames += ver == 4 ? TagBuilder.synchsafe(n) : TagBuilder.be32(n)
            frames.append(0)
            frames.append(UInt8(truncatingIfNeeded: formatFlags))
        }
        frames += payload
        return self
    }

    /// APIC (v2.3/2.4) or PIC (v2.2) frame.
    @discardableResult
    func picture(_ type: Int, _ description: String, _ image: [UInt8]) -> TagBuilder {
        var p: [UInt8] = [UInt8(TagBuilder.LATIN1)]
        p += TagBuilder.latin1(ver == 2 ? "JPG" : "image/jpeg")
        if ver != 2 { p.append(0) }
        p.append(UInt8(truncatingIfNeeded: type))
        p += TagBuilder.latin1(description)
        p.append(0)
        p += image
        return frame(ver == 2 ? "PIC" : "APIC", p, 0)
    }

    @discardableResult
    func headerFlags(_ f: Int) -> TagBuilder {
        headerFlags = f
        return self
    }

    /// v2.3 extended header: size (excluding itself), flags, padding size.
    @discardableResult
    func extendedHeaderV23() -> TagBuilder {
        extHeader = [0, 0, 0, 6, 0, 0, 0, 0, 0, 0]
        headerFlags |= 0x40
        return self
    }

    func build() -> [UInt8] {
        var b: [UInt8] = extHeader
        b += frames
        b += [UInt8](repeating: 0, count: 16)                  // padding
        if (headerFlags & 0x80) != 0 && ver < 4 { b = TagBuilder.unsync(b) }
        var out: [UInt8] = [0x49, 0x44, 0x33, UInt8(ver), 0, UInt8(truncatingIfNeeded: headerFlags)]
        out += TagBuilder.synchsafe(b.count)
        out += b
        return out
    }

    /// Writes the tag followed by some fake audio (and an optional v1 block) to a file.
    @discardableResult
    func write(_ f: URL, _ v1: [UInt8]?) throws -> URL {
        try TagBuilder.writeFile(f, build(), v1)
    }

    @discardableResult
    static func writeFile(_ f: URL, _ tag: [UInt8]?, _ v1: [UInt8]?) throws -> URL {
        var o: [UInt8] = []
        if let tag = tag { o += tag }
        var audio = [UInt8](repeating: 0, count: 2048)
        for i in stride(from: 0, to: audio.count, by: 2) { audio[i] = 0xFF }   // FF 00 pairs like real frames
        o += audio
        if let v1 = v1 { o += v1 }
        try Data(o).write(to: f)
        return f
    }

    static func textPayload(_ enc: Int, _ value: String) -> [UInt8] {
        let v: [UInt8]
        if enc == UTF16 {
            v = value.isEmpty ? [] : [0xFE, 0xFF] + utf16BE(value)
        } else if enc == UTF16BE {
            v = utf16BE(value)
        } else if enc == UTF8 {
            v = Array(value.utf8)
        } else {
            v = latin1(value)
        }
        return [UInt8(truncatingIfNeeded: enc)] + v
    }

    static func v1(_ title: String, _ artist: String, _ album: String, _ track: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 128)
        b[0] = 0x54
        b[1] = 0x41
        b[2] = 0x47
        put(&b, 3, title)
        put(&b, 33, artist)
        put(&b, 63, album)
        b[125] = 0
        b[126] = UInt8(truncatingIfNeeded: track)
        return b
    }

    private static func put(_ b: inout [UInt8], _ o: Int, _ s: String) {
        let v = latin1(s)
        for k in 0..<min(30, v.count) { b[o + k] = v[k] }
    }

    static func unsync(_ b: [UInt8]) -> [UInt8] {
        var o: [UInt8] = []
        for i in 0..<b.count {
            o.append(b[i])
            if b[i] == 0xFF && (i + 1 == b.count || b[i + 1] == 0 || (b[i + 1] & 0xE0) == 0xE0) { o.append(0) }
        }
        return o
    }

    static func synchsafe(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7f), UInt8((n >> 14) & 0x7f), UInt8((n >> 7) & 0x7f), UInt8(n & 0x7f)]
    }

    private static func be32(_ n: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16), UInt8(truncatingIfNeeded: n >> 8),
         UInt8(truncatingIfNeeded: n)]
    }

    // ---- Java charset helpers for the tests

    /// getBytes(ISO_8859_1): '?' for characters outside Latin-1.
    static func latin1(_ s: String) -> [UInt8] {
        s.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : 0x3F }
    }

    static func utf16BE(_ s: String) -> [UInt8] {
        s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// getBytes(UTF_16): a big-endian byte order mark, then big-endian text; nothing for "".
    static func utf16(_ s: String) -> [UInt8] {
        s.isEmpty ? [] : [0xFE, 0xFF] + utf16BE(s)
    }
}
