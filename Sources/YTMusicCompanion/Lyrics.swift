import Foundation

private final class ConcurrentResult<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ initialValue: Value) {
        storedValue = initialValue
    }

    var value: Value {
        lock.withLock { storedValue }
    }

    func store(_ value: Value) {
        lock.withLock { storedValue = value }
    }
}

/// One timestamped lyric line. `Codable` so the disk cache (`LyricsCache`) can
/// persist resolved lyrics between sessions.
struct LyricLine: Equatable, Codable {
    let time: Double   // seconds
    let text: String   // may be empty (instrumental break → shown as ♪)
    // Optional for backwards compatibility with saved and imported plain LRC.
    let words: [LyricWordCue]?

    init(time: Double, text: String, words: [LyricWordCue]? = nil) {
        self.time = time
        self.text = text
        self.words = words
    }
}

enum LyricScript: String, Equatable {
    case japanese
    case korean
    case cjk
    case latin
    case other

    var displayName: String {
        switch self {
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .cjk: "CJK"
        case .latin: "Latin / Romanized"
        case .other: "Other"
        }
    }
}

/// One selectable synced-lyrics result from LRCLIB. Metadata is kept alongside
/// the lines so the settings panel can show why two candidates differ.
struct LyricCandidate: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let lines: [LyricLine]

    var script: LyricScript {
        var hasJapanese = false
        var hasHangul = false
        var hasCJK = false
        var hasLatin = false

        for scalar in lines.lazy.flatMap(\.text.unicodeScalars) {
            let value = scalar.value
            hasJapanese = hasJapanese
                || (0x3040...0x30FF).contains(value)
                || (0x31F0...0x31FF).contains(value)
            hasHangul = hasHangul
                || (0xAC00...0xD7A3).contains(value)
                || (0x1100...0x11FF).contains(value)
                || (0x3130...0x318F).contains(value)
            hasCJK = hasCJK || (0x3400...0x9FFF).contains(value)
            hasLatin = hasLatin
                || (0x0041...0x005A).contains(value)
                || (0x0061...0x007A).contains(value)
        }

        if hasJapanese { return .japanese }
        if hasHangul { return .korean }
        if hasCJK { return .cjk }
        if hasLatin { return .latin }
        return .other
    }
}

/// Fetches synced lyrics from LRCLIB (free, no API key) and parses the LRC format.
enum LRCLIB {
    // LRCLIB politely asks clients to identify themselves. Shared with Artwork's
    // iTunes lookup so both HTTP clients send one consistent User-Agent.
    static let userAgent = AppConfiguration.userAgent

    /// Returns a confidently matched version, an empty list if none matched, or
    /// nil if the request failed. Runs synchronously off the main thread.
    static func fetchSynced(for track: NowPlaying) -> [LyricLine]? {
        guard let candidates = fetchCandidates(for: track) else { return nil }
        return recommendedCandidate(in: candidates, for: track)?.lines ?? []
    }

    /// The user can choose any result, including versions with uncertain metadata.
    static func fetchCandidates(for track: NowPlaying) -> [LyricCandidate]? {
        fetchCandidates(for: track, cancellation: CancellationToken())
    }

    static func recommendedCandidate(
        in candidates: [LyricCandidate],
        for track: NowPlaying
    ) -> LyricCandidate? {
        guard track.duration.isFinite, track.duration > 0 else { return nil }
        let titles = titleMatchKeys(track.title)
        let artists = artistMatchKeys(track.artist)
        return candidates.first { candidate in
            candidate.duration > 0
                && abs(candidate.duration - track.duration) <= 3
                && !titles.isDisjoint(with: titleMatchKeys(candidate.title))
                && !artists.isDisjoint(with: artistMatchKeys(candidate.artist))
        }
    }

    private static func titleMatchKeys(_ title: String) -> Set<String> {
        let labels = title.components(separatedBy: " - ")
        let isBilingual = labels.count == 2 && areBilingual(labels[0], labels[1])
        return Set(([title] + (isBilingual ? labels : [])).map(matchKey).filter { !$0.isEmpty })
    }

