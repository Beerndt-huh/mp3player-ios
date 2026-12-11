// Port of Id3.java.
// Minimal ID3v2 (2.2 / 2.3 / 2.4) reader for the text tags and the cover picture, and an ID3v2.3 writer that keeps
// the frames it does not know (so rewriting a file never loses data the app does not show).
import Foundation

public enum Id3 {

    public struct Tags {
        public var title = ""
        public var artist = ""
        public var album = ""
        public var albumArtist = ""
        public var track = 0
        public var disc = 0
        /// Embedded cover (only filled by `readCover` / `readFull`).
        public var cover: [UInt8]?
        public var coverType = -1
        /// Unsynchronised lyrics (USLT); may hold [mm:ss.xx] time stamps (only filled by `readFull`).
        public var lyrics = ""
        /// True if the tag holds a picture (also set by the cheap `read`).
        public var hasCover = false
        /// ReplayGain from TXXX frames (dB), NaN when absent.
        public var rgTrack = Double.nan, rgAlbum = Double.nan
        /// Year of the recording (TYER / TDRC), 0 when absent.
        public var year = 0
        /// Genre as text (ID3v1 numbers like "(17)" are turned into names).
        public var genre = ""
        /// The comment without a description (COMM); comments with one (iTunes data) are kept as they are.
        public var comment = ""
        /// Frames the writer does not produce itself, as complete ID3v2.3 frames (only filled by `readFull`):
        /// written back unchanged, so other players' data (sort names, gapless info, MusicBrainz ids …) survives.
        public var keep: [[UInt8]] = []
        /// Synced lyrics (SYLT) as [mm:ss.xx] lines; used when there is no USLT.
        public var synced = ""

        public init() {}
    }

    /// An I/O failure while rewriting a file (Java's `IOException`).
    public struct IOError: Error, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// ID3v1 genre numbers (with the Winamp extensions up to 125).
    public static let GENRES: [String] = ["Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge",
        "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock", "Techno",
        "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno", "Ambient", "Trip-Hop",
        "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip",
        "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
        "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk",
        "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40", "Christian Rap", "Pop/Funk",
        "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi",
        "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock", "Folk",
        "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival", "Celtic", "Bluegrass",
        "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock", "Symphonic Rock", "Slow Rock",
        "Big Band", "Chorus", "Easy Listening", "Acoustic", "Humour", "Speech", "Chanson", "Opera",
        "Chamber Music", "Sonata", "Symphony", "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam", "Club",
        "Tango", "Samba", "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle", "Duet", "Punk Rock",
        "Drum Solo", "A cappella", "Euro-House", "Dance Hall"]

    /// Java's `Integer.parseInt` failing on a number that does not fit an int.
    private struct NumberFormatError: Error, CustomStringConvertible {
        let description: String
    }

    /// "(17)", "17", "(17)Rock", "(RX)" … → a genre name; other text is returned trimmed.
    /// (Java throws on a number too big for an int, like "(99999999999)"; this returns "" for it.)
    public static func genre(_ raw: String?) -> String {
        (try? genreChecked(raw)) ?? ""
    }

    private static func genreChecked(_ raw: String?) throws -> String {
        let v = jtrim(raw ?? "")
        let s = Array(v.unicodeScalars)
        var code: String?
        // ^\((\d+|RX|CR)\)(.*)$  ('.' does not match line terminators, \d is ASCII only)
        if s.first == "(", let close = s.firstIndex(of: ")") {
            let inner = s[1..<close]
            let innerStr = String(String.UnicodeScalarView(inner))
            let isCode = (!inner.isEmpty && inner.allSatisfy(isAsciiDigit)) || innerStr == "RX" || innerStr == "CR"
            let rest = s[(close + 1)...]
            let lineEnd: Set<Unicode.Scalar> = ["\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"]
            if isCode && !rest.contains(where: { lineEnd.contains($0) }) {
                let after = jtrim(String(String.UnicodeScalarView(rest)))
                if !after.isEmpty { return after }                 // "(17)Rock" refines the number
                code = innerStr
            }
        }
        if code == nil && !s.isEmpty && s.count <= 3 && s.allSatisfy(isAsciiDigit) {
            code = v
        }
        guard let c = code else { return v }
        if c == "RX" { return "Remix" }
        if c == "CR" { return "Cover" }
        guard let n = Int(c), n <= Int(Int32.max) else { throw NumberFormatError(description: "For input string: \"\(c)\"") }
        return n < GENRES.count ? GENRES[n] : ""
    }

