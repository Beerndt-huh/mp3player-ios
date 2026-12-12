// The downloader's engine: yt-dlp in the embedded Python (MP3Player/Python, python/app/mp3dl.py). Android gets the
// same from youtubedl-android; iOS cannot start programs, so Python runs inside the app, YouTube's JavaScript
// challenges run in WebKit (the yt-dlp-apple-webkit-jsi plugin) and nothing uses ffmpeg. DownloadService uses it.
//
// Links: `mp3player://download?url=<link>` (a Shortcut or a bookmarklet can open it from Safari's share sheet; the
// older `mp3player://youtube?url=` works too) stands in for Android's "Share → MP3 Player": the page is asked to
// look (__checkShare) and opens the download dialog with the link (takeSharedLink).
import Foundation
import MP3Core

enum YouTubeDL {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Starts Python once (about a second; later calls return at once). Blocks: never on the main thread.
    static func start() throws {
        let res = Bundle.main.bundleURL
        let error = mp3py_start(res.appendingPathComponent("python").path, res.appendingPathComponent("app").path)
        if let error {
            defer { free(error) }
            throw Failure(message: String(cString: error))
        }
    }

    /// Calls mp3dl.<function> with a JSON object and returns its answer. Blocks (a download takes as long as it
    /// takes): call it from a background queue, never the main one, because the WebKit plugin needs the main
    /// thread to answer YouTube's challenges.
    static func call(_ function: String, _ argument: [String: Any]) throws -> [String: Any] {
        precondition(!Thread.isMainThread, "yt-dlp would wait for the main thread forever")
        try start()
        let data = try JSONSerialization.data(withJSONObject: argument)
        var error: UnsafeMutablePointer<CChar>?
        guard let out = mp3py_call(function, String(decoding: data, as: UTF8.self), &error) else {
            defer { free(error) }
            throw Failure(message: error.map { String(cString: $0) } ?? "Python did not answer")
        }
        defer { free(out) }
        let text = String(cString: out)
        guard let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw Failure(message: "Python answered: \(text.prefix(200))")
        }
        return obj
    }

    /// yt-dlp's cache (YouTube's player code and the like), kept between downloads.
    static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("yt-dlp", isDirectory: true)

    // MARK: shared links

    /// Posted on the main thread when a link arrived (DownloadService asks the page to take it).
    static let linkArrived = Notification.Name("de.mp3player.ios.downloadLink")
    private static let linkLock = NSLock()
    nonisolated(unsafe) private static var sharedLink: String?

    /// Handles mp3player://download?url=<link> and mp3player://youtube?url=<link>: keeps the link until the page
    /// takes it, as Android keeps a shared one. False for other links (files to import).
    static func open(_ url: URL) -> Bool {
        guard url.scheme == "mp3player", url.host == "download" || url.host == "youtube" else { return false }
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "url" })?.value
        // the first http(s) link in it, as Android takes from shared text
        guard let link = Downloads.linkIn(value) else {
            Logs.w("download link without a link: \(url.absoluteString.prefix(200))")
            return true
        }
        Logs.i("download link: \(link)")
        linkLock.lock()
        sharedLink = link
        linkLock.unlock()
        NotificationCenter.default.post(name: linkArrived, object: nil)
        return true
    }

    /// The link that came in, once ("" if none): the page's takeSharedLink.
    static func takeSharedLink() -> String {
        linkLock.lock()
        defer { linkLock.unlock() }
        let link = sharedLink ?? ""
        sharedLink = nil
        return link
    }
}
