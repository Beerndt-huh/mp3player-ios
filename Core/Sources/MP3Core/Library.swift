// Port of Library.java.
// The imported MP3s (the app's music folder), their tags (cached on disk) and the playlists file. Shared by the UI
// bridge and the playback side (CarPlay browsing). Android's `Library.get(Context)` found everything under the app's
// files folder: the music in `<filesDir>/music`, the tag cache in `<filesDir>/tags.json` and the playlists in
// `<filesDir>/playlists.json`. Here the folders are passed in: `init(musicDir:stateDir:)` (state files keep the Java
// names and JSON formats), or `init(filesDir:)` for the Android layout. The app creates one instance.
// JSON values are `[String: Any]` / `[Any]` (org.json's JSONObject / JSONArray).
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public final class Library: @unchecked Sendable {

    public struct Track {
        /// The file name.
        public let id: String
        public let file: URL
        public let size: Int
        /// Milliseconds since 1970 (File.lastModified()); the page shows it as "added".
        public let modified: Int
        public var title = ""
        public var artist = ""
        public var album = ""
        public var albumArtist = ""
        public var trackNo = 0
        public var discNo = 0
        /// The file has an embedded picture.
        public var hasCover = false
        /// ReplayGain from the tags (dB), NaN when absent.
        public var rgTrack = Double.nan, rgAlbum = Double.nan
        /// Year (0 = unknown) and genre ("" = unknown) from the tags.
        public var year = 0
        public var genre = ""
        /// Average bitrate (kbit/s, 0 = unknown) and length (ms) from the audio frames.
        public var bitrate = 0
        public var ms = 0

        /// Size and time are read from the file (0 when it does not exist).
        public init(_ f: URL) {
            id = f.lastPathComponent
            file = f
            size = Library.length(f)
            modified = Library.lastModified(f)
        }

        public func displayTitle() -> String {
            if !title.isEmpty { return title }
            return Library.endsWithMp3(id) ? Library.dropMp3(id) : id
        }

        /// Groups tracks that share a cover: the album (with its album artist), else the track itself.
        public func albumKey() -> String {
            album.isEmpty ? "tr:" + id : Library.albumKeyOf(album, albumArtist)
        }
    }

    public struct Album {
        public var id: String
        public var name: String
        public var artist = ""
        public var tracks: [Track] = []
    }

    public struct Artist {
        public var id: String
        public var name: String
        public var tracks: [Track] = []
    }

    public static let UNKNOWN_ALBUM = "Unknown album"
    public static let VARIOUS = "Various artists"
    private static let TAG_VERSION = 6   // bump to force a re-read of all tags

    /// The file names Android uses in its files folder.
    public static let TAG_CACHE = "tags.json"
    public static let PLAYLISTS = "playlists.json"

    private static let fm = FileManager.default

    private let dir: URL
    private let cacheFile: URL
    private let playlistFile: URL
    /// Covers picked for playlists: `<id>.jpg` (not in any MP3). The same folder name in backups.
    public static let PLAYLIST_COVERS = "playlist-covers"
    private let playlistCoverDir: URL
    /// `synchronized` in Java; recursive because find() scans and rewrite() finds and scans.
    private let lock = NSRecursiveLock()
    private var tracksList: [Track] = []
    /// Read by peek() without the big lock (volatile in Java); this lock is only held to swap the map.
    private let byIdLock = NSLock()
    private var byIdMap: [String: Track] = [:]
    private var albumsCache: [Album]?    // built lazily, dropped on every change
    private var artistsCache: [Artist]?
    private var scanned = false

    /// musicDir: the folder with the MP3s (created if missing). stateDir: where tags.json and playlists.json live.
    public init(musicDir: URL, stateDir: URL) {
        dir = musicDir
        try? Library.fm.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try? Library.fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        cacheFile = stateDir.appendingPathComponent(Library.TAG_CACHE, isDirectory: false)
        playlistFile = stateDir.appendingPathComponent(Library.PLAYLISTS, isDirectory: false)
        playlistCoverDir = stateDir.appendingPathComponent(Library.PLAYLIST_COVERS, isDirectory: true)
    }

    /// The Android layout: `<filesDir>/music`, `<filesDir>/tags.json`, `<filesDir>/playlists.json`.
    public convenience init(filesDir: URL) {
        self.init(musicDir: filesDir.appendingPathComponent("music", isDirectory: true), stateDir: filesDir)
    }

    public func musicDir() -> URL {
        dir
    }

    /// A file name without characters Android / FAT storage reject.
    public static func safeFileName(_ name: String) -> String {
        var out = String.UnicodeScalarView()
        for c in name.unicodeScalars {
            let bad = c.value <= 0x1f || "\\/:*?\"<>|".unicodeScalars.contains(c)
            out.append(bad ? "_" : c)
        }
        let n = Id3.jtrim(String(out))
        return n.utf16.count > 150 ? Id3.jtrim(utf16Prefix(n, 150)) : n
    }

    /// The file name to store an import under, or nil if it is not an MP3 (by extension or MIME type).
    public static func mp3Name(_ name: String?, _ mime: String?) -> String? {
        if let name = name, endsWithMp3(name.lowercased()) { return name }
        if mime != "audio/mpeg" && mime != "audio/mp3" { return nil }
        var n = name ?? ""
        if Id3.jtrim(n).isEmpty { n = "Imported \(nowMs())" }
        return n + ".mp3"
    }

    /// name.mp3, or "name (2).mp3" … if that exists already.
    public func uniqueFile(_ safeName: String) -> URL {
        var f = dir.appendingPathComponent(safeName, isDirectory: false)
        if !Library.fm.fileExists(atPath: f.path) { return f }
        var base = safeName, ext = ""
        if let dot = safeName.lastIndex(of: "."), dot != safeName.startIndex {
            base = String(safeName[..<dot])
            ext = String(safeName[dot...])
        }
        var n = 2
        while true {
            f = dir.appendingPathComponent("\(base) (\(n))\(ext)", isDirectory: false)
            if !Library.fm.fileExists(atPath: f.path) { return f }
            n += 1
        }
    }

    public static func albumKeyOf(_ album: String, _ albumArtist: String) -> String {
        album.lowercased() + "\u{1}" + albumArtist.lowercased()
    }

    // ------------------------------------------------------------ tracks

    /// Re-reads the folder; tags are only parsed for new or changed files.
    @discardableResult
    public func scan() -> [Track] {
        lock.lock()
        defer { lock.unlock() }
        let t0 = Library.nowMs()
        var parsed = 0
        let cache = Library.readObject(cacheFile)
        var fresh: [String: Any] = [:]
        var out: [Track] = []
        let names = (try? Library.fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where Library.endsWithMp3(name.lowercased()) {
            let f = dir.appendingPathComponent(name, isDirectory: false)
            var t = Track(f)
            var e = cache[t.id] as? [String: Any]
            if e == nil || Library.optInt(e!, "v", 0) != Library.TAG_VERSION || Library.optLong(e!, "s", -1) != t.size
                || Library.optLong(e!, "m", -1) != t.modified {
                let g = Id3.read(f)
                parsed += 1
                var n: [String: Any] = [:]
                n["v"] = Library.TAG_VERSION
                n["s"] = t.size
                n["m"] = t.modified
                n["t"] = g.title
                n["a"] = g.artist
                n["al"] = g.album
                n["aa"] = g.albumArtist
                n["n"] = g.track
                n["d"] = g.disc
                n["c"] = g.hasCover
                if !g.rgTrack.isNaN { n["rt"] = g.rgTrack }
                if !g.rgAlbum.isNaN { n["ra"] = g.rgAlbum }
                if g.year > 0 { n["y"] = g.year }
                if !g.genre.isEmpty { n["g"] = g.genre }
                let mi = Mp3Info.read(f)
                if mi.bitrate > 0 {
                    n["br"] = mi.bitrate
                    n["ms"] = mi.ms
                }
                e = n
            }
            fresh[t.id] = e
            if let e = e {
                t.title = Library.optString(e, "t", "")
                t.artist = Library.optString(e, "a", "")
                t.album = Library.optString(e, "al", "")
                t.albumArtist = Library.optString(e, "aa", "")
                t.trackNo = Library.optInt(e, "n", 0)
                t.discNo = Library.optInt(e, "d", 0)
                t.hasCover = Library.optBoolean(e, "c", false)
                t.rgTrack = Library.optDouble(e, "rt", .nan)
                t.rgAlbum = Library.optDouble(e, "ra", .nan)
                t.year = Library.optInt(e, "y", 0)
                t.genre = Library.optString(e, "g", "")
                t.bitrate = Library.optInt(e, "br", 0)
                t.ms = Library.optLong(e, "ms", 0)
            }
            out.append(t)
        }
        out = Library.sorted(out) { Library.compareIgnoreCase($0.id, $1.id) }
        if parsed > 0 || fresh.count != cache.count {
            if let s = Library.jsonText(fresh) { Library.writeFile(cacheFile, s) }
            else { Logs.w("tag cache entry failed: not JSON") }
        }
        setTracks(out)
        scanned = true
        Logs.i("scan: \(out.count) tracks, \(parsed) tags parsed, \(Library.nowMs() - t0) ms")
        return out
    }

    private func setTracks(_ list: [Track]) {
        tracksList = list
        var m: [String: Track] = [:]
        for t in list { m[t.id] = t }
        byIdLock.lock()
        byIdMap = m                  // published complete: peek() reads it without the big lock
        byIdLock.unlock()
        albumsCache = nil
        artistsCache = nil
    }

    public func tracks() -> [Track] {
        lock.lock()
        defer { lock.unlock() }
        if !scanned { scan() }
        return tracksList
    }

    public func find(_ id: String) -> Track? {
        lock.lock()
        defer { lock.unlock() }
        if !scanned { scan() }
        return peek(id)
    }

    /// The song if the library has been read already, else nil; never waits for a scan (safe on the main thread).
    public func peek(_ id: String) -> Track? {
        byIdLock.lock()
        defer { byIdLock.unlock() }
        return byIdMap[id]
    }

    public func forget(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        setTracks(tracksList.filter { $0.id != id })
    }

    /// Rewrites the ID3 tags of a song (the audio is copied unchanged; the cover, lyrics, year, genre, comment and
    /// every frame the app does not know are kept). Returns nil on success, otherwise a message for the user.
    public func editTags(_ id: String, _ title: String?, _ artist: String?, _ album: String?, _ albumArtist: String?,
                         _ track: Int, _ disc: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rewrite(id, { g in
            g.title = title.map(Id3.jtrim) ?? ""
            g.artist = artist.map(Id3.jtrim) ?? ""
            g.album = album.map(Id3.jtrim) ?? ""
            g.albumArtist = albumArtist.map(Id3.jtrim) ?? ""
            g.track = max(0, track)
            g.disc = max(0, disc)
        })
    }

    /// The lyrics stored in a song's file ("" if none).
    public func lyrics(_ id: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let t = find(Library.fileName(id)) else { return "" }
        return Id3.readFull(t.file).lyrics
    }

    /// Stores lyrics (plain text, or lines with [mm:ss.xx] time stamps) in the file; "" removes them.
    public func saveLyrics(_ id: String, _ text: String?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rewrite(id, { g in g.lyrics = text.map(Id3.jtrim) ?? "" })
    }

    /// Changes several songs at once (multi-select): each entry is {id, title?, artist?, album?, albumArtist?,
    /// track?, disc?, year?, genre?}; only the keys that are present change. The library is re-read once at the end.
    /// Returns the number of songs saved and the problems ("file: message").
    public func editTagsMany(_ changes: [Any]) -> BatchResult {
        lock.lock()
        defer { lock.unlock() }
        var r = BatchResult()
        for item in changes {
            guard let c = item as? [String: Any] else { continue }
            let id = Library.optString(c, "id", "")
            if let err = rewrite(id, { g in Library.applyChange(&g, c) }, false) {
                r.errors.append(id + ": " + err)
            } else {
                r.saved += 1
            }
        }
        if r.saved > 0 { scan() }
        Logs.i("edit tags of \(r.saved) songs" + (r.errors.isEmpty ? "" : ", \(r.errors.count) failed"))
        return r
    }

    public struct BatchResult {
        public var saved = 0
        public var errors: [String] = []

        public init() {}

        /// {"saved": n, "errors": ["file: message", …]}
        public func json() -> String {
            Library.jsonText(["saved": saved, "errors": errors]) ?? "{}"
        }
    }

    /// Like `editTagsMany` for one song, optionally with a new cover (JPEG / PNG bytes).
    public func setTags(_ id: String, _ c: [String: Any], _ cover: [UInt8]?, _ rescan: Bool) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return rewrite(id, { g in
            Library.applyChange(&g, c)
            if let cover = cover { g.cover = cover }
        }, rescan)
    }

    /// Puts the picture (JPEG / PNG bytes) into every song as its front cover, or takes the cover out when cover is
    /// nil; the other tags stay. One rescan at the end. Songs that are gone or cannot be written count as errors.
    public func setCovers(_ ids: [String], _ cover: [UInt8]?) -> BatchResult {
        lock.lock()
        defer { lock.unlock() }
        var r = BatchResult()
        for id in ids {
            if let err = rewrite(id, { g in g.cover = cover }, false) {
                r.errors.append(id + ": " + err)
            } else {
                r.saved += 1
            }
        }
        if r.saved > 0 { scan() }
        Logs.i((cover == nil ? "cover removed from " : "cover set on ") + "\(r.saved) songs")
        return r
    }

    /// Sets the fields named in c (strings trimmed, numbers >= 0); absent keys keep their value.
    public static func applyChange(_ g: inout Id3.Tags, _ c: [String: Any]) {
        if c["title"] != nil { g.title = Id3.jtrim(optString(c, "title", "")) }
        if c["artist"] != nil { g.artist = Id3.jtrim(optString(c, "artist", "")) }
        if c["album"] != nil { g.album = Id3.jtrim(optString(c, "album", "")) }
        if c["albumArtist"] != nil { g.albumArtist = Id3.jtrim(optString(c, "albumArtist", "")) }
        if c["track"] != nil { g.track = max(0, optInt(c, "track", 0)) }
        if c["disc"] != nil { g.disc = max(0, optInt(c, "disc", 0)) }
        if c["year"] != nil { g.year = Id3.year(optString(c, "year", "")) }
        if c["genre"] != nil { g.genre = Id3.jtrim(optString(c, "genre", "")) }
        if c["rgTrack"] != nil { g.rgTrack = optDouble(c, "rgTrack", .nan) }
        if c["rgAlbum"] != nil { g.rgAlbum = optDouble(c, "rgAlbum", .nan) }
        if c["lyrics"] != nil { g.lyrics = Id3.jtrim(optString(c, "lyrics", "")) }
    }

    private func rewrite(_ id: String, _ change: (inout Id3.Tags) -> Void, _ rescan: Bool = true) -> String? {
        guard let t = find(Library.fileName(id)), Library.fm.fileExists(atPath: t.file.path) else {
            return "Song not found"
        }
        let f = t.file
        let tmp = dir.appendingPathComponent(t.id + ".tmp", isDirectory: false)
        do {
            var g = Id3.readFull(f)
            change(&g)
            let m = Library.lastModified(f)
            try Id3.retag(f, tmp, g)
            if !Library.renameTo(tmp, f) { throw Id3.IOError("could not replace the file") }
            // the tag cache is keyed by size + time: make sure the new file is re-read even if the size matches
            Library.setLastModified(f, m + 1000)
        } catch {
            try? Library.fm.removeItem(at: tmp)
            Logs.w("edit tags: " + id, error)
            return "Could not save the tags: " + Library.message(error)
        }
        if !rescan { return nil }
        scan()
        Logs.i("edit tags: " + id)
        return nil
    }

    /// Songs by genre, sorted by genre name without case (a TreeMap with CASE_INSENSITIVE_ORDER in Java):
    /// looking a genre up ignores case too.
    public struct Genres {
        public private(set) var entries: [(name: String, tracks: [Track])] = []

        /// The genre names in order.
        public var keys: [String] { entries.map { $0.name } }
        public var count: Int { entries.count }

        public subscript(name: String) -> [Track]? {
            get { index(name).map { entries[$0].tracks } }
        }

        func index(_ name: String) -> Int? {
            entries.firstIndex { Library.compareIgnoreCase($0.name, name) == 0 }
        }

        mutating func append(_ name: String, _ t: Track) {
            if let i = index(name) {
                entries[i].tracks.append(t)
                return
            }
            let at = entries.firstIndex { Library.compareIgnoreCase($0.name, name) > 0 } ?? entries.count
            entries.insert((name, [t]), at: at)
        }

        mutating func sortTracks(_ cmp: (Track, Track) -> Int) {
            for i in entries.indices { entries[i].tracks = Library.sorted(entries[i].tracks, cmp) }
        }
    }

    /// Songs by genre (name as first written, compared without case; "Rock; Pop" or "Rock/Pop" count for both),
    /// genres by name, songs by title. Songs without a genre are left out.
    public static func byGenre(_ input: [Track]) -> Genres {
        var names: [String: String] = [:]
        var groups = Genres()
        for t in input {
            var seen = Set<String>()
            for part in javaSplit(t.genre, { $0 == ";" || $0 == "/" }) {
                let g = Id3.jtrim(part)
                let key = g.lowercased()
                if g.isEmpty || !seen.insert(key).inserted { continue }
                if names[key] == nil { names[key] = g }
                groups.append(names[key]!, t)
            }
        }
        groups.sortTracks { compareIgnoreCase($0.displayTitle(), $1.displayTitle()) }
        return groups
    }

    public func genres() -> Genres {
        Library.byGenre(tracks())
    }

    /// Songs sorted by title, for the "Songs" list.
    public func songsByTitle() -> [Track] {
        Library.byTitle(tracks())
    }

    // ------------------------------------------------------------ albums

    /// Albums by name ("Unknown album" last), tracks in disc / track order.
    public func albums() -> [Album] {
        lock.lock()
        defer { lock.unlock() }
        if !scanned { scan() }
        if let a = albumsCache { return a }
        var order: [String] = []
        var map: [String: Album] = [:]
        var mains: [String: [String]] = [:]
        var albumArtists: [String: String] = [:]
        for t in tracksList {
            let key = Library.albumKeyOf(t.album, t.albumArtist)
            if map[key] == nil {
                map[key] = Album(id: "a" + Library.hashHex(key), name: t.album.isEmpty ? Library.UNKNOWN_ALBUM : t.album)
                order.append(key)
                mains[key] = []
                albumArtists[key] = t.albumArtist
            }
            map[key]!.tracks.append(t)
            if let first = Library.splitArtists(t.artist).first, !mains[key]!.contains(first) {
                mains[key]!.append(first)
            }
        }
        var out: [Album] = []
        for key in order {
            var a = map[key]!
            a.artist = Library.albumArtist(albumArtists[key], mains[key]!)
            a.tracks = Library.sorted(a.tracks, Library.albumOrder)
            out.append(a)
        }
        out = Library.sorted(out) { a, b in
            let ua = a.name == Library.UNKNOWN_ALBUM, ub = b.name == Library.UNKNOWN_ALBUM
            if ua != ub { return ua ? 1 : -1 }
            return Library.compareIgnoreCase(a.name, b.name)
        }
        albumsCache = out
        return out
    }

    /// The album artist tag if there is one; otherwise the main artist when all tracks share it
    /// ("A" and "A feat. B" are both by A), else "Various artists". mainArtists: distinct names in order.
    public static func albumArtist(_ tag: String?, _ mainArtists: [String]) -> String {
        if let tag = tag, !tag.isEmpty { return tag }
        var lower = Set<String>()
        for n in mainArtists { lower.insert(n.lowercased()) }
        if lower.isEmpty { return "" }
        return lower.count == 1 ? mainArtists[0] : VARIOUS
    }

    public static func albumOrder(_ x: Track, _ y: Track) -> Int {
        if x.discNo != y.discNo { return x.discNo < y.discNo ? -1 : 1 }
        let nx = x.trackNo == 0 ? 9999 : x.trackNo
        let ny = y.trackNo == 0 ? 9999 : y.trackNo
        if nx != ny { return nx < ny ? -1 : 1 }
        return compareIgnoreCase(x.id, y.id)
    }

    public func album(_ albumId: String) -> Album? {
        albums().first { $0.id == albumId }
    }

    /// The album a track belongs to.
    public func albumOf(_ t: Track) -> Album? {
        album("a" + Library.hashHex(Library.albumKeyOf(t.album, t.albumArtist)))
    }

    // ------------------------------------------------------------ artists

    /// Artists from the tags ("A feat. B" counts for both), sorted by name.
    public func artists() -> [Artist] {
        lock.lock()
        defer { lock.unlock() }
        if !scanned { scan() }
        if let a = artistsCache { return a }
        var order: [String] = []
        var map: [String: Artist] = [:]
        for t in tracksList {
            for n in Library.splitArtists(t.artist) {
                let key = n.lowercased()
                if map[key] == nil {
                    map[key] = Artist(id: "r" + Library.hashHex(key), name: n)
                    order.append(key)
                }
                map[key]!.tracks.append(t)
            }
        }
        let out = Library.sorted(order.map { map[$0]! }) { Library.compareIgnoreCase($0.name, $1.name) }
        artistsCache = out
        return out
    }

    public func artist(_ artistId: String) -> Artist? {
        artists().first { $0.id == artistId }
    }

    // ------------------------------------------------------------ search (voice commands, car search)

    /// What a search found: kind is "artist", "title", "album", "any" (everything) or "none".
    public struct SearchResult {
        public let kind: String
        public let tracks: [Track]
    }

    /// True if the words of `part` appear in `whole` as whole words ("neon hearts" in "the neon hearts band").
    private static func containsWords(_ whole: String, _ part: String) -> Bool {
        !part.isEmpty && indexOf(" " + whole + " ", " " + part + " ") >= 0
    }

    private static func hasArtist(_ t: Track, _ normName: String, _ exact: Bool) -> Bool {
        for n in splitArtists(t.artist) {
            let x = SongMatcher.norm(n)
            if exact ? x == normName : containsWords(x, normName) { return true }
        }
        return false
    }

    private static func byTitle(_ l: [Track]) -> [Track] {
        sorted(l) { compareIgnoreCase($0.displayTitle(), $1.displayTitle()) }
    }

    /// Finds songs for a spoken or typed query: an artist ("Neon Hearts"), a song ("Pulse"), an album,
    /// "song by artist", or a few words of any of them. Voice search may also pass the parts it recognised
    /// (artist / album / title); those narrow the search first. Names are compared without case, accents,
    /// punctuation and a leading "the". An empty query matches everything.
    public func search(_ query: String?, _ artistHint: String?, _ albumHint: String?, _ titleHint: String?)
        -> SearchResult {
        lock.lock()
        defer { lock.unlock() }
        if !scanned { scan() }
        let tracks = tracksList
        let q = SongMatcher.norm(query)
        let ha = SongMatcher.norm(artistHint), hb = SongMatcher.norm(albumHint), ht = SongMatcher.norm(titleHint)

        if !ha.isEmpty || !hb.isEmpty || !ht.isEmpty {
            var l: [Track] = []
            for t in tracks {
                if !ht.isEmpty && !Library.containsWords(SongMatcher.norm(t.displayTitle()), ht) { continue }
                if !ha.isEmpty && !Library.hasArtist(t, ha, false) { continue }
                if !hb.isEmpty && !Library.containsWords(SongMatcher.norm(t.album), hb) { continue }
                l.append(t)
            }
            if !l.isEmpty {
                if ht.isEmpty && !hb.isEmpty { l = Library.sorted(l, Library.albumOrder) } else { l = Library.byTitle(l) }
                return SearchResult(kind: !ht.isEmpty ? "title" : !hb.isEmpty ? "album" : "artist", tracks: l)
            }
        }
        if q.isEmpty { return SearchResult(kind: "any", tracks: Library.byTitle(tracks)) }

        // exact artist, exact title, exact album
        var l = tracks.filter { Library.hasArtist($0, q, true) }
        if !l.isEmpty { return SearchResult(kind: "artist", tracks: Library.byTitle(l)) }
        l = tracks.filter { SongMatcher.norm($0.displayTitle()) == q }
        if !l.isEmpty { return SearchResult(kind: "title", tracks: Library.byTitle(l)) }
        l = tracks.filter { SongMatcher.norm($0.album) == q }
        if !l.isEmpty { return SearchResult(kind: "album", tracks: Library.sorted(l, Library.albumOrder)) }

        // "<song> by <artist>"
        let qu = Array(q.utf16)
        let by = Library.indexOf(q, " by ")
        if by > 0 {
            let what = String(decoding: qu[..<by], as: UTF16.self)
            let who = String(decoding: qu[(by + 4)...], as: UTF16.self)
            l = tracks.filter { t in
                Library.hasArtist(t, who, false)
                    && (Library.containsWords(SongMatcher.norm(t.displayTitle()), what)
                        || Library.containsWords(SongMatcher.norm(t.album), what))
            }
            if !l.isEmpty { return SearchResult(kind: "title", tracks: Library.byTitle(l)) }
        }

        // the query is part of an artist, title or album name
        l = tracks.filter { Library.hasArtist($0, q, false) }
        if !l.isEmpty { return SearchResult(kind: "artist", tracks: Library.byTitle(l)) }
        l = tracks.filter { Library.containsWords(SongMatcher.norm($0.displayTitle()), q) }
        if !l.isEmpty { return SearchResult(kind: "title", tracks: Library.byTitle(l)) }
        l = tracks.filter { Library.containsWords(SongMatcher.norm($0.album), q) }
        if !l.isEmpty { return SearchResult(kind: "album", tracks: Library.sorted(l, Library.albumOrder)) }

        // every word somewhere in title / artist / album
        let words = Library.javaSplit(q.replacingOccurrences(of: " by ", with: " "), { $0 == " " })
        l = tracks.filter { t in
            let hay = SongMatcher.norm(t.displayTitle()) + " " + SongMatcher.norm(t.artist) + " "
                + SongMatcher.norm(t.album)
            return words.allSatisfy { $0.isEmpty || Library.indexOf(hay, $0) >= 0 }
        }
        if !l.isEmpty { return SearchResult(kind: "any", tracks: Library.byTitle(l)) }
        return SearchResult(kind: "none", tracks: [])
    }

    // ------------------------------------------------------------ playlists

    /// JSON array: [{"id":..,"name":..,"items":[fileName,..]}]
    public func playlistsJson() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let s = Library.readText(playlistFile), !Id3.jtrim(s).isEmpty else { return "[]" }
        return s
    }

    /// Stores the playlists (the text as given); text that is not a JSON array is rejected and the old file kept.
    public func savePlaylists(_ json: String) {
        lock.lock()
        defer { lock.unlock() }
        do {
            let all = try Library.parseArray(json)     // validate
            Library.writeFile(playlistFile, json)
            dropUnusedPlaylistCovers(all)
        } catch {
            Logs.w("rejected invalid playlists JSON", error)
        }
    }

    /// The cover file of a playlist (it may not exist), or nil for an id that is not a plain name.
    public func playlistCover(_ id: String) -> URL? {
        // [A-Za-z0-9_-]{1,64}, as on Android
        let ok = !id.isEmpty && id.utf8.count <= 64 && id.utf8.allSatisfy { c in
            (97...122).contains(c) || (65...90).contains(c) || (48...57).contains(c) || c == 95 || c == 45
        }
        return ok ? playlistCoverDir.appendingPathComponent(id + ".jpg", isDirectory: false) : nil
    }

    /// Stores a playlist's cover (a JPEG), or deletes it when jpg is nil. False if it could not be written.
    @discardableResult
    public func setPlaylistCover(_ id: String, _ jpg: Data?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let f = playlistCover(id) else { return false }
        guard let jpg else {
            if !Library.fm.fileExists(atPath: f.path) { return true }
            return (try? Library.fm.removeItem(at: f)) != nil
        }
        do {
            try Library.fm.createDirectory(at: playlistCoverDir, withIntermediateDirectories: true)
            try jpg.write(to: f, options: .atomic)
            return true
        } catch {
            Logs.w("playlist cover \(id)", error)
            return false
        }
    }

    /// Covers of playlists that are no longer in the list are deleted.
    private func dropUnusedPlaylistCovers(_ all: [Any]) {
        guard let names = try? Library.fm.contentsOfDirectory(atPath: playlistCoverDir.path) else { return }
        var keep = Set<String>()
        for case let p as [String: Any] in all { keep.insert(Library.optString(p, "id", "") + ".jpg") }
        for n in names where !keep.contains(n) {
            try? Library.fm.removeItem(at: playlistCoverDir.appendingPathComponent(n, isDirectory: false))
        }
    }

    /// Adds a playlist (from a playlist file); returns its id.
    @discardableResult
    public func addPlaylist(_ name: String, _ ids: [String]) -> String? {
        lock.lock()
        defer { lock.unlock() }
        var all = playlists()
        let id = "p" + String(Library.nowMs(), radix: 36) + String(Int.random(in: 0..<46656), radix: 36)
        all.append(["id": id, "name": name, "items": ids])
        guard let s = Library.jsonText(all) else {
            Logs.w("add playlist: not JSON")
            return nil
        }
        savePlaylists(s)
        return id
    }

    /// Playlist name from a playlist file name ("Road trip.m3u8" → "Road trip").
    public static func playlistName(_ fileName: String?) -> String {
        var n = fileName ?? ""
        if isAsciiSuffix(n, ".m3u8") { n = dropScalars(n, 5) } else if isAsciiSuffix(n, ".m3u") { n = dropScalars(n, 4) }
        n = Id3.jtrim(n)
        return n.isEmpty ? "Imported playlist" : n
    }

    /// The playlists as parsed JSON ([] when the file is unreadable).
    public func playlists() -> [Any] {
        do {
            return try Library.parseArray(playlistsJson())
        } catch {
            Logs.w("playlists.json is corrupt", error)
            return []
        }
    }

    public func playlistTracks(_ playlistId: String) -> [Track] {
        var out: [Track] = []
        for item in playlists() {
            guard let p = item as? [String: Any], Library.optString(p, "id", "") == playlistId else { continue }
            guard let items = p["items"] as? [Any] else { break }
            for x in items {
                if let t = find(Library.jsonString(x) ?? "") { out.append(t) }
            }
            break
        }
        return out
    }

    // ------------------------------------------------------------ files

    private static func readObject(_ f: URL) -> [String: Any] {
        guard let s = readText(f) else { return [:] }
        do {
            guard let o = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else {
                throw Id3.IOError("not a JSON object")
            }
            return o
        } catch {
            Logs.w("unreadable " + f.lastPathComponent, error)
            return [:]
        }
    }

    private static func readText(_ f: URL) -> String? {
        if !fm.fileExists(atPath: f.path) { return nil }
        do {
            return String(decoding: try Data(contentsOf: f), as: UTF8.self)
        } catch {
            Logs.w("read failed: " + f.lastPathComponent, error)
            return nil
        }
    }

    /// Writes through a temporary file, so a crash never leaves half a file.
    private static func writeFile(_ f: URL, _ s: String) {
        do {
            try Data(s.utf8).write(to: f, options: .atomic)
        } catch {
            Logs.w("write failed: " + f.lastPathComponent, error)
        }
    }

    static func parseArray(_ s: String) throws -> [Any] {
        guard let a = try JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) as? [Any]
        else { throw Id3.IOError("not a JSON array") }
        return a
    }

    /// JSONObject / JSONArray.toString(); nil for values JSON cannot hold.
    static func jsonText(_ v: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.withoutEscapingSlashes]) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    static func length(_ f: URL) -> Int {
        ((try? fm.attributesOfItem(atPath: f.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Milliseconds since 1970, 0 when unknown (File.lastModified()).
    static func lastModified(_ f: URL) -> Int {
        guard let d = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date else { return 0 }
        return Int((d.timeIntervalSince1970 * 1000).rounded(.down))
    }

    @discardableResult
    static func setLastModified(_ f: URL, _ ms: Int) -> Bool {
        (try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(ms) / 1000)],
                               ofItemAtPath: f.path)) != nil
    }

    /// File.renameTo: rename(2), which replaces an existing destination atomically. (FileManager.replaceItemAt is
    /// not reliable in swift-corelibs-foundation on Linux: it failed there and lost the original.)
    private static func renameTo(_ from: URL, _ to: URL) -> Bool {
        from.withUnsafeFileSystemRepresentation { a in
            to.withUnsafeFileSystemRepresentation { b in
                guard let a = a, let b = b else { return false }
                return rename(a, b) == 0
            }
        }
    }

    static func nowMs() -> Int {
        Int((Date().timeIntervalSince1970 * 1000).rounded(.down))
    }

    private static func message(_ e: Error) -> String {
        if let e = e as? Id3.IOError { return e.description }
        return e.localizedDescription
    }

    /// new File(path).getName(): the part after the last '/'.
    static func fileName(_ path: String) -> String {
        var p = Substring(path)
        while p.count > 1 && p.hasSuffix("/") { p = p.dropLast() }
        if let slash = p.lastIndex(of: "/") { return String(p[p.index(after: slash)...]) }
        return String(p)
    }

    // ------------------------------------------------------------ Java string semantics

    /// s.toLowerCase().endsWith(".mp3") on an already lower-cased (or any) string: the last four scalars.
    static func endsWithMp3(_ s: String) -> Bool {
        isAsciiSuffix(s, ".mp3")
    }

    /// The name without its last four characters (".mp3").
    static func dropMp3(_ s: String) -> String {
        dropScalars(s, 4)
    }

    /// The last scalars of s are suffix, ASCII letters compared without case.
    static func isAsciiSuffix(_ s: String, _ suffix: String) -> Bool {
        let a = Array(s.unicodeScalars.suffix(suffix.unicodeScalars.count)), b = Array(suffix.unicodeScalars)
        if a.count != b.count { return false }
        for (x, y) in zip(a, b) where asciiLower(x.value) != asciiLower(y.value) { return false }
        return true
    }

    private static func asciiLower(_ v: UInt32) -> UInt32 {
        v >= 0x41 && v <= 0x5A ? v + 32 : v
    }

    static func dropScalars(_ s: String, _ n: Int) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.dropLast(n)))
    }

    /// s.substring(0, n) in UTF-16 units; a surrogate pair cut in half is dropped whole.
    private static func utf16Prefix(_ s: String, _ n: Int) -> String {
        var u = Array(s.utf16.prefix(n))
        if let last = u.last, UTF16.isLeadSurrogate(last) { u.removeLast() }
        return String(decoding: u, as: UTF16.self)
    }

    /// String.indexOf in UTF-16 units, -1 when absent.
    static func indexOf(_ s: String, _ sub: String) -> Int {
        let a = Array(s.utf16), b = Array(sub.utf16)
        if b.isEmpty { return 0 }
        if b.count > a.count { return -1 }
        outer: for i in 0...(a.count - b.count) {
            for j in 0..<b.count where a[i + j] != b[j] { continue outer }
            return i
        }
        return -1
    }

    /// String.split on single characters: trailing empty parts dropped (an empty string gives [""]).
    static func javaSplit(_ s: String, _ isSep: (Unicode.Scalar) -> Bool) -> [String] {
        var parts: [String] = []
        var cur = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            if isSep(c) {
                parts.append(String(cur))
                cur = String.UnicodeScalarView()
            } else {
                cur.append(c)
            }
        }
        parts.append(String(cur))
        if parts.count == 1 { return parts }
        while let last = parts.last, last.isEmpty { parts.removeLast() }
        return parts
    }

    /// String.compareToIgnoreCase (also String.CASE_INSENSITIVE_ORDER): char by char, upper then lower case.
    public static func compareIgnoreCase(_ a: String, _ b: String) -> Int {
        var i1 = a.utf16.makeIterator(), i2 = b.utf16.makeIterator()
        while true {
            let x = i1.next(), y = i2.next()
            guard var c1 = x, var c2 = y else {
                if x == nil && y == nil { return 0 }
                return x == nil ? -1 : 1
            }
            if c1 == c2 { continue }
            c1 = upper(c1)
            c2 = upper(c2)
            if c1 == c2 { continue }
            c1 = lower(c1)
            c2 = lower(c2)
            if c1 != c2 { return Int(c1) - Int(c2) }
        }
    }

    /// Character.toUpperCase(char): the simple (one character) mapping.
    private static func upper(_ c: UInt16) -> UInt16 {
        if c < 0x80 { return c >= 0x61 && c <= 0x7A ? c - 32 : c }
        guard let s = Unicode.Scalar(c) else { return c }
        return single(s.properties.uppercaseMapping) ?? c
    }

    private static func lower(_ c: UInt16) -> UInt16 {
        if c < 0x80 { return c >= 0x41 && c <= 0x5A ? c + 32 : c }
        guard let s = Unicode.Scalar(c) else { return c }
        return single(s.properties.lowercaseMapping) ?? c
    }

    private static func single(_ m: String) -> UInt16? {
        let u = Array(m.utf16)
        return u.count == 1 ? u[0] : nil
    }

    /// Collections.sort with a comparator: stable.
    static func sorted<T>(_ l: [T], _ cmp: (T, T) -> Int) -> [T] {
        l.enumerated().sorted { a, b in
            let c = cmp(a.element, b.element)
            return c != 0 ? c < 0 : a.offset < b.offset
        }.map { $0.element }
    }

    /// Integer.toHexString(s.hashCode()).
    static func hashHex(_ s: String) -> String {
        var h: Int32 = 0
        for c in s.utf16 { h = h &* 31 &+ Int32(c) }
        return String(UInt32(bitPattern: h), radix: 16)
    }

    /// ArtistStats.split: "A feat. B", "A ft B", "A featuring B", "A; B" and "A / B" name several artists.
    /// (A copy of ArtistStats.split, which is not ported yet: switch to it once it is.)
    static func splitArtists(_ s: String?) -> [String] {
        guard let s = s else { return [] }
        let ns = NSString(string: s)
        var out: [String] = []
        var start = 0
        for m in artistSplit.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: start, length: m.range.location - start)))
            start = m.range.location + m.range.length
        }
        out.append(ns.substring(from: start))
        return out.map(Id3.jtrim).filter { !$0.isEmpty }
    }

    // Java's \s is ASCII whitespace only; (?i) without UNICODE_CASE is ASCII-only case folding
    private static let ws = "[ \\t\\n\\x{0B}\\f\\r]"
    private static let artistSplit = try! NSRegularExpression(
        pattern: ";|\(ws)+/\(ws)+|\(ws)+(?:[fF][eE][aA][tT]\\.?|[fF][tT]\\.?|[fF][eE][aA][tT][uU][rR][iI][nN][gG])\(ws)+")

    // ------------------------------------------------------------ org.json (Android) semantics

    /// JSONObject.optString: strings as they are, JSON null as "null", numbers / booleans as text.
    static func jsonString(_ v: Any?) -> String? {
        switch v {
        case .none: return nil
        case let s as String: return s
        case is NSNull: return "null"
        case let x?: return "\(x)"
        }
    }

    static func optString(_ o: [String: Any], _ key: String, _ fallback: String) -> String {
        jsonString(o[key]) ?? fallback
    }

    /// JSONObject.optLong / optInt: numbers (doubles cut off), numeric strings, else the fallback.
    static func optLong(_ o: [String: Any], _ key: String, _ fallback: Int) -> Int {
        switch o[key] {
        case let i as Int: return i
        case let d as Double: return javaLong(d)
        case let n as NSNumber: return javaLong(n.doubleValue)
        case let s as String: return Double(Id3.jtrim(s)).map(javaLong) ?? fallback
        default: return fallback
        }
    }

    static func optInt(_ o: [String: Any], _ key: String, _ fallback: Int) -> Int {
        optLong(o, key, fallback)
    }

    static func optDouble(_ o: [String: Any], _ key: String, _ fallback: Double) -> Double {
        switch o[key] {
        case let i as Int: return Double(i)
        case let d as Double: return d
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(Id3.jtrim(s)) ?? fallback
        default: return fallback
        }
    }

    static func optBoolean(_ o: [String: Any], _ key: String, _ fallback: Bool) -> Bool {
        switch o[key] {
        case let b as Bool: return b
        case let s as String where s.lowercased() == "true": return true
        case let s as String where s.lowercased() == "false": return false
        default: return fallback
        }
    }

    /// Java's (long) cast of a double: NaN is 0, out of range clamps.
    private static func javaLong(_ d: Double) -> Int {
        if d.isNaN { return 0 }
        if d >= 9.223372036854775807e18 { return Int.max }
        if d <= -9.223372036854775808e18 { return Int.min }
        return Int(d)
    }
}
