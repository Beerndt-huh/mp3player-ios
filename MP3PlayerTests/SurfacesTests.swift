// Phase 4, the iOS surfaces, in the simulator: the quick actions (Info.plist and handing them to the page once),
// the widget extension inside the app, and what the app writes for the widgets in the App Group container.
import XCTest
import UIKit
@testable import MP3Player

@MainActor
final class SurfacesTests: XCTestCase {
    func testQuickActionsAreListedForTheIcon() {
        let items = Bundle.main.object(forInfoDictionaryKey: "UIApplicationShortcutItems") as? [[String: Any]] ?? []
        let types = items.compactMap { $0["UIApplicationShortcutItemType"] as? String }
        XCTAssertEqual(types, ["shuffle", "favourites", "continue", "search"])
        XCTAssertEqual(Set(types), QuickActions.kinds)
        for item in items {
            let symbol = item["UIApplicationShortcutItemIconSymbolName"] as? String ?? ""
            XCTAssertNotNil(UIImage(systemName: symbol), "no SF Symbol \(symbol)")
        }
    }

    func testQuickActionIsTakenOnce() {
        _ = QuickActions.take()
        QuickActions.arrived("favourites", atLaunch: true)
        XCTAssertEqual(QuickActions.take(), "favourites")
        XCTAssertEqual(QuickActions.take(), "", "only once")
        QuickActions.arrived("continue", atLaunch: false)        // while running: the page is told too
        XCTAssertEqual(QuickActions.take(), "continue")
        QuickActions.arrived("something-else", atLaunch: true)
        XCTAssertEqual(QuickActions.take(), "", "unknown actions are ignored")
    }

    func testWidgetExtensionIsInsideTheApp() throws {
        let plugins = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        let appex = try XCTUnwrap(Bundle(url: plugins.appendingPathComponent("Widgets.appex")), "Widgets.appex missing")
        let ext = appex.object(forInfoDictionaryKey: "NSExtension") as? [String: Any]
        XCTAssertEqual(ext?["NSExtensionPointIdentifier"] as? String, "com.apple.widgetkit-extension")
        XCTAssertEqual(appex.bundleIdentifier, (Bundle.main.bundleIdentifier ?? "") + ".widgets")
    }

    func testGroupNamesPreferSideStoresOnes() {
        // no ALTAppGroups in a build from Xcode: only the name from the entitlements
        XCTAssertEqual(NowPlaying.groupNames.last, NowPlaying.defaultGroup)
        XCTAssertEqual(NowPlaying.groupNames.filter { $0 == NowPlaying.defaultGroup }.count, 1)
    }

    func testFeedWritesTheSongForTheWidgets() throws {
        // a folder of its own: the real container (if this build has one) stays as it is
        let real = NowPlaying.folder
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NowPlaying.folder = dir
        defer { NowPlaying.folder = real; try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(NowPlaying.load())
        let feed = WidgetFeed(describe: { id in
            id == "a.mp3" ? (title: "Glass Harbour", artist: "Lumen Drive", album: "Night Ferries") : nil
        })
        feed.update(id: "a.mp3", playing: true)
        XCTAssertEqual(NowPlaying.load(), NowPlaying(id: "a.mp3", title: "Glass Harbour", artist: "Lumen Drive",
                                                     album: "Night Ferries", playing: true))
        feed.update(id: "a.mp3", playing: false)
        XCTAssertEqual(NowPlaying.load()?.playing, false)
        // no tags: the file name
        feed.update(id: "Some Song.mp3", playing: true)
        XCTAssertEqual(NowPlaying.load()?.title, "Some Song")
        XCTAssertFalse(FileManager.default.fileExists(atPath: NowPlaying.coverFile!.path), "no cover, none left over")
        feed.update(id: nil, playing: false)
        XCTAssertEqual(NowPlaying.load(), NowPlaying())
        // the sleep timer, for the Control Center switch
        let in10min = Int(Date().timeIntervalSince1970 * 1000) + 600_000
        feed.update(id: nil, playing: false, sleepAt: in10min)
        XCTAssertEqual(NowPlaying.load()?.sleepAt, in10min)
        XCTAssertEqual(NowPlaying.load()?.sleepOn, true)
        feed.update(id: nil, playing: false, sleepSong: true)
        XCTAssertEqual(NowPlaying.load()?.sleepOn, true)
        feed.update(id: nil, playing: false)
        XCTAssertEqual(NowPlaying.load()?.sleepOn, false)
        XCTAssertEqual(NowPlaying(sleepAt: 1000).sleepOn, false, "a time that has passed")
    }

    func testStateFromAnOlderVersionStillReads() throws {
        let old = #"{"id":"a.mp3","title":"Pulse","artist":"Neon Hearts","album":"","playing":true}"#
        let s = try JSONDecoder().decode(NowPlaying.self, from: Data(old.utf8))
        XCTAssertEqual(s, NowPlaying(id: "a.mp3", title: "Pulse", artist: "Neon Hearts", playing: true))
    }

    // MARK: Siri (phase 5)

    func testSiriPhrasesAreThere() {
        XCTAssertEqual(MP3PlayerShortcuts.appShortcuts.count, 6)
    }

    func testVoiceWithAnEmptyLibrarySaysSo() throws {
        // the test app has no songs: nothing is played, and Siri says why
        try XCTSkipUnless(AppModel.shared.library.lib.tracks().isEmpty, "this simulator has songs")
        XCTAssertThrowsError(try Voice.play("")) { e in
            XCTAssertEqual(String(localized: (e as? VoiceError)?.localizedStringResource ?? "x"),
                           "There are no songs in MP3 Player yet")
        }
        XCTAssertThrowsError(try Voice.playFavourites())
        XCTAssertTrue(Voice.artists().isEmpty)
    }
}
