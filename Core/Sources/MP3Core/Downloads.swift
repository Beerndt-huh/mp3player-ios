// The downloader's logic that needs neither yt-dlp nor iOS: DownloadService.java's job list, and what
// MainActivity's dl* methods and Downloader.java do with yt-dlp's answers (the info shown before a download, the
// requests for a playlist's songs, the tags and the file name of a finished download). The app's
// DownloadService.swift runs yt-dlp (python/app/mp3dl.py), converts, tags and reports through the bridge.
//
// Jobs and events (the page's `__dl`): {id, title, artist, state: queued|downloading|converting|tagging|done|error|
// cancelled, pct, message, file}. A request: {url, title, artist, album, albumArtist, track, disc, cover (image URL)}.
import Foundation

public enum Downloads {

    /// Most songs taken from one playlist link (Downloader.MAX_PLAYLIST).
    public static let MAX_PLAYLIST = 200

    /// MainActivity.linkIn: the first http(s) link in shared text (apps often share "Title https://…").
    public static func linkIn(_ text: String?) -> String? {
        guard let text, let r = text.range(of: "https?://[^ \\t\\n\\x{0B}\\f\\r]+", options: .regularExpression)
        else { return nil }
        return String(text[r])
    }

    /// A request's text field, read as org.json's optString ("" when missing).
    public static func field(_ req: [String: Any], _ key: String) -> String {
        Library.optString(req, key, "")
    }

    /// The tags DownloadService writes: the request's fields, trimmed (the cover comes separately).
    public static func tags(_ req: [String: Any]) -> Id3.Tags {
        var t = Id3.Tags()
        t.title = Id3.jtrim(Library.optString(req, "title", ""))
        t.artist = Id3.jtrim(Library.optString(req, "artist", ""))
        t.album = Id3.jtrim(Library.optString(req, "album", ""))
        t.albumArtist = Id3.jtrim(Library.optString(req, "albumArtist", ""))
        t.track = Library.optInt(req, "track", 0)
        t.disc = Library.optInt(req, "disc", 0)
        return t
    }

    /// "Artist - Title.mp3" ("Download" without a title), as DownloadService names a finished download.
    public static func fileName(_ t: Id3.Tags) -> String {
        Library.safeFileName((t.artist.isEmpty ? "" : t.artist + " - ") + (t.title.isEmpty ? "Download" : t.title))
            + ".mp3"
    }

    /// dlStartMany: the request for one chosen playlist entry {url, title, channel, thumb, album?, albumArtist?,
    /// track?, cover?}. Artist and title are guessed from the video title (no Deezer look-up per song). nil without
    /// a url (Java's getString throws there and the rest of the list is not queued).
    public static func request(fromPlaylistItem it: [String: Any]) -> [String: Any]? {
        guard let url = it["url"] as? String else { return nil }
        let g = SongMatcher.guess(Library.optString(it, "title", ""), Library.optString(it, "channel", ""), nil, nil)
        // album, albumArtist, track and cover are optional: the page sets them when the user asked for an album
        return ["url": url, "artist": g[0], "title": g[1].isEmpty ? Library.optString(it, "title", "") : g[1],
                "album": Library.optString(it, "album", ""), "albumArtist": Library.optString(it, "albumArtist", ""),
                "track": Library.optInt(it, "track", 0), "disc": 0,
                "cover": it["cover"] != nil ? Library.optString(it, "cover", "") : Library.optString(it, "thumb", "")]
    }

    /// Deezer matches for an artist / title / length (SongMatcher.lookup, blocking: call from a background queue).
    public typealias Lookup = (_ artist: String, _ title: String, _ durationSec: Int, _ max: Int) -> [[String: Any]]

    public static let lookup: Lookup = { artist, title, secs, max in
        TagFixer.wait { await SongMatcher.lookup(artist, title, secs, max, get: TagFixer.deezerGet) }
    }

    /// Albums on Deezer for a name (SongMatcher.albumSearch, blocking).
    public static func albumSearch(_ query: String, _ max: Int) -> [[String: Any]] {
        TagFixer.wait { await SongMatcher.albumSearch(query, max, get: TagFixer.deezerGet) }
    }

