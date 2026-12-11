// The page → app half of the bridge (vendor/mp3player/docs/BRIDGE.md): one WKScriptMessageHandlerWithReply named
// "native" gets {name, args} and replies with the method's result. Services register their methods with `on`.
//
// Order: WebKit delivers messages on the main thread in the order the page sent them, and every handler runs there
// to its end before the next message, so `setFavourite` and then `getFavourites` read back the change. Handlers that
// take long start their work elsewhere and report through a callback (`page.call("__x", ...)`), like on Android.
import Foundation
import WebKit
import MP3Core

/// The arguments of one call, as WebKit hands them over (strings, NSNumber for numbers and booleans).
struct Args {
    let list: [Any]
    func str(_ i: Int) -> String { list.indices.contains(i) ? (list[i] as? String ?? (list[i] as? NSNumber)?.stringValue ?? "") : "" }
    func int(_ i: Int) -> Int { list.indices.contains(i) ? ((list[i] as? NSNumber)?.intValue ?? Int(str(i)) ?? 0) : 0 }
    func double(_ i: Int) -> Double { list.indices.contains(i) ? ((list[i] as? NSNumber)?.doubleValue ?? Double(str(i)) ?? 0) : 0 }
    func bool(_ i: Int) -> Bool { list.indices.contains(i) ? ((list[i] as? NSNumber)?.boolValue ?? (str(i) == "true")) : false }
    /// A JSON text argument, parsed.
    func json(_ i: Int) -> Any? { parseJSON(str(i)) }
    func strings(_ i: Int) -> [String] { (json(i) as? [Any])?.compactMap { $0 as? String } ?? [] }
}

struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
    typealias Handler = (Args) throws -> Any?
    private var handlers: [String: Handler] = [:]
    /// The page, for callbacks. Set by WebViewController.
    weak var page: WebViewController?

    override init() {
        super.init()
        registerDefaults()
    }

    /// Registers a method the page can call. The result is sent back as is: a JSON *string* for JSON results
    /// (use `json(...)`), Bool, Int, Double, String, or nil for nothing.
    func on(_ name: String, _ handler: @escaping Handler) {
        handlers[name] = handler
    }

    /// Runs a callback in the page (see WebViewController.call).
    func call(_ function: String, _ args: Any...) {
        guard let page else { return }
        let list = args.map { json($0) }.joined(separator: ",")
        page.run("window.\(function)&&window.\(function)(\(list))")
    }

    // WebKit calls this on the main thread (the protocol is main-actor isolated in the iOS 17 SDK)
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let name = body["name"] as? String else {
            replyHandler(nil, "bad message")
            return
        }
        let args = Args(list: body["args"] as? [Any] ?? [])
        guard let handler = handlers[name] else {
            // never stay silent: a call without an answer leaves the page's Promise waiting forever
            replyHandler(nil, "not available on iOS yet: \(name)")
            return
        }
        do {
            replyHandler(try handler(args), nil)
        } catch {
            Logs.w("bridge \(name)", error)
            replyHandler(nil, error.localizedDescription)
        }
    }

    /// Methods whose features come in later phases (docs/IOS_PORT_PLAN.md): they answer the way an empty or
    /// switched-off feature does, so the page shows "nothing yet" instead of failing. Services replace them with `on`.
    private func registerDefaults() {
        let emptyObject: Handler = { _ in "{}" }
        let emptyList: Handler = { _ in "[]" }
        let nothing: Handler = { _ in nil }
        // stats and history (ListenLog, phase 3)
        for m in ["getTrackPlays", "getArtistStats", "releaseLookups", "lastCheck", "getListenStats", "getWrapped"] { on(m, emptyObject) }
        on("getHistory", emptyList)
        // sound (phase 2)
        on("getSound", { _ in json(["settings": [String: Any](), "info": ["available": false]]) })
        on("loudnessStatus", { _ in json(["measured": 0, "total": 0, "unsaved": 0]) })
        for m in ["setSound", "measureLoudness", "measureLoudnessStop", "writeReplayGain"] { on(m, nothing) }
        // online features (phase 3)
        on("getScrobble", emptyObject)
        on("getAutoBackup", emptyObject)
        on("getMusicFolders", { _ in json(["folders": [Any]()]) })
        on("getLyrics", { _ in "" })
        on("notificationsEnabled", { _ in false })
        // no downloader on iOS: the page does not call these, but answer anyway
        on("dlJobs", emptyList)
        on("takeSharedLink", { _ in "" })
    }
}
