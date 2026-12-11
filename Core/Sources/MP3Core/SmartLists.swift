// Port of SmartLists.java.
// The self-updating playlists for the car (Android Auto there, CarPlay here): the same lists, in the same order, as
// the phone UI builds in smartLists() (index.html) – except the phone's "Low quality" list, which is for tidying up,
// not for listening. Java read the library, favourites, history and play counts through a Context; here they are
// passed in (the play counts are ArtistStats.trackPlays(), only read for the "Most played" list).
import Foundation

public enum SmartLists {

    public static let PREFIX = "smart:"
    public static let FAVOURITES = "smart:fav"
    public static let HISTORY = "smart:history"
    public static let TOP = "smart:top"
    public static let RECENT = "smart:recent"
    public static let IDS = [FAVOURITES, HISTORY, TOP, RECENT]
    public static let MAX = 50

    /// The list's name, or nil for an unknown id.
    public static func name(_ id: String) -> String? {
        switch id {
        case FAVOURITES: return "Favourites"
        case HISTORY: return "Recently played"
        case TOP: return "Most played"
        case RECENT: return "Recently added"
        default: return nil
        }
    }

    /// plays: file name → number of plays (ArtistStats.trackPlays); evaluated only for TOP.
    public static func tracks(_ id: String, _ lib: Library, _ favourites: Favourites, _ history: History,
                              _ plays: @autoclosure () -> [String: Int]) -> [Library.Track] {
        switch id {
        case FAVOURITES:
            return byIds(lib, favourites.list().reversed())        // newest like first
        case HISTORY:
            return byIds(lib, historyIds(history.json()))
        case TOP:
            return mostPlayed(lib.songsByTitle(), plays())
        case RECENT:
            return recentlyAdded(lib.songsByTitle())
        default:
            return []
        }
    }

    /// The songs behind the file names, in that order; names without a song are left out.
    private static func byIds(_ lib: Library, _ ids: [String]) -> [Library.Track] {
        ids.compactMap { lib.find($0) }
    }

    public static func historyIds(_ json: String) -> [String] {
        var out: [String] = []
        do {
            for item in try Library.parseArray(json) {
                if let o = item as? [String: Any] { out.append(Library.optString(o, "id", "")) }
            }
        } catch {
            Logs.w("history unreadable", error)
        }
        return out
    }

    /// The MAX most played songs; never played ones are left out. byTitle decides ties (the sort is stable).
    public static func mostPlayed(_ byTitle: [Library.Track], _ plays: [String: Int]) -> [Library.Track] {
        let l = byTitle.filter { (plays[$0.id] ?? 0) > 0 }
        return head(Library.sorted(l) { a, b in
            let x = plays[b.id]!, y = plays[a.id]!
            return x < y ? -1 : x == y ? 0 : 1
        })
    }

    /// The MAX newest files.
    public static func recentlyAdded(_ byTitle: [Library.Track]) -> [Library.Track] {
        let l = byTitle.filter { $0.modified > 0 }
        return head(Library.sorted(l) { a, b in b.modified < a.modified ? -1 : b.modified == a.modified ? 0 : 1 })
    }

    private static func head(_ l: [Library.Track]) -> [Library.Track] {
        l.count <= MAX ? l : Array(l.prefix(MAX))
    }
}
