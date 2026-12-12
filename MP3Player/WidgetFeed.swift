// Keeps the widgets up to date: when the song or play/pause changes, it writes the song and its cover into the
// App Group container (Shared/NowPlaying.swift) and asks WidgetKit to draw them again. While the app plays audio
// these reloads are not counted against the widgets' daily budget.
import UIKit
import WidgetKit

@MainActor
final class WidgetFeed {
    private var last: NowPlaying?
    private var coverFor: String?
    private let describe: (String) -> (title: String, artist: String, album: String)?

    init(describe: @escaping (String) -> (title: String, artist: String, album: String)?) {
        self.describe = describe
        last = NowPlaying.load()
        coverFor = last?.id
    }

    /// The player changed (called often: only a new song or play/pause is passed on).
    func update(id: String?, playing: Bool) {
        guard NowPlaying.folder != nil else { return }
        let id = id ?? ""
        if id == last?.id && playing == last?.playing { return }
        publish(id: id, playing: playing)
    }

    /// A song's tags were edited: if it is the one shown, show the new title and cover.
    func edited(_ id: String) {
        guard let last, id == last.id else { return }
        coverFor = nil
        publish(id: id, playing: last.playing)
    }

    private func publish(id: String, playing: Bool) {
        var now = NowPlaying(id: id, playing: playing)
        if !id.isEmpty {
            let d = describe(id)
            now.title = d?.title.isEmpty == false ? d!.title : (id as NSString).deletingPathExtension
            now.artist = d?.artist ?? ""
            now.album = d?.album ?? ""
        }
        if id != coverFor { writeCover(id) }
        now.save()
        last = now
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func writeCover(_ id: String) {
        guard let f = NowPlaying.coverFile else { return }
        coverFor = id
        // small: a widget has little memory, and the record widget shows it at most ~170 pt wide
        if !id.isEmpty, let img = CoverSchemeHandler.image(for: id, size: 360), let data = img.jpegData(compressionQuality: 0.85) {
            try? data.write(to: f, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
