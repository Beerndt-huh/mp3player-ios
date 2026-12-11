// Port of TagFixer.java.
// Finds covers and tags for songs that lack them, on Deezer (SongMatcher's lookup): one song at a time with a choice
// of matches, or many songs at once, where only confident matches are used and only empty fields are filled in (a
// song's own title, artist and album are never replaced). Covers are written into the MP3 with the tags
// (Library.setTags → Id3).
//
// Synchronous like the Java code: call from a background queue. SongMatcher.lookup is async (its HTTP GET is passed
// in); `wait` runs it and blocks the calling thread, while the requests themselves run on GCD threads, so the
// Swift concurrency pool is never blocked.
import Foundation

public enum TagFixer {

    /// A match at least this good is used without asking (see SongMatcher.score: 6+ is confident).
    public static let AUTO_SCORE = 6.0
    public static let COVER_SIZE = 800
    /// Stay well inside Deezer's request limit.
    public static let PAUSE_MS = 250

    /// Covers.squareJpeg: centre-crops a picture to a square JPEG no larger than size, nil if undecodable. Set by
    /// the app (it needs UIKit); without it a downloaded picture is used as it is.
    nonisolated(unsafe) public static var squareJpeg: ((_ image: [UInt8], _ size: Int) -> [UInt8]?)?

    /// Artist and title to search for: the tags, else guessed from the file name ("Artist - Title.mp3").
    public static func query(_ t: Library.Track) -> [String] {
        if !t.artist.isEmpty && !t.title.isEmpty { return [t.artist, t.title] }
        var stem = replaceAll(mp3Suffix, t.id, "")
        stem = replaceAll(leadingNumber, stem, "").replacingOccurrences(of: "_", with: " ")
        let g = SongMatcher.guess(stem, "", nil, nil)
        let artist = !t.artist.isEmpty ? t.artist : g[0]
        let title = !t.title.isEmpty ? t.title : (g[1].isEmpty ? stem : g[1])
        return [artist, title]
    }

    /// The song's length in seconds (helps to pick the right version), 0 if unknown. Android asks the media
    /// framework; here the library already measured it from the audio frames.
    public static func seconds(_ t: Library.Track) -> Int {
        max(0, t.ms) / 1000
    }

    /// Matches for one song: {id, query:{artist, title}, matches:[{title, artist, album, albumArtist, track, disc,
    /// cover, coverSmall, score}]}.
    public static func lookup(_ t: Library.Track) -> [String: Any] {
        let q = query(t), secs = seconds(t)
        let m = wait { await SongMatcher.lookup(q[0], q[1], secs, 6, get: deezerGet) }
        return ["id": t.id, "query": ["artist": q[0], "title": q[1]], "matches": m]
    }

    private static func sameAlbum(_ a: String, _ b: String) -> Bool {
        let x = SongMatcher.norm(a), y = SongMatcher.norm(b)
        return !x.isEmpty && (x == y || x.hasPrefix(y + " ") || y.hasPrefix(x + " "))
    }

    /// The fields a match may fill in for a song: only empty ones. Track and disc numbers and the cover are only
    /// taken when the album is the match's album (or the song had none and gets the match's), because they belong
    /// to that album. Returns {title?, artist?, album?, albumArtist?, track?, disc?, cover? (image URL)}.
    public static func missingFields(_ t: Library.Track, _ match: [String: Any]) -> [String: Any] {
        var c: [String: Any] = [:]
        let mTitle = Library.optString(match, "title", ""), mArtist = Library.optString(match, "artist", "")
        if t.title.isEmpty && !mTitle.isEmpty { c["title"] = mTitle }
        if t.artist.isEmpty && !mArtist.isEmpty { c["artist"] = mArtist }
        let mAlbum = Library.optString(match, "album", "")
        let albumFits: Bool
        if t.album.isEmpty && !mAlbum.isEmpty {
            c["album"] = mAlbum
            albumFits = true
        } else {
            albumFits = sameAlbum(t.album, mAlbum)
        }
        if albumFits {
            let aa = Library.optString(match, "albumArtist", mArtist)
            if t.albumArtist.isEmpty && !aa.isEmpty && c["album"] != nil { c["albumArtist"] = aa }
            if t.trackNo == 0 && Library.optInt(match, "track", 0) > 0 { c["track"] = Library.optInt(match, "track", 0) }
            if t.discNo == 0 && Library.optInt(match, "disc", 0) > 0 { c["disc"] = Library.optInt(match, "disc", 0) }
            let cover = Library.optString(match, "cover", "")
            if !t.hasCover && !cover.isEmpty { c["cover"] = cover }
        }
        return c
    }

