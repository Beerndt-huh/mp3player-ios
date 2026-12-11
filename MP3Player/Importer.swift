// Getting songs in: the Files picker ("Import MP3 files"), "Open in MP3 Player" from other apps, and anything
// dropped into Documents/Music through the Files app or Finder (found by the next library scan). Playlist files
// (.m3u / .m3u8) opened from other apps become playlists (FilesService).
// Like Android, files are copied into the app; a file with the same name and size is already there and skipped.
import UIKit
import UniformTypeIdentifiers
import MP3Core

@MainActor
final class Importer: NSObject, UIDocumentPickerDelegate {
    private let bridge: Bridge
    /// Makes a playlist from an opened .m3u / .m3u8 file (set by FilesService).
    var openPlaylist: ((URL) -> Void)?

    init(bridge: Bridge) {
        self.bridge = bridge
        super.init()
        bridge.on("pickFiles") { [unowned self] _ in pickFiles(); return nil }
    }

    func pickFiles() {
        guard let host = bridge.page else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.mp3], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        host.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        importFiles(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}

    /// "Open in MP3 Player": the system hands over a file (a copy in the app's Inbox, or one to read with access).
    func opened(_ url: URL) {
        if AutoImport.isPlaylist(url.lastPathComponent), let openPlaylist {
            openPlaylist(url)
            return
        }
        importFiles([url])
    }

    /// Copies the files into Documents/Music off the main thread, reporting each one
    /// (`__nativeImport(i, total, name)`, then `__nativeImportDone(added, skipped, failed)`).
    func importFiles(_ urls: [URL]) {
        let bridge = self.bridge
        DispatchQueue.global(qos: .userInitiated).async {
            var added = 0, skipped = 0, failed = 0
            for (i, url) in urls.enumerated() {
                let name = Importer.fileName(url)
                DispatchQueue.main.async { bridge.call("__nativeImport", i + 1, urls.count, name) }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                switch Importer.copyIn(url, name: name) {
                case .added: added += 1
                case .skipped: skipped += 1
                case .failed: failed += 1
                }
                // the system's Inbox copy is not needed any more
                if url.path.contains("/Inbox/") { try? Store.fm.removeItem(at: url) }
            }
            DispatchQueue.main.async { bridge.call("__nativeImportDone", added, skipped, failed) }
        }
    }

    enum Outcome { case added, skipped, failed }

    /// The name a file gets: its own, with ".mp3" added when missing (as Android does for audio/mpeg files).
    nonisolated static func fileName(_ url: URL) -> String {
        let n = url.lastPathComponent
        return n.lowercased().hasSuffix(".mp3") ? n : n + ".mp3"
    }

    nonisolated static func copyIn(_ url: URL, name: String) -> Outcome {
        let fm = FileManager.default
        do {
            let size = (try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
            var dest = Store.music.appendingPathComponent(name)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let existing = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.int64Value
                if existing == size { return .skipped }              // the same file again
                let stem = (name as NSString).deletingPathExtension
                dest = Store.music.appendingPathComponent("\(stem) (\(n)).mp3")
                n += 1
            }
            try fm.copyItem(at: url, to: dest)
            return .added
        } catch {
            Logs.w("import \(name)", error)
            return .failed
        }
    }
}
