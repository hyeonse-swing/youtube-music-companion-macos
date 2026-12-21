import Foundation
import Combine
import CryptoKit

/// Local, opt-in aggregates. They never affect the independently opted-in
/// weekly Discord counter. Keep only the days needed for these two periods.
@MainActor
final class ListeningHistory: ObservableObject {
    enum Period: CaseIterable {
        case week, month
    }

    struct Day: Identifiable {
        let date: Date
        let songs: Int
        var id: Date { date }
    }

    struct Summary {
        let days: [Day]
        let dateRange: ClosedRange<Date>
        let songs: Int
        let artists: Int
        var activeDays: Int { days.filter { $0.songs > 0 }.count }
    }

    private struct Item: Hashable, Codable {
        let artist: Data
        let song: Data
    }

    private struct Archive: Codable {
        var salt = UUID()
        var days: [Int: Set<Item>] = [:]
    }

    private static let key = "localListeningHistory.v1"
    private let defaults: UserDefaults
    private let timeZone: TimeZone
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }

    @Published private var archive: Archive?
    private var lastRecorded: (key: String, date: Int)?
    var isEnabled: Bool { archive != nil }

    init(defaults: UserDefaults = .standard, timeZone: TimeZone = .autoupdatingCurrent, now: Date = Date()) {
        self.defaults = defaults
        self.timeZone = timeZone
        if let data = defaults.data(forKey: Self.key),
           let saved = try? PropertyListDecoder().decode(Archive.self, from: data) {
            archive = saved
            prune(now: now)
        }
    }

    func enable() {
        guard !isEnabled else { return }
        persist(Archive())
    }

    func disableAndErase() {
        lastRecorded = nil
        archive = nil
        defaults.removeObject(forKey: Self.key)
    }

    func record(_ track: NowPlaying, now: Date = Date()) {
        guard isEnabled, track.isPlaying, track.rate > 0 else { return }
        let day = dayKey(now)
        if lastRecorded?.key == track.trackKey && lastRecorded?.date == day { return }
        prune(now: now)
        guard var updated = archive, let item = identity(track, salt: updated.salt) else { return }
        lastRecorded = (track.trackKey, day)
        guard updated.days[day, default: []].insert(item).inserted else { return }
        persist(updated)
    }

    func remove(_ track: NowPlaying) {
        guard var updated = archive, let item = identity(track, salt: updated.salt) else { return }
        lastRecorded = nil
        var changed = false
        for key in Array(updated.days.keys) where updated.days[key]?.contains(item) == true {
            updated.days[key]?.remove(item)
            if updated.days[key]?.isEmpty == true { updated.days[key] = nil }
            changed = true
        }
        if changed { persist(updated) }
    }

    func summary(for period: Period, now: Date = Date()) -> Summary {
        let start = beginning(of: period, now: now)
        var all: Set<Item> = []
        var days: [Day] = []
        for offset in 0..<(period == .week ? 7 : 31) {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start),
                  date <= now else { break }
            let plays = archive?.days[dayKey(date)] ?? []
            all.formUnion(plays)
            days.append(Day(date: date, songs: plays.count))
        }
        let unit: Calendar.Component = period == .week ? .weekOfYear : .month
        let end = calendar.dateInterval(of: unit, for: now)?.end ?? now
        return Summary(days: days, dateRange: start...end, songs: all.count, artists: Set(all.map(\.artist)).count)
    }

    private func beginning(of period: Period, now: Date) -> Date {
        calendar.dateInterval(of: period == .week ? .weekOfYear : .month, for: now)?.start
            ?? calendar.startOfDay(for: now)
    }

    func prune(now: Date) {
        guard var updated = archive else { return }
        let earliest = dayKey(min(beginning(of: .week, now: now), beginning(of: .month, now: now)))
        let expired = updated.days.keys.filter { $0 < earliest }
        guard !expired.isEmpty else { return }
        for key in expired { updated.days[key] = nil }
        persist(updated)
    }

    private func dayKey(_ date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    private func persist(_ value: Archive) {
        guard let data = try? PropertyListEncoder().encode(value) else { return }
        defaults.set(data, forKey: Self.key)
        archive = value
    }

    private func identity(_ track: NowPlaying, salt: UUID) -> Item? {
        func normalized(_ value: String) -> String {
            value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .precomposedStringWithCanonicalMapping.lowercased()
        }
        let artist = normalized(track.artist)
        let title = normalized(track.title)
        guard !artist.isEmpty, !title.isEmpty else { return nil }
        func digest(_ fields: String...) -> Data {
            let raw = salt.uuidString + fields.map { "\($0.utf8.count):\($0)" }.joined()
            return Data(SHA256.hash(data: Data(raw.utf8)))
        }
        return Item(artist: digest("artist", artist), song: digest("song", artist, title))
    }
}
