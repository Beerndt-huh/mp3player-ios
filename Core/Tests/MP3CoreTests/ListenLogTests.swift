// Port of ListenLogTest.java, plus tests for the stored log (stats.json) and its sharing with ArtistStats.
import XCTest
@testable import MP3Core

final class ListenLogTests: XCTestCase {

    private func at(_ y: Int, _ m: Int, _ d: Int) -> Int {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        let date = c.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        return Int(date.timeIntervalSince1970 * 1000)
    }

    private func list(_ o: [String: Any], _ key: String) -> [[String: Any]] {
        (o[key] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }

    private func int(_ o: [String: Any], _ key: String) -> Int? {
        let v = o[key]
        return (v as? Int) ?? (v as? NSNumber)?.intValue
    }

    func testPeriodStartsCountTodayAsDayOne() {
        let now = at(2026, 11, 22)
        XCTAssertEqual("2026-11-22", ListenLog.firstDay(now, 1))
        XCTAssertEqual("2026-11-16", ListenLog.firstDay(now, 7))
        XCTAssertEqual("2026-10-24", ListenLog.firstDay(now, 30))
        XCTAssertEqual("2025-11-23", ListenLog.firstDay(now, 365))
        XCTAssertEqual("", ListenLog.firstDay(now, 0))
    }

    func testSummaryAddsUpTimePlaysAndRanksTopLists() {
        var log: [String: Any] = [:]
        ListenLog.addTime(&log, "2026-11-22", 90_000)
        ListenLog.addTime(&log, "2026-11-22", 30_000)
        ListenLog.addPlay(&log, "2026-11-22", "a.mp3", ["Lumen Drive", "Nova"])
        ListenLog.addPlay(&log, "2026-11-22", "b.mp3", ["Nova"])
        ListenLog.addTime(&log, "2026-11-20", 60_000)
        ListenLog.addPlay(&log, "2026-11-20", "b.mp3", ["Nova"])
        ListenLog.addPlay(&log, "2026-11-20", "b.mp3", ["Nova"])
        ListenLog.addTime(&log, "2026-01-05", 600_000)
        ListenLog.addPlay(&log, "2026-01-05", "old.mp3", ["Old Band"])

        let week = ListenLog.summary(log, "2026-11-16", 10)
        XCTAssertEqual(3, int(week, "minutes"))
        XCTAssertEqual(4, int(week, "plays"))
        XCTAssertEqual(2, int(week, "days"))
        let tracks = list(week, "topTracks")
        XCTAssertEqual("b.mp3", tracks[0]["id"] as? String)
        XCTAssertEqual(3, int(tracks[0], "plays"))
        XCTAssertEqual("a.mp3", tracks[1]["id"] as? String)
        XCTAssertEqual(2, tracks.count)
        let artists = list(week, "topArtists")
        XCTAssertEqual("Nova", artists[0]["name"] as? String)
        XCTAssertEqual(4, int(artists[0], "plays"))
        XCTAssertEqual("Lumen Drive", artists[1]["name"] as? String)

        let all = ListenLog.summary(log, "", 10)
        XCTAssertEqual(13, int(all, "minutes"))
        XCTAssertEqual(3, int(all, "days"))
        XCTAssertEqual(3, list(all, "topTracks").count)
    }

    func testTopListIsCutAndTiesAreAlphabetical() {
        var log: [String: Any] = [:]
        for id in ["c.mp3", "a.mp3", "b.mp3"] { ListenLog.addPlay(&log, "2026-11-22", id, []) }
        let top = list(ListenLog.summary(log, "", 2), "topTracks")
        XCTAssertEqual(2, top.count)
        XCTAssertEqual("a.mp3", top[0]["id"] as? String)
        XCTAssertEqual("b.mp3", top[1]["id"] as? String)
    }

    func testEmptyLogAndBlankNamesGiveZeros() {
        var log: [String: Any] = [:]
        ListenLog.addTime(&log, "2026-11-22", 0)
        ListenLog.addPlay(&log, "2026-11-22", "", [" ", ""])
        let s = ListenLog.summary(log, "", 5)
        XCTAssertEqual(0, int(s, "minutes"))
        XCTAssertEqual(0, int(s, "plays"))
        XCTAssertEqual(0, list(s, "topArtists").count)
    }

    func testPruneAndForgetRemoveOldDaysAndDeletedSongs() {
        var log: [String: Any] = [:]
        ListenLog.addPlay(&log, "2025-01-01", "x.mp3", ["X"])
        ListenLog.addPlay(&log, "2026-11-22", "x.mp3", ["X"])
        ListenLog.addPlay(&log, "2026-11-22", "y.mp3", ["Y"])
        ListenLog.prune(&log, "2026-01-01")
        XCTAssertNil(log["2025-01-01"])
        ListenLog.forget(&log, "x.mp3")
        let top = list(ListenLog.summary(log, "", 5), "topTracks")
        XCTAssertEqual(1, top.count)
        XCTAssertEqual("y.mp3", top[0]["id"] as? String)
    }

    // ------------------------------------------------------------ year in review

    private func year2026() -> [String: Any] {
        var log: [String: Any] = [:]
        // a streak over the month boundary, a gap, then a shorter one
        for day in ["2026-01-30", "2026-01-31", "2026-02-01", "2026-02-02", "2026-02-10", "2026-02-11"] {
            ListenLog.addTime(&log, day, 10 * 60_000)
        }
        ListenLog.addTime(&log, "2026-02-11", 50 * 60_000)          // busiest day: 60 min
        ListenLog.addPlay(&log, "2026-02-11", "a.mp3", ["Nova", "Lumen Drive"])
        ListenLog.addPlay(&log, "2026-02-11", "a.mp3", ["Nova"])
        ListenLog.addPlay(&log, "2026-02-10", "b.mp3", ["Nova"])
        ListenLog.addTime(&log, "2026-11-05", 30 * 60_000)
        ListenLog.addPlay(&log, "2026-11-05", "c.mp3", ["Lumen Drive"])
        // other years must not leak in
        ListenLog.addTime(&log, "2025-12-31", 999 * 60_000)
        ListenLog.addPlay(&log, "2025-12-31", "old.mp3", ["Old Band"])
        ListenLog.addTime(&log, "2027-01-01", 999 * 60_000)
        ListenLog.addPlay(&log, "2027-01-01", "new.mp3", ["New Band"])
        return log
    }

    func testWrappedCountsOnlyThatCalendarYear() {
        let w = ListenLog.wrapped(year2026(), 2026)
        XCTAssertEqual(2026, int(w, "year"))
        XCTAssertEqual(6 * 10 + 50 + 30, int(w, "minutes"))
        XCTAssertEqual(4, int(w, "plays"))
        XCTAssertEqual(7, int(w, "days"))
        XCTAssertEqual(3, int(w, "songs"))
        XCTAssertEqual(2, int(w, "artists"))
        let tracks = list(w, "topTracks")
        XCTAssertEqual("a.mp3", tracks[0]["id"] as? String)
        XCTAssertEqual(2, int(tracks[0], "plays"))
        let artists = list(w, "topArtists")
        XCTAssertEqual("Nova", artists[0]["name"] as? String)
        XCTAssertEqual(3, int(artists[0], "plays"))
        for a in artists { XCTAssertFalse((a["name"] as? String ?? "").hasSuffix("Band")) }
    }

    func testWrappedFindsStreakBusiestDayAndMonths() {
        let w = ListenLog.wrapped(year2026(), 2026)
        XCTAssertEqual(4, int(w, "streak"))                       // 30 Jan - 2 Feb
        XCTAssertEqual("2026-02-11", w["busiest"] as? String)
        XCTAssertEqual(60, int(w, "busiestMinutes"))
        XCTAssertEqual("2026-01-30", w["first"] as? String)
        let m = w["months"] as? [Int] ?? []
        XCTAssertEqual(12, m.count)
        XCTAssertEqual(20, m[0])                                  // January
        XCTAssertEqual(90, m[1])                                  // February: 10 + 10 + 10 + (10 + 50)
        XCTAssertEqual(30, m[10])
        XCTAssertEqual(0, m[5])
        XCTAssertEqual(1, int(w, "topMonth"))
    }

    func testWrappedStreakIsOneForSingleDaysAndTiesGoToTheEarlierBusiestDay() {
        var log: [String: Any] = [:]
        ListenLog.addTime(&log, "2026-03-09", 20 * 60_000)
        ListenLog.addTime(&log, "2026-03-03", 20 * 60_000)
        ListenLog.addTime(&log, "2026-03-20", 5 * 60_000)
        let w = ListenLog.wrapped(log, 2026)
        XCTAssertEqual(1, int(w, "streak"))
        XCTAssertEqual("2026-03-03", w["busiest"] as? String)
    }

    func testWrappedOfAnEmptyYearIsAllZeros() {
        let w = ListenLog.wrapped(year2026(), 2024)
        XCTAssertEqual(0, int(w, "minutes"))
        XCTAssertEqual(0, int(w, "plays"))
        XCTAssertEqual(0, int(w, "days"))
        XCTAssertEqual(0, int(w, "streak"))
        XCTAssertEqual(-1, int(w, "topMonth"))
        XCTAssertEqual("", w["busiest"] as? String)
        XCTAssertEqual("", w["first"] as? String)
        XCTAssertEqual(0, list(w, "topTracks").count)
        XCTAssertEqual(12, (w["months"] as? [Int])?.count)
    }

    func testListeningWithoutACountedPlayStillMakesAnActiveDay() {
        var log: [String: Any] = [:]
        ListenLog.addTime(&log, "2026-06-01", 20_000)              // under 30 s: time only, no counted play
        ListenLog.addPlay(&log, "2026-06-02", "x.mp3", [])
        let w = ListenLog.wrapped(log, 2026)
        XCTAssertEqual(2, int(w, "days"))
        XCTAssertEqual(2, int(w, "streak"))
    }

    // ------------------------------------------------------------ iOS: dates and the stored file

    func testStreakCountsAcrossYearAndLeapDays() {
        XCTAssertEqual(1, ListenLog.epochDay("2024-03-01")! - ListenLog.epochDay("2024-02-29")!)
        XCTAssertEqual(0, ListenLog.epochDay("1970-01-01"))
        XCTAssertNil(ListenLog.epochDay("2025-02-29"))
        XCTAssertNil(ListenLog.epochDay("2026-1-05"))
        var log: [String: Any] = [:]
        for day in ["2028-02-28", "2028-02-29", "2028-03-01"] { ListenLog.addTime(&log, day, 60_000) }
        XCTAssertEqual(3, int(ListenLog.wrapped(log, 2028), "streak"))
    }

    func testStoredLogSharesTheStatsFileWithArtistStats() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("listenlog-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ListenLog(dir), stats = ArtistStats(dir)
        stats.countTrack("a.mp3")
        log.addTime(90_000)
        log.addPlay("a.mp3", ["Nova"])
        stats.countTrack("a.mp3")
        let today = try XCTUnwrap(parseObject(log.summaryJson(1)))
        XCTAssertEqual(2, int(today, "minutes"))
        XCTAssertEqual(1, int(today, "plays"))
        XCTAssertEqual(2, stats.plays("a.mp3"))
        // the Android layout: one prefs file "stats" with JSON strings under "listenlog" and "tracks"
        let prefs = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("stats.json"))) as? [String: Any])
        XCTAssertTrue(prefs["listenlog"] is String)
        XCTAssertTrue(prefs["tracks"] is String)
        log.forget("a.mp3")
        XCTAssertEqual(0, list(try XCTUnwrap(parseObject(log.summaryJson(0))), "topTracks").count)
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        XCTAssertEqual(year, int(try XCTUnwrap(parseObject(log.wrappedJson(year))), "year"))
    }

    private func parseObject(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
}
