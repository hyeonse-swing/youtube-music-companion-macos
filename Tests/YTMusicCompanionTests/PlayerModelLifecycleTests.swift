import XCTest
import Combine
@testable import YTMusicCompanion

@MainActor
final class PlayerModelLifecycleTests: XCTestCase {
    func testDiscordPresenceIsDisabledWhenNoPreferenceIsSaved() {
        let suiteName = "PlayerModelDiscordDefaultTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )

        XCTAssertFalse(model.discordEnabled)
        XCTAssertNil(defaults.object(forKey: "discordEnabled"))
    }

    func testDiscordPresenceUsesSavedEnabledPreference() {
        let suiteName = "PlayerModelDiscordEnabledTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "discordEnabled")

        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )

        XCTAssertTrue(model.discordEnabled)
    }

    func testDiscordPresenceUsesSavedDisabledPreference() {
        let suiteName = "PlayerModelDiscordDisabledTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "discordEnabled")

        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )

        XCTAssertFalse(model.discordEnabled)
    }

    func testStartIsIdempotentAndStopCancelsTheActivePoll() {
        let started = expectation(description: "poll started")
        let cancelled = expectation(description: "poll cancelled")
        let query = BlockingNowPlayingQuery(started: started, cancelled: cancelled)
        let suiteName = "PlayerModelLifecycleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            nowPlayingQuery: query,
            defaults: defaults
        )

        model.start()
        model.start()
        wait(for: [started], timeout: 1)
        model.stop()
        wait(for: [cancelled], timeout: 1)

        XCTAssertEqual(query.callCount, 1)
        XCTAssertTrue(model.runtimeDiagnostics.activeOperations.isEmpty)
    }

    func testStopReleasesModelWhileANonCooperativePollIsStillBlocked() {
        let started = expectation(description: "non-cooperative poll started")
        let query = NonCooperativeNowPlayingQuery(started: started)
        let suiteName = "PlayerModelRetentionTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            query.release()
            defaults.removePersistentDomain(forName: suiteName)
        }
        weak var weakModel: PlayerModel?
        var model: PlayerModel? = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            nowPlayingQuery: query,
            defaults: defaults
        )
        weakModel = model

        model?.start()
        wait(for: [started], timeout: 1)
        model?.stop()
        model = nil

        XCTAssertNil(weakModel)
    }

    func testUnchangedRuntimeDiagnosticsAreNotRepublished() {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let suiteName = "PlayerModelDiagnosticsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let lines = [LyricLine(time: 1, text: "test")]
        LyricsCache.save(lines, for: "diagnostics fixture")
        LyricTranslationCache.save(
            ["테스트"],
            for: "diagnostics fixture",
            targetLanguage: "ko",
            tone: .naturalLyrics,
            sourceLines: lines
        )
        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )
        model.clearSavedLyricsCache()
        XCTAssertEqual(LyricsCache.statistics().fileCount, 0)
        XCTAssertEqual(LyricTranslationCache.statistics().fileCount, 0)
        var publicationCount = 0
        let observation = model.$runtimeDiagnostics
            .dropFirst()
            .sink { _ in publicationCount += 1 }

        model.clearSavedLyricsCache()

        withExtendedLifetime(observation) {}
        XCTAssertEqual(publicationCount, 0)
    }

    func testTrackChangeCancelsThePreviousMetadataLookup() {
        let firstLookupStarted = expectation(description: "first metadata lookup started")
        let firstLookupCancelled = expectation(description: "first metadata lookup cancelled")
        let first = track(title: "First")
        let second = track(title: "Second")
        let query = SequenceNowPlayingQuery(tracks: [first, second])
        let resolver = BlockingMetadataResolver(
            blockedTitle: first.title,
            started: firstLookupStarted,
            cancelled: firstLookupCancelled
        )
        let suiteName = "PlayerModelTrackChangeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        LyricsCache.overrideDirectory = tempDirectory
        LyricsCache.save([LyricLine(time: 0, text: "cached")], for: second.trackKey)
        defer {
            LyricsCache.overrideDirectory = nil
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDirectory)
        }

        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            metadataResolver: resolver,
            nowPlayingQuery: query,
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )

        model.start()
        wait(for: [firstLookupStarted, firstLookupCancelled], timeout: 2)
        model.stop()

        XCTAssertGreaterThanOrEqual(query.callCount, 2)
        XCTAssertTrue(resolver.cancelledTitles.contains(first.title))
    }

    func testCustomLyricsTakePriorityAndCanRestoreSavedOnlineLyrics() throws {
        let current = track(title: "Pinned")
        let suiteName = "PlayerModelCustomLyricsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(suiteName, isDirectory: true)
        LyricsCache.overrideDirectory = tempDirectory.appendingPathComponent("cache")
        CustomLyricsStore.overrideDirectory = tempDirectory.appendingPathComponent("custom")
        LyricsCache.save(
            [LyricLine(time: 0, text: "online")],
            for: current.trackKey
        )
        try CustomLyricsStore.save(
            CustomLyricsDocument(
                sourceName: "pinned.lrc",
                lines: [LyricLine(time: 0, text: "custom")]
            ),
            for: current.trackKey
        )
        defer {
            LyricsCache.overrideDirectory = nil
            CustomLyricsStore.overrideDirectory = nil
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDirectory)
        }

        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [current]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        let loaded = expectation(description: "custom lyrics loaded")
        model.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            XCTAssertEqual(model.lines.first?.text, "custom")
            XCTAssertEqual(model.importedLyrics?.sourceName, "pinned.lrc")
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 1)

        try model.removeLocalLyrics(.imported, target: XCTUnwrap(model.lyricTrackTarget))

        XCTAssertEqual(model.lines.first?.text, "online")
        XCTAssertNil(model.importedLyrics)
        XCTAssertNil(CustomLyricsStore.load(current.trackKey))
        model.stop()
    }

    func testPendingLyricActionsRespectTrackAndExportSnapshot() throws {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let defaults = UserDefaults(suiteName: storage.suite)!
        let a = track(title: "Track A")
        let b = track(title: "Track B")
        let importedA = CustomLyricsDocument(
            sourceName: "A.lrc",
            lines: [LyricLine(time: 1, text: "first")]
        )
        let importedB = CustomLyricsDocument(
            sourceName: "B.lrc",
            lines: [LyricLine(time: 2, text: "second")]
        )
        try CustomLyricsStore.save(importedA, for: a.trackKey)
        try CustomLyricsStore.save(importedB, for: b.trackKey)
        let newFile = storage.root.appendingPathComponent("A-new.lrc")
        try Data("[00:02.50] replacement".utf8).write(to: newFile)
        let model = makeLyricTestModel(tracks: [a, b, a], defaults: defaults)
        model.start()
        defer { model.stop() }
        waitForLyrics { model.lines == importedA.lines }

        let target = try XCTUnwrap(model.lyricTrackTarget)
        let export = try XCTUnwrap(model.lyricsExportSnapshot())
        var draft = try XCTUnwrap(model.makeLyricTimingDraft())
        draft.setTime("1.25", at: 0)
        waitForLyrics { model.lines == importedB.lines }

        XCTAssertThrowsError(try model.importCustomLyrics(from: newFile, target: target)) {
            XCTAssertEqual($0 as? LyricsFileError, .trackChanged)
        }
        XCTAssertThrowsError(try model.removeLocalLyrics(.imported, target: target)) {
            XCTAssertEqual($0 as? LyricsFileError, .trackChanged)
        }
        XCTAssertThrowsError(try model.saveLyricTimingEdits(draft)) {
            XCTAssertEqual($0 as? LyricsFileError, .trackChanged)
        }
        XCTAssertEqual(CustomLyricsStore.load(b.trackKey), importedB)
        XCTAssertNil(CustomLyricsStore.load(b.trackKey, kind: .timingEdits))

        let exportURL = storage.root.appendingPathComponent(export.suggestedFilename)
        try export.write(to: exportURL)
        XCTAssertEqual(exportURL.lastPathComponent, "Artist - Track A.lrc")
        let contents = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(contents.contains("[ti:Track A]"))
        XCTAssertEqual(LRCLIB.parseLRC(contents), importedA.lines)
        waitForLyrics { model.lines == importedA.lines }
        XCTAssertFalse(model.isCurrentLyricTrack(target))
        XCTAssertThrowsError(try model.saveLyricTimingEdits(draft))
        XCTAssertEqual(CustomLyricsStore.load(a.trackKey), importedA)
        XCTAssertNil(CustomLyricsStore.load(a.trackKey, kind: .timingEdits))
    }

    func testManualOnlineSelectionAndTimingEditsLeaveImportedLyricsAvailableAfterRestart() throws {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let defaults = UserDefaults(suiteName: storage.suite)!
        let current = track(title: "Pinned mix")
        let imported = CustomLyricsDocument(
            sourceName: "custom.lrc",
            lines: [
                LyricLine(time: 1, text: "keep this"),
                LyricLine(time: 3, text: "and this"),
            ]
        )
        try CustomLyricsStore.save(imported, for: current.trackKey)
        let online = LyricCandidate(
            id: "manual",
            title: current.title,
            artist: "Alternate Artist",
            album: current.album,
            duration: current.duration,
            lines: [LyricLine(time: 2, text: "online")]
        )
        let model = makeLyricTestModel(tracks: [current], defaults: defaults, candidates: [online])
        model.start()
        defer { model.stop() }
        waitForLyrics { model.lyricVersion == .imported }
        model.setOnlineLyricsEnabled(true)
        model.reloadLyricCandidates()
        waitForLyrics { model.lyricCandidates == [online] }
        XCTAssertEqual(model.lines, imported.lines)
        XCTAssertNil(model.recommendedLyricCandidateID)

        model.selectLyricCandidate(online.id)
        XCTAssertEqual(model.lyricVersion, .online)
        XCTAssertEqual(model.lines, online.lines)
        XCTAssertEqual(CustomLyricsStore.load(current.trackKey), imported)
        model.useLyricVersion(.imported)
        XCTAssertEqual(model.lines, imported.lines)

        var draft = try XCTUnwrap(model.makeLyricTimingDraft())
        draft.setTime("4.5", at: 0)
        XCTAssertEqual(model.lines, imported.lines)
        XCTAssertNil(CustomLyricsStore.load(current.trackKey, kind: .timingEdits))
        try model.saveLyricTimingEdits(draft)
        XCTAssertEqual(model.lines.map(\.time), [3, 4.5])
        XCTAssertEqual(model.lines.map(\.text), ["and this", "keep this"])
        XCTAssertEqual(CustomLyricsStore.load(current.trackKey), imported)
        model.stop()

        let restarted = makeLyricTestModel(tracks: [current], defaults: defaults)
        restarted.start()
        defer { restarted.stop() }
        waitForLyrics { restarted.lyricVersion == .timingEdits }
        XCTAssertEqual(restarted.lines.map(\.time), [3, 4.5])
        restarted.useLyricVersion(.online)
        XCTAssertEqual(restarted.selectedLyricCandidateID, online.id)
        XCTAssertEqual(restarted.lines, online.lines)
        restarted.useLyricVersion(.imported)
        XCTAssertEqual(restarted.lines, imported.lines)
        try restarted.removeLocalLyrics(.timingEdits, target: XCTUnwrap(restarted.lyricTrackTarget))
        XCTAssertEqual(restarted.lines, imported.lines)
        XCTAssertNil(CustomLyricsStore.load(current.trackKey, kind: .timingEdits))
    }

    func testUncertainLyricSearchDoesNotPopulateOverlayOrCache() {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let defaults = UserDefaults(suiteName: storage.suite)!
        let current = track(title: "Same Title")
        let cover = LyricCandidate(
            id: "different-artist",
            title: current.title,
            artist: "Cover Artist",
            album: current.album,
            duration: 181,
            lines: [LyricLine(time: 2, text: "cover")]
        )
        let model = makeLyricTestModel(tracks: [current], defaults: defaults, candidates: [cover])
        model.start()
        defer { model.stop() }
        model.setOnlineLyricsEnabled(true)
        waitForLyrics { model.lyricCandidates == [cover] }

        XCTAssertNil(model.selectedLyricCandidateID)
        XCTAssertTrue(model.lines.isEmpty)
        XCTAssertNil(LyricsCache.load(current.trackKey))

        model.selectLyricCandidate(cover.id)
        XCTAssertEqual(model.lines, cover.lines)
        XCTAssertEqual(LyricsCache.selection(for: current.trackKey)?.candidateID, cover.id)
    }

    func testOnlineLyricsRequireOptInAndDiscardAnInFlightResultWhenDisabled() {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let defaults = UserDefaults(suiteName: storage.suite)!
        let current = track(title: "Uncached track")
        let releaseResponse = DispatchSemaphore(value: 0)
        let requestStarted = expectation(description: "Lookup starts after enabling")
        let requestFinished = expectation(description: "Cancelled lookup returns")
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: LifecyclePresencePublisher()),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [current]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults,
            lyricCandidatesQuery: { _, cancellation in
                requestStarted.fulfill()
                guard releaseResponse.wait(timeout: .now() + 5) == .success else { return nil }
                XCTAssertTrue(cancellation.isCancelled)
                requestFinished.fulfill()
                return [LyricCandidate(
                    id: "late", title: current.title, artist: current.artist, album: current.album,
                    duration: current.duration, lines: [LyricLine(time: 3, text: "fixture")]
                )]
            }
        )
        model.start()
        defer { model.stop() }
        waitForLyrics { model.hasNowPlaying && model.lyricCandidateStatusMessage != nil }
        XCTAssertFalse(model.onlineLyricsEnabled)
        XCTAssertFalse(model.isFetchingLyricCandidates)
        model.reloadLyricCandidates()
        XCTAssertFalse(model.isFetchingLyricCandidates)

        model.setOnlineLyricsEnabled(true)
        wait(for: [requestStarted], timeout: 5)
        XCTAssertTrue(CompanionPreferences(defaults: defaults).onlineLyricsEnabled)
        model.setOnlineLyricsEnabled(false)
        releaseResponse.signal()
        wait(for: [requestFinished], timeout: 5)
        XCTAssertFalse(CompanionPreferences(defaults: defaults).onlineLyricsEnabled)
        XCTAssertFalse(model.isFetchingLyricCandidates)
        XCTAssertTrue(model.lyricCandidates.isEmpty)
        XCTAssertTrue(model.lines.isEmpty)
        XCTAssertNil(LyricsCache.load(current.trackKey))
    }

    func testLegacyManualLyricChoiceRemainsAvailableOffline() throws {
        let storage = LifecycleLyricsStorage()
        defer { storage.restore() }
        let defaults = UserDefaults(suiteName: storage.suite)!
        let current = track(title: "Old Download")
        let offlineLines = [LyricLine(time: 2, text: "saved")]
        LyricsCache.save(offlineLines, for: current.trackKey)
        let cacheFiles = try FileManager.default.contentsOfDirectory(
            at: XCTUnwrap(LyricsCache.overrideDirectory),
            includingPropertiesForKeys: nil
        )
        let legacyFile = try XCTUnwrap(cacheFiles.first)
        let legacyData = try JSONEncoder().encode(offlineLines)
        try legacyData.write(to: legacyFile, options: .atomic)

        XCTAssertNil(LyricsCache.selection(for: current.trackKey))
        XCTAssertEqual(try Data(contentsOf: legacyFile), legacyData)

        var preferences = CompanionPreferences(defaults: defaults)
        preferences.selectLyricCandidate("old-selection", for: current.trackKey)
        let model = makeLyricTestModel(tracks: [current], defaults: defaults)
        model.start()
        defer { model.stop() }
        waitForLyrics { model.lines == offlineLines }
        XCTAssertEqual(model.selectedLyricCandidateID, "old-selection")
        XCTAssertEqual(try Data(contentsOf: legacyFile), legacyData)
    }

    private func makeLyricTestModel(
        tracks: [NowPlaying],
        defaults: UserDefaults,
        candidates: [LyricCandidate] = []
    ) -> PlayerModel {
        PlayerModel(
            presenceController: DiscordPresenceController(publisher: LifecyclePresencePublisher()),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: tracks),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults,
            lyricCandidatesQuery: { _, _ in candidates }
        )
    }

    private func waitForLyrics(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testRomanizationPublishesOnlyTheNewestLyricSnapshot() {
        let suiteName = "PlayerModelRomanizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )

        let newestResult = expectation(description: "newest romanization published")
        let observation = model.$romanizedLines.filter { !$0.isEmpty }.sink { lines in
            XCTAssertEqual(lines, ["Privet mir"])
            newestResult.fulfill()
        }
        model.showsRomanizedLyrics = true
        model.lines = [LyricLine(time: 0, text: "안녕하세요")]
        model.lines = [LyricLine(time: 0, text: "Привет мир")]

        wait(for: [newestResult], timeout: 5)
        withExtendedLifetime(observation) {}
    }

    func testResetLyricLayersReturnsToOriginalOnlyAndPersists() {
        let suiteName = "PlayerModelLayerResetTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )
        model.showsRomanizedLyrics = true
        model.showsTranslatedLyrics = true
        model.translationTargetLanguage = .korean
        model.translationTone = .system

        model.resetLyricLayers()

        XCTAssertFalse(model.showsRomanizedLyrics)
        XCTAssertFalse(model.showsTranslatedLyrics)
        XCTAssertEqual(model.translationTargetLanguage, .system)
        XCTAssertEqual(model.translationTone, .naturalLyrics)
        let restored = CompanionPreferences(defaults: defaults)
        XCTAssertFalse(restored.showsRomanizedLyrics)
        XCTAssertFalse(restored.showsTranslatedLyrics)
        XCTAssertEqual(restored.translationTargetLanguage, .system)
        XCTAssertEqual(restored.translationTone, .naturalLyrics)
    }

    func testManualDiscordPresencePublishesAndReturnsToLiveWithoutPersistence() throws {
        let suiteName = "PlayerModelManualPresenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "discordEnabled")
        let publisher = RecordingLifecyclePresencePublisher()
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publisher),
            defaults: defaults
        )
        var weeklyConfiguration = DiscordPresenceConfiguration.standard
        weeklyConfiguration.showsWeeklyArtistCount = true
        model.applyDiscordPresenceConfiguration(weeklyConfiguration)

        XCTAssertNil(model.publishManualDiscordPresence(.example))
        let session = try XCTUnwrap(model.manualDiscordPresenceSession)
        XCTAssertEqual(publisher.activities.last?.details, ManualDiscordPresence.example.title)
        XCTAssertGreaterThan(session.expiresAt, session.startedAt)
        XCTAssertNil(defaults.data(forKey: "weeklyListeningSnapshot"))

        model.returnToLiveDiscordPresence()

        XCTAssertNil(model.manualDiscordPresenceSession)
        XCTAssertEqual(publisher.clearCount, 1)

        let restored = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: RecordingLifecyclePresencePublisher()
            ),
            defaults: defaults
        )
        XCTAssertNil(restored.manualDiscordPresenceSession)
    }

    func testInvalidManualDiscordPresenceNeverStartsASession() {
        let suiteName = "PlayerModelInvalidManualPresenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let publisher = RecordingLifecyclePresencePublisher()
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publisher),
            defaults: defaults
        )
        var invalid = ManualDiscordPresence.example
        invalid.songURL = "http://example.com/song"

        XCTAssertNotNil(model.publishManualDiscordPresence(invalid))
        XCTAssertNil(model.manualDiscordPresenceSession)
        XCTAssertTrue(publisher.activities.isEmpty)
    }

    func testWeeklySummaryCountsLocalPlaybackBeforeSharingAndDropsHiddenTrack() {
        let suiteName = "PlayerModelWeeklySummaryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let current = track(title: "First")
        let publisher = RecordingLifecyclePresencePublisher()
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publisher),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [current]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        model.appLanguage = .english
        var configuration = DiscordPresenceConfiguration.standard
        configuration.showsWeeklyArtistCount = true
        model.applyDiscordPresenceConfiguration(configuration)
        model.listeningHistory.enable()
        model.start()

        let checked = expectation(description: "local weekly count and privacy")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertEqual(model.discordPreviewWeeklyArtistCount, 1)
            XCTAssertTrue(publisher.activities.isEmpty)
            XCTAssertEqual(model.listeningHistory.summary(for: .week).songs, 1)

            model.discordEnabled = true
            XCTAssertEqual(publisher.activities.last?.state, "Artist · 1 song this week")

            model.setCurrentDiscordTrackPrivate(true)
            XCTAssertNil(model.discordPreviewWeeklyArtistCount)
            XCTAssertEqual(WeeklyListeningStore(defaults: defaults).count(for: current), 0)
            XCTAssertEqual(model.privateDiscordTrackCount, 1)
            XCTAssertEqual(model.listeningHistory.summary(for: .month).songs, 0)

            model.setCurrentDiscordTrackPrivate(false)
            XCTAssertEqual(model.discordPreviewWeeklyArtistCount, 1)
            XCTAssertEqual(model.privateDiscordTrackCount, 0)

            configuration.showsWeeklyArtistCount = false
            model.applyDiscordPresenceConfiguration(configuration)
            XCTAssertEqual(WeeklyListeningStore(defaults: defaults).count(for: current), 0)
            XCTAssertEqual(publisher.activities.last?.state, "Artist")
            model.stop()
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    func testWeeklySummaryUsesCanonicalSourceArtistWithEnrichedScreenLabels() {
        let suiteName = "PlayerModelWeeklyArtistAliasTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let source = track(title: "Source Song")
        let publisher = RecordingLifecyclePresencePublisher()
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publisher),
            metadataResolver: FixedMetadataResolver(metadata: TrackMetadata(
                title: "Screen Song", artist: "Screen Artist", album: "Screen Album"
            )),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [source]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        model.appLanguage = .english
        var configuration = DiscordPresenceConfiguration.standard
        configuration.showsWeeklyArtistCount = true
        model.applyDiscordPresenceConfiguration(configuration)
        model.discordEnabled = true
        model.start()

        let checked = expectation(description: "screen label and source weekly bucket")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertEqual(publisher.activities.last?.details, "Screen Song")
            XCTAssertEqual(publisher.activities.last?.name, "Screen Song - Screen Artist")
            XCTAssertEqual(publisher.activities.last?.state, "Artist · 1 song this week")
            XCTAssertEqual(model.discordPreviewWeeklyArtistCount, 1)
            XCTAssertEqual(WeeklyListeningStore(defaults: defaults).count(for: source), 1)
            model.stop()
            checked.fulfill()
        }
        wait(for: [checked], timeout: 2)
    }

    func testLegacyURLOnlyPrivacyDefersUnresolvedSongAndMigratesExactMatch() {
        let suiteName = "PlayerModelLegacyDiscordPrivacyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let url = URL(string: "https://music.youtube.com/watch?v=private-song")!
        var preferences = CompanionPreferences(defaults: defaults)
        preferences.setDiscordTrackPrivate(true, identifier: url.absoluteString)
        let current = track(title: "Private Song")
        var configuration = DiscordPresenceConfiguration.standard
        configuration.showsWeeklyArtistCount = true

        let unresolvedPublisher = RecordingLifecyclePresencePublisher()
        let unresolved = PlayerModel(
            presenceController: DiscordPresenceController(publisher: unresolvedPublisher),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [current]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        unresolved.listeningHistory.enable()
        unresolved.applyDiscordPresenceConfiguration(configuration)
        unresolved.discordEnabled = true
        unresolved.start()

        let checkedUnresolved = expectation(description: "unknown legacy URL stays private")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertTrue(unresolvedPublisher.activities.isEmpty)
            XCTAssertNil(unresolved.discordPreviewWeeklyArtistCount)
            XCTAssertEqual(unresolved.listeningHistory.summary(for: .week).songs, 0)
            XCTAssertEqual(WeeklyListeningStore(defaults: defaults).count(for: current), 0)
            unresolved.stop()
            checkedUnresolved.fulfill()
        }
        wait(for: [checkedUnresolved], timeout: 2)

        let resolvedPublisher = RecordingLifecyclePresencePublisher()
        let resolved = PlayerModel(
            presenceController: DiscordPresenceController(publisher: resolvedPublisher),
            metadataResolver: FixedMetadataResolver(metadata: TrackMetadata(
                title: current.title, artist: current.artist, album: current.album,
                trackURL: url
            )),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [current]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        resolved.discordEnabled = true
        resolved.start()

        let checkedResolved = expectation(description: "exact URL stays hidden after migration")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertTrue(resolvedPublisher.activities.isEmpty)
            XCTAssertNil(resolved.discordPreviewWeeklyArtistCount)
            XCTAssertEqual(resolved.listeningHistory.summary(for: .month).songs, 0)
            XCTAssertEqual(resolved.privateDiscordTrackCount, 1)
            XCTAssertFalse(CompanionPreferences(defaults: defaults).hasUnboundDiscordPrivateTracks)
            XCTAssertTrue(CompanionPreferences(defaults: defaults).isDiscordTrackPrivate(
                identifier: url.absoluteString
            ))
            resolved.stop()
            checkedResolved.fulfill()
        }
        wait(for: [checkedResolved], timeout: 2)

        let publicPublisher = RecordingLifecyclePresencePublisher()
        let publicTrack = track(title: "Unrelated Public Song")
        let publicModel = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publicPublisher),
            metadataResolver: ImmediateMetadataResolver(),
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [publicTrack]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults
        )
        publicModel.discordEnabled = true
        publicModel.start()
        let checkedPublic = expectation(description: "known private song does not block another song")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertEqual(publicPublisher.activities.last?.details, "Unrelated Public Song")
            XCTAssertEqual(publicPublisher.activities.last?.name,
                           "Unrelated Public Song - Artist")
            XCTAssertEqual(publicModel.discordPreviewWeeklyArtistCount, 1)
            publicModel.stop()
            checkedPublic.fulfill()
        }
        wait(for: [checkedPublic], timeout: 2)
    }

    func testOverlayPresetAppliesRecommendedSizeAndCanResetAppearance() {
        let suiteName = "PlayerModelOverlayAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = PlayerModel(
            presenceController: DiscordPresenceController(
                publisher: LifecyclePresencePublisher()
            ),
            defaults: defaults
        )

        model.applyOverlayPreset(.focused)
        model.karaokeModeEnabled = true

        XCTAssertEqual(model.overlayPreset, .focused)
        XCTAssertEqual(model.lyricsFontSize, 36)
        XCTAssertTrue(model.karaokeModeEnabled)

        model.resetOverlayAppearance()

        XCTAssertEqual(model.overlayPreset, .balanced)
        XCTAssertEqual(model.lyricsFontSize, 30)
        XCTAssertFalse(model.karaokeModeEnabled)
    }

    private func track(title: String) -> NowPlaying {
        NowPlaying(
            title: title,
            artist: "Artist",
            album: "Album",
            duration: 180,
            elapsed: 10,
            timestamp: Date().timeIntervalSince1970,
            isPlaying: true,
            rate: 1,
            sourceBundle: "com.google.Chrome.app.cinhimbnkkaeohfgghhklpknlkffjgod",
            sourcePID: 0
        )
    }
    func testSongLinkAppearsWhenTheSameTrackGainsAWatchURL() {
        let suiteName = "PlayerModelSongLinkRetryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let source = track(title: "Source Song")
        let url = URL(string: "https://music.youtube.com/watch?v=abc123")!
        let resolver = LinkAfterPlayerPageMetadataResolver(url: url)
        let publisher = RecordingLifecyclePresencePublisher()
        let model = PlayerModel(
            presenceController: DiscordPresenceController(publisher: publisher),
            metadataResolver: resolver,
            nowPlayingQuery: SequenceNowPlayingQuery(tracks: [source]),
            artworkQuery: EmptyArtworkQuery(),
            defaults: defaults,
            metadataRetryInterval: 0
        )
        model.discordEnabled = true
        model.start()
        defer { model.stop() }

        wait(for: [resolver.secondResolution], timeout: 4)
        let published = expectation(description: "same-track link republished")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            XCTAssertNil(publisher.activities.first?.detailsURL)
            XCTAssertEqual(publisher.activities.last?.detailsURL, url)
            XCTAssertEqual(model.discordPreviewTrack?.trackURL, url)
            published.fulfill()
        }
        wait(for: [published], timeout: 2)
    }
}

