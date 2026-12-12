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
    /// the sleep timer: when it stops the music (ms since 1970, 0 = off), or at the end of this song
    var sleepAt = 0
    var sleepSong = false

    var sleepOn: Bool { sleepSong || Double(sleepAt) > Date().timeIntervalSince1970 * 1000 }

    init(id: String = "", title: String = "", artist: String = "", album: String = "", playing: Bool = false,
         sleepAt: Int = 0, sleepSong: Bool = false) {
        self.id = id; self.title = title; self.artist = artist; self.album = album; self.playing = playing
        self.sleepAt = sleepAt; self.sleepSong = sleepSong
    }

    /// Missing keys (a file from an older version) keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        playing = try c.decodeIfPresent(Bool.self, forKey: .playing) ?? false
        sleepAt = try c.decodeIfPresent(Int.self, forKey: .sleepAt) ?? 0
        sleepSong = try c.decodeIfPresent(Bool.self, forKey: .sleepSong) ?? false
    }

    static let defaultGroup = "group.de.mp3player.ios"
    /// the kind of the sleep timer's Control Center switch
    static let sleepControl = "de.mp3player.ios.sleep"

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
