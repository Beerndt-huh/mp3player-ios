// The downloader's engine: yt-dlp in the embedded Python (MP3Player/Python, python/app/mp3dl.py). Android gets the
// same from youtubedl-android; iOS cannot start programs, so Python runs inside the app, YouTube's JavaScript
// challenges run in WebKit (the yt-dlp-apple-webkit-jsi plugin) and nothing uses ffmpeg.
//
// Proof of concept for now: `mp3player://youtube?url=<link>` (open it in Safari) downloads the audio of one video
// into Documents/Downloads (visible in the Files app) and writes what happened to the log in Settings → Diagnostics.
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

    // MARK: proof of concept

    private static let queue = DispatchQueue(label: "yt-dlp", qos: .userInitiated)
    static let downloads = Store.documents.appendingPathComponent("Downloads", isDirectory: true)
    static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("yt-dlp", isDirectory: true)

    /// Handles mp3player://youtube?url=<link>; false for other links.
    static func open(_ url: URL) -> Bool {
        guard url.scheme == "mp3player", url.host == "youtube",
              let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "url" })?.value, !link.isEmpty else { return false }
        Logs.i("yt-dlp: \(link)")
        queue.async { tryOnce(link) }
        return true
    }

    private static func tryOnce(_ link: String) {
        do {
            let t0 = Date()
            let probe = try call("probe", ["webkit": true])
            Logs.i("yt-dlp probe (\(Int(Date().timeIntervalSince(t0) * 1000)) ms): \(summary(probe))")
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            let t1 = Date()
            let r = try call("audio", ["url": link, "dir": downloads.path, "cache": cache.path])
            for line in (r["log"] as? [String] ?? []).suffix(25) { Logs.i("yt-dlp | \(line.prefix(300))") }
            if let e = r["error"] as? String {
                Logs.w("yt-dlp failed: \(e)")
            } else {
                Logs.i("yt-dlp done in \(Int(Date().timeIntervalSince(t1))) s: \(summary(r))")
            }
        } catch {
            Logs.w("yt-dlp", error)
        }
    }

    private static func summary(_ o: [String: Any]) -> String {
        o.filter { $0.key != "log" && $0.key != "trace" }
            .map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", ")
    }
}
