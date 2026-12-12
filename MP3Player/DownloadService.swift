// The downloader behind the page's download dialog (BRIDGE.md, "Downloads"): MainActivity's dl* methods,
// Downloader.java and DownloadService.java. Search, video info and playlists come from yt-dlp in the embedded
// Python (YouTubeDL, python/app/mp3dl.py), the Deezer matches and album search from SongMatcher. Answers go to the
// page as window.__dl({type: results|info|playlist|albums|updated|error, …}), job progress as
// window.__dl({id, title, artist, state, pct, message, file}), exactly as on Android.
//
// A job, one after another as Android's single worker: yt-dlp downloads the audio as it is (AAC in .m4a, polled for
// progress), the app converts it to MP3 (Mp3Encoder, LAME: iOS has no ffmpeg), writes the tags and the cover, and
// moves the file into the library ("Artist - Title.mp3"), which is scanned before "done"; the page then reloads
// the library itself.
//
// iOS differences: there is no foreground service. Each job asks for background time
// (UIApplication.beginBackgroundTask), so a download keeps going for a while after switching apps, but iOS may still
// stop it (after about half a minute); it then fails and can be retried. yt-dlp comes with the app and is updated
// with it, so dlUpdate only says which version is there.
import Foundation
import UIKit
import MP3Core

@MainActor
final class DownloadService {
    private let bridge: Bridge
    private let worker: DownloadWorker
    /// Search, info, playlists, album search: one at a time, as MainActivity's dl executor.
    private let lookups = DispatchQueue(label: "download look-ups", qos: .userInitiated)
    private var linkObserver: NSObjectProtocol?

    init(bridge: Bridge, library: Library) {
        self.bridge = bridge
        let b = bridge
        worker = DownloadWorker(library: library) { job in
            onMain { b.call("__dl", job) }
        }
        register()
        // a link opened the app (YouTubeDL.open): the page takes it, as after Android's "Share → MP3 Player"
        linkObserver = NotificationCenter.default.addObserver(forName: YouTubeDL.linkArrived, object: nil,
                                                              queue: .main) { _ in
            MainActor.assumeIsolated { b.call("__checkShare") }
        }
    }

    /// The bundled yt-dlp's version (dlVersion answers at once, without starting Python).
    static var version: String { AppInfo.ytdlpVersion ?? "unknown" }

    // MARK: bridge

    private func register() {
        let b = bridge, w = worker, jobs = worker.jobs

        b.on("dlSearch") { [unowned self] a in
            let q = a.str(0)
            lookup("search") {
                let r = try DownloadService.python("search", ["query": q, "max": 10])
                return ["type": "results", "query": q, "items": r["items"] as? [Any] ?? []]
            }
            return nil
        }
        b.on("dlInfo") { [unowned self] a in
            let url = a.str(0)
            lookup("info") {
                let v = try DownloadService.python("info", ["url": url])
                var o = Downloads.info(v)
                o["type"] = "info"
                return o
            }
            return nil
        }
        b.on("dlPlaylist") { [unowned self] a in
            let url = a.str(0)
            lookup("playlist") {
                let p = try DownloadService.python("playlist", ["url": url])
                var o = SongMatcher.playlistFrom(p, url)
                Logs.i("playlist \"\(o["title"] ?? "")\": \(o["count"] ?? 0) songs")
                o["type"] = "playlist"
                return o
            }
            return nil
        }
        b.on("dlAlbumSearch") { [unowned self] a in
            let q = a.str(0)
            lookup("albums") { ["type": "albums", "query": q, "items": Downloads.albumSearch(q, 8)] }
            return nil
        }
        // {url, title, artist, album, albumArtist, track, disc, cover} → the job id, "" when it did not start
        b.on("dlStart") { a in
            guard let req = a.json(0) as? [String: Any] else {
                Logs.w("dlStart: not a request")
                return ""
            }
            let id = jobs.enqueue(req)
            w.start(id)
            return id
        }
        // [{url, title, channel, thumb, album?, albumArtist?, track?, cover?}] → [{id, title, artist}]
        b.on("dlStartMany") { a in
            var out: [[String: Any]] = []
            for item in (a.json(0) as? [Any] ?? []).prefix(Downloads.MAX_PLAYLIST) {
                guard let it = item as? [String: Any], let req = Downloads.request(fromPlaylistItem: it) else {
                    Logs.w("dlStartMany: an entry without a link")
                    break
                }
                let id = jobs.enqueue(req)
                w.start(id)
                out.append(["id": id, "title": req["title"] ?? "", "artist": req["artist"] ?? ""])
            }
            return json(out)
        }
        // a failed or cancelled download again, with the same settings
        b.on("dlRetry") { a in
            let id = a.str(0)
            guard jobs.retry(id) else { return false }
            w.start(id)
            return true
        }
        b.on("dlCancel") { a in w.cancel(a.str(0)); return nil }
        b.on("dlJobs") { _ in json(jobs.list()) }
        b.on("dlUpdate") { _ in
            // iOS: yt-dlp is part of the app (no downloading of code), so there is nothing to update here
            b.call("__dl", ["type": "updated",
                            "message": "version \(DownloadService.version) comes with the app; newer versions arrive "
                                + "with app updates through SideStore"])
            return nil
        }
        b.on("dlVersion") { _ in DownloadService.version }
        b.on("takeSharedLink") { _ in YouTubeDL.takeSharedLink() }
    }

