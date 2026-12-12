// What the widgets show, shared between the app and the widget extension through the App Group container:
// now-playing.json (song, artist, playing) and now-playing.jpg (the cover). The app writes (WidgetFeed.swift),
// the widgets read (Widgets/Widgets.swift).
//
// SideStore (and AltStore) sign the app with your own Apple ID and give the App Group a new name of their own; they
// list the names they used in the Info.plist key ALTAppGroups. So the group is looked up there first, in the
// extension's Info.plist and the app's, and only then under the name in the entitlements.
import Foundation

struct NowPlaying: Codable, Equatable {
    var id = ""
    var title = ""
    var artist = ""
    var album = ""
    var playing = false

    static let defaultGroup = "group.de.mp3player.ios"

    /// The App Group names to try, in order.
    static var groupNames: [String] {
        var bundles = [Bundle.main]
        // inside the widget extension (MP3Player.app/PlugIns/Widgets.appex): the app's Info.plist too
        if Bundle.main.bundleURL.pathExtension == "appex",
           let app = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) {
            bundles.append(app)
        }
        var names = bundles.flatMap { $0.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [] }
        names.append(defaultGroup)
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// The shared folder, or nil when the app was installed without its App Group (no widgets then). Tests set
    /// their own (a build without signing, as in CI, has no group).
    static var folder: URL? = groupNames.lazy
        .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        .first

    static var stateFile: URL? { folder?.appendingPathComponent("now-playing.json") }
    static var coverFile: URL? { folder?.appendingPathComponent("now-playing.jpg") }

    static func load() -> NowPlaying? {
        guard let f = stateFile, let data = try? Data(contentsOf: f) else { return nil }
        return try? JSONDecoder().decode(NowPlaying.self, from: data)
    }

    func save() {
        guard let f = Self.stateFile, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: f, options: .atomic)
    }
}