    private static func artistMatchKeys(_ artist: String) -> Set<String> {
        let primaryLabel = normalizedArtist(artist)
        let bracketedLabel = String(artist.dropFirst(primaryLabel.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        let labels = areBilingual(primaryLabel, bracketedLabel)
            ? [artist, primaryLabel, bracketedLabel]
            : [artist]
        return Set(labels.map(matchKey).filter { !$0.isEmpty })
    }

    private static func matchKey(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    private static func areBilingual(_ first: String, _ second: String) -> Bool {
        let eastAsian = #"\p{Han}|\p{Hiragana}|\p{Katakana}|\p{Hangul}"#
        let latin = #"\p{Latin}"#
        let firstHasEastAsian = first.range(of: eastAsian, options: .regularExpression) != nil
        let secondHasEastAsian = second.range(of: eastAsian, options: .regularExpression) != nil
        return firstHasEastAsian != secondHasEastAsian
            && (firstHasEastAsian ? second : first).range(of: latin, options: .regularExpression) != nil
    }

    static func fetchCandidates(
        for track: NowPlaying,
        cancellation: CancellationToken
    ) -> [LyricCandidate]? {
        guard !cancellation.isCancelled else { return nil }
        let fullArtist = normalizedArtist(track.artist)
        let first = attempt(track, artist: fullArtist, cancellation: cancellation)
        if !first.candidates.isEmpty { return first.candidates }
        // Collaboration credits ("Sunburn et Nelt.", "X feat. Y") usually aren't how
        // LRCLIB indexes the track — it files it under the lead act ("Sunburn"). Retry
        // with just the lead artist. This runs ONLY after the full credit misses, so a
        // band whose real name contains "and"/"&"/"," ("Florence and the Machine") is
        // matched in full first and never reaches the aggressive split.
        let lead = primaryArtist(fullArtist)
        var failed = first.failed
        if lead != fullArtist {
            guard !cancellation.isCancelled else { return nil }
            let second = attempt(track, artist: lead, cancellation: cancellation)
            if !second.candidates.isEmpty { return second.candidates }
            failed = failed || second.failed
        }
        // No lyrics found. If any underlying request hard-failed transiently, the
        // overall outcome is a failure (nil → don't cache, retry); otherwise every
        // request answered and this is a definitive empty ([] → cache it).
        return failed ? nil : []
    }

    /// One artist spelling, several title spellings, tried in order until one hits:
    ///   1. the exact title;
    ///   2. the Hangul/parenthesis-simplified form — MediaRemote often appends a
    ///      Korean subtitle ("하늘 위로 Up") while LRCLIB stores only "Up";
    ///   3. the base title with a trailing parenthetical dropped — an alternate cut
    ///      like "FASTLIFE! (acoustique)" isn't indexed under that name, so we fall
    ///      back to "FASTLIFE!" and let the duration filter pick the upload whose
    ///      length matches THIS cut (e.g. the 176s acoustic over the 179s studio).
    /// Returns the found lines (nil = none found) plus whether any request failed
    /// transiently.
    private static func attempt(
        _ track: NowPlaying,
        artist: String,
        cancellation: CancellationToken
    ) -> (candidates: [LyricCandidate], failed: Bool) {
        var failed = false
        for title in titleVariants(track.title) {
            guard !cancellation.isCancelled else { return ([], true) }
            let r = resolve(
                track,
                artist: artist,
                title: title,
                cancellation: cancellation
            )
            if !r.candidates.isEmpty { return (r.candidates, false) }
            failed = failed || r.failed
        }
        return ([], failed)
    }

    static func titleVariants(_ title: String) -> [String] {
        let components = title.components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rawTitles = components.count > 1 ? [title] + components : [title]

        var variants: [String] = []
        for candidate in rawTitles + rawTitles.flatMap({
            [simplifiedTitle($0), baseTitle($0)]
        }) where !candidate.isEmpty && !variants.contains(candidate) {
            variants.append(candidate)
        }
        return variants
    }

    /// Resolve for a specific artist + title spelling. Fetches the canonical (`/api/get`)
    /// and search candidates concurrently; the canonical defines the trusted start
    /// time, and a romanised candidate is only swapped in when its timing agrees.
    /// Returns the lines (nil = no usable match) plus whether either concurrent
    /// request hard-failed transiently (so the caller can retry rather than cache).
    private static func resolve(
        _ track: NowPlaying,
        artist norm: String,
        title: String,
        cancellation: CancellationToken
    ) -> (candidates: [LyricCandidate], failed: Bool) {
        let canonicalResult = ConcurrentResult<(candidate: LyricCandidate?, failed: Bool)>((nil, false))
        let searchResult = ConcurrentResult<(candidates: [LyricCandidate], failed: Bool)>(([], false))
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            canonicalResult.store(
                getExact(
                    track,
                    artist: norm,
                    title: title,
                    cancellation: cancellation
                )
            )
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            searchResult.store(
                searchCandidates(
                    track,
                    artist: norm,
                    title: title,
                    cancellation: cancellation
                )
            )
            group.leave()
        }
        group.wait()
        guard !cancellation.isCancelled else { return ([], true) }

        let canonical = canonicalResult.value
        let search = searchResult.value
        let candidates = search.candidates
        // A request that 504'd anywhere here means a no-match could be a false
        // negative, so propagate the failure flag whenever we end up empty-handed.
        let failed = canonical.failed || search.failed

        if let canonicalCandidate = canonical.candidate {
            // The source-script result stays primary. A compatible romanized
            // candidate can still be used as the optional pronunciation layer or
            // chosen manually, but it never replaces the original automatically.
            return (deduplicated([canonicalCandidate] + candidates), false)
        }

        // No canonical → ranked search candidates, if any survived the filters.
        if !candidates.isEmpty { return (deduplicated(candidates), false) }
        return ([], failed)
    }

    /// Drops a trailing parenthetical from a title: "FASTLIFE! (acoustique)" →
    /// "FASTLIFE!", "Song (feat. X)" → "Song". Unlike `simplifiedTitle` (which keeps
    /// the inner text), this removes the whole group, so an alternate cut falls back
    /// to the base track; the duration filter then selects the matching-length upload.
    static func baseTitle(_ title: String) -> String {
        let stripped = title.replacingOccurrences(
            of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
        return stripped.isEmpty ? title : stripped
    }

    /// Strips a trailing parenthetical (e.g. the Korean name) so the artist
    /// matches LRCLIB's canonical entry: "EVERGLOW (에버글로우)" → "EVERGLOW".
    static func normalizedArtist(_ artist: String) -> String {
        let stripped = artist.replacingOccurrences(
            of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
        return stripped.isEmpty ? artist : stripped
    }

    /// The lead act, for a fallback lookup when the full collaboration credit matches
    /// nothing: keeps the part before the first collaboration separator
    /// ("Sunburn et Nelt." → "Sunburn", "A feat. B" → "A"). Only safe because the
    /// caller tries the full credit FIRST — so a real name containing one of these
    /// tokens is matched intact before we ever cut here.
    static func primaryArtist(_ artist: String) -> String {
        // Surrounding spaces (or a leading comma) keep these from matching mid-word.
        let separators = [", ", " et ", " feat. ", " feat ", " ft. ", " ft ",
                          " featuring ", " & ", " x ", " vs. ", " vs ", " with "]
        let lower = artist.lowercased()
        var cut = artist.count
        for sep in separators {
            if let r = lower.range(of: sep) {
                cut = min(cut, lower.distance(from: lower.startIndex, to: r.lowerBound))
            }
        }
        let primary = String(artist.prefix(cut)).trimmingCharacters(in: .whitespaces)
        return primary.isEmpty ? artist : primary
    }

    /// Drops Hangul and parentheses, collapsing whitespace, to recover the
    /// English title LRCLIB indexes under: "하늘 위로 Up" → "Up". Empty if the
    /// title is purely Hangul (caller then keeps the original).
    static func simplifiedTitle(_ title: String) -> String {
        let noHangul = String(title.unicodeScalars.filter { u in
            let v = u.value
            return !((0xAC00...0xD7A3).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v))
        })
        var s = noHangul.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// True if any line contains a Hangul scalar (so romanised lyrics test false).
    static func containsHangul(_ lines: [LyricLine]) -> Bool {
        for line in lines {
            for u in line.text.unicodeScalars {
                let v = u.value
                if (0xAC00...0xD7A3).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - /api/get

    /// Returns the canonical synced lyrics (nil = LRCLIB has no synced canonical
    /// for this query), plus `failed` = the request hard-failed transiently (504
    /// /non-JSON/network) after retries. A `failed` request gives no information,
    /// so the caller must treat "no lyrics anywhere" as a failure, not an empty.
    private static func getExact(
        _ track: NowPlaying,
        artist: String,
        title: String,
        cancellation: CancellationToken
    ) -> (candidate: LyricCandidate?, failed: Bool) {
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        comps.queryItems = [
            .init(name: "artist_name", value: artist),
            .init(name: "track_name", value: title),
            .init(name: "album_name", value: track.album),
            .init(name: "duration", value: String(Int(exactly: track.duration.rounded()) ?? 0)),
        ]
        guard case .value(let json) = getJSON(
            comps.url,
            cancellation: cancellation
        ) else { return (nil, true) }
        // Definitive JSON answer (possibly a 404 object, or a hit without synced
        // lyrics): not a failure, just no usable canonical.
        guard let dict = json as? [String: Any] else { return (nil, false) }
        return (makeCandidate(from: dict), false)
    }

    // MARK: - /api/search

    /// Synced search hits, filtered to the right cut and ranked: exact title
    /// first (so "Dynamite" beats "Dynamite - EDM Remix"), then closest duration.
    /// `failed` = the search request hard-failed transiently after retries (so an
    /// empty candidate list means "nothing found", not "the request died").
    private static func searchCandidates(
        _ track: NowPlaying,
        artist: String,
        title: String,
        cancellation: CancellationToken
    ) -> (candidates: [LyricCandidate], failed: Bool) {
        var comps = URLComponents(string: "https://lrclib.net/api/search")!
        comps.queryItems = [.init(name: "q", value: "\(artist) \(title)")]
        guard case .value(let json) = getJSON(
            comps.url,
            cancellation: cancellation
        ) else { return ([], true) }
        guard let arr = json as? [[String: Any]] else { return ([], false) }

        let wantTitle = title.lowercased()
        let wantArtist = matchKey(artist)
        let scored = arr.compactMap { hit -> (Int, Int, Double, LyricCandidate)? in
            let dur = (hit["duration"] as? NSNumber)?.doubleValue ?? 0
            let delta = dur > 0 && track.duration > 0 ? abs(dur - track.duration) : .infinity
            if delta.isFinite && delta > 7 { return nil }
            guard let candidate = makeCandidate(from: hit) else { return nil }
            let name = (hit["trackName"] as? String ?? "").lowercased()
            let titleRank = name == wantTitle ? 0 : (name.hasPrefix(wantTitle) ? 1 : 2)
            let artistRank = matchKey(candidate.artist) == wantArtist ? 0 : 1
            return (titleRank, artistRank, delta, candidate)
        }
        let ranked = scored
            .sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
            .map(\.3)
        return (ranked, false)
    }

    private static func makeCandidate(from hit: [String: Any]) -> LyricCandidate? {
        guard
            let synced = hit["syncedLyrics"] as? String,
            !synced.isEmpty
        else { return nil }
        let lines = parseLRC(synced)
        guard !lines.isEmpty else { return nil }

        let title = hit["trackName"] as? String ?? ""
        let artist = hit["artistName"] as? String ?? ""
        let album = hit["albumName"] as? String ?? ""
        let duration = (hit["duration"] as? NSNumber)?.doubleValue ?? 0
        let remoteID = (hit["id"] as? NSNumber)?.stringValue
        let fallbackID = [artist, title, album, String(Int(exactly: duration.rounded()) ?? 0)]
            .joined(separator: "|")

        return LyricCandidate(
            id: "lrclib-\(remoteID ?? fallbackID)",
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            lines: lines
        )
    }

    private static func deduplicated(_ candidates: [LyricCandidate]) -> [LyricCandidate] {
        var seen: Set<String> = []
        return candidates.filter { seen.insert($0.id).inserted }
    }

    // MARK: - networking

    /// Outcome of a single LRCLIB request. We must tell a *definitive* answer
    /// (the server replied with valid JSON — even a 404 "track not found" object
    /// counts) from a *transient failure* (504 gateway HTML, an empty body, or a
    /// curl/network error), because only the latter should be retried upstream and
    /// must never be cached as "no lyrics". A parse failure ⇒ transient; a
    /// successful parse ⇒ definitive, even when the JSON is a 404 error object.
    private enum JSONResult {
        case value(Any)   // server replied with parseable JSON (the definitive answer)
        case failure      // 504/non-JSON/empty/network error after retries — retry upstream
    }

    /// Shells out to `curl`. URLSession requests stall to ~8s under this app's
    /// AppKit run loop (bundle-less GUI executable), but a subprocess is immune —
    /// the same reason the MediaRemote bridge uses `osascript`.
    ///
    /// Bounded retry: under the concurrent /api/get + /api/search load LRCLIB
    /// frequently answers a single request with an nginx 504 Gateway Time-out HTML
    /// page (not JSON). That body fails to parse, so we retry a couple of times with
    /// a short backoff — a retry almost always succeeds. We only retry parse
    /// failures: a *valid* JSON body (including LRCLIB's 404 "not found" object) is
    /// a real answer and is returned immediately, never retried.
    private static func getJSON(
        _ url: URL?,
        cancellation: CancellationToken
    ) -> JSONResult {
        guard let url, !cancellation.isCancelled else { return .failure }
        let backoffs: [Double] = [0.3, 0.6]   // delays AFTER attempts 1 and 2; 3 attempts total
        for attempt in 0...backoffs.count {
            guard !cancellation.isCancelled else { return .failure }
            if let json = curlJSON(url, cancellation: cancellation) { return .value(json) }
            // Parse failed (504 HTML, empty body, or curl error) → transient. Back
            // off briefly and retry, unless this was the last attempt.
            if attempt < backoffs.count {
                Thread.sleep(forTimeInterval: backoffs[attempt])
            }
        }
        return .failure
    }

    /// One curl invocation. Returns the parsed JSON, or nil if the body didn't
    /// parse (a 504 HTML page, an empty body, or a curl/network error) — the caller
    /// treats nil as a transient failure worth retrying.
    private static func curlJSON(
        _ url: URL,
        cancellation: CancellationToken
    ) -> Any? {
        guard let result = SubprocessRunner.run(
            executable: "/usr/bin/curl",
            arguments: [
                "-s",
                "--max-time", "10",
                "-H", "User-Agent: \(userAgent)",
                url.absoluteString,
            ],
            timeout: 11,
            cancellation: cancellation
        ), result.succeeded else { return nil }
        return try? JSONSerialization.jsonObject(with: result.output)
    }

    // MARK: - LRC parsing

    /// `[mm:ss.xx]` timestamp tag. Compiled once, reused across every parse.
    private static let tagRegex = try! NSRegularExpression(pattern: #"\[(\d+):(\d{2}(?:\.\d+)?)\]"#)
    /// Parse a repeated line once, keeping its word timings relative to its
    /// first timestamp so repeats and per-line edits stay in sync.
    static func parseLRC(_ raw: String) -> [LyricLine] {
        var out: [LyricLine] = []
        for line in raw.components(separatedBy: .newlines) {
            let ns = line as NSString
            let matches = tagRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let starts = matches.compactMap { LyricWordCue.timestamp(in: ns, match: $0) }
            guard let first = starts.first else { continue }
            let rawText = ns.substring(from: NSMaxRange(last.range))
            let (text, words) = LyricWordCue.parse(rawText, startingAt: first)
            for time in starts {
                out.append(LyricLine(time: time, text: text, words: words))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}