    private static func isAsciiDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 0x30 && c.value <= 0x39 }

    /// A plausible year from "1999", "1999-05-12" …; 0 otherwise.
    public static func year(_ v: String?) -> Int {
        let y = leadingInt(jtrim(v ?? ""))
        return y >= 1000 && y <= 2999 ? y : 0
    }

    private static let MAX_TAG = 8 * 1024 * 1024
    private static let PIC_FRONT_COVER = 3

    public static func read(_ f: URL) -> Tags {
        var t = readV2(f, false)
        if t.title.isEmpty || t.artist.isEmpty { readV1(f, &t) }
        return t
    }

    /// The embedded picture (front cover preferred), or nil.
    public static func readCover(_ f: URL) -> [UInt8]? {
        readV2(f, true).cover
    }

    /// Text frames plus the cover and the lyrics (a bigger read than `read`, for rewriting a file).
    public static func readFull(_ f: URL) -> Tags {
        var t = readV2(f, true)
        if t.title.isEmpty || t.artist.isEmpty { readV1(f, &t) }
        if t.lyrics.isEmpty { t.lyrics = t.synced }
        return t
    }

    private static func readV2(_ f: URL, _ pictures: Bool) -> Tags {
        var t = Tags()
        do {
            let fh = try FileHandle(forReadingFrom: f)
            defer { try? fh.close() }
            let h = try readFully(fh, 10)
            if h.count == 10 && h[0] == 0x49 && h[1] == 0x44 && h[2] == 0x33 {     // "ID3"
                let ver = Int(h[3])
                let flags = Int(h[5])
                let size = synchsafe(h, 6)
                var b = try readFully(fh, max(0, min(size, MAX_TAG)))
                var len = b.count
                if ver < 4 && (flags & 0x80) != 0 {             // whole tag is unsynchronised
                    b = deunsync(b, len)
                    len = b.count
                }
                try parse(b, len, ver, flags, &t, pictures)
            }
        } catch {
            Logs.w("ID3 read failed: " + f.lastPathComponent, error)
        }
        return t
    }

    /// Old-style ID3v1 block in the last 128 bytes; only fills fields the v2 tag left empty.
    private static func readV1(_ f: URL, _ t: inout Tags) {
        do {
            let r = try FileHandle(forReadingFrom: f)
            defer { try? r.close() }
            let length = try r.seekToEnd()
            if length < 128 { return }
            try r.seek(toOffset: length - 128)
            let b = try readFully(r, 128)
            if b.count < 128 { throw IOError("EOF") }
            if b[0] != 0x54 || b[1] != 0x41 || b[2] != 0x47 { return }   // "TAG"
            let title = v1(b, 3, 30), artist = v1(b, 33, 30), album = v1(b, 63, 30)
            if t.title.isEmpty { t.title = title }
            if t.artist.isEmpty { t.artist = artist }
            if t.album.isEmpty { t.album = album }
            if t.track == 0 && b[125] == 0 && b[126] != 0 { t.track = Int(b[126]) }
            if t.year == 0 { t.year = year(v1(b, 93, 4)) }
            if t.comment.isEmpty { t.comment = v1(b, 97, b[125] == 0 ? 28 : 30) }
            if t.genre.isEmpty && Int(b[127]) < GENRES.count { t.genre = GENRES[Int(b[127])] }
        } catch {
            Logs.w("ID3v1 read failed: " + f.lastPathComponent, error)
        }
    }

    private static func v1(_ b: [UInt8], _ o: Int, _ n: Int) -> String {
        var e = o + n
        while e > o && (b[e - 1] == 0 || b[e - 1] == 0x20) { e -= 1 }
        return jtrim(replacing(decode(b, o, e, 0), "\0", " "))
    }

    /// Undo unsynchronisation: FF 00 -> FF.
    private static func deunsync(_ b: [UInt8], _ len: Int) -> [UInt8] {
        var o: [UInt8] = []
        o.reserveCapacity(len)
        var i = 0
        while i < len {
            o.append(b[i])
            if b[i] == 0xFF && i + 1 < len && b[i + 1] == 0 { i += 1 }
            i += 1
        }
        return o
    }

    /// Up to n bytes (fewer only at the end of the file).
    private static func readFully(_ fh: FileHandle, _ n: Int) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(n)
        while out.count < n {
            guard let d = try fh.read(upToCount: n - out.count), !d.isEmpty else { break }
            out.append(contentsOf: d)
        }
        return out
    }

    private static func synchsafe(_ b: [UInt8], _ o: Int) -> Int {
        (Int(b[o] & 0x7f) << 21) | (Int(b[o + 1] & 0x7f) << 14) | (Int(b[o + 2] & 0x7f) << 7) | Int(b[o + 3] & 0x7f)
    }

    /// Big-endian 32 bits, signed like Java's int.
    private static func be32(_ b: [UInt8], _ o: Int) -> Int {
        let u = (UInt32(b[o]) << 24) | (UInt32(b[o + 1]) << 16) | (UInt32(b[o + 2]) << 8) | UInt32(b[o + 3])
        return Int(Int32(bitPattern: u))
    }

    private static func parse(_ b: [UInt8], _ len: Int, _ ver: Int, _ flags: Int, _ t: inout Tags,
                              _ pictures: Bool) throws {
        var p = 0
        if ver >= 3 && (flags & 0x40) != 0 && len >= 4 {      // skip extended header
            let ext = ver == 4 ? synchsafe(b, 0) : Int(Int32(truncatingIfNeeded: be32(b, 0) + 4))
            if ext > 0 && ext < len { p = ext }
        }
        let v22 = ver == 2
        let idLen = v22 ? 3 : 4
        let hdr = v22 ? 6 : 10
        while p + hdr <= len {
            var idOk = true
            for k in p..<(p + idLen) {
                let c = b[k]
                if !((c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39)) { idOk = false; break }
            }
            if !idOk { break }
            let id = String(decoding: b[p..<(p + idLen)], as: UTF8.self)   // ASCII only here
            let fs: Int
            if v22 {
                fs = (Int(b[p + 3]) << 16) | (Int(b[p + 4]) << 8) | Int(b[p + 5])
            } else if ver == 4 {
                fs = synchsafe(b, p + 4)
            } else {
                fs = be32(b, p + 4)
            }
            if fs < 0 { break }
            var start = p + hdr
            let truncated = fs > len - start
            let end = truncated ? len : start + fs
            let status = v22 ? 0 : Int(b[p + 8])
            var format = v22 ? 0 : Int(b[p + 9])
            if ver == 4 && fs > 0 && !truncated {
                if (format & 0x01) != 0 && end - start > 4 { start += 4 }   // data length indicator
                if (format & 0x02) != 0 {                      // frame is unsynchronised
                    let d = deunsync(Array(b[start..<end]), end - start)
                    if d.count > 0, try !handle(id, d, 0, d.count, &t, pictures), pictures {
                        keep(id, ver, status, format & ~0x03, d, 0, d.count, &t)
                    }
                    p += hdr + fs
                    continue
                }
                format &= ~0x01
            }
            if fs > 0, try !handle(id, b, start, end, &t, pictures), pictures && !truncated {
                keep(id, ver, status, format, b, start, end, &t)
            }
            if truncated { break }
            // Note: as in the Java original, a skipped data length indicator (without unsync) also moves p.
            p = start + fs
        }
    }

    /// Reads a frame into t; true when the writer writes it again itself (so it is not kept as it is).
    private static func handle(_ id: String, _ b: [UInt8], _ start: Int, _ end: Int, _ t: inout Tags,
                               _ pictures: Bool) throws -> Bool {
        switch id {
        case "TIT2", "TT2":
            t.title = text(b, start, end)
        case "TPE1", "TP1":
            t.artist = text(b, start, end)
        case "TPE2", "TP2":
            t.albumArtist = text(b, start, end)
        case "TALB", "TAL":
            t.album = text(b, start, end)
        case "TRCK", "TRK":
            t.track = leadingInt(text(b, start, end))
        case "TPOS", "TPA":
            t.disc = leadingInt(text(b, start, end))
        case "APIC", "PIC":
            t.hasCover = true
            if pictures { picture(id == "PIC", b, start, end, &t) }
        case "TXXX", "TXX":
            return userText(b, start, end, &t)
        case "USLT", "ULT":
            if pictures && t.lyrics.isEmpty { t.lyrics = lyrics(b, start, end) }
        case "SYLT", "SLT":
            if pictures && t.synced.isEmpty { t.synced = synced(b, start, end) }
            // written back as USLT with time stamps
        case "TYER", "TYE", "TDRC":
            if t.year == 0 { t.year = year(text(b, start, end)) }
        case "TCON", "TCO":
            t.genre = try genreChecked(text(b, start, end))
        case "COMM", "COM":
            return comment(b, start, end, &t)
        default:
            return false
        }
        return true
    }

    /// COMM: enc, language (3), short description (terminated per enc), text. Only the one without a description.
    private static func comment(_ b: [UInt8], _ s: Int, _ e: Int, _ t: inout Tags) -> Bool {
        if e - s < 5 || !t.comment.isEmpty { return false }
        let enc = Int(b[s])
        var i = s + 4
        let wide = enc == 1 || enc == 2
        let d = i
        if wide {
            while i + 1 < e && (b[i] != 0 || b[i + 1] != 0) { i += 2 }
        } else {
            while i < e && b[i] != 0 { i += 1 }
        }
        if !jtrim(removing(decode(b, d, min(i, e), enc), "\u{FEFF}")).isEmpty { return false }
        i += wide ? 2 : 1
        let v = i >= e ? "" : decode(b, i, e, enc)
        t.comment = jtrim(removing(stripTrailingNuls(v), "\u{FEFF}"))
        return true
    }

    /// SYLT: enc, language (3), time stamp format (2 = milliseconds), content type, description, then text + 4-byte
    /// time stamp pairs. Returned as "[mm:ss.xx] line" lines; MPEG-frame time stamps are not supported.
    public static func synced(_ b: [UInt8], _ s: Int, _ e: Int) -> String {
        if e - s < 7 || b[s + 4] != 2 { return "" }
        let enc = Int(b[s])
        let wide = enc == 1 || enc == 2
        var i = s + 6
        i = skipText(b, i, e, wide)                             // description
        var out = ""
        while i < e {
            let a = i
            let z = skipText(b, i, e, wide)
            let textEnd = min(e, z - (wide ? 2 : 1))
            if z + 4 > e { break }
            let line = jtrim(replacing(removing(decode(b, a, max(a, textEnd), enc), "\u{FEFF}"), "\n", " "))
            let ms = Int(UInt32(truncatingIfNeeded: be32(b, z)))
            i = z + 4
            if line.isEmpty { continue }
            // Java: String.format(Locale.ROOT, "[%02d:%05.2f] ", ms / 60000, (ms % 60000) / 1000.0), which rounds
            // the exact decimal value half up
            let centis = (ms % 60000 + 5) / 10
            out += "[" + pad2(ms / 60000) + ":" + pad2(centis / 100) + "." + pad2(centis % 100) + "] "
            out += line + "\n"
        }
        return jtrim(out)
    }

    private static func pad2(_ n: Int) -> String {
        n < 10 ? "0\(n)" : "\(n)"
    }

    /// Index just after a text terminated per the encoding (or e).
    private static func skipText(_ b: [UInt8], _ i0: Int, _ e: Int, _ wide: Bool) -> Int {
        var i = i0
        if wide {
            while i + 1 < e && (b[i] != 0 || b[i + 1] != 0) { i += 2 }
            return min(e, i + 2)
        }
        while i < e && b[i] != 0 { i += 1 }
        return min(e, i + 1)
    }

    /// Frames written by `build` or that only exist in ID3v2.4 (they would be wrong in a v2.3 tag).
    private static let NOT_KEPT: Set<String> = [
        "TIT2", "TPE1", "TALB", "TPE2", "TRCK", "TPOS", "APIC", "USLT", "SYLT", "TYER", "TDRC", "TCON",
        "TDOR", "TDRL", "TDTG", "TDEN", "TIPL", "TMCL", "TMOO", "TPRO", "TSST", "SEEK", "ASPI", "RVA2", "EQU2",
        "SIGN", "TSIZ"]

    /// Keeps a frame the writer does not produce, as an ID3v2.3 frame. Not kept: ID3v2.2 tags (other frame ids),
    /// frames marked "discard when the tag changes", compressed / encrypted / grouped frames, and v2.4 text that
    /// cannot be expressed in v2.3. ID3v2.4 UTF-8 text is converted to UTF-16.
    private static func keep(_ id: String, _ ver: Int, _ status: Int, _ format: Int, _ b: [UInt8], _ s: Int,
                             _ e: Int, _ t: inout Tags) {
        if ver < 3 || NOT_KEPT.contains(id) || e <= s { return }
        let discard = ver == 4 ? (status & 0x40) != 0 : (status & 0x80) != 0
        let packed = ver == 4 ? (format & 0x4C) != 0 : (format & 0xE0) != 0
        if discard || packed { return }
        var payload: [UInt8]? = Array(b[s..<e])
        if ver == 4 { payload = v23(id, payload!) }
        guard let pl = payload else { return }
        var f: [UInt8] = []
        frame(&f, id, pl)
        t.keep.append(f)
    }

    /// An ID3v2.4 payload as v2.3: UTF-8 / UTF-16BE text becomes UTF-16 with BOM; nil when that is not possible.
    public static func v23(_ id: String, _ p: [UInt8]) -> [UInt8]? {
        guard let first = p.first else { return p }               // (Java would fail on an empty payload)
        let texty = id.hasPrefix("T") || id == "COMM" || id == "USLT"
        let enc = Int(first)
        if enc < 2 { return p }
        let hasEnc = texty || id == "APIC" || id == "GEOB" || id == "WXXX" || id == "USER"
            || id == "OWNE" || id == "COMR" || id == "SYLT" || id == "IPLS"
        if !hasEnc { return p }
        if !texty || enc > 3 { return nil }
        let pre = id == "COMM" || id == "USLT" ? 3 : 0           // language
        if p.count < 1 + pre { return nil }
        let v = stripTrailingNuls(enc == 3 ? utf8(p, 1 + pre, p.count) : utf16(p, 1 + pre, p.count, bom: false))
        var o: [UInt8] = [1]
        o.append(contentsOf: p[1..<(1 + pre)])
        let described = id == "TXXX" || pre > 0
        let parts = described ? split2(v, "\0") : [replacing(v, "\0", "/")]
        for i in 0..<(described ? 2 : 1) {
            if i > 0 {
                o.append(0)
                o.append(0)
            }
            let part = i < parts.count ? parts[i] : ""
            o.append(contentsOf: utf16Bytes(part))
        }
        return o
    }

    /// TXXX: enc, description (terminated per enc), value. Only ReplayGain is used ("-6.48 dB"); true for those.
    private static func userText(_ b: [UInt8], _ s: Int, _ e: Int, _ t: inout Tags) -> Bool {
        if e - s < 3 { return false }
        let enc = Int(b[s])
        var i = s + 1
        if enc == 1 || enc == 2 {
            while i + 1 < e && (b[i] != 0 || b[i + 1] != 0) { i += 2 }
        } else {
            while i < e && b[i] != 0 { i += 1 }
        }
        let desc = jtrim(removing(decode(b, s + 1, min(i, e), enc), "\u{FEFF}")).uppercased()
        if desc != "REPLAYGAIN_TRACK_GAIN" && desc != "REPLAYGAIN_ALBUM_GAIN" { return false }
        i += (enc == 1 || enc == 2) ? 2 : 1
        if i >= e { return true }
        let db = gain(decode(b, i, e, enc))
        if desc == "REPLAYGAIN_TRACK_GAIN" { t.rgTrack = db } else { t.rgAlbum = db }
        return true
    }

    /// "-6.48 dB" → -6.48; NaN when it is not a number or out of a sane range.
    public static func gain(_ v: String?) -> Double {
        // first match of ([+-]?\d+(?:[.,]\d+)?), \d being ASCII digits
        let s = Array((v ?? "").unicodeScalars)
        var i = 0
        var found = -1
        while i < s.count {
            if isAsciiDigit(s[i]) { found = i; break }
            if (s[i] == "+" || s[i] == "-") && i + 1 < s.count && isAsciiDigit(s[i + 1]) { found = i; break }
            i += 1
        }
        if found < 0 { return .nan }
        var j = found
        if s[j] == "+" || s[j] == "-" { j += 1 }
        while j < s.count && isAsciiDigit(s[j]) { j += 1 }
        if j + 1 < s.count && (s[j] == "." || s[j] == ",") && isAsciiDigit(s[j + 1]) {
            j += 1
            while j < s.count && isAsciiDigit(s[j]) { j += 1 }
        }
        let m = String(String.UnicodeScalarView(s[found..<j])).replacingOccurrences(of: ",", with: ".")
        guard let d = Double(m) else { return .nan }
        return d < -60 || d > 60 ? .nan : d
    }

    /// USLT: enc, language (3), content descriptor (terminated per enc), text.
    private static func lyrics(_ b: [UInt8], _ s: Int, _ e: Int) -> String {
        if e - s < 5 { return "" }
        let enc = Int(b[s])
        var i = s + 4
        if enc == 1 || enc == 2 {
            while i + 1 < e && (b[i] != 0 || b[i + 1] != 0) { i += 2 }
            i += 2
        } else {
            while i < e && b[i] != 0 { i += 1 }
            i += 1
        }
        if i >= e { return "" }
        let v = stripTrailingNuls(decode(b, i, e, enc))
        return jtrim(normalizeNewlines(removing(v, "\u{FEFF}")))
    }

    /// APIC: enc, mime\0 (PIC: 3-char format), picture type, description (terminated per enc), data.
    private static func picture(_ v22: Bool, _ b: [UInt8], _ s: Int, _ e: Int, _ t: inout Tags) {
        if e - s < 4 { return }
        let enc = Int(b[s])
        var i = s + 1
        if v22 {
            i += 3
        } else {
            while i < e && b[i] != 0 { i += 1 }
            i += 1
        }
        if i >= e { return }
        let type = Int(b[i])
        i += 1
        if enc == 1 || enc == 2 {
            while i + 1 < e && (b[i] != 0 || b[i + 1] != 0) { i += 2 }
            i += 2
        } else {
            while i < e && b[i] != 0 { i += 1 }
            i += 1
        }
        if i >= e { return }
        // keep the first picture unless a front cover comes later
        if t.cover != nil && (t.coverType == PIC_FRONT_COVER || type != PIC_FRONT_COVER) { return }
        t.cover = Array(b[i..<e])
        t.coverType = type
    }

    /// Latin-1 text that is really valid UTF-8 (common with mislabelled tags) is read as UTF-8.
    private static func decode(_ b: [UInt8], _ s: Int, _ e: Int, _ enc: Int) -> String {
        if e <= s { return "" }
        if enc == 0 {
            if b[s..<e].contains(where: { $0 & 0x80 != 0 }), let strict = strictUtf8(b[s..<e]) {
                return strict
            }
            return latin1(b[s..<e])
        }
        if enc == 1 { return utf16(b, s, e, bom: true) }
        if enc == 2 { return utf16(b, s, e, bom: false) }
        return utf8(b, s, e)
    }

    private static func text(_ b: [UInt8], _ s: Int, _ e: Int) -> String {
        if e - s < 2 { return "" }
        let v = stripTrailingNuls(decode(b, s + 1, e, Int(b[s])))
        // inner NULs separate multiple values (ID3v2.4): present them as "A;B"
        return jtrim(replacing(removing(v, "\u{FEFF}"), "\0", ";"))
    }

    // ------------------------------------------------------------ writing

    /// Builds an ID3v2.3 tag with the text frames and the cover (as the front cover, JPEG).
    /// Text that fits Latin-1 is stored as Latin-1, anything else as UTF-16.
    public static func build(_ t: Tags) -> [UInt8] {
        var body: [UInt8] = []
        textFrame(&body, "TIT2", t.title)
        textFrame(&body, "TPE1", t.artist)
        textFrame(&body, "TALB", t.album)
        textFrame(&body, "TPE2", t.albumArtist)
        textFrame(&body, "TRCK", t.track > 0 ? String(t.track) : "")
        textFrame(&body, "TPOS", t.disc > 0 ? String(t.disc) : "")
        textFrame(&body, "TYER", t.year > 0 ? String(t.year) : "")
        textFrame(&body, "TCON", t.genre)
        if !jtrim(t.comment).isEmpty {
            let text = jtrim(t.comment)
            let isLatin1 = canEncodeLatin1(text)
            var p: [UInt8] = [isLatin1 ? 0 : 1]
            p += [0x78, 0x78, 0x78]                             // language: "xxx" = unknown
            p.append(0)                                         // empty description
            if !isLatin1 { p.append(0) }
            p += isLatin1 ? latin1Bytes(text) : utf16Bytes(text)
            frame(&body, "COMM", p)
        }
        if !t.rgTrack.isNaN { userTextFrame(&body, "REPLAYGAIN_TRACK_GAIN", fixed2(t.rgTrack) + " dB") }
        if !t.rgAlbum.isNaN { userTextFrame(&body, "REPLAYGAIN_ALBUM_GAIN", fixed2(t.rgAlbum) + " dB") }
        if let cover = t.cover, !cover.isEmpty {
            var p: [UInt8] = [0]                                // Latin-1 description
            p += latin1Bytes(isPng(cover) ? "image/png" : "image/jpeg")
            p.append(0)
            p.append(UInt8(PIC_FRONT_COVER))
            p.append(0)                                         // empty description
            p += cover
            frame(&body, "APIC", p)
        }
        if !jtrim(t.lyrics).isEmpty {
            let text = jtrim(t.lyrics)
            let isLatin1 = canEncodeLatin1(text)
            let data = isLatin1 ? latin1Bytes(text) : utf16Bytes(text)
            var p: [UInt8] = [isLatin1 ? 0 : 1]
            p += [0x78, 0x78, 0x78]                             // language: "xxx" = unknown
            p.append(0)                                         // empty descriptor
            if !isLatin1 { p.append(0) }
            p += data
            frame(&body, "USLT", p)
        }
        for f in t.keep { body += f }
        body += [UInt8](repeating: 0, count: 512)               // padding
        let n = body.count
        var out: [UInt8] = [0x49, 0x44, 0x33, 3, 0, 0]          // "ID3", v2.3, no flags
        out.append(UInt8((n >> 21) & 0x7f))
        out.append(UInt8((n >> 14) & 0x7f))
        out.append(UInt8((n >> 7) & 0x7f))
        out.append(UInt8(n & 0x7f))
        out += body
        return out
    }

    /// Copies an MP3 to out with its existing ID3v2 / ID3v1 tags replaced by t.
    public static func retag(_ inURL: URL, _ out: URL, _ t: Tags) throws {
        var start: UInt64 = 0
        var end: UInt64
        do {
            let r = try FileHandle(forReadingFrom: inURL)
            defer { try? r.close() }
            end = try r.seekToEnd()
            while start + 10 <= end {                           // there can be more than one v2 tag
                try r.seek(toOffset: start)
                let h = try readFully(r, 10)
                if h.count < 10 { throw IOError("EOF") }
                if h[0] != 0x49 || h[1] != 0x44 || h[2] != 0x33 { break }
                start += 10 + UInt64(synchsafe(h, 6)) + ((h[5] & 0x10) != 0 ? 10 : 0)   // + footer (v2.4)
            }
            if end >= start && end - start >= 128 {
                try r.seek(toOffset: end - 128)
                let v1 = try readFully(r, 3)
                if v1.count == 3 && v1[0] == 0x54 && v1[1] == 0x41 && v1[2] == 0x47 { end -= 128 }
            }
        }
        if start >= end { throw IOError("no audio data in " + inURL.lastPathComponent) }
        let fi = try FileHandle(forReadingFrom: inURL)
        defer { try? fi.close() }
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else {
            throw IOError("cannot write " + out.lastPathComponent)
        }
        let fo = try FileHandle(forWritingTo: out)
        defer { try? fo.close() }
        try fo.write(contentsOf: build(t))
        try fi.seek(toOffset: start)
        var left = end - start
        let bufSize: UInt64 = 64 * 1024
        while left > 0 {
            guard let d = try fi.read(upToCount: Int(min(bufSize, left))), !d.isEmpty else { break }
            try fo.write(contentsOf: d)
            left -= UInt64(d.count)
        }
    }

    private static func textFrame(_ body: inout [UInt8], _ id: String, _ value: String) {
        if value.isEmpty { return }
        let isLatin1 = canEncodeLatin1(value)
        var p: [UInt8] = [isLatin1 ? 0 : 1]
        p += isLatin1 ? latin1Bytes(value) : utf16Bytes(value)
        frame(&body, id, p)
    }

    /// TXXX with a Latin-1 description and value.
    private static func userTextFrame(_ body: inout [UInt8], _ desc: String, _ value: String) {
        var p: [UInt8] = [0]
        p += latin1Bytes(desc)
        p.append(0)
        p += latin1Bytes(value)
        frame(&body, "TXXX", p)
    }

    private static func frame(_ body: inout [UInt8], _ id: String, _ payload: [UInt8]) {
        body += latin1Bytes(id).prefix(4)
        let n = payload.count
        body.append(UInt8(truncatingIfNeeded: n >> 24))
        body.append(UInt8(truncatingIfNeeded: n >> 16))
        body.append(UInt8(truncatingIfNeeded: n >> 8))
        body.append(UInt8(truncatingIfNeeded: n))
        body.append(0)
        body.append(0)
        body += payload
    }

    private static func isPng(_ b: [UInt8]) -> Bool {
        b.count > 4 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47
    }

    /// Leading digits as a number (Java's Character.isDigit, so any Unicode decimal digit of the BMP counts).
    private static func leadingInt(_ s: String) -> Int {
        var n = 0
        for u in s.utf16 {
            guard n < 100000, let c = Unicode.Scalar(u), c.properties.generalCategory == .decimalNumber else { break }
            n = n * 10 + (Int(u) - 0x30)
        }
        return n
    }

    // ------------------------------------------------------------ Java string helpers

    /// Java's String.trim(): strips characters up to U+0020 at both ends.
    static func jtrim(_ v: String) -> String {
        let s = v.unicodeScalars
        guard let a = s.firstIndex(where: { $0.value > 0x20 }) else { return "" }
        let z = s.lastIndex(where: { $0.value > 0x20 })!
        return String(String.UnicodeScalarView(s[a...z]))
    }

    private static func stripTrailingNuls(_ v: String) -> String {
        let s = v.unicodeScalars
        guard let z = s.lastIndex(where: { $0 != "\0" }) else { return "" }
        return String(String.UnicodeScalarView(s[...z]))
    }

    private static func removing(_ v: String, _ c: Unicode.Scalar) -> String {
        var out = String.UnicodeScalarView()
        for x in v.unicodeScalars where x != c { out.append(x) }
        return String(out)
    }

    private static func replacing(_ v: String, _ a: Unicode.Scalar, _ b: Unicode.Scalar) -> String {
        var out = String.UnicodeScalarView()
        for x in v.unicodeScalars { out.append(x == a ? b : x) }
        return String(out)
    }

    /// replace("\r\n", "\n").replace('\r', '\n')
    private static func normalizeNewlines(_ v: String) -> String {
        let s = Array(v.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if s[i] == "\r" {
                out.append("\n")
                if i + 1 < s.count && s[i + 1] == "\n" { i += 1 }
            } else {
                out.append(s[i])
            }
            i += 1
        }
        return String(out)
    }

    /// Java's split(sep, 2): at most two parts, trailing empty parts kept.
    private static func split2(_ v: String, _ sep: Unicode.Scalar) -> [String] {
        let s = v.unicodeScalars
        guard let i = s.firstIndex(of: sep) else { return [v] }
        return [String(String.UnicodeScalarView(s[..<i])), String(String.UnicodeScalarView(s[s.index(after: i)...]))]
    }

    private static func latin1<S: Sequence>(_ b: S) -> String where S.Element == UInt8 {
        var out = String.UnicodeScalarView()
        for x in b { out.append(Unicode.Scalar(x)) }
        return String(out)
    }

    /// Valid UTF-8 as text, nil on any malformed input.
    private static func strictUtf8(_ b: ArraySlice<UInt8>) -> String? {
        var it = b.makeIterator()
        var dec = UTF8()
        var out = String.UnicodeScalarView()
        while true {
            switch dec.decode(&it) {
            case .scalarValue(let u): out.append(u)
            case .emptyInput: return String(out)
            case .error: return nil
            }
        }
    }

    /// UTF-8 with malformed input replaced (like Java's `new String(b, UTF_8)`).
    private static func utf8(_ b: [UInt8], _ s: Int, _ e: Int) -> String {
        String(decoding: b[s..<e], as: UTF8.self)
    }

    /// UTF-16 (Java's UTF_16 with a byte order mark at the start, else big-endian; UTF_16BE without), malformed
    /// input replaced by U+FFFD.
    private static func utf16(_ b: [UInt8], _ s: Int, _ e: Int, bom: Bool) -> String {
        var i = s
        var little = false
        if bom && e - i >= 2 {
            if b[i] == 0xFE && b[i + 1] == 0xFF {
                i += 2
            } else if b[i] == 0xFF && b[i + 1] == 0xFE {
                little = true
                i += 2
            }
        }
        var units: [UInt16] = []
        units.reserveCapacity((e - i) / 2)
        while i + 1 < e {
            units.append(little ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i]) << 8 | UInt16(b[i + 1]))
            i += 2
        }
        var v = String(decoding: units, as: UTF16.self)
        if i < e { v += "\u{FFFD}" }                            // a lone last byte
        return v
    }

    private static func canEncodeLatin1(_ v: String) -> Bool {
        v.unicodeScalars.allSatisfy { $0.value <= 0xFF }
    }

    /// ISO-8859-1 bytes, '?' for anything else (like Java's getBytes).
    private static func latin1Bytes(_ v: String) -> [UInt8] {
        v.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : 0x3F }
    }

    /// Java's getBytes(UTF_16): a big-endian byte order mark, then big-endian text; nothing for "".
    private static func utf16Bytes(_ v: String) -> [UInt8] {
        if v.isEmpty { return [] }
        var out: [UInt8] = [0xFE, 0xFF]
        for u in v.utf16 {
            out.append(UInt8(u >> 8))
            out.append(UInt8(u & 0xFF))
        }
        return out
    }

    /// Java's String.format(Locale.ROOT, "%.2f", d): the shortest decimal form of d, rounded half up.
    static func fixed2(_ d: Double) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d < 0 ? "-Infinity" : "Infinity" }
        let neg = d.sign == .minus
        let desc = "\(abs(d))"                                  // shortest round-trip form, maybe "1e-05"
        let parts = desc.split(separator: "e", maxSplits: 1)
        let mantissa = String(parts[0])
        let exp = parts.count > 1 ? Int(parts[1].replacingOccurrences(of: "+", with: "")) ?? 0 : 0
        let mp = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let intPart = String(mp[0])
        let fracPart = mp.count > 1 ? String(mp[1]) : ""
        var digits = (intPart + fracPart).compactMap { $0.wholeNumberValue }
        var point = intPart.count + exp                         // digits before the decimal point
        while let f = digits.first, f == 0 { digits.removeFirst(); point -= 1 }
        if digits.isEmpty { return (neg ? "-" : "") + "0.00" }
        // digits for the places 10^top … 10^-2, rounding on 10^-3
        let top = max(point - 1, 0)
        func digit(_ q: Int) -> Int {
            let k = point - 1 - q
            return k >= 0 && k < digits.count ? digits[k] : 0
        }
        var out: [Int] = (-2...top).reversed().map { digit($0) }
        if digit(-3) >= 5 {
            var i = out.count - 1
            while i >= 0 {
                if out[i] == 9 { out[i] = 0; i -= 1 } else { out[i] += 1; break }
            }
            if i < 0 { out.insert(1, at: 0) }
        }
        let whole = out.dropLast(2).map(String.init).joined()
        let frac = out.suffix(2).map(String.init).joined()
        return (neg ? "-" : "") + whole + "." + frac
    }
}
