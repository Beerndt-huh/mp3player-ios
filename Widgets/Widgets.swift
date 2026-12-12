// The widgets, as on Android: the player bar (cover, song, previous / play / next) and the round record with the
// cover as its label. On the Lock Screen: cover and song, a play/pause button, and the song in one line. In Control
// Center (iOS 18): the sleep timer switch, like Android's Quick Settings tile.
// The app writes what they show (Shared/NowPlaying.swift); the buttons are App Intents (Shared/PlayerIntents.swift)
// that run in the app. A tap anywhere else opens the app.
import SwiftUI
import WidgetKit
import AppIntents

@main
struct PlayerWidgets: WidgetBundle {
    var body: some Widget {
        PlayerBarWidget()
        RecordWidget()
        LockScreenWidget()
        if #available(iOS 18.0, *) {
            SleepTimerControl()
        }
    }
}

// MARK: Control Center (iOS 18)

@available(iOS 18.0, *)
struct SleepTimerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: NowPlaying.sleepControl, provider: SleepTimerValue()) { on in
            ControlWidgetToggle("Sleep timer", isOn: on, action: SleepTimerToggleIntent()) { isOn in
                let text: String = isOn ? "On" : "\(SleepTimerToggleIntent.minutes) min"
                Label(text, systemImage: isOn ? "moon.zzz.fill" : "moon.zzz")
            }
        }
        .displayName("Sleep timer")
        .description("Stops the music in \(SleepTimerToggleIntent.minutes) minutes, fading out. Tap again to turn it off.")
    }
}

@available(iOS 18.0, *)
struct SleepTimerValue: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool { NowPlaying.load()?.sleepOn ?? false }
}

// MARK: timeline

struct SongEntry: TimelineEntry {
    let date: Date
    let song: NowPlaying
    let cover: UIImage?
    /// false: installed without the App Group (SideStore left it out), so the app cannot tell the widget anything
    let shared: Bool

    static let sample = SongEntry(date: .now, song: NowPlaying(id: "x", title: "Glass Harbour", artist: "Lumen Drive",
                                                                playing: true), cover: nil, shared: true)
}

struct SongProvider: TimelineProvider {
    func placeholder(in context: Context) -> SongEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (SongEntry) -> Void) {
        let e = current()
        completion(context.isPreview && e.song.id.isEmpty ? .sample : e)
    }

    /// One entry: the app asks for a new timeline whenever the song or play/pause changes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<SongEntry>) -> Void) {
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> SongEntry {
        let song = NowPlaying.load() ?? NowPlaying()
        let cover = song.id.isEmpty ? nil : NowPlaying.coverFile.flatMap { UIImage(contentsOfFile: $0.path) }
        return SongEntry(date: .now, song: song, cover: cover, shared: NowPlaying.folder != nil)
    }
}

private let accent = Color(red: 0x1e / 255, green: 0xd7 / 255, blue: 0x60 / 255)    // the page's accent (dark)
private let surface = Color(red: 0.07, green: 0.07, blue: 0.07)

private extension SongEntry {
    var title: String {
        if !shared { return "Open MP3 Player" }
        return song.id.isEmpty ? "Nothing playing" : song.title
    }
    var subtitle: String { shared ? song.artist : "Widgets need the app's App Group" }
}

// MARK: the player bar (home screen, medium)

struct PlayerBarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "player", provider: SongProvider()) { e in
            PlayerBarView(entry: e).containerBackground(surface, for: .widget)
        }
        .configurationDisplayName("Player")
        .description("The song that is playing, with play/pause and skip.")
        .supportedFamilies([.systemMedium])
    }
}

struct PlayerBarView: View {
    let entry: SongEntry

