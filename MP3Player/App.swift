// The app: one screen, the shared page, and the services behind the bridge.
import SwiftUI
import UIKit
import os
import MP3Core

@main
struct MP3PlayerApp: App {
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            PageView()
                .ignoresSafeArea()
                .onOpenURL { AppModel.shared.importer.opened($0) }
        }
        .onChange(of: phase) { _, p in
            if p == .background { AppModel.shared.player.save() }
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
    let app: AppInfo
    lazy var page = WebViewController(bridge: bridge)

    private init() {
        Store.prepare()
        let log = os.Logger(subsystem: "de.mp3player.ios", category: "MP3Player")
        Logs.sink = { warning, line in
            if warning { log.warning("\(line, privacy: .public)") } else { log.info("\(line, privacy: .public)") }
        }
        library = LibraryService(bridge: bridge)
        importer = Importer(bridge: bridge)
        app = AppInfo(bridge: bridge)
        sound = SoundService(bridge: bridge, player: player, library: library.lib)
        connectPlayer()
        library.onDelete = { [unowned self] id in player.forget(id) }
        app.libraryCounts = { [unowned self] in library.libraryCounts() }
    }

    private func connectPlayer() {
        let p = player, b = bridge
        p.onChange = { withQueue in b.call("__player", p.state(withQueue: withQueue)) }
        p.describe = { [unowned self] id in library.describe(id) }
        p.artwork = { id in CoverSchemeHandler.image(for: id, size: 720) }
        p.onListened = { [unowned self] id in library.played(id) }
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
