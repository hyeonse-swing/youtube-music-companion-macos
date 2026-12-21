import XCTest
@testable import YTMusicCompanion

final class LyricsTests: XCTestCase {

    // MARK: - parseLRC

    func testParsesBasicTimestamps() {
        let lines = LRCLIB.parseLRC("[00:12.33] Hello\n[01:05.50] World")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 12.33, accuracy: 0.001)
        XCTAssertEqual(lines[0].text, "Hello")
        XCTAssertEqual(lines[1].time, 65.50, accuracy: 0.001)   // 1:05.50 → 65.5s
        XCTAssertEqual(lines[1].text, "World")
    }

    func testExpandsMultipleTimestampsOnOneLine() {
        // A line can carry several timestamps; each becomes its own entry.
        let lines = LRCLIB.parseLRC("[00:01.00][00:05.00] yo")
        XCTAssertEqual(lines.map(\.time), [1.0, 5.0])
        XCTAssertEqual(Set(lines.map(\.text)), ["yo"])
    }

    func testStripsEnhancedLRCWordTimestampsFromDisplayedText() {
        let lines = LRCLIB.parseLRC("[00:12.00]<00:12.00>Hello <00:12.45>world")
        XCTAssertEqual(lines, [LyricLine(time: 12, text: "Hello world", words: [
            LyricWordCue(offset: 0, character: 0), LyricWordCue(offset: 0.45, character: 6)
        ])])
    }

    func testEnhancedLRCKeepsLineTimingAndUnrelatedAngleBrackets() {
        let raw = "[ar:Artist]\r\n[00:05.00][00:35.00]<00:05.00>안녕 <00:05.65>world\r\n[00:40.00]<note> <00:40.25>again"
        let lines = LRCLIB.parseLRC(raw)
        let repeated = [LyricWordCue(offset: 0, character: 0), LyricWordCue(offset: 0.65, character: 3)]
        XCTAssertEqual(lines, [
            LyricLine(time: 5, text: "안녕 world", words: repeated),
            LyricLine(time: 35, text: "안녕 world", words: repeated),
            LyricLine(time: 40, text: "<note> again", words: [
                LyricWordCue(offset: 0, character: 0), LyricWordCue(offset: 0.25, character: 7)
            ]),
        ])
    }

    func testSortsByTime() {
        let lines = LRCLIB.parseLRC("[00:30.00] late\n[00:05.00] early")
        XCTAssertEqual(lines.map(\.text), ["early", "late"])
    }

    func testTimestampWithNoTextYieldsEmptyLine() {
        // Instrumental break: a bare timestamp → empty text (rendered as ♪), no crash.
        let lines = LRCLIB.parseLRC("[00:10.00]")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 10.0, accuracy: 0.001)
        XCTAssertEqual(lines[0].text, "")
    }

    func testSkipsLinesWithoutTimestamps() {
        // Metadata / untimed lines are ignored.
        let lines = LRCLIB.parseLRC("[ar: Some Artist]\nplain text\n[00:03.00] kept")
        XCTAssertEqual(lines.map(\.text), ["kept"])
    }

    func testEmptyInputYieldsNoLines() {
        XCTAssertTrue(LRCLIB.parseLRC("").isEmpty)
    }

    // MARK: - normalizedArtist

    func testStripsTrailingKoreanParenthetical() {
        XCTAssertEqual(LRCLIB.normalizedArtist("EVERGLOW (에버글로우)"), "EVERGLOW")
        XCTAssertEqual(LRCLIB.normalizedArtist("IZ*ONE (아이즈원)"), "IZ*ONE")
    }

    func testLeavesPlainArtistUntouched() {
        XCTAssertEqual(LRCLIB.normalizedArtist("BTS"), "BTS")
        XCTAssertEqual(LRCLIB.normalizedArtist("Daft Punk"), "Daft Punk")
    }

    func testDoesNotReduceToEmpty() {
        // If stripping would leave nothing, keep the original.
        XCTAssertEqual(LRCLIB.normalizedArtist("(에버글로우)"), "(에버글로우)")
    }

    // MARK: - simplifiedTitle

    func testSimplifiedTitleStripsKoreanSubtitle() {
        XCTAssertEqual(LRCLIB.simplifiedTitle("하늘 위로 Up"), "Up")
        XCTAssertEqual(LRCLIB.simplifiedTitle("사랑 (Love)"), "Love")
    }

    func testSimplifiedTitleLeavesEnglishUntouched() {
        XCTAssertEqual(LRCLIB.simplifiedTitle("DUN DUN"), "DUN DUN")
    }

    func testSimplifiedTitleEmptyForPureHangul() {
        XCTAssertEqual(LRCLIB.simplifiedTitle("안녕"), "")
    }

    // MARK: - baseTitle

    func testBaseTitleDropsTrailingParenthetical() {
        XCTAssertEqual(LRCLIB.baseTitle("FASTLIFE! (acoustique)"), "FASTLIFE!")
        XCTAssertEqual(LRCLIB.baseTitle("Song (feat. X)"), "Song")
    }

    func testBaseTitleLeavesPlainTitleAndKeepsAllParenIfEmptied() {
        XCTAssertEqual(LRCLIB.baseTitle("DUN DUN"), "DUN DUN")     // nothing to drop
        XCTAssertEqual(LRCLIB.baseTitle("(Intro)"), "(Intro)")    // would empty → keep original
    }

    func testBilingualTitleTriesTheFullJapaneseAndEnglishLabels() {
        XCTAssertEqual(
            LRCLIB.titleVariants("鋼の羽根 - Iron Feather"),
            ["鋼の羽根 - Iron Feather", "鋼の羽根", "Iron Feather"]
        )
    }

    // MARK: - containsHangul

    func testDetectsHangul() {
        XCTAssertTrue(LRCLIB.containsHangul([LyricLine(time: 0, text: "안녕하세요")]))
    }

    func testRomanizedIsNotHangul() {
        XCTAssertFalse(LRCLIB.containsHangul([LyricLine(time: 0, text: "annyeong haseyo")]))
        XCTAssertFalse(LRCLIB.containsHangul([LyricLine(time: 0, text: "Yeah, EVERGLOW (whoo)")]))
    }

    // MARK: - lyric candidate labels

    func testCandidateDetectsJapaneseLyrics() {
        let candidate = LyricCandidate(
            id: "lrclib-1",
            title: "鋼の羽根",
            artist: "RADWIMPS",
            album: "鋼の羽根",
            duration: 318,
            lines: [LyricLine(time: 1, text: "一人だけで生きていける強さを")]
        )

        XCTAssertEqual(candidate.script, .japanese)
        XCTAssertEqual(candidate.script.displayName, "Japanese")
    }

    func testCandidateDetectsKoreanAndLatinLyrics() {
        let korean = LyricCandidate(
            id: "lrclib-2", title: "Song", artist: "Artist", album: "", duration: 180,
            lines: [LyricLine(time: 1, text: "안녕하세요")]
        )
        let latin = LyricCandidate(
            id: "lrclib-3", title: "Song", artist: "Artist", album: "", duration: 180,
            lines: [LyricLine(time: 1, text: "konnichiwa")]
        )

        XCTAssertEqual(korean.script, .korean)
        XCTAssertEqual(latin.script, .latin)
    }

    // MARK: - NowPlaying

    func testTrackKeyIncludesAlbumButExcludesDuration() {
        let a = NowPlaying(title: "Song", artist: "Band", album: "X",
                           duration: 180, elapsed: 0, timestamp: 0, isPlaying: true, rate: 1,
                           sourceBundle: "", sourcePID: 0)
        let b = NowPlaying(title: "Song", artist: "Band", album: "X",
                           duration: 999, elapsed: 0, timestamp: 0, isPlaying: true, rate: 1,
                           sourceBundle: "", sourcePID: 0)
        let alternateAlbum = NowPlaying(title: "Song", artist: "Band", album: "Y",
                                        duration: 180, elapsed: 0, timestamp: 0, isPlaying: true, rate: 1,
                                        sourceBundle: "", sourcePID: 0)
        XCTAssertEqual(a.trackKey, b.trackKey)   // duration must not affect identity
        XCTAssertEqual(a.trackKey, "Band|Song|X")
        XCTAssertNotEqual(a.trackKey, alternateAlbum.trackKey)
    }

    func testIsValidRequiresArtistAndTitle() {
        func np(_ artist: String, _ title: String) -> NowPlaying {
            NowPlaying(title: title, artist: artist, album: "", duration: 0,
                       elapsed: 0, timestamp: 0, isPlaying: true, rate: 1,
                       sourceBundle: "", sourcePID: 0)
        }
        XCTAssertTrue(np("Band", "Song").isValid)
        XCTAssertFalse(np("", "Song").isValid)
        XCTAssertFalse(np("Band", "").isValid)
    }
}