    var body: some View {
        HStack(spacing: 14) {
            CoverView(image: entry.cover, corner: 12)
                .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.headline).foregroundStyle(.white).lineLimit(2)
                Text(entry.subtitle)
                    .font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                Spacer(minLength: 6)
                HStack(spacing: 0) {
                    Button(intent: PreviousSongIntent()) { ControlIcon(name: "backward.fill", size: 20) }
                    Spacer()
                    Button(intent: TogglePlayIntent()) {
                        Image(systemName: entry.song.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(accent))
                    }
                    Spacer()
                    Button(intent: NextSongIntent()) { ControlIcon(name: "forward.fill", size: 20) }
                }
                .buttonStyle(.plain)
                .disabled(!entry.shared)
            }
        }
    }
}

struct ControlIcon: View {
    let name: String
    let size: CGFloat

    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

struct CoverView: View {
    let image: UIImage?
    let corner: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.22), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                    Image(systemName: "music.note").font(.system(size: 30, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: the record (home screen, small)

struct RecordWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "record", provider: SongProvider()) { e in
            RecordView(entry: e).containerBackground(surface, for: .widget)
        }
        .configurationDisplayName("Record")
        .description("A record with the cover as its label. Tap it to play or pause.")
        .supportedFamilies([.systemSmall])
    }
}

struct RecordView: View {
    let entry: SongEntry

    var body: some View {
        ZStack {
            Button(intent: TogglePlayIntent()) {
                Record(cover: entry.cover, playing: entry.song.playing)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .disabled(!entry.shared)
            // the corner buttons skip, as on Android
            VStack {
                Spacer()
                HStack {
                    Button(intent: PreviousSongIntent()) { CornerIcon(name: "backward.fill") }
                    Spacer()
                    Button(intent: NextSongIntent()) { CornerIcon(name: "forward.fill") }
                }
                .buttonStyle(.plain)
                .disabled(!entry.shared)
            }
            .padding(-6)
        }
    }
}

struct CornerIcon: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(Circle().fill(Color(white: 0.2)))
    }
}

/// Black vinyl with fine grooves, a light sheen, the cover as its label and a spindle hole (VinylArt on Android).
struct Record: View {
    let cover: UIImage?
    let playing: Bool
    static let label: CGFloat = 0.36          // the label's share of the record's width, as on Android

    var body: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(Color(white: 0.06))
                // grooves: thin rings from the label to the rim
                ForEach(0..<14, id: \.self) { i in
                    let f = Self.label + (0.97 - Self.label) * CGFloat(i) / 13
                    Circle()
                        .stroke(Color.white.opacity(i % 3 == 0 ? 0.09 : 0.05), lineWidth: 0.6)
                        .frame(width: d * f, height: d * f)
                }
                // the sheen: two light wedges opposite each other
                Circle().fill(AngularGradient(
                    gradient: Gradient(colors: [.clear, .white.opacity(0.13), .clear, .clear, .white.opacity(0.09), .clear, .clear]),
                    center: .center, angle: .degrees(-30)))
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 1)
                // label: the cover
                Group {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        accent
                    }
                }
                .frame(width: d * Self.label, height: d * Self.label)
                .clipShape(Circle())
                // spindle hole
                Circle().fill(Color(white: 0.05))
                    .frame(width: d * 0.04, height: d * 0.04)
                    .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.8))
                // paused: a play mark on the label
                if !playing {
                    Image(systemName: "play.fill")
                        .font(.system(size: d * 0.1, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 3)
                }
            }
            .frame(width: d, height: d)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Lock Screen

struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "lockscreen", provider: SongProvider()) { e in
            LockScreenView(entry: e).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Now playing")
        .description("The song that is playing.")
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct LockScreenView: View {
    let entry: SongEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Button(intent: TogglePlayIntent()) {
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: entry.song.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .disabled(!entry.shared)
        case .accessoryInline:
            Text(entry.song.id.isEmpty || entry.song.artist.isEmpty ? entry.title : "\(entry.song.title) · \(entry.song.artist)")
        default:
            HStack(spacing: 8) {
                CoverView(image: entry.cover, corner: 6)
                    .frame(width: 44, height: 44)
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title).font(.headline).lineLimit(1)
                    Text(entry.subtitle).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