    /// Downloads an image and makes it a square JPEG for the tag; nil on failure.
    public static func fetchCover(_ url: String?) -> [UInt8]? {
        guard let url, url.hasPrefix("https://"), !Net.offline else { return nil }
        do {
            let r = try Net.get(url)
            if r.status >= 400 { throw Net.HTTPError(status: r.status, text: "") }
            let img = [UInt8](r.body.prefix(8 << 20))
            if img.isEmpty { return nil }
            guard let square = squareJpeg else { return img }
            return square(img, COVER_SIZE)
        } catch {
            Logs.w("cover download failed: " + url, error)
            return nil
        }
    }

    /// Writes the chosen tags (the keys present in c; "cover" is an image URL, "" keeps the current cover).
    /// Returns nil on success, else a message.
    public static func apply(_ lib: Library, _ id: String, _ c: [String: Any], _ rescan: Bool) -> String? {
        var cover: [UInt8]?
        let url = Library.optString(c, "cover", "")
        if !url.isEmpty {
            cover = fetchCover(url)
            if cover == nil { return "Could not download the cover" }
        }
        return lib.setTags(id, c, cover, rescan)
    }

    /// Looks up many songs, filling in what is missing from confident matches. Returns
    /// {checked, fixed, covers, notFound, failed, cancelled}. progress(done, total, name) comes before each song.
    public static func fillMissing(_ lib: Library, _ ids: [String], _ progress: ((Int, Int, String) -> Void)?,
                                   _ cancelled: () -> Bool, pauseMs: Int = PAUSE_MS) -> [String: Any] {
        var fixed = 0, covers = 0, notFound = 0, failed = 0, checked = 0
        var i = 0
        while i < ids.count && !cancelled() {
            defer { i += 1 }
            guard let t = lib.find(ids[i]) else { continue }
            progress?(i + 1, ids.count, t.displayTitle())
            checked += 1
            let q = query(t), secs = seconds(t)
            let m = wait { await SongMatcher.lookup(q[0], q[1], secs, 1, get: deezerGet) }
            if m.isEmpty || Library.optDouble(m[0], "score", .nan) < AUTO_SCORE {
                notFound += 1
            } else {
                let c = missingFields(t, m[0])
                if !c.isEmpty {
                    if let err = apply(lib, t.id, c, false) {
                        failed += 1
                        Logs.w("fill missing: " + t.id + ": " + err)
                    } else {
                        fixed += 1
                        if c["cover"] != nil { covers += 1 }
                    }
                }
            }
            if pauseMs > 0 { Thread.sleep(forTimeInterval: Double(pauseMs) / 1000) }
        }
        if fixed > 0 { lib.scan() }
        Logs.i("fill missing: \(checked) checked, \(fixed) fixed (\(covers) covers), \(notFound) not found")
        return ["checked": checked, "fixed": fixed, "covers": covers, "notFound": notFound, "failed": failed,
                "cancelled": cancelled()]
    }

    // ------------------------------------------------------------ Deezer requests

    /// ReleaseChecker.get: the body of a GET that asks for JSON; throws for any status but 200.
    static func httpGet(_ url: String) throws -> String {
        let r = try Net.get(url, headers: ["Accept": "application/json"])
        if r.status != 200 { throw Net.HTTPError(status: r.status, text: r.text) }
        return r.text
    }

    /// SongMatcher's GET: the blocking request on a GCD thread, not on the concurrency pool.
    static let deezerGet: SongMatcher.Get = { url in
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(with: Result { try httpGet(url) }) }
        }
    }

    private final class Box: @unchecked Sendable { var value: Any? }

    /// Runs async work and waits for its result (call from a background queue, never from the main thread).
    static func wait<T>(_ work: @escaping () async -> T) -> T {
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            box.value = await work()
            done.signal()
        }
        done.wait()
        return box.value as! T
    }

    // ------------------------------------------------------------ Java regexes

    private static let mp3Suffix = try! NSRegularExpression(pattern: "\\.mp3$", options: [.caseInsensitive])
    /// ^\d{1,3}[ ._-]+ (Java's \d is ASCII only)
    private static let leadingNumber = try! NSRegularExpression(pattern: "^[0-9]{1,3}[ ._-]+")

    private static func replaceAll(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length),
                                    withTemplate: with)
    }
}
