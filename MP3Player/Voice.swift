// Siri and the Shortcuts app: "Play music in MP3 Player", "Play Neon Hearts in MP3 Player", "Play the album Road
// Trip in MP3 Player", "Play my favourites in MP3 Player", "Find a song in MP3 Player" (Siri asks what), "Start a
// sleep timer in MP3 Player". App Shortcuts need no Siri entitlement, so they work with SideStore and a free Apple ID.
// They are AudioPlaybackIntents: iOS runs them in the app, starting it in the background if needed.
// The words are matched as on Android (VoiceQueue / Library.search).
import AppIntents
import MP3Core

// MARK: what Siri can name

struct ArtistEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Artist"
    static var defaultQuery = ArtistQuery()
    let id: String
    let name: String
    let songs: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(songs) songs")
    }
}

struct ArtistQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
        let all = await Voice.artists()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [ArtistEntity] {
        VoiceQueue.names(await Voice.artists(), string, name: \.name)
    }

    /// Every artist: Siri learns the names from these (Voice.refresh).
    func suggestedEntities() async throws -> [ArtistEntity] { await Voice.artists() }
}

struct AlbumEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static var defaultQuery = AlbumQuery()
    let id: String
    let name: String
    let artist: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(artist)")
    }
}

struct AlbumQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
        let all = await Voice.albums()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [AlbumEntity] {
        VoiceQueue.names(await Voice.albums(), string, name: \.name)
    }

    func suggestedEntities() async throws -> [AlbumEntity] { await Voice.albums() }
}

// MARK: the intents

struct PlayMusicIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play music"
    static var description = IntentDescription("Plays all your songs, starting with a random one.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let n = try await Voice.play("")
        return .result(dialog: "Playing your \(n) songs")
    }
}

struct PlaySearchIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play songs"
    static var description = IntentDescription("Plays a song, an artist or an album: \"Pulse\", \"Neon Hearts\", \"Pulse by Neon Hearts\".")
    static var openAppWhenRun = false

    @Parameter(title: "Song, artist or album", requestValueDialog: "What should I play?")
    var query: String

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$query)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let n = try await Voice.play(query)
        if n == 1 { return .result(dialog: "Playing \(query)") }
        return .result(dialog: "Playing \(n) songs")
    }
}

struct PlayArtistIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play an artist"
    static var description = IntentDescription("Plays an artist's songs, the most played first.")
    static var openAppWhenRun = false

    @Parameter(title: "Artist", requestValueDialog: "Which artist?")
    var artist: ArtistEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$artist)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let n = try await Voice.playArtist(artist.id)
        return .result(dialog: "Playing \(n) songs by \(artist.name)")
    }
}

struct PlayAlbumIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play an album"
    static var description = IntentDescription("Plays an album from the start.")
    static var openAppWhenRun = false

    @Parameter(title: "Album", requestValueDialog: "Which album?")
    var album: AlbumEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$album)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await Voice.playAlbum(album.id)
        return .result(dialog: "Playing \(album.name)")
    }
}

struct PlayFavouritesIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play favourites"
    static var description = IntentDescription("Shuffles the songs you marked with the heart.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let n = try await Voice.playFavourites()
        return .result(dialog: "Playing your \(n) favourites")
    }
}

struct StartSleepTimerIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Start the sleep timer"
    static var description = IntentDescription("Stops the music after a while, fading out at the end. 0 turns it off.")
    static var openAppWhenRun = false

    @Parameter(title: "Minutes", default: 30)
    var minutes: Int

    static var parameterSummary: some ParameterSummary { Summary("Stop the music in \(\.$minutes) minutes") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = max(0, min(minutes, 600))
        await PlayerCommand.run(.sleep(m))
        if m == 0 { return .result(dialog: "Sleep timer off") }
        return .result(dialog: "The music stops in \(m) minutes")
    }
}

// MARK: Siri's phrases (each must name the app)

