import XCTest
@testable import YTMusicCompanion

final class LyricManagementTests: XCTestCase {
    func testRecommendationRequiresMatchingRecordingMetadata() {
        let track = NowPlaying(
            title: "鋼の羽根 - Iron Feather", artist: "EVERGLOW (에버글로우)",
            album: "Album", duration: 180, elapsed: 0, timestamp: 0,
            isPlaying: true, rate: 1, sourceBundle: "", sourcePID: 0
        )
        let cover = candidate(id: "cover", title: "Iron Feather", artist: "Another Artist", duration: 180)
        let remix = candidate(id: "remix", title: "Iron Feather (Remix)", artist: "EVERGLOW", duration: 180)
        let longer = candidate(id: "longer", title: "Iron Feather", artist: "EVERGLOW", duration: 185)
        let unknown = candidate(id: "unknown", title: "Iron Feather", artist: "EVERGLOW", duration: 0)
        let emptyArtist = candidate(id: "empty", title: "Iron Feather", artist: "", duration: 180)
        let match = candidate(id: "match", title: "  Iron   Feather  ", artist: "everglow", duration: 181)
        let uncertain = [cover, remix, longer, unknown, emptyArtist]

        XCTAssertNil(LRCLIB.recommendedCandidate(in: uncertain, for: track))
        XCTAssertEqual(LRCLIB.recommendedCandidate(in: uncertain + [match], for: track)?.id, match.id)
        var missingDuration = track
        missingDuration.duration = 0
        XCTAssertNil(LRCLIB.recommendedCandidate(in: [match], for: missingDuration))
    }

    func testTimingDraftValidatesAndPreservesWordCues() throws {
        let target = LyricTrackTarget(playbackID: UUID(), trackKey: "first", name: "First")
        let cues = [LyricWordCue(offset: 0, character: 0), LyricWordCue(offset: 0.4, character: 3)]
        let source = [
            LyricLine(time: 1, text: "한 줄 가사", words: cues),
            LyricLine(time: 2, text: "second"),
        ]
        var draft = LyricTimingDraft(target: target, lines: source)
        XCTAssertFalse(draft.hasChanges)

        for invalid in ["NaN", "-1", "Infinity", "abc", "1e30"] {
            draft.setTime(invalid, at: 0)
            XCTAssertThrowsError(try draft.sortedLines()) {
                XCTAssertEqual($0 as? LyricsFileError, .invalidLineTime)
            }
        }

        draft.setTime(2.501, at: 0)
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(try draft.sortedLines(), [
            source[1],
            LyricLine(time: 2.501, text: source[0].text, words: cues),
        ])
        XCTAssertEqual(draft.originalLines, source)
    }

    private func candidate(id: String, title: String, artist: String, duration: Double) -> LyricCandidate {
        LyricCandidate(
            id: id, title: title, artist: artist, album: "",
            duration: duration, lines: [LyricLine(time: 1, text: "fixture")]
        )
    }
}
