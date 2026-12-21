import Foundation
import CryptoKit

struct LyricsCacheStatistics: Equatable {
    let fileCount: Int
    let totalBytes: Int

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)
    }
}

struct SavedOnlineLyrics: Codable {
    let candidateID: String?
    let lines: [LyricLine]
}

/// On-disk persistence for resolved lyrics, layered behind `PlayerModel`'s
/// in-memory `lyricsCache`. We mostly replay our own library, and LRCLIB is
/// often slow (and 504s under concurrent load), so a track resolved once should
/// load instantly — and offline — on every later play, across app restarts.
///
/// One JSON file per track under Caches, named by a SHA-256 of the `trackKey`
/// (which is free-form `"artist|title|album"` and can't be a filename directly). This
/// stores the selected online candidate alongside its lines. PlayerModel writes
/// only manually selected or confidently matched candidates. A legacy line-only
/// entry can restore a remembered manual choice. Automatic results created
/// before matching was validated are resolved again when a track plays.
///
/// Caches (not Application Support) is deliberate: this is re-derivable data, so
/// it's fine for the OS to purge it under disk pressure — we just refetch.
enum LyricsCache {
    private static let maximumFileCount = 1_000
    private static let maximumTotalBytes = 50 * 1_024 * 1_024
    private static let statisticsLock = NSLock()
    private static var cachedStatistics: LyricsCacheStatistics?

    /// Storage directory override for tests. nil → the default Caches location.
    static var overrideDirectory: URL? {
        didSet { invalidateStatistics() }
    }

    /// The default Caches location, resolved and created exactly once per process
    /// (lazy `static let` is thread-safe). nil only if the Caches directory itself
    /// can't be located, in which case caching no-ops silently.
    private static let defaultDirectory: URL? = {
        guard let base = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent(
            "\(AppConfiguration.cacheDirectoryName)/lyrics",
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Resolve (and ensure) the cache directory. The default path is created once
    /// (above); a test `overrideDirectory` is created on demand since it changes
    /// per test. Returns nil only when no Caches directory exists.
    private static func directory() -> URL? {
        guard let dir = overrideDirectory else { return defaultDirectory }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(for trackKey: String) -> URL? {
        guard let dir = directory() else { return nil }
        let digest = SHA256.hash(data: Data(trackKey.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name).appendingPathExtension("json")
    }

    static func load(_ trackKey: String) -> [LyricLine]? {
        selection(for: trackKey)?.lines
    }

    static func selection(
        for trackKey: String,
        legacyCandidateID: String? = nil
    ) -> SavedOnlineLyrics? {
        guard let url = fileURL(for: trackKey),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        if let selection = try? decoder.decode(SavedOnlineLyrics.self, from: data) {
            return selection
        }
        if let lines = try? decoder.decode([LyricLine].self, from: data) {
            guard let legacyCandidateID else { return nil }
            return SavedOnlineLyrics(candidateID: legacyCandidateID, lines: lines)
        }

        statisticsLock.withLock {
            // A concurrent save can replace what we just read.
            if (try? Data(contentsOf: url)) == data {
                try? FileManager.default.removeItem(at: url)
            }
            cachedStatistics = nil
        }
        return nil
    }

    /// A write failure leaves the current selection usable for this session.
    static func save(_ lines: [LyricLine], for trackKey: String, candidateID: String? = nil) {
        guard let url = fileURL(for: trackKey),
              let data = encodedData(SavedOnlineLyrics(candidateID: candidateID, lines: lines)) else {
            return
        }
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        statisticsLock.withLock {
            cachedStatistics = nil
            pruneIfNeededLocked()
        }
    }

    static func statistics() -> LyricsCacheStatistics {
        statisticsLock.withLock {
            if let cachedStatistics {
                return cachedStatistics
            }
            let files = cachedFiles()
            let statistics = LyricsCacheStatistics(
                fileCount: files.count,
                totalBytes: files.reduce(0) { $0 + $1.size }
            )
            cachedStatistics = statistics
            return statistics
        }
    }

    static func clear() {
        statisticsLock.withLock {
            cachedFiles().forEach { try? FileManager.default.removeItem(at: $0.url) }
            cachedStatistics = nil
        }
    }

    private struct CachedFile {
        let url: URL
        let size: Int
        let modifiedAt: Date
    }

    private static func cachedFiles() -> [CachedFile] {
        guard let directory = directory() else { return [] }
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .fileSizeKey,
            .isRegularFileKey,
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return CachedFile(
                url: url,
                size: values.fileSize ?? 0,
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
        }
    }

    /// Caller must hold `statisticsLock` so an older directory scan cannot
    /// overwrite statistics produced by a newer save or clear.
    private static func pruneIfNeededLocked() {
        var files = cachedFiles()
        var totalBytes = files.reduce(0) { $0 + $1.size }
        guard files.count > maximumFileCount || totalBytes > maximumTotalBytes else {
            cachedStatistics = LyricsCacheStatistics(
                fileCount: files.count,
                totalBytes: totalBytes
            )
            return
        }

        files.sort { $0.modifiedAt < $1.modifiedAt }
        var remainingFileCount = files.count
        var index = 0
        while
            (remainingFileCount > maximumFileCount || totalBytes > maximumTotalBytes),
            index < files.count
        {
            let oldest = files[index]
            index += 1
            do {
                try FileManager.default.removeItem(at: oldest.url)
                remainingFileCount -= 1
                totalBytes = max(0, totalBytes - oldest.size)
            } catch {
                continue
            }
        }
        cachedStatistics = LyricsCacheStatistics(
            fileCount: remainingFileCount,
            totalBytes: totalBytes
        )
    }

    private static func invalidateStatistics() {
        statisticsLock.withLock { cachedStatistics = nil }
    }

    private static func encodedData<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(value)
    }
}
