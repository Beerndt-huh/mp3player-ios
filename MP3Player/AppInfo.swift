// The app-level bridge methods: theme, status bar, offline switch, crash note and diagnostics. The diagnostics
// sheet's *Copy report* is the page's own (it copies the text it shows).
import UIKit
import MetricKit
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
        Net.offline = UserDefaults.standard.bool(forKey: "offline")
        bridge.on("getOffline") { _ in Net.offline }
        bridge.on("setOffline") { a in
            UserDefaults.standard.set(a.bool(0), forKey: "offline")
            Net.offline = a.bool(0)
            return nil
        }
        bridge.on("takeShortcut") { _ in QuickActions.take() }
        bridge.on("haptic") { [unowned self] a in haptic(a.str(0)); return nil }
        bridge.on("newCrash") { _ in CrashNote.takeNew() }
        bridge.on("clearCrash") { _ in CrashNote.clear(); return nil }
        bridge.on("diagnostics") { [unowned self] _ in json(diagnostics()) }
    }

    private let impact = UIImpactFeedbackGenerator(style: .medium)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let selection = UISelectionFeedbackGenerator()

    /// The page's haptic(kind): select (a long press picked a song), drag (picked up a queue row), tick (it moved)
    private func haptic(_ kind: String) {
        switch kind {
        case "drag":
            lightImpact.impactOccurred()
            selection.prepare()                 // ticks follow
        case "tick": selection.selectionChanged()
        default: impact.impactOccurred()
        }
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
        if let v = AppInfo.ytdlpVersion { d["ytdlp"] = v }
        return d
    }

    /// The bundled yt-dlp's version, read from its files (asking Python would start it just for this).
    static let ytdlpVersion: String? = {
        let lib = Bundle.main.bundleURL.appendingPathComponent("python/lib")
        guard let py = (try? FileManager.default.contentsOfDirectory(atPath: lib.path))?.first(where: { $0.hasPrefix("python3.") }),
              let text = try? String(contentsOf: lib.appendingPathComponent("\(py)/site-packages/yt_dlp/version.py"), encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("__version__") }) else { return nil }
        return line.split(separator: "'").dropFirst().first.map(String.init)
    }()

    private func deviceModel() -> String {
        var s = utsname()
        uname(&s)
        let id = withUnsafeBytes(of: &s.machine) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(UIDevice.current.model) (\(id))"
    }
}

/// The last crash, kept for the diagnostics sheet (MP3Core.CrashLog, as on Android): an uncaught Objective-C
/// exception is written as the app dies; crashes iOS saw itself (Swift traps, signals, the watchdog) arrive from
/// MetricKit on a later start. Both also go into the recent-problems log. The page hears about a new one once.
enum CrashNote {
    static let dir = Store.state

    static func install() {
        NSSetUncaughtExceptionHandler { e in
            let thread = Thread.isMainThread ? "main" : (Thread.current.name ?? "")
            let trace = "\(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.joined(separator: "\n")
            CrashLog.write(CrashNote.dir, CrashLog.report(thread.isEmpty ? "?" : thread, Int(Date().timeIntervalSince1970 * 1000),
                                                          CrashNote.version, trace))
        }
        MXMetricManager.shared.add(CrashReports.shared)
    }

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    static func text() -> String? {
        let t = CrashLog.last(dir)
        return t.isEmpty ? nil : t
    }

    /// True once after a crash: the page shows a hint.
    static func takeNew() -> Bool { CrashLog.takeNew(dir) }

    static func clear() { CrashLog.clear(dir) }

    /// A crash iOS reported. If the exception handler wrote this crash already (same time span), the report is
    /// added to that note without telling the page a second time.
    static func record(_ c: MXCrashDiagnostic, _ p: MXDiagnosticPayload) {
        var lines = ["Reported by iOS (MetricKit)"]
        if let r = c.exceptionReason { lines.append("\(r.exceptionName): \(r.composedMessage)") }
        var what: [String] = []
        if let x = c.exceptionType { what.append("exception type \(x)") }
        if let x = c.exceptionCode { what.append("code \(x)") }
        if let x = c.signal { what.append("signal \(x)") }
        if !what.isEmpty { lines.append(what.joined(separator: ", ")) }
        if let x = c.terminationReason, !x.isEmpty { lines.append(x) }
        if let x = c.virtualMemoryRegionInfo, !x.isEmpty { lines.append(x) }
        lines.append(frames(c.callStackTree))
        let trace = lines.joined(separator: "\n")
        Logs.w("crash reported by iOS: " + lines.prefix(3).joined(separator: " · "))
        let time = Int(p.timeStampEnd.timeIntervalSince1970 * 1000)
        if let written = CrashLog.written(dir), let old = text(), !old.contains("Reported by iOS"),
           written >= p.timeStampBegin.addingTimeInterval(-60), written <= p.timeStampEnd.addingTimeInterval(60) {
            CrashLog.write(dir, old + "\n\n" + trace, markNew: false)
        } else {
            CrashLog.write(dir, CrashLog.report("crashed", time, c.applicationVersion, trace))
        }
    }

    /// The crashed thread's stack, one frame a line (binary + offset; symbols come from the dSYM).
    private static func frames(_ tree: MXCallStackTree) -> String {
        let data = tree.jsonRepresentation()
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stacks = o["callStacks"] as? [[String: Any]] else { return String(decoding: data, as: UTF8.self) }
        let stack = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks.first
        var lines: [String] = []
        var frame = (stack?["callStackRootFrames"] as? [[String: Any]])?.first
        while let f = frame, lines.count < 200 {
            lines.append("\(lines.count) \(f["binaryName"] as? String ?? "?") + \(f["offsetIntoBinaryTextSegment"] ?? "?")")
            frame = (f["subFrames"] as? [[String: Any]])?.first
        }
        return lines.joined(separator: "\n")
    }
}

/// MetricKit hands over diagnostics (crashes, hangs) from earlier runs, usually at the next start.
final class CrashReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashReports()

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for c in p.crashDiagnostics ?? [] { CrashNote.record(c, p) }
            for h in p.hangDiagnostics ?? [] {
                Logs.w("iOS reported a hang of \(h.hangDuration.formatted()) (version \(h.applicationVersion))")
            }
        }
    }
}