struct MP3PlayerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayArtistIntent(), phrases: [
            "Play \(\.$artist) in \(.applicationName)",
            "Play songs by \(\.$artist) in \(.applicationName)",
        ], shortTitle: "Play an artist", systemImageName: "music.mic")
        AppShortcut(intent: PlayAlbumIntent(), phrases: [
            "Play the album \(\.$album) in \(.applicationName)",
            "Play \(\.$album) album in \(.applicationName)",
        ], shortTitle: "Play an album", systemImageName: "square.stack")
        AppShortcut(intent: PlayMusicIntent(), phrases: [
            "Play music in \(.applicationName)",
            "Play some music in \(.applicationName)",
            "Shuffle \(.applicationName)",
        ], shortTitle: "Play music", systemImageName: "shuffle")
        AppShortcut(intent: PlayFavouritesIntent(), phrases: [
            "Play my favourites in \(.applicationName)",
            "Play my favorites in \(.applicationName)",
        ], shortTitle: "Favourites", systemImageName: "heart")
        AppShortcut(intent: PlaySearchIntent(), phrases: [
            "Find a song in \(.applicationName)",
            "Search and play in \(.applicationName)",
        ], shortTitle: "Play a song", systemImageName: "magnifyingglass")
        AppShortcut(intent: StartSleepTimerIntent(), phrases: [
            "Start a sleep timer in \(.applicationName)",
            "Set a sleep timer in \(.applicationName)",
        ], shortTitle: "Sleep timer", systemImageName: "moon.zzz")
    }
}

// MARK: playing

struct VoiceError: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource
}

@MainActor
enum Voice {
    private static var model: AppModel { AppModel.shared }

    /// Tells Siri the artist and album names again (at start and when the app goes to the background).
    static func refresh() {
        MP3PlayerShortcuts.updateAppShortcutParameters()
    }

    static func artists() -> [ArtistEntity] {
        model.library.lib.artists().map { ArtistEntity(id: $0.id, name: $0.name, songs: $0.tracks.count) }
    }

    static func albums() -> [AlbumEntity] {
        model.library.lib.albums()
            .filter { $0.name != Library.UNKNOWN_ALBUM }
            .map { AlbumEntity(id: $0.id, name: $0.name, artist: $0.artist) }
    }

    /// "play <query>" ("" = everything): the number of songs queued.
    static func play(_ query: String) throws -> Int {
        let lib = model.library
        guard let q = VoiceQueue.make(lib.lib, query, plays: lib.plays) else {
            throw VoiceError(localizedStringResource: lib.lib.tracks().isEmpty
                ? "There are no songs in MP3 Player yet"
                : "Nothing in your music matches \(query)")
        }
        model.player.playQueue(q.ids, start: q.start)
        return q.ids.count
    }

    static func playArtist(_ id: String) throws -> Int {
        let lib = model.library
        guard let a = lib.lib.artist(id), !a.tracks.isEmpty else {
            throw VoiceError(localizedStringResource: "That artist is no longer in your music")
        }
        let ids = VoiceQueue.mostPlayedFirst(a.tracks, lib.plays).map(\.id)
        model.player.playQueue(ids, start: 0)
        return ids.count
    }

    static func playAlbum(_ id: String) throws {
        guard let a = model.library.lib.album(id), !a.tracks.isEmpty else {
            throw VoiceError(localizedStringResource: "That album is no longer in your music")
        }
        model.player.playQueue(a.tracks.map(\.id), start: 0)
    }

    static func playFavourites() throws -> Int {
        let lib = model.library
        let ids = lib.favourites.list().filter { lib.lib.peek($0) != nil }.shuffled()
        guard !ids.isEmpty else {
            throw VoiceError(localizedStringResource: "No favourites yet: tap the heart on the player screen")
        }
        model.player.playQueue(ids, start: 0)
        return ids.count
    }
}
