// Port of M3u.java.
// Playlists as M3U / M3U8 files: reading (with #EXTINF titles), matching the entries to songs in the library, and
// writing. Foundation only.
import Foundation

public enum M3u {

    public struct Item {
        public let path: String
        /// "Artist - Title" from #EXTINF, or "".
        public let title: String
        public let seconds: Int

        public init(_ path: String, _ title: String, _ seconds: Int) {
            self.path = path
            self.title = title
            self.seconds = seconds
        }

        /// The file name without folders (both / and \ separate).
        public func fileName() -> String {
            var p = path.replacingOccurrences(of: "\\", with: "/")
            if p.hasPrefix("file:"), let d = M3u.urlDecode(String(p.dropFirst(5))) { p = d }
            if let slash = p.lastIndex(of: "/") { return String(p[p.index(after: slash)...]) }
            return p
        }
    }

    public static func parse(_ text: String) -> [Item] {
        var out: [Item] = []
        var title = ""
        var secs = -1
        for raw in lines(text.replacingOccurrences(of: "\u{FEFF}", with: "")) {
            let line = Id3.jtrim(raw)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXTINF:") {
                let rest = String(line.dropFirst(8))
                let comma = rest.firstIndex(of: ",")
                let number = Id3.jtrim(String(rest[..<(comma ?? rest.endIndex)]))
                let first = number.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                secs = Int32(first).map { Int($0) } ?? -1
                title = comma.map { Id3.jtrim(String(rest[rest.index(after: $0)...])) } ?? ""
                continue
            }
            if line.hasPrefix("#") { continue }
            if isStream(line) {          // streams cannot be in the library
                title = ""
                secs = -1
                continue
            }
            out.append(Item(line, title, secs))
            title = ""
            secs = -1
        }
        return out
    }

    /// What a playlist file became: the library ids found (in order, each once) and how many entries were not found.
    public struct Match {
        public var ids: [String] = []
        public var missing = 0
    }

    /// Finds the songs: by file name (also as the library would have named it on import), then by "Artist - Title"
    /// from #EXTINF or the file name, then by the title alone when only one song has it. renamed maps file names from
    /// an import to the names they got in the library.
    public static func match(_ items: [Item], _ tracks: [Library.Track], _ renamed: [String: String]?) -> Match {
        var byName: [String: String] = [:], byArtistTitle: [String: String] = [:], byTitle: [String: String] = [:]
        for t in tracks {
            byName[t.id.lowercased()] = t.id
            if !t.title.isEmpty {
                byArtistTitle[norm(t.artist + " - " + t.title)] = t.id
                let k = norm(t.title)
                byTitle[k] = byTitle[k] != nil ? "" : t.id          // "" = more than one song
            }
        }
        var m = Match()
        var seen = Set<String>()
        for it in items {
            let name = it.fileName()
            var id: String? = renamed?[name]
            if id == nil { id = byName[name.lowercased()] }
            if id == nil, let mp3 = Library.mp3Name(name, nil) { id = byName[Library.safeFileName(mp3).lowercased()] }
            let stem = stripAudioExtension(name)
            if id == nil && !it.title.isEmpty { id = byArtistTitle[norm(it.title)] }
            if id == nil { id = byArtistTitle[norm(stem)] }
            if id == nil && !it.title.isEmpty { id = nonEmpty(byTitle[norm(it.title)]) }
            if id == nil { id = nonEmpty(byTitle[norm(stripTrackNumber(stem))]) }
            if let id = id {
                if seen.insert(id).inserted { m.ids.append(id) }
            } else {
                m.missing += 1
            }
        }
        return m
    }

    private static func nonEmpty(_ s: String?) -> String? {
        s == nil || s!.isEmpty ? nil : s
    }

    /// Lower case, no accents, single spaces: for comparing names.
    public static func norm(_ s: String?) -> String {
        var noMarks = String.UnicodeScalarView()
        for c in (s ?? "").decomposedStringWithCanonicalMapping.unicodeScalars where !isMark(c) { noMarks.append(c) }
        var out = String.UnicodeScalarView()
        var space = false
        for c in String(noMarks).lowercased().unicodeScalars {
            if isJavaSpace(c) {
                if !space { out.append(" ") }
                space = true
            } else {
                out.append(c)
                space = false
            }
        }
        return Id3.jtrim(String(out))
    }

    /// An extended M3U8 (UTF-8) with the songs' file names, so it works next to the exported files.
    public static func write(_ tracks: [Library.Track]) -> String {
        var b = "#EXTM3U\n"
        for t in tracks {
            let shown = t.artist.isEmpty ? t.displayTitle() : t.artist + " - " + t.displayTitle()
            let secs = t.ms > 0 ? Int((Double(t.ms) / 1000.0 + 0.5).rounded(.down)) : -1     // Math.round
            b += "#EXTINF:\(secs)," + shown.replacingOccurrences(of: "\n", with: " ") + "\n" + t.id + "\n"
        }
        return b
    }

    // ------------------------------------------------------------ Java string / regex semantics

    /// split("\r\n|\r|\n") (empty lines are skipped by the caller anyway).
    private static func lines(_ text: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        var afterCR = false
        for c in text.unicodeScalars {
            if c == "\n" && afterCR {
                afterCR = false
                continue
            }
            afterCR = c == "\r"
            if c == "\r" || c == "\n" {
                out.append(String(cur))
                cur = String.UnicodeScalarView()
            } else {
                cur.append(c)
            }
        }
        out.append(String(cur))
        return out
    }

    /// matches("(?i)^(https?|rtsp)://.*"): `.` does not match line terminators.
    private static func isStream(_ line: String) -> Bool {
        let lower = String(String.UnicodeScalarView(line.unicodeScalars.map { c -> Unicode.Scalar in
            c.value >= 0x41 && c.value <= 0x5A ? Unicode.Scalar(c.value + 32)! : c
        }))
        guard let p = ["http://", "https://", "rtsp://"].first(where: { lower.hasPrefix($0) }) else { return false }
        return !line.unicodeScalars.dropFirst(p.count).contains { [0x0A, 0x0D, 0x85, 0x2028, 0x2029].contains($0.value) }
    }

    /// replaceAll("(?i)\\.(mp3|m4a|flac|ogg|opus|wav|aac)$", "").
    private static func stripAudioExtension(_ name: String) -> String {
        for ext in [".mp3", ".m4a", ".flac", ".ogg", ".opus", ".wav", ".aac"] where Library.isAsciiSuffix(name, ext) {
            return Library.dropScalars(name, ext.unicodeScalars.count)
        }
        return name
    }

    /// replaceFirst("^\\d{1,3}[ .\\-_]+", ""): a leading track number (1 to 3 ASCII digits) and separators.
    private static func stripTrackNumber(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        var i = 0
        while i < u.count && u[i].value >= 0x30 && u[i].value <= 0x39 { i += 1 }
        if i < 1 || i > 3 { return s }
        var j = i
        while j < u.count && " .-_".unicodeScalars.contains(u[j]) { j += 1 }
        if j == i { return s }
        return String(String.UnicodeScalarView(u[j...]))
    }

    static func isMark(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// Java regex \s: [ \t\n\x0B\f\r].
    private static func isJavaSpace(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == "\u{0B}" || c == "\u{0C}" || c == "\r"
    }

    /// URLDecoder.decode(s, "UTF-8"): '+' is a space, %XX are UTF-8 bytes; nil for a broken % escape.
    static func urlDecode(_ s: String) -> String? {
        var out = ""
        var bytes: [UInt8] = []
        let u = Array(s.unicodeScalars)
        var i = 0
        func flush() {
            if !bytes.isEmpty { out += String(decoding: bytes, as: UTF8.self) }
            bytes = []
        }
        while i < u.count {
            let c = u[i]
            if c == "%" {
                guard i + 2 < u.count, let hi = hex(u[i + 1]), let lo = hex(u[i + 2]) else { return nil }
                bytes.append(UInt8(hi << 4 | lo))
                i += 3
                continue
            }
            flush()
            out.unicodeScalars.append(c == "+" ? " " : c)
            i += 1
        }
        flush()
        return out
    }

    private static func hex(_ c: Unicode.Scalar) -> Int? {
        switch c.value {
        case 0x30...0x39: return Int(c.value - 0x30)
        case 0x41...0x46: return Int(c.value - 0x41 + 10)
        case 0x61...0x66: return Int(c.value - 0x61 + 10)
        default: return nil
        }
    }
}
