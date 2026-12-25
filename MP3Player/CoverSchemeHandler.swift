// Cover thumbnails for the page: mp3://cover/<size>/<encoded song id>, as Android's CoverProvider, and the covers
// picked for playlists: mp3://cover/pl/<playlist id> (CoverService).
//
// One square JPEG per album and size in Caches/covers. The picture comes from the song itself, else from
// another song of its album. A ".none" marker remembers albums without any picture, so they are not read
// again. Both are thrown away when a song of the album is newer than them.
import UIKit
import WebKit
import MP3Core

final class CoverSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mp3"

    /// A song's album, as LibraryService knows it: a key for the album and the files of its songs, the song first.
    struct Album {
        let key: String
        let files: [URL]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var albums: [String: Album] = [:]
    /// A playlist's cover file (Library.playlistCover), set by CoverService.
    nonisolated(unsafe) static var playlistCover: ((String) -> URL?)?
    private static let work = DispatchQueue(label: "covers", qos: .userInitiated, attributes: .concurrent)

    /// Called by LibraryService after every scan.
    static func setAlbums(_ map: [String: Album]) {
        lock.lock(); albums = map; lock.unlock()
    }

    private static func album(_ id: String) -> Album? {
        lock.lock(); defer { lock.unlock() }
        return albums[id]
    }

    static func clearCache() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: Store.covers, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: f)
        }
    }

    // MARK: Thumbnails

    /// The cached thumbnail's file, made when needed; nil when the album has no picture. Blocks, so not on the main thread.
    static func thumb(_ id: String, size: Int) -> URL? {
        guard let a = album(id) else { return nil }
        let s = min(max(size, 64), 1024)
        let base = Store.covers.appendingPathComponent(String(fnv(a.key), radix: 16) + "_\(s)")
        let jpg = base.appendingPathExtension("jpg"), none = base.appendingPathExtension("none")
        let newest = a.files.compactMap(modified).max() ?? .distantPast
        if let t = modified(jpg), t >= newest { return jpg }
        if let t = modified(none), t >= newest { return nil }
        for f in a.files {
            guard let bytes = Id3.readCover(f), let img = UIImage(data: Data(bytes)),
                  let data = square(img, s)?.jpegData(compressionQuality: 0.88) else { continue }
            try? FileManager.default.removeItem(at: none)
            if (try? data.write(to: jpg, options: .atomic)) != nil { return jpg }
            return nil
        }
        FileManager.default.createFile(atPath: none.path, contents: nil)
        return nil
    }

    /// The thumbnail as a picture (lock screen artwork).
    static func image(for id: String, size: Int) -> UIImage? {
        thumb(id, size: size).flatMap { UIImage(contentsOfFile: $0.path) }
    }

    /// {hue, saturation} of the cover's main colour; nil without a cover. Blocks.
    static func color(_ id: String) -> [Float]? {
        guard let cg = image(for: id, size: 64)?.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt32](repeating: 0, count: w * h)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? CoverColor.main(px) : nil  // little-endian ARGB words, like Android's getPixels
    }

    /// A picture (JPEG, PNG, HEIC …) as a centre-cropped square JPEG no bigger than size; nil if unreadable.
    static func jpeg(_ data: Data, size: Int) -> Data? {
        guard let img = UIImage(data: data) else { return nil }
        // the photo's orientation is drawn into the pixels first, so the crop sees the picture the right way up
        var upright = img
        if img.imageOrientation != .up {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1                                    // pixels, not the screen's 2× / 3×
            upright = UIGraphicsImageRenderer(size: img.size, format: format).image { _ in
                img.draw(in: CGRect(origin: .zero, size: img.size))
            }
        }
        return square(upright, size)?.jpegData(compressionQuality: 0.88)
    }

    /// Centre-cropped square, no bigger than size.
    private static func square(_ img: UIImage, _ size: Int) -> UIImage? {
        guard let cg = img.cgImage else { return nil }
        let side = min(cg.width, cg.height)
        guard side > 0, let crop = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2,
                                                         width: side, height: side)) else { return nil }
        let out = CGFloat(min(side, size))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: format).image { _ in
            UIImage(cgImage: crop).draw(in: CGRect(x: 0, y: 0, width: out, height: out))
        }
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Stable across launches (Swift's hashValue is not).
    private static func fnv(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    // MARK: WKURLSchemeHandler

    private var stopped = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        // mp3://cover/<size>/<id>: host "cover", path "/<size>/<id>" (the id percent-encoded in one segment)
        let parts = url.path(percentEncoded: true).split(separator: "/", maxSplits: 1).map(String.init)
        let size = parts.first.flatMap { Int($0) } ?? 240
        let id = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        let key = ObjectIdentifier(task)
        Self.work.async {
            let file: URL?
            if url.host != "cover" {
                file = nil
            } else if parts.first == "pl" {                     // a playlist's own cover
                file = Self.playlistCover?(id).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            } else {
                file = Self.thumb(id, size: size)
            }
            let data = file.flatMap { try? Data(contentsOf: $0) }
            DispatchQueue.main.async {
                guard self.stopped.remove(key) == nil else { return }
                let status = data == nil ? 404 : 200
                let headers = ["Content-Type": "image/jpeg", "Cache-Control": "max-age=3600",
                               "Content-Length": String(data?.count ?? 0)]
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                task.didReceive(response)
                if let data { task.didReceive(data) }
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(task))
    }
}