    /// Downloader.info: what the page needs to confirm a download. v is mp3dl.info's answer (the video's url, title,
    /// channel, duration, thumb, site and yt-dlp's artist / track / album); adds the guessed artist / title and the
    /// Deezer matches (best first).
    public static func info(_ v: [String: Any], lookup: Lookup = Downloads.lookup) -> [String: Any] {
        let title = Library.optString(v, "title", "")
        let channel = Library.optString(v, "channel", "")
        let dur = Library.optLong(v, "duration", 0)
        let g = SongMatcher.guess(title, channel, v["artist"] as? String, v["track"] as? String)
        let album = Library.optString(v, "album", "")
        let matches = lookup(g[0], g[1], dur, 4)
        Logs.i("info: \"\(title)\" → \(g[0]) / \(g[1]), \(matches.count) Deezer matches")
        return ["url": Library.optString(v, "url", ""), "title": title, "channel": channel, "duration": dur,
                "thumb": Library.optString(v, "thumb", ""), "site": Library.optString(v, "site", ""),
                "guess": ["artist": g[0], "title": g[1], "album": album == "null" ? "" : album],
                "matches": matches]
    }
}

/// DownloadService.java's jobs of this session, oldest first. Thread-safe: the bridge, the download worker and the
/// progress poller all use it.
public final class DownloadJobs: @unchecked Sendable {
    private let lock = NSLock()
    private var order: [String] = []
    /// Each job as Android keeps it: the public fields plus "req" (the request), "cancel" and "run" (the key of
    /// the current attempt for mp3dl's status / cancel: a retry must not see the last attempt's cancel).
    private var jobs: [String: [String: Any]] = [:]
    private var counter = 0
    private var runs = 0

    public init() {}

    /// Queues a request; returns its job id.
    public func enqueue(_ req: [String: Any]) -> String {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        let id = "dl\(Library.nowMs())_\(counter)"
        jobs[id] = ["id": id, "title": Downloads.field(req, "title"), "artist": Downloads.field(req, "artist"),
                    "state": "queued", "pct": 0, "req": req]
        order.append(id)
        return id
    }

    /// All jobs without the request details, oldest first.
    public func list() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { jobs[$0].map(Self.publicView) }
    }

    /// One job as the page sees it.
    public func view(_ id: String) -> [String: Any]? {
        lock.lock(); defer { lock.unlock() }
        return jobs[id].map(Self.publicView)
    }

    public func state(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return jobs[id]?["state"] as? String
    }

    /// Puts a failed or cancelled job back in the queue; false if there is nothing to retry.
    public func retry(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id], j["req"] != nil else { return false }
        let st = j["state"] as? String
        if st != "error" && st != "cancelled" { return false }
        j["cancel"] = nil
        j["file"] = nil
        Self.set(&j, "queued", 0, "")
        jobs[id] = j
        return true
    }

    /// Marks the job cancelled (a queued one at once). Returns the running attempt's key for mp3dl.cancel, if any.
    @discardableResult
    public func cancel(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id] else { return nil }
        j["cancel"] = true
        if j["state"] as? String == "queued" { Self.set(&j, "cancelled", 0, "") }
        jobs[id] = j
        return j["run"] as? String
    }

    public func isCancelled(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return jobs[id]?["cancel"] as? Bool ?? false
    }

    /// Starts a queued job: it becomes "downloading" and gets a new attempt key. nil when it is not queued any more
    /// (cancelled while waiting).
    public func begin(_ id: String) -> (req: [String: Any], run: String)? {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id], j["state"] as? String == "queued",
              let req = j["req"] as? [String: Any] else { return nil }
        runs += 1
        let run = "\(id).\(runs)"
        j["run"] = run
        Self.set(&j, "downloading", 0, "")
        jobs[id] = j
        return (req, run)
    }

    public func set(_ id: String, _ state: String, _ pct: Int, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id] else { return }
        Self.set(&j, state, pct, message)
        jobs[id] = j
    }

    /// Download progress, unless the job moved on meanwhile (the poller runs beside the worker).
    public func progress(_ id: String, _ pct: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id], j["state"] as? String == "downloading", j["pct"] as? Int != pct else { return false }
        j["pct"] = pct
        jobs[id] = j
        return true
    }

    /// The song is in the library as file.
    public func done(_ id: String, file: String) {
        lock.lock(); defer { lock.unlock() }
        guard var j = jobs[id] else { return }
        j["file"] = file
        Self.set(&j, "done", 100, "")
        jobs[id] = j
    }

    private static func set(_ j: inout [String: Any], _ state: String, _ pct: Int, _ message: String) {
        j["state"] = state
        j["pct"] = pct
        j["message"] = message
    }

    private static func publicView(_ j: [String: Any]) -> [String: Any] {
        var o = j
        o["req"] = nil
        o["run"] = nil
        return o
    }
}
