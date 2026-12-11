// Where things live on the phone, and small JSON files for the app's state.
//
//   Documents/Music/            the songs (visible in the Files app and in Finder, see UIFileSharingEnabled)
//   Application Support/state/  playlists.json, favourites.json, history.json, tags.json, queue.json … (same formats as the Android app,
//                               so backups move between the two)
//   Application Support/trash/  Recently deleted songs (30 days), out of sight of the Files app
//   Caches/covers/              cover thumbnails (made again when missing)
import Foundation
import MP3Core

enum Store {
    static let fm = FileManager.default

    static let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let music = documents.appendingPathComponent("Music", isDirectory: true)
    static let state = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("state", isDirectory: true)
    static let trash = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("trash", isDirectory: true)
    static let covers = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("covers", isDirectory: true)

    /// Creates the folders once at start.
    static func prepare() {
        for dir in [music, state, trash, covers] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    static func stateFile(_ name: String) -> URL { state.appendingPathComponent(name) }

    /// The song file for an id (song ids are file names, as on Android).
    static func song(_ id: String) -> URL { music.appendingPathComponent(id, isDirectory: false) }

    // MARK: JSON text files

    /// The file's text, or nil when it does not exist or cannot be read.
    static func readText(_ name: String) -> String? {
        try? String(contentsOf: stateFile(name), encoding: .utf8)
    }

    /// Writes atomically (a crash never leaves half a file).
    static func writeText(_ name: String, _ text: String) {
        do {
            try Data(text.utf8).write(to: stateFile(name), options: .atomic)
        } catch {
            Logs.w("write \(name)", error)
        }
    }

    static func readJSON(_ name: String) -> Any? {
        guard let d = readText(name)?.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    static func writeJSON(_ name: String, _ value: Any) {
        writeText(name, json(value))
    }
}

/// JSON text for a value made of dictionaries, arrays, strings, numbers, booleans and NSNull.
func json(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value) || value is String || value is NSNumber || value is NSNull,
          let d = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
          let s = String(data: d, encoding: .utf8) else { return "null" }
    return s
}

/// Parses JSON text the page sent; nil when it is not valid.
func parseJSON(_ text: String) -> Any? {
    guard let d = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
}
