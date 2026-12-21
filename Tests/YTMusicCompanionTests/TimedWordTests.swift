import XCTest
@testable import YTMusicCompanion

final class TimedWordTests: XCTestCase {
    func testPreciseWordBoundariesRespectPlaybackRatherThanTheLineTransitionLead() throws {
        let lines = LRCLIB.parseLRC("[00:03.250] <00:03.550>👩🏽‍💻 <00:04.720>반가워 <00:06.010>hi<00:07.000>")
        let row = try XCTUnwrap(lines.first)
        XCTAssertEqual(row.text, "👩🏽‍💻 반가워 hi")
        func count(_ now: Double) -> Int {
            let progress = LyricKaraokeTimeline.progress(elapsed: now + 0.2, currentIndex: 0, lines: lines,
                                                         trackDuration: 10, wordElapsed: now)
            return LyricKaraokeTimeline.highlightedCharacterCount(in: row.text, progress: progress)
        }
        XCTAssertEqual(count(3.54), 0)
        XCTAssertEqual(count(3.55), 2)
        XCTAssertEqual(count(4.71), 2)
        XCTAssertEqual(count(4.72), 6)
        XCTAssertEqual(count(6.01), row.text.count)
        XCTAssertEqual(count(3.6), 2)
    }

    func testSavedPlainLyricsRemainReadableAndWordCuesRoundTripAfterAnEdit() throws {
        let oldData = Data(#"{"time":1.2,"text":"plain"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LyricLine.self, from: oldData).words)
        let row = try XCTUnwrap(LRCLIB.parseLRC("[00:01.002]<00:01.002>君<00:02.887>と").first)
        let edited = LyricLine(time: 3.012, text: row.text, words: row.words)
        let track = NowPlaying(title: "Example", artist: "Example", album: "", duration: 20,
                               elapsed: 0, timestamp: 0, isPlaying: true, rate: 1, sourceBundle: "", sourcePID: 0)
        let export = LyricsFileDocument.exportedText(lines: [edited], track: track)
        XCTAssertTrue(export.contains("<00:04.897>"))
        XCTAssertEqual(LRCLIB.parseLRC(export), [edited])
        XCTAssertEqual(try JSONDecoder().decode(LyricLine.self, from: JSONEncoder().encode(edited)), edited)
    }

    func testOutOfOrderTagsDoNotCorruptVisibleText() throws {
        let line = try XCTUnwrap(LRCLIB.parseLRC("[00:00.00]<00:02.00>one <00:01.99>two").first)
        XCTAssertEqual(line.text, "one two")
        XCTAssertNil(line.words)
    }
}
