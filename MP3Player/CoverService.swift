// Covers the user picks (BRIDGE.md: pickCover / removeCover), as Android's MainActivity does: a picture from the
// photo picker, centre-cropped to 800 px, written into the songs' MP3s as the front cover (the page sends whole
// albums: an album shows one cover) or kept for a playlist (Library.setPlaylistCover, served as mp3://cover/pl/<id>).
// The photo picker runs outside the app, so it needs no photo library permission.
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import MP3Core

@MainActor
final class CoverService: NSObject, PHPickerViewControllerDelegate {
    /// Edge of a picked cover, as Android's Covers.PICKED (and the covers found online).
    nonisolated static let PICKED = 800

    /// What a cover is for: a playlist, or songs (their ids).
    private struct Target: Sendable {
        let playlist: String?
        let ids: [String]

        init?(_ json: Any?) {
            guard let o = json as? [String: Any] else { return nil }
            if o["kind"] as? String == "playlist" {
                guard let id = o["id"] as? String else { return nil }
                playlist = id
                ids = []
            } else {
                playlist = nil
                ids = (o["ids"] as? [Any])?.compactMap { $0 as? String } ?? []
            }
        }
    }

    private let bridge: Bridge
    private let lib: Library
    private let work = DispatchQueue(label: "picked covers", qos: .userInitiated)
    /// What the picture being picked is for, until the picker answers.
    private var target: Target?
    /// Songs whose cover changed (lock screen, widgets).
    var onChanged: (([String]) -> Void)?

    init(bridge: Bridge, library: Library) {
        self.bridge = bridge
        self.lib = library
        super.init()
        CoverSchemeHandler.playlistCover = { [library] id in library.playlistCover(id) }
        bridge.on("pickCover") { [unowned self] a in
            guard let t = Target(a.json(0)) else { failed("Nothing to put a cover on"); return nil }
            pick(t)
            return nil
        }
        bridge.on("removeCover") { [unowned self] a in
            guard let t = Target(a.json(0)) else { failed("Nothing to take a cover from"); return nil }
            save(t, nil)
            return nil
        }
    }

    private func pick(_ t: Target) {
        guard let host = bridge.page else { failed("No app found to pick an image"); return }
        target = t
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        host.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        let t = target
        target = nil
        guard let t, let item = results.first?.itemProvider,
              item.hasItemConformingToTypeIdentifier(UTType.image.identifier) else {
            bridge.call("__cover", ["type": "cancelled"])
            return
        }
        // HEIC, JPEG, PNG …: UIImage reads them all; the result is always a JPEG
        item.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
            if let error { Logs.w("picked cover not readable", error) }
            let jpg = data.flatMap { CoverSchemeHandler.jpeg($0, size: CoverService.PICKED) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let jpg { self.save(t, jpg) } else { self.failed("This image cannot be read") }
                }
            }
        }
    }

    /// Saves the cover (nil removes it) and answers with __cover: {type:"saving", n} first for songs, then
    /// {type:"done", kind:"songs", saved, errors, removed} / {type:"done", kind:"playlist", id, v} or {type:"error"}.
    private func save(_ t: Target, _ jpg: Data?) {
        let b = bridge, lib = lib
        if let id = t.playlist {
            work.async {
                let ok = lib.setPlaylistCover(id, jpg)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if !ok { self.failed("Could not save the cover"); return }
                        b.call("__cover", ["type": "done", "kind": "playlist", "id": id, "v": jpg == nil ? 0 : now()])
                    }
                }
            }
            return
        }
        let ids = t.ids
        b.call("__cover", ["type": "saving", "n": ids.count])
        work.async {
            let r = lib.setCovers(ids, jpg.map { [UInt8]($0) })
            // the cached thumbnails would still look newer than the files: a tag rewrite keeps their old time
            CoverSchemeHandler.clearCache()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.onChanged?(ids)
                    b.call("__cover", ["type": "done", "kind": "songs", "saved": r.saved, "errors": r.errors,
                                       "removed": jpg == nil])
                }
            }
        }
    }

    private func failed(_ message: String) {
        bridge.call("__cover", ["type": "error", "error": message])
    }
}
