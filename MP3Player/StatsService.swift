// Listening stats, the year in review and release alerts (BRIDGE.md, "Playlists, favourites, stats" and "Release
// alerts"). The counting and the checks are in MP3Core (ListenLog, ArtistStats, ListenerCompare, ReleaseChecker),
// ported from the Android app; this file feeds them from the player and posts the release notifications.
//
// Android checks for new releases in a periodic job (every ~6 h); here a BGAppRefreshTask asks for the same, and iOS
// decides when it really runs. A tap on a release notification opens the release on Deezer.
import Foundation
import UIKit
import UserNotifications
import BackgroundTasks
import MP3Core

@MainActor
final class StatsService {
    let artists = ArtistStats(Store.state)
    let log = ListenLog(Store.state)
    let releases = ReleaseChecker(Store.state)
    private let compare = ListenerCompare(Store.state)

    /// The ListenBrainz token when scrobbling there is connected ("" if not): the comparison then finds the
    /// artists through the user's account first (Scrobbler.lbToken on Android).
    var listenBrainzToken: () -> String = { "" }

    private let bridge: Bridge
    private let library: Library
    /// Counting and writing the stats, one at a time (PlaybackService's bg executor on Android).
    private let work = DispatchQueue(label: "stats", qos: .utility)
    /// The ListenBrainz comparison (network, slow: MusicBrainz allows one request a second).
    private let net = DispatchQueue(label: "listener compare", qos: .userInitiated)

    /// notificationsEnabled must answer at once: kept from the last getNotificationSettings.
    private var notificationsAllowed = false
    /// Listening time not written yet, and the last tick's song and time (to count only what was played since).
    private var unsavedMs = 0
    private var lastId = ""
    private var lastListenedMs = 0
    private var activeObserver: NSObjectProtocol?

    init(bridge: Bridge, library: Library) {
        self.bridge = bridge
        self.library = library
        register()
        // Android asks for POST_NOTIFICATIONS when the app starts; iOS only asks once, later calls just answer
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, error in
            if let error { Logs.w("notification permission", error) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refreshNotificationSetting() } }
        }
        // back from the system settings: the switch may have changed
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNotificationSetting() }
        }
        ReleaseAlerts.schedule()
    }

    /// Registers the background release check and the notification delegate. Must run before the app finishes
    /// launching (MP3PlayerApp.init), so a tap on a notification that started the app is not lost.
    nonisolated static func registerBackgroundTasks() {
        ReleaseAlerts.register()
    }

    // MARK: from the player

    /// The song counted as played (30 s or half of it): play counts, artist stats, the day's log.
    func played(_ id: String) {
        let lib = library, artists = artists, log = log
        work.async {
            guard let t = lib.find(id) else { return }
            Logs.i("listen counted: " + t.id)
            artists.countTrack(t.id)
            let names = ArtistStats.split(t.artist)
            let changed = !t.artist.isEmpty && artists.countPlay(names)
            log.addPlay(t.id, names)
            if changed { ReleaseAlerts.check() }     // a newly followed artist: look right away, as Android
        }
    }

    /// Every player tick while a song plays: adds what was listened since the last tick, written every 30 s.
    func playing(_ id: String, listenedMs: Int, durationMs: Int) {
        // listenedMs starts again at 0 for a new song (or the same one again)
        let delta = id == lastId && listenedMs >= lastListenedMs ? listenedMs - lastListenedMs : listenedMs
        lastId = id
        lastListenedMs = listenedMs
        unsavedMs += max(0, min(delta, 1000))      // a tick is 200 ms: never count a jump as listening
        if unsavedMs >= 30000 { flush() }
    }

    /// Writes the listening time not saved yet (when the app goes to the background).
    func flush() {
        let ms = unsavedMs
        if ms <= 0 { return }
        unsavedMs = 0
        let log = log
        work.async { log.addTime(ms) }
    }

    /// How often a song was played, for the song details.
    func plays(_ id: String) -> Int {
        artists.plays(id)
    }

    /// A song is gone for good (Recently deleted emptied): its play count and listening stats go too.
    func forget(_ id: String) {
        let artists = artists, log = log
        work.async {
            artists.forgetTrack(id)
            log.forget(id)
        }
    }

    // MARK: notifications

    private func refreshNotificationSetting() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] s in
            let on = ReleaseAlerts.allowed(s.authorizationStatus)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.notificationsAllowed = on } }
        }
    }

    // MARK: bridge

    private func register() {
        let b = bridge, artists = artists, log = log, releases = releases, compare = compare, net = net

        b.on("getTrackPlays") { _ in artists.tracksJson() }
        b.on("getListenStats") { a in log.summaryJson(a.int(0)) }
        b.on("getWrapped") { a in log.wrappedJson(a.int(0)) }
        b.on("compareWrapped") { [unowned self] a in
            let year = a.int(0), list = a.json(1) as? [Any], token = listenBrainzToken()
            let thisYear = Calendar.current.component(.year, from: Date())
            net.async {
                // unreadable artists: {} as on Android (the page then keeps waiting for its year)
                let r = list.map { compare.run(year, thisYear, $0, lbToken: token) } ?? [:]
                DispatchQueue.main.async { MainActor.assumeIsolated { b.call("__wrCompare", r) } }
            }
            return nil
        }

        b.on("getArtistStats") { _ in artists.json() }
        b.on("releaseLookups") { _ in releases.lookupState() }
        b.on("setFollow") { a in
            if artists.setFollow(a.str(0), a.bool(1)) { ReleaseAlerts.check() }
            return nil
        }
        b.on("addArtist") { a in
            if artists.add(a.str(0)) { ReleaseAlerts.check() }
            return nil
        }
        b.on("removeArtist") { a in
            if artists.remove(a.str(0)) { ReleaseAlerts.check() }
            return nil
        }
        b.on("checkNow") { _ in
            ReleaseAlerts.check(done: { res in
                DispatchQueue.main.async { MainActor.assumeIsolated { b.call("__nativeChecked", res, "") } }
            })
            return nil
        }
        b.on("lastCheck") { _ in releases.last() }
        b.on("notificationsEnabled") { [unowned self] _ in
            refreshNotificationSetting()
            return notificationsAllowed
        }
    }
}

