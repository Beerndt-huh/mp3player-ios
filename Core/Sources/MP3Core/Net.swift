// Port of Net.java, plus the HTTP helper every online feature used to write for itself.
// Offline mode: one switch that stops every network call the app makes (Deezer look-ups and covers, LRCLIB lyrics,
// scrobbling, release checks, the ListenBrainz comparison). Every request goes through `Net.request`, which asks
// `check()` first. The app loads the switch at start and sets it from the settings (AppInfo, "offline").
//
// Requests are synchronous, like the Java code they replace: call them from a background queue, never the main one.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum Net {

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _offline = false

    public static var offline: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _offline }
        set { lock.lock(); _offline = newValue; lock.unlock(); Logs.i("offline mode \(newValue ? "on" : "off")") }
    }

    public struct OfflineError: LocalizedError {
        public init() {}
        public var errorDescription: String? { "Offline mode is on (Settings → Offline mode)" }
    }

    public struct HTTPError: LocalizedError {
        public let status: Int
        public let text: String
        public var errorDescription: String? { "HTTP \(status)" }
    }

    public static func check() throws {
        if offline { throw OfflineError() }
    }

    public static let userAgent = "MP3Player-iOS"

    /// One answer: the status code and the body (also for error statuses, like getErrorStream in Java).
    public struct Response {
        public let status: Int
        public let body: Data
        public init(status: Int, body: Data) { self.status = status; self.body = body }
        public var text: String { String(decoding: body, as: UTF8.self) }
        public var ok: Bool { (200..<300).contains(status) }
        /// The body as JSON, or nil.
        public var json: Any? { try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) }
    }

    /// Replaces the network in tests: gets the request, returns the answer or throws.
    nonisolated(unsafe) public static var transport: ((URLRequest) throws -> Response)?

    /// Sends a request and waits for the answer (timeout in seconds, like Java's 15 s connect + 20 s read).
    public static func request(_ method: String, _ url: String, headers: [String: String] = [:], body: Data? = nil,
                               timeout: TimeInterval = 30) throws -> Response {
        try check()
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = body
        if let transport { return try transport(r) }

        final class Box: @unchecked Sendable { var result: Result<Response, Error> = .failure(URLError(.unknown)) }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: r) { data, response, error in
            if let error {
                box.result = .failure(error)
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                box.result = .success(Response(status: status, body: data ?? Data()))
            }
            done.signal()
        }
        task.resume()
        done.wait()
        return try box.result.get()
    }

    public static func get(_ url: String, headers: [String: String] = [:]) throws -> Response {
        try request("GET", url, headers: headers)
    }

    /// GET that throws for a status outside 200–299 and returns the body as JSON.
    public static func getJSON(_ url: String, headers: [String: String] = [:]) throws -> Any {
        let r = try get(url, headers: headers)
        guard r.ok else { throw HTTPError(status: r.status, text: r.text) }
        guard let j = r.json else { throw HTTPError(status: r.status, text: "not JSON") }
        return j
    }

    /// Percent-encodes a query value (spaces as %20, & = + ? / escaped).
    public static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
