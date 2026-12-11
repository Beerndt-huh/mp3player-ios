// The app-level bridge methods: theme, status bar, offline switch, crash note and diagnostics.
import UIKit
import MP3Core

@MainActor
final class AppInfo {
    private let bridge: Bridge
    /// songs, bytes, albums, artists – filled in by the library
    var libraryCounts: () -> (songs: Int, bytes: Int64, albums: Int, artists: Int) = { (0, 0, 0, 0) }

    init(bridge: Bridge) {
        self.bridge = bridge
        CrashNote.install()
        bridge.on("theme") { [unowned bridge] _ in
            // iOS has no wallpaper colours: only whether the system is dark (BRIDGE.md, theme())
            json(["dark": bridge.page?.traitCollection.userInterfaceStyle != .light])
        }
        bridge.on("setBars") { [unowned self] a in
            // the page's background: light pages get dark status bar text
            let light = a.str(0).lowercased() == "#f7f7f7"
            self.bridge.page?.statusBarStyle = light ? .darkContent : .lightContent
            return nil
        }
        bridge.on("getOffline") { _ in UserDefaults.standard.bool(forKey: "offline") }
        bridge.on("setOffline") { a in UserDefaults.standard.set(a.bool(0), forKey: "offline"); return nil }
        bridge.on("takeShortcut") { _ in "" }                 // home-screen quick actions: phase 4
        bridge.on("newCrash") { _ in CrashNote.takeNew() }
        bridge.on("clearCrash") { _ in CrashNote.clear(); return nil }
        bridge.on("diagnostics") { [unowned self] _ in json(diagnostics()) }
    }

    private func diagnostics() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let c = libraryCounts()
        let playlists = (Store.readJSON("playlists.json") as? [Any])?.count ?? 0
        let covers = (try? Store.fm.contentsOfDirectory(at: Store.covers, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let coverBytes = covers.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        var d: [String: Any] = [
            "version": "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            "android": UIDevice.current.systemVersion,          // the OS version; the key is shared with Android
            "device": deviceModel(),
            "songs": c.songs, "musicBytes": c.bytes, "albums": c.albums, "artists": c.artists,
            "playlists": playlists, "covers": covers.count, "coverBytes": coverBytes,
            "log": Logs.recent(),
        ]
        #if DEBUG
        d["debug"] = true
        #endif
        if let crash = CrashNote.text() { d["crash"] = crash }
        return d
    }

    private func deviceModel() -> String {
        var s = utsname()
        uname(&s)
        let id = withUnsafeBytes(of: &s.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(UIDevice.current.model) (\(id))"
    }
}

/// The last uncaught Objective-C exception, written to a file so the next start can mention it (as on Android).
/// Swift runtime traps are not caught here; MetricKit reports for those come in phase 3.
enum CrashNote {
    static let file = Store.stateFile("crash.txt")
    static let seenKey = "crashSeen"

    static func install() {
        NSSetUncaughtExceptionHandler { e in
            let text = "\(Date())\n\(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.joined(separator: "\n")
            try? Data(text.utf8).write(to: CrashNote.file)
            UserDefaults.standard.set(false, forKey: CrashNote.seenKey)
        }
    }

    static func text() -> String? { try? String(contentsOf: file, encoding: .utf8) }

    /// True once after a crash: the page shows a hint.
    static func takeNew() -> Bool {
        guard text() != nil, !UserDefaults.standard.bool(forKey: seenKey) else { return false }
        UserDefaults.standard.set(true, forKey: seenKey)
        return true
    }

    static func clear() { try? Store.fm.removeItem(at: file) }
}