private struct LifecycleLyricsStorage {
    let suite = "LifecycleLyricsTests.\(UUID().uuidString)"
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LifecycleLyrics-\(UUID().uuidString)", isDirectory: true)

    private let previousCache = LyricsCache.overrideDirectory
    private let previousTranslations = LyricTranslationCache.overrideDirectory
    private let previousLocalLyrics = CustomLyricsStore.overrideDirectory

    init() {
        LyricsCache.overrideDirectory = root.appendingPathComponent("downloads")
        LyricTranslationCache.overrideDirectory = root.appendingPathComponent("translations")
        CustomLyricsStore.overrideDirectory = root.appendingPathComponent("local")
    }

    func restore() {
        LyricsCache.overrideDirectory = previousCache
        LyricTranslationCache.overrideDirectory = previousTranslations
        CustomLyricsStore.overrideDirectory = previousLocalLyrics
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

private struct ImmediateMetadataResolver: TrackMetadataResolving {
    func resolve(for track: NowPlaying) -> TrackMetadata? {
        track.metadata
    }
}

private final class BlockingNowPlayingQuery: NowPlayingQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private let started: XCTestExpectation
    private let cancelled: XCTestExpectation
    private var calls = 0

    init(started: XCTestExpectation, cancelled: XCTestExpectation) {
        self.started = started
        self.cancelled = cancelled
    }

    var callCount: Int {
        lock.withLock { calls }
    }

    func query(cancellation: CancellationToken) -> NowPlaying? {
        lock.withLock { calls += 1 }
        started.fulfill()

        let semaphore = DispatchSemaphore(value: 0)
        let registration = cancellation.register { [cancelled] in
            cancelled.fulfill()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        registration.invalidate()
        return nil
    }
}

private final class NonCooperativeNowPlayingQuery: NowPlayingQuerying, @unchecked Sendable {
    private let started: XCTestExpectation
    private let semaphore = DispatchSemaphore(value: 0)

    init(started: XCTestExpectation) {
        self.started = started
    }

    func query(cancellation: CancellationToken) -> NowPlaying? {
        started.fulfill()
        semaphore.wait()
        return nil
    }

    func release() {
        semaphore.signal()
    }
}

private final class LifecyclePresencePublisher: PresencePublishing {
    let isConfigured = true

    func setActivity(_ activity: PresenceActivity, completion: ((Bool) -> Void)?) {
        completion?(true)
    }

    func clear() {}
    func disconnect() {}

}

private final class RecordingLifecyclePresencePublisher: PresencePublishing {
    let isConfigured = true
    private(set) var activities: [PresenceActivity] = []
    private(set) var clearCount = 0

    func setActivity(_ activity: PresenceActivity, completion: ((Bool) -> Void)?) {
        activities.append(activity)
        completion?(true)
    }

    func clear() {
        clearCount += 1
    }

    func disconnect() {}
}

private final class SequenceNowPlayingQuery: NowPlayingQuerying, @unchecked Sendable {
    private let lock = NSLock()
    private let tracks: [NowPlaying]
    private var calls = 0

    init(tracks: [NowPlaying]) {
        self.tracks = tracks
    }

    var callCount: Int {
        lock.withLock { calls }
    }

    func query(cancellation: CancellationToken) -> NowPlaying? {
        lock.withLock {
            let index = min(calls, tracks.count - 1)
            calls += 1
            return tracks[index]
        }
    }
}

private struct FixedMetadataResolver: TrackMetadataResolving {
    let metadata: TrackMetadata

    func resolve(for track: NowPlaying) -> TrackMetadata? { metadata }
}

private final class LinkAfterPlayerPageMetadataResolver: TrackMetadataResolving, @unchecked Sendable {
    let secondResolution = XCTestExpectation(description: "watch URL resolved")
    private let lock = NSLock()
    private let url: URL
    private var calls = 0

    init(url: URL) { self.url = url }

    func resolve(for track: NowPlaying) -> TrackMetadata? {
        let call = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        if call == 2 { secondResolution.fulfill() }
        return TrackMetadata(
            title: "Screen Song",
            artist: "Screen Artist",
            album: "Screen Album",
            trackURL: call == 1 ? nil : url
        )
    }
}

private final class BlockingMetadataResolver: TrackMetadataResolving, @unchecked Sendable {
    private let lock = NSLock()
    private let blockedTitle: String
    private let started: XCTestExpectation
    private let cancelled: XCTestExpectation
    private var cancelledValues: Set<String> = []

    init(
        blockedTitle: String,
        started: XCTestExpectation,
        cancelled: XCTestExpectation
    ) {
        self.blockedTitle = blockedTitle
        self.started = started
        self.cancelled = cancelled
    }

    var cancelledTitles: Set<String> {
        lock.withLock { cancelledValues }
    }

    func resolve(for track: NowPlaying) -> TrackMetadata? {
        track.metadata
    }

    func resolve(for track: NowPlaying, cancellation: CancellationToken) -> TrackMetadata? {
        guard track.title == blockedTitle else { return track.metadata }

        started.fulfill()
        let semaphore = DispatchSemaphore(value: 0)
        let registration = cancellation.register { [weak self, cancelled] in
            _ = self?.lock.withLock { self?.cancelledValues.insert(track.title) }
            cancelled.fulfill()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5)
        registration.invalidate()
        return nil
    }
}

private struct EmptyArtworkQuery: NowPlayingArtworkQuerying {
    func query() -> NowPlayingArtwork? { nil }

    func query(cancellation: CancellationToken) -> NowPlayingArtwork? {
        nil
    }
}
