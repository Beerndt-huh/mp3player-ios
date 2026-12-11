// Port of Duplicates.java.
// Finds songs that are in the library more than once: the same title and artist (also "Song (2).mp3" copies of a
// file) or byte-identical files under different names. Live / remastered versions are not duplicates: a bracketed
// part counts as part of the title.
import Foundation

public enum Duplicates {

    public struct Group {
        public let title: String
        public let artist: String
        /// All files are byte for byte the same.
        public let identical: Bool
        /// The suggested one to keep first (largest file, then the shortest name), then the others.
        public let tracks: [Library.Track]

        public func keep() -> Library.Track {
            tracks[0]
        }
    }

    /// "Song (2).mp3" → "Song": the name uniqueFile() gives a second copy.
    public static func stem(_ fileName: String) -> String {
        var n = fileName
        if Library.endsWithMp3(n) { n = Library.dropMp3(n) }
        // replaceFirst("\\s*\\(\\d+\\)$", "")
        var u = Array(n.unicodeScalars)
        if u.last == ")" {
            var i = u.count - 2
            while i >= 0 && u[i].value >= 0x30 && u[i].value <= 0x39 { i -= 1 }
            if i < u.count - 2 && i >= 0 && u[i] == "(" {
                var j = i
                while j > 0 && isJavaSpace(u[j - 1]) { j -= 1 }
                u.removeSubrange(j...)
            }
        }
        return Id3.jtrim(String(String.UnicodeScalarView(u)))
    }

    public static func simple(_ s: String?) -> String {
        let lower = (s ?? "").lowercased().decomposedStringWithCanonicalMapping
        var a = String.UnicodeScalarView()
        for c in lower.unicodeScalars where !M3u.isMark(c) { a.append(c) }
        let b = String(a).replacingOccurrences(of: "&", with: " and ")
        // replaceAll("[^\\p{L}\\p{N}()\\[\\]]+", " ")
        var out = String.UnicodeScalarView()
        var gap = false
        for c in b.unicodeScalars {
            if isLetterOrNumber(c) || "()[]".unicodeScalars.contains(c) {
                out.append(c)
                gap = false
            } else if !gap {
                out.append(" ")
                gap = true
            }
        }
        let t = Id3.jtrim(String(out))
        return t.hasPrefix("the ") ? String(t.unicodeScalars.dropFirst(4)) : t
    }

    private static func key(_ t: Library.Track) -> String {
        let title = t.title.isEmpty ? stem(t.id) : t.title
        return simple(title) + "\u{1}" + simple(t.artist)
    }

    public static func find(_ tracks: [Library.Track]) -> [Group] {
        var keys: [String] = []
        var byKey: [String: [Library.Track]] = [:]
        for t in tracks {
            let k = key(t)
            if byKey[k] == nil { keys.append(k) }
            byKey[k, default: []].append(t)
        }
        var out: [Group] = []
        var singles: [Library.Track] = []
        for k in keys {
            let l = byKey[k]!
            if l.count > 1 { out.append(group(l, true)) } else { singles.append(l[0]) }
        }
        // different tags, same bytes (e.g. a renamed copy)
        var sizes: [Int] = []
        var bySize: [Int: [Library.Track]] = [:]
        for t in singles {
            if bySize[t.size] == nil { sizes.append(t.size) }
            bySize[t.size, default: []].append(t)
        }
        for s in sizes {
            let l = bySize[s]!
            if l.count < 2 { continue }
            var hashes: [String] = []
            var byHash: [String: [Library.Track]] = [:]
            for t in l {
                guard let h = hash(t.file) else { continue }
                if byHash[h] == nil { hashes.append(h) }
                byHash[h, default: []].append(t)
            }
            for h in hashes where byHash[h]!.count > 1 { out.append(group(byHash[h]!, false)) }
        }
        return Library.sorted(out) { Library.compareIgnoreCase($0.title, $1.title) }
    }

    private static func group(_ l: [Library.Track], _ checkHash: Bool) -> Group {
        let sorted = Library.sorted(l) { a, b in
            if a.size != b.size { return a.size > b.size ? -1 : 1 }
            if a.id.utf16.count != b.id.utf16.count { return a.id.utf16.count - b.id.utf16.count }
            return Library.compareIgnoreCase(a.id, b.id)
        }
        var same = true
        var first: String?
        for t in sorted {
            if t.size != sorted[0].size {
                same = false
                break
            }
            if !checkHash { continue }
            let h = hash(t.file)
            if first == nil { first = h }
            if h == nil || h != first {
                same = false
                break
            }
        }
        let k = sorted[0]
        return Group(title: k.displayTitle(), artist: k.artist, identical: same, tracks: sorted)
    }

    /// The SHA-1 of the file as hex, nil when it cannot be read.
    private static func hash(_ f: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: f) else { return nil }
        defer { try? fh.close() }
        var sha = SHA1()
        do {
            // read(upToCount:) gives nil (or empty data) at the end of the file; a read error throws
            while let d = try fh.read(upToCount: 64 * 1024), !d.isEmpty { sha.update(d) }
        } catch {
            return nil
        }
        return sha.finish().map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    private static func isLetterOrNumber(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// Java regex \s: [ \t\n\x0B\f\r].
    private static func isJavaSpace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\u{0B}" || c == "\u{0C}" || c == "\r"
    }

    /// SHA-1 (Foundation has no digests on Linux).
    private struct SHA1 {
        private var h: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        private var buffer: [UInt8] = []
        private var length: UInt64 = 0

        mutating func update(_ data: Data) {
            length += UInt64(data.count)
            buffer.append(contentsOf: data)
            var o = 0
            while buffer.count - o >= 64 {
                block(buffer, o)
                o += 64
            }
            buffer.removeFirst(o)
        }

        mutating func finish() -> [UInt8] {
            var tail = buffer
            tail.append(0x80)
            while tail.count % 64 != 56 { tail.append(0) }
            let bits = length &* 8
            for i in (0..<8).reversed() { tail.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
            var o = 0
            while o < tail.count {
                block(tail, o)
                o += 64
            }
            return h.flatMap { v in (0..<4).reversed().map { UInt8(truncatingIfNeeded: v >> (UInt32($0) * 8)) } }
        }

        private mutating func block(_ b: [UInt8], _ o: Int) {
            var w = [UInt32](repeating: 0, count: 80)
            for i in 0..<16 {
                w[i] = UInt32(b[o + 4 * i]) << 24 | UInt32(b[o + 4 * i + 1]) << 16 | UInt32(b[o + 4 * i + 2]) << 8
                    | UInt32(b[o + 4 * i + 3])
            }
            for i in 16..<80 {
                let x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]
                w[i] = x << 1 | x >> 31
            }
            var a = h[0], b2 = h[1], c = h[2], d = h[3], e = h[4]
            for i in 0..<80 {
                let f: UInt32, k: UInt32
                switch i {
                case 0..<20: f = (b2 & c) | (~b2 & d); k = 0x5A827999
                case 20..<40: f = b2 ^ c ^ d; k = 0x6ED9EBA1
                case 40..<60: f = (b2 & c) | (b2 & d) | (c & d); k = 0x8F1BBCDC
                default: f = b2 ^ c ^ d; k = 0xCA62C1D6
                }
                let t = (a << 5 | a >> 27) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = b2 << 30 | b2 >> 2
                b2 = a
                a = t
            }
            h[0] = h[0] &+ a
            h[1] = h[1] &+ b2
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
        }
    }
}