    /// Runs a look-up on its queue and sends the answer, or {type: error, where, message} (MainActivity.dlError).
    private func lookup(_ where: String, _ work: @escaping @Sendable () throws -> [String: Any]) {
        let b = bridge
        lookups.async {
            do {
                let o = try work()
                onMain { b.call("__dl", o) }
            } catch {
                Logs.w("download \(`where`) failed", error)
                let o: [String: Any] = ["type": "error", "where": `where`, "message": error.localizedDescription]
                onMain { b.call("__dl", o) }
            }
        }
    }

    /// mp3dl.<function>, refused in offline mode like Downloader.run (yt-dlp's requests do not go through Net).
    /// Its error becomes the thrown message; yt-dlp's log goes to the app's log then.
    nonisolated static func python(_ function: String, _ argument: [String: Any]) throws -> [String: Any] {
        try Net.check()
        let r = try YouTubeDL.call(function, argument)
        if let e = r["error"] as? String {
            for line in (r["log"] as? [String] ?? []).suffix(15) { Logs.i("yt-dlp | \(line.prefix(300))") }
            if let d = r["detail"] as? String { Logs.w("yt-dlp \(function): \(d.prefix(500))") }
            throw YouTubeDL.Failure(message: e)
        }
        return r
    }
}

/// The jobs and their worker, off the main thread (DownloadService.java's service part).
final class DownloadWorker: @unchecked Sendable {
    let jobs = DownloadJobs()
    private let library: Library
    private let send: @Sendable ([String: Any]) -> Void
    /// The yt-dlp step: (url, work folder, attempt key, progress 0–100) → the audio file. Tests replace it.
    var fetch: (_ url: String, _ dir: URL, _ run: String, _ progress: @escaping @Sendable (Int) -> Void) throws -> URL
    /// One download after another, as Android's single-thread executor.
    private let queue = DispatchQueue(label: "downloads", qos: .userInitiated)
    private let lock = NSLock()
    private var lastEmit = Date.distantPast
    /// Where jobs work (Android: cacheDir/dl/<id>); each job's folder is deleted when it ends.
    static let work = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("dl", isDirectory: true)

    struct Cancelled: Error {}

    init(library: Library, send: @escaping @Sendable ([String: Any]) -> Void) {
        self.library = library
        self.send = send
        fetch = DownloadWorker.ytdlp
    }

    /// Queues the job's work (it starts once the ones before it are through).
    func start(_ id: String) {
        queue.async { [self] in process(id) }
    }

    func cancel(_ id: String) {
        guard let run = jobs.cancel(id) else { return }
        // stops yt-dlp at its next progress report; the converter asks jobs.isCancelled itself
        DispatchQueue.global(qos: .userInitiated).async {
            do { _ = try YouTubeDL.call("cancel", ["id": run]) } catch { Logs.w("cancel \(id)", error) }
        }
    }

