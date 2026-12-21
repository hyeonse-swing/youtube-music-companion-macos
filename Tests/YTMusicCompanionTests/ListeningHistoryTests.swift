import XCTest
@testable import YTMusicCompanion

@MainActor
final class ListeningHistoryTests: XCTestCase {
    private let zone = TimeZone(identifier: "Asia/Seoul")!

    func testOptInDistinctCountsRestartPrivacyAndErasure() throws {
        let suite = "LocalStats-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monday = date("2026-11-23T00:01:00Z")
        let tuesday = monday.addingTimeInterval(86400)
        let history = ListeningHistory(defaults: defaults, timeZone: zone, now: monday)
        let a = track("Synthetic first")
        let b = track("Synthetic second")
        XCTAssertFalse(history.isEnabled)
        history.record(a, now: monday)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?["localListeningHistory.v1"])
        history.enable()
        var paused = b
        paused.isPlaying = false
        history.record(paused, now: monday)
        history.record(a, now: monday)
        history.record(track("  synthetic   FIRST "), now: monday)
        history.record(a, now: tuesday)
        history.record(b, now: tuesday)
        let restarted = ListeningHistory(defaults: defaults, timeZone: zone, now: tuesday)
        XCTAssertTrue(restarted.isEnabled)
        let week = restarted.summary(for: .week, now: tuesday)
        XCTAssertEqual(week.days.map(\.songs), [1, 2])
        XCTAssertEqual(week.songs, 2)
        XCTAssertEqual(week.artists, 1)
        XCTAssertEqual(week.activeDays, 2)
        let saved = try XCTUnwrap(defaults.data(forKey: "localListeningHistory.v1"))
        XCTAssertNil(saved.range(of: Data(a.title.utf8)))
        XCTAssertNil(saved.range(of: Data(a.artist.utf8)))
        restarted.remove(a)
        XCTAssertEqual(restarted.summary(for: .week, now: tuesday).days.map(\.songs), [0, 1])
        restarted.disableAndErase()
        XCTAssertNil(defaults.data(forKey: "localListeningHistory.v1"))
        XCTAssertFalse(ListeningHistory(defaults: defaults, timeZone: zone).isEnabled)
    }

    func testMondayAndMonthBoundaryUseLocalTime() throws {
        let suite = "LocalStats-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = ListeningHistory(defaults: defaults, timeZone: zone)
        history.enable()
        let sunday = date("2026-11-29T14:59:59Z")
        let monday = date("2026-11-29T15:00:00Z")
        let december = date("2026-11-30T15:00:00Z")
        history.record(track("Sunday"), now: sunday)
        history.record(track("Monday"), now: monday)
        XCTAssertEqual(history.summary(for: .month, now: monday).songs, 2)
        XCTAssertEqual(history.summary(for: .week, now: monday).songs, 1)
        history.record(track("Tuesday"), now: december)
        XCTAssertEqual(history.summary(for: .month, now: december).songs, 1)
        XCTAssertEqual(history.summary(for: .week, now: december).songs, 2)
        history.prune(now: date("2026-12-06T15:00:00Z"))
        XCTAssertEqual(history.summary(for: .month, now: monday).songs, 0)
    }

    private func track(_ title: String) -> NowPlaying {
        NowPlaying(title: title, artist: "Local artist", album: "", duration: 123,
                   elapsed: 10, timestamp: 0, isPlaying: true, rate: 1, sourceBundle: "", sourcePID: 0)
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
}
