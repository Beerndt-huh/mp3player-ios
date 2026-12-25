// The app: one screen, the shared page, and the services behind the bridge.
import SwiftUI
import UIKit
import os
import MP3Core

@main
struct MP3PlayerApp: App {
    @Environment(\.scenePhase) private var phase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // background tasks must be registered before the app finishes launching
        StatsService.registerBackgroundTasks()
        FilesService.registerBackgroundTasks { AppModel.shared.files }
    }

    var body: some Scene {
        WindowGroup {
            PageView()
                .ignoresSafeArea()
                .onOpenURL { url in
                    // mp3player://download?url=… (or youtube?url=…) opens the downloader; anything else is a file
                    if !YouTubeDL.open(url) { AppModel.shared.importer.opened(url) }
                }
        }
        .onChange(of: phase) { _, p in
            let m = AppModel.shared
            if p == .background { m.player.save(); m.stats.flush(); Voice.refresh() }
            if p == .active { m.online.flushSoon() }
        }
    }
}

/// The page's view controller inside SwiftUI.
struct PageView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebViewController { AppModel.shared.page }
    func updateUIViewController(_ vc: WebViewController, context: Context) {}
}

/// Everything the bridge talks to, created once.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let bridge = Bridge()
    let player = Player()
    let library: LibraryService
    let importer: Importer
    let sound: SoundService
    let stats: StatsService
    let online: OnlineService
    let files: FilesService
    let downloads: DownloadService
    let covers: CoverService
    let app: AppInfo
    let widgets: WidgetFeed
    lazy var page = WebViewController(bridge: bridge)

    private init() {
        Store.prepare()
        let log = os.Logger(subsystem: "de.mp3player.ios", category: "MP3Player")
        Logs.sink = { warning, line in
            if warning { log.warning("\(line, privacy: .public)") } else { log.info("\(line, privacy: .public)") }
        }
        library = LibraryService(bridge: bridge)
        stats = StatsService(bridge: bridge, library: library.lib)
        online = OnlineService(bridge: bridge, library: library.lib)
        importer = Importer(bridge: bridge)
        app = AppInfo(bridge: bridge)
        sound = SoundService(bridge: bridge, player: player, library: library.lib)
        files = FilesService(bridge: bridge, library: library.lib, importer: importer)
        downloads = DownloadService(bridge: bridge, library: library.lib)
        covers = CoverService(bridge: bridge, library: library.lib)
        widgets = WidgetFeed(describe: { [unowned library] id in library.describe(id) })
        connectPlayer()
        library.onDelete = { [unowned self] id in player.forget(id) }
        library.onEdited = { [unowned self] id in widgets.edited(id) }
        // a new cover (picked, or found online): lock screen and widgets show it at once
        covers.onChanged = { [unowned self] ids in coversChanged(ids) }
        online.onTagsChanged = { [unowned self] ids in coversChanged(ids) }
        app.libraryCounts = { [unowned self] in library.libraryCounts() }
        library.plays = { [unowned self] id in stats.plays(id) }
        stats.listenBrainzToken = { [unowned self] in online.listenBrainzToken ?? "" }
        // a restored backup replaced the sound settings (the other services read their files on every call)
        files.onRestored = { [unowned self] in sound.reloadSettings() }
        files.scanAtStart()
        // Siri learns the artist and album names (Voice.swift)
        Task { @MainActor in Voice.refresh() }
    }

    private func coversChanged(_ ids: [String]) {
        ids.forEach { widgets.edited($0) }
        if let id = player.currentId, ids.contains(id) { player.artworkChanged() }
    }

    private func connectPlayer() {
        let p = player, b = bridge
        p.onChange = { [unowned self] withQueue in
            b.call("__player", p.state(withQueue: withQueue))
            widgets.update(id: p.currentId, playing: p.playing, sleepAt: p.sleepAt, sleepSong: p.sleepSong)
        }
        p.describe = { [unowned self] id in library.describe(id) }
        p.artwork = { id in CoverSchemeHandler.image(for: id, size: 720) }
        p.onListened = { [unowned self] id in library.played(id); stats.played(id) }
        p.onPlaying = { [unowned self] id, ms, duration in
            stats.playing(id, listenedMs: ms, durationMs: duration)
            online.playing(id, listenedMs: ms, durationMs: duration)
        }
        b.on("requestState") { _ in b.call("__player", p.state(withQueue: true)); return nil }
        b.on("playQueue") { a in p.playQueue(a.strings(0), start: a.int(1)); return nil }
        b.on("enqueue") { a in p.enqueue([a.str(0)], next: a.bool(1)); return nil }
        b.on("enqueueMany") { a in p.enqueue(a.strings(0), next: a.bool(1)); return nil }
        b.on("togglePlay") { _ in p.togglePlay(); return nil }
        b.on("next") { _ in p.next(); return nil }
        b.on("prev") { _ in p.prev(); return nil }
        b.on("seekTo") { a in p.seek(ms: a.int(0)); return nil }
        b.on("setShuffle") { a in p.setShuffle(a.bool(0)); return nil }
        b.on("setRepeat") { a in p.setRepeat(a.str(0)); return nil }
        b.on("queueJump") { a in p.queueJump(a.int(0)); return nil }
        b.on("queueRemove") { a in p.queueRemove(a.int(0)); return nil }
        b.on("queuePlayNext") { a in p.queuePlayNext(a.int(0)); return nil }
        b.on("queueMove") { a in p.queueMove(a.int(0), a.int(1)); return nil }
        b.on("queueClearUpcoming") { _ in p.queueClearUpcoming(); return nil }
        b.on("setSpeed") { a in p.setSpeed(a.double(0)); return nil }
        b.on("setAB") { a in p.setAB(a.int(0), a.int(1)); return nil }
        b.on("setSleepTimer") { a in p.setSleepTimer(a.int(0)); return nil }
    }
}
