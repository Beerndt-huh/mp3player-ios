// The widgets' buttons: play/pause, next, previous. They are AudioPlaybackIntents, so iOS runs them in the app's
// process (starting it in the background if needed), where the player is: the widget extension only shows them.
import AppIntents

struct TogglePlayIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Play or pause"
    static var description = IntentDescription("Plays or pauses the current song.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await PlayerCommand.run(.toggle)
        return .result()
    }
}

struct NextSongIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Next song"
    static var description = IntentDescription("Skips to the next song.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await PlayerCommand.run(.next)
        return .result()
    }
}

struct PreviousSongIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Previous song"
    static var description = IntentDescription("Goes back to the previous song, or the start of this one.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await PlayerCommand.run(.previous)
        return .result()
    }
}

/// The sleep timer switch in Control Center (iOS 18, Widgets.swift): on = 30 minutes, as Android's Quick Settings tile.
@available(iOS 18.0, *)
struct SleepTimerToggleIntent: SetValueIntent, AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Sleep timer"
    static var description = IntentDescription("Stops the music in 30 minutes, or turns the sleep timer off.")
    static let minutes = 30

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        await PlayerCommand.run(.sleep(value ? Self.minutes : 0))
        return .result()
    }
}

enum PlayerCommand {
    case toggle, next, previous
    /// minutes; 0 turns the timer off
    case sleep(Int)

    static func run(_ c: PlayerCommand) async {
        #if WIDGET_EXTENSION
        // not reached: iOS runs audio intents in the app. Nothing to play from here.
        #else
        await MainActor.run {
            let p = AppModel.shared.player
            switch c {
            case .toggle: p.togglePlay()
            case .next: p.next()
            case .previous: p.prev()
            case .sleep(let minutes): p.setSleepTimer(minutes)
            }
        }
        #endif
    }
}