    /// Runs one job to its end (blocking). DownloadService.process.
    func process(_ id: String) {
        guard let begun = jobs.begin(id) else { return }       // gone, or cancelled while waiting
        let req = begun.req, run = begun.run
        let label = "\(Downloads.field(req, "artist")) – \(Downloads.field(req, "title"))"
        let keepAlive = KeepAlive("download \(id)")
        let work = DownloadWorker.work.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        defer {
            try? fm.removeItem(at: work)
            emit(id, force: true)
            keepAlive.end()
        }
        emit(id, force: true)
        do {
            try Net.check()
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let audio = try fetch(Downloads.field(req, "url"), work, run) { [self] pct in
                if jobs.progress(id, pct) { emit(id, force: false) }
            }
            if jobs.isCancelled(id) { throw Cancelled() }

            // Android's "[ExtractAudio]" step (ffmpeg there, LAME here); no percentage, as there
            jobs.set(id, "converting", 100, "")
            emit(id, force: true)
            let mp3 = work.appendingPathComponent("audio.mp3")
            let t0 = Date()
            try Mp3Encoder.encode(audio, to: mp3, progress: { _ in }, cancelled: { [jobs] in jobs.isCancelled(id) })
            if jobs.isCancelled(id) { throw Cancelled() }
            Logs.i("converted \(audio.lastPathComponent) in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")

            jobs.set(id, "tagging", 100, "")
            emit(id, force: true)
            var t = Downloads.tags(req)
            // the chosen cover (Deezer's or the video's thumbnail) as a square JPEG, as TagFixer.fetchCover does
            t.cover = TagFixer.fetchCover(Downloads.field(req, "cover"))
            let dest = library.uniqueFile(Downloads.fileName(t))
            let tmp = work.appendingPathComponent("tagged.mp3")
            try Id3.retag(mp3, tmp, t)
            do {
                try fm.moveItem(at: tmp, to: dest)
            } catch {
                throw YouTubeDL.Failure(message: "could not move the file into the library")
            }
            library.scan()
            jobs.done(id, file: dest.lastPathComponent)
            let kb = ((try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.intValue ?? 0) / 1024
            Logs.i("downloaded \(dest.lastPathComponent) (\(kb) kB)")
        } catch {
            let cancelled = jobs.isCancelled(id) || error is Cancelled
            jobs.set(id, cancelled ? "cancelled" : "error", 0, cancelled ? "" : error.localizedDescription)
            if !cancelled { Logs.w("download failed: \(label)", error) }
        }
    }

    /// Sends the job to the page; progress at most every 400 ms (DownloadService.emit).
    private func emit(_ id: String, force: Bool) {
        lock.lock()
        let now = Date()
        if !force && now.timeIntervalSince(lastEmit) < 0.4 {
            lock.unlock()
            return
        }
        lastEmit = now
        lock.unlock()
        if let view = jobs.view(id) { send(view) }
    }

    /// The real yt-dlp step: mp3dl.download on this thread while another asks mp3dl.status every 500 ms.
    static func ytdlp(_ url: String, _ dir: URL, _ run: String,
                      _ progress: @escaping @Sendable (Int) -> Void) throws -> URL {
        let finished = Flag()
        DispatchQueue.global(qos: .utility).async {
            while !finished.get() {
                Thread.sleep(forTimeInterval: 0.5)
                if finished.get() { break }
                guard let s = try? YouTubeDL.call("status", ["id": run]) else { continue }
                let state = s["state"] as? String
                if state == "downloading" || state == "finished", let pct = (s["pct"] as? NSNumber)?.intValue {
                    progress(pct)
                }
            }
        }
        defer { finished.set(true) }
        let r = try DownloadService.python("download", ["id": run, "url": url, "dir": dir.path,
                                                         "cache": YouTubeDL.cache.path])
        if r["cancelled"] as? Bool == true { throw Cancelled() }
        guard let file = r["file"] as? String else { throw YouTubeDL.Failure(message: "yt-dlp produced no audio") }
        Logs.i("yt-dlp: \(r["ext"] ?? "?") \(r["acodec"] ?? "?") \(r["abr"] ?? "?") kbit/s, \(r["duration"] ?? "?") s")
        return URL(fileURLWithPath: file)
    }
}

/// Background time for one job (Android keeps a foreground service instead). Begun and ended on the main thread.
private final class KeepAlive: @unchecked Sendable {
    private var task = UIBackgroundTaskIdentifier.invalid     // main thread only

    init(_ name: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                // when the time is up iOS calls this; the job then goes on until iOS suspends the app
                self.task = UIApplication.shared.beginBackgroundTask(withName: name) {
                    MainActor.assumeIsolated { self.finish() }
                }
            }
        }
    }

    func end() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.finish() } }
    }

    @MainActor private func finish() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// Java's AtomicBoolean.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}

/// Page callbacks from background queues, on the main thread in the order they were sent.
private func onMain(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
}