/// The release check outside the page: the background task, the notifications and taps on them.
enum ReleaseAlerts {
    static let taskId = "de.mp3player.ios.releases"
    /// Android's job runs every 6 hours; iOS treats this as "not before".
    static let interval: TimeInterval = 6 * 60 * 60

    /// One check at a time (Android's checker executor).
    private static let queue = DispatchQueue(label: "release check", qos: .utility)
    private static let delegate = ReleaseNotificationDelegate()

    static func register() {
        UNUserNotificationCenter.current().delegate = delegate
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: nil) { task in
            refresh(task)
        }
        if !ok { Logs.w("release check: background task not registered") }
    }

    /// Asks for the next background check, unless one is waiting already (like getPendingJob on Android).
    static func schedule() {
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
            if !requests.contains(where: { $0.identifier == taskId }) { submit() }
        }
    }

    private static func submit() {
        let r = BGAppRefreshTaskRequest(identifier: taskId)
        r.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        do {
            try BGTaskScheduler.shared.submit(r)
        } catch {
            Logs.w("release check not scheduled", error)
        }
    }

    private static func refresh(_ task: BGTask) {
        submit()                                   // the next one first, so the checks go on like a periodic job
        let once = Once()
        task.expirationHandler = {
            // out of time: stop before the next artist and end now (iOS ends apps that overrun)
            if once.take() { task.setTaskCompleted(success: false) }
        }
        check(stop: { once.done }, done: { _ in
            if once.take() { task.setTaskCompleted(success: true) }
        })
    }

    static func allowed(_ s: UNAuthorizationStatus) -> Bool {
        switch s {
        case .authorized, .provisional, .ephemeral: return true
        case .denied, .notDetermined: return false
        @unknown default: return false
        }
    }

    /// Checks the followed artists in the background and posts the new releases; done gets the result JSON.
    static func check(stop: @escaping () -> Bool = { false }, done: ((String) -> Void)? = nil) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let canNotify = allowed(s.authorizationStatus)
            queue.async {
                let res = ReleaseChecker(Store.state).run(canNotify: canNotify, notify: post, stop: stop)
                done?(res)
            }
        }
    }

    private static func post(_ r: ReleaseChecker.Release) {
        let c = UNMutableNotificationContent()
        c.title = r.artist
        c.body = "New release: " + r.title
        c.sound = .default
        c.threadIdentifier = "releases"
        // tapping opens the release on Deezer (app or browser); without a link, just this app
        if r.link.hasPrefix("https://") { c.userInfo = ["link": r.link] }
        let req = UNNotificationRequest(identifier: "release-\(r.albumId)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            if let error { Logs.w("release notification", error) }
        }
    }
}

/// Shows release notifications while the app is open too (Android does), and opens the release on a tap.
final class ReleaseNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let link = response.notification.request.content.userInfo["link"] as? String,
           link.hasPrefix("https://"), let url = URL(string: link) {
            DispatchQueue.main.async { MainActor.assumeIsolated { UIApplication.shared.open(url) } }
        }
        completionHandler()
    }
}

/// Ends a background task exactly once, whoever comes first: the check or the expiration.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false

    var done: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDone
    }

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isDone { return false }
        isDone = true
        return true
    }
}
