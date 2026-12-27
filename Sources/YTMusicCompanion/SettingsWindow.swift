import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General"
    case lyrics = "Lyrics"
    case metadata = "Metadata"
    case discord = "Discord"
    case listening = "Listening"
    case diagnostics = "Diagnostics"

    var id: Self { self }
}

private struct CompanionSettingsView: View {
    @ObservedObject var model: PlayerModel
    let showPlayerSetup: () -> Void
    @State private var selectedTab = SettingsTab.general

    var body: some View {
        VStack(spacing: 12) {
            Picker("Settings section", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 630)

            selectedContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .frame(minWidth: 680, idealWidth: 720, minHeight: 600, idealHeight: 650)
        .environment(\.locale, model.appLanguage.locale)
    }

    @ViewBuilder
    private var selectedContent: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsView(model: model, showPlayerSetup: showPlayerSetup)
        case .lyrics:
            LyricsSettingsView(model: model)
        case .metadata:
            MetadataSettingsView(model: model)
        case .discord:
            DiscordSettingsView(model: model)
        case .listening:
            ListeningDashboard(history: model.listeningHistory)
        case .diagnostics:
            DiagnosticsSettingsView(model: model)
        }
    }
}

private struct GeneralSettingsView: View {
    @ObservedObject var model: PlayerModel
    let showPlayerSetup: () -> Void

    var body: some View {
        Form {
            Section("YouTube Music") {
                Button("Set Up YouTube Music…", action: showPlayerSetup)
            }

            Section("Language & Region") {
                Picker("App language", selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(displayName(for: language)).tag(language)
                    }
                }

                LabeledContent("Current interface language") {
                    Text(currentLanguageName)
                        .foregroundStyle(.secondary)
                }

                Text(
                    AppLocalization.string(
                        "System Default follows the first supported language in macOS. "
                            + "Changes apply immediately and do not affect lyric translation.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("Use System Language") {
                        model.appLanguage = .system
                    }
                    .disabled(model.appLanguage == .system)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func displayName(for language: AppLanguage) -> String {
        guard language == .system else { return language.nativeDisplayName }
        return AppLocalization.string(
            language.nativeDisplayName,
            language: model.appLanguage
        )
    }

    private var currentLanguageName: String {
        let identifier = model.appLanguage.resolvedIdentifier
        let language = Locale(identifier: identifier)
        return language.localizedString(forLanguageCode: identifier)
            ?? identifier
    }
}

private struct SettingsEmptyState: View {
    let title: String
    let systemImage: String
    let description: String
    let language: AppLanguage

    var body: some View {
        AppContentUnavailableView(
            verbatimTitle: AppLocalization.string(title, language: language),
            systemImage: systemImage,
            description: Text(
                AppLocalization.string(description, language: language)
            )
        )
        .frame(maxWidth: .infinity)
        .frame(height: 180)
    }
}

private struct LyricsSettingsView: View {
    @ObservedObject var model: PlayerModel
    @State private var confirmsResetAllTiming = false
    @State private var removalRequest: LyricsRemovalRequest?
    @State private var fileAlert: LyricsFileAlert?
    @State private var timingDraft: LyricTimingDraft?

    var body: some View {
        Form {
            Section(localized("Online Lyric Lookup")) {
                Toggle(
                    localized("Allow online lyric lookup"),
                    isOn: Binding(
                        get: { model.onlineLyricsEnabled },
                        set: { model.setOnlineLyricsEnabled($0) }
                    )
                )
                Text(localized("When enabled, song title, artist, album, and duration may be sent to LRCLIB. Your IP address is visible to that service. Saved and imported lyrics work with lookup off."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Appearance") {
                Picker(
                    "Overlay preset",
                    selection: Binding(
                        get: { model.overlayPreset },
                        set: { model.applyOverlayPreset($0) }
                    )
                ) {
                    ForEach(OverlayPreset.allCases) { preset in
                        Text(
                            AppLocalization.string(
                                preset.displayName,
                                language: model.appLanguage
                            )
                        )
                        .tag(preset)
                    }
                }

                Text(
                    AppLocalization.string(
                        model.overlayPreset.helpText,
                        language: model.appLanguage
                    )
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Image(systemName: "textformat.size.smaller")
                        .accessibilityHidden(true)
                    Slider(
                        value: $model.lyricsFontSize,
                        in: CompanionPreferences.minimumLyricsFontSize...CompanionPreferences.maximumLyricsFontSize,
                        step: 1
                    )
                    .accessibilityLabel("Lyrics size")
                    Image(systemName: "textformat.size.larger")
                        .accessibilityHidden(true)
                    Text("\(Int(model.lyricsFontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                    Button("Reset Size") { model.resetLyricsFontSize() }
                }

                Toggle(
                    "Karaoke highlighting",
                    isOn: $model.karaokeModeEnabled
                )
                Text(
                    AppLocalization.string(
                        "Enhanced LRC highlights each word at its timestamp. Standard LRC uses estimated line progress.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("Reset Appearance") {
                        model.resetOverlayAppearance()
                    }
                    .disabled(
                        model.overlayPreset == .balanced
                            && model.lyricsFontSize
                                == CompanionPreferences.defaultLyricsFontSize
                            && !model.karaokeModeEnabled
                    )
                }
            }

            Section("Lyric Layers") {
                LabeledContent("Original lyrics") {
                    Label("Always shown", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }

                Toggle("Show romanization", isOn: $model.showsRomanizedLyrics)
                Text(
                    AppLocalization.string(
                        "Adds a pronunciation line only when it differs from the original. "
                            + "A timing-matched lyric version is preferred when available.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if #available(macOS 15.0, *) {
                    Toggle("Show translation", isOn: $model.showsTranslatedLyrics)

                    Picker(
                        "Translate to",
                        selection: $model.translationTargetLanguage
                    ) {
                        ForEach(LyricTranslationLanguage.allCases) { language in
                            Text(
                                language.displayName(
                                    locale: model.appLanguage.locale,
                                    appLanguage: model.appLanguage
                                )
                            )
                            .tag(language)
                        }
                    }
                    .disabled(!model.showsTranslatedLyrics)

                    Picker(
                        "Translation style",
                        selection: $model.translationTone
                    ) {
                        ForEach(LyricTranslationTone.allCases) { tone in
                            Text(
                                AppLocalization.string(
                                    tone.displayName,
                                    language: model.appLanguage
                                )
                            )
                            .tag(tone)
                        }
                    }
                    .disabled(!model.showsTranslatedLyrics)

                    Text(
                        AppLocalization.string(
                            "Natural lyrics keeps Korean sentence endings in one "
                                + "conversational tone. Other target languages keep "
                                + "the system translator’s wording.",
                            language: model.appLanguage
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .disabled(!model.showsTranslatedLyrics)

                    if model.showsTranslatedLyrics {
                        HStack(spacing: 8) {
                            if model.lyricTranslationStatus == .translating {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(
                                    systemName: model.lyricTranslationStatus.systemImage
                                )
                                .accessibilityHidden(true)
                            }
                            Text(
                                AppLocalization.string(
                                    model.lyricTranslationStatus.displayName,
                                    language: model.appLanguage
                                )
                            )
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    Toggle(
                        "Show translation",
                        isOn: $model.showsTranslatedLyrics
                    )
                    .disabled(true)
                    Text("On-device lyric translation requires macOS 15 or later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("Use Original Only") {
                        model.resetLyricLayers()
                    }
                    .disabled(
                        !model.showsRomanizedLyrics
                            && !model.showsTranslatedLyrics
                            && model.translationTargetLanguage == .system
                            && model.translationTone == .naturalLyrics
                    )
                }
            }

            Section("Timing") {
                LabeledContent("Current adjustment") {
                    Text(
                        AppLocalization.format(
                            "%+.2f seconds",
                            language: model.appLanguage,
                            arguments: model.syncOffset
                        )
                    )
                        .monospacedDigit()
                }

                HStack {
                    Text("Scroll over the visible lyric to fine-tune its timing.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Current Song") { model.resetCurrentLyricsTiming() }
                        .disabled(!model.hasNowPlaying)
                    Button("Reset All…") { confirmsResetAllTiming = true }
                }
                Button(localized("Edit Lyric Timing…")) {
                    timingDraft = model.makeLyricTimingDraft()
                }
                .disabled(!model.canExportLyrics)
            }

            Section("Local Lyrics") {
                Picker(
                    "Current source",
                    selection: Binding(
                        get: { model.lyricVersion },
                        set: { model.useLyricVersion($0) }
                    )
                ) {
                    Text(localized("Online Lyrics")).tag(LyricVersion.online)
                    if model.importedLyrics != nil {
                        Text(localized("Imported Lyrics")).tag(LyricVersion.imported)
                    }
                    if model.timingEdits != nil {
                        Text(localized("Timing Edits")).tag(LyricVersion.timingEdits)
                    }
                }
                .disabled(model.lyricTrackTarget == nil)

                if let imported = model.importedLyrics {
                    LabeledContent(localized("Imported Lyrics")) {
                        Text(imported.sourceName)
                            .lineLimit(1)
                            .help(imported.sourceName)
                    }
                } else if !model.hasNowPlaying {
                    Text(localized("Start a song to import or export its synced lyrics."))
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Button(localized(model.importedLyrics == nil ? "Import LRC…" : "Replace LRC…")) {
                        importLyrics()
                    }
                    .disabled(model.lyricTrackTarget == nil)
                    Button("Export Current…") { exportLyrics() }
                        .disabled(!model.canExportLyrics)
                    Spacer()
                    if model.importedLyrics != nil || model.timingEdits != nil {
                        Menu(localized("Manage Local Lyrics")) {
                            if model.importedLyrics != nil {
                                Button(localized("Remove Imported Lyrics"), role: .destructive) {
                                    requestLyricRemoval(.imported)
                                }
                            }
                            if model.timingEdits != nil {
                                Button(localized("Remove Timing Edits…"), role: .destructive) {
                                    requestLyricRemoval(.timingEdits)
                                }
                            }
                        }
                        .disabled(model.lyricTrackTarget == nil)
                    }
                }
            }

            Section("Lyric Version") {
                lyricVersionContent
            }
        }
        .formStyle(.grouped)
        .alert("Reset all lyric timing?", isPresented: $confirmsResetAllTiming) {
            Button("Cancel", role: .cancel) {}
            Button("Reset All", role: .destructive) { model.resetAllLyricsTiming() }
        } message: {
            Text("This clears the timing adjustment for every song and the learned default.")
        }
        .alert(
            localized("Remove Local Lyrics?"),
            isPresented: Binding(
                get: { removalRequest != nil },
                set: { if !$0 { removalRequest = nil } }
            ),
            presenting: removalRequest
        ) { request in
            Button("Cancel", role: .cancel) {}
            Button(localized("Remove"), role: .destructive) {
                do {
                    try model.removeLocalLyrics(request.kind, target: request.target)
                } catch {
                    showLyricsError("Couldn’t Remove Lyrics", error: error)
                }
            }
        } message: { request in
            Text(AppLocalization.format(
                "Remove the local lyrics for %@ from this app?",
                language: model.appLanguage,
                arguments: request.target.name
            ))
        }
        .alert(item: $fileAlert) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text("OK"))
            )
        }
        .sheet(item: $timingDraft) { draft in
            LyricTimingEditor(model: model, draft: draft)
        }
    }

    @ViewBuilder
    private var lyricVersionContent: some View {
        if !model.hasNowPlaying {
            SettingsEmptyState(
                title: "Nothing Playing",
                systemImage: "captions.bubble",
                description: "Start a song in YouTube Music to choose its synced lyrics.",
                language: model.appLanguage
            )
        } else if model.lyricCandidates.isEmpty {
            VStack(spacing: 12) {
                if model.isFetchingLyricCandidates {
                    ProgressView("Finding synced lyrics…")
                        .controlSize(.small)
                } else if model.lyricVersion == .imported {
                    AppContentUnavailableView(
                        "Using Imported Lyrics",
                        systemImage: "doc.badge.checkmark",
                        description: Text(
                            localizedStatusMessage(
                                fallback: "The imported LRC file is pinned to this song."
                            )
                        )
                    )
                } else if model.lyricVersion == .timingEdits {
                    Text(localized("Timing Edits"))
                        .foregroundStyle(.secondary)
                } else if !model.lines.isEmpty {
                    AppContentUnavailableView(
                        "Using Saved Lyrics",
                        systemImage: "checkmark.circle",
                        description: Text(
                            localizedStatusMessage(
                                fallback: "Saved lyrics are active for this song."
                            )
                        )
                    )
                } else {
                    AppContentUnavailableView(
                        "No Lyric Choices",
                        systemImage: "text.badge.xmark",
                        description: Text(
                            localizedStatusMessage(
                                fallback: "No synced lyrics have been loaded for this song."
                            )
                        )
                    )
                }
                Button(
                    AppLocalization.string(
                        model.lines.isEmpty ? "Try Again" : "Load Lyric Choices",
                        language: model.appLanguage
                    )
                ) {
                    model.reloadLyricCandidates()
                }
                    .disabled(model.isFetchingLyricCandidates || !model.onlineLyricsEnabled)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        } else {
            let recommendedID = model.recommendedLyricCandidateID
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(
                        localizedStatusMessage(
                            fallback: "Choose the LRCLIB result used for this song. Your choice is remembered."
                        )
                    )
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.isFetchingLyricCandidates {
                        ProgressView().controlSize(.small)
                    }
                    Button("Refresh") { model.reloadLyricCandidates() }
                        .disabled(model.isFetchingLyricCandidates || !model.onlineLyricsEnabled)
                }

                List(selection: lyricSelection) {
                    ForEach(model.lyricCandidates) { candidate in
                        LyricCandidateRow(
                            candidate: candidate,
                            isRecommended: recommendedID == candidate.id,
                            isSelected: model.selectedLyricCandidateID == candidate.id,
                            language: model.appLanguage
                        )
                        .tag(candidate.id)
                    }
                }
                .frame(minHeight: 180)
                .accessibilityLabel("Available lyric versions")
            }
        }
    }

    private var lyricSelection: Binding<String?> {
        let target = model.lyricTrackTarget
        return Binding(
            get: { model.selectedLyricCandidateID },
            set: { id in
                if let id, let target, model.isCurrentLyricTrack(target) {
                    model.selectLyricCandidate(id)
                }
            }
        )
    }

    private func localizedStatusMessage(fallback: String) -> String {
        localized(model.lyricCandidateStatusMessage ?? fallback)
    }

    private func localized(_ key: String) -> String {
        AppLocalization.string(key, language: model.appLanguage)
    }

    private func showLyricsError(_ title: String, error: Error) {
        fileAlert = LyricsFileAlert(title: localized(title), message: localized(error.localizedDescription))
    }

    private func requestLyricRemoval(_ kind: CustomLyricsStore.Kind) {
        guard let target = model.lyricTrackTarget else { return }
        removalRequest = LyricsRemovalRequest(kind: kind, target: target)
    }

    private func importLyrics() {
        guard let target = model.lyricTrackTarget else { return }
        let replacing = model.importedLyrics != nil
        let panel = NSOpenPanel()
        panel.title = localized(replacing ? "Replace Imported Lyrics" : "Import Synced Lyrics")
        panel.message = AppLocalization.format(
            "Choose a UTF-8 LRC file for %@.",
            language: model.appLanguage,
            arguments: target.name
        )
        panel.prompt = localized(replacing ? "Replace" : "Import")
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try model.importCustomLyrics(from: url, target: target)
            } catch {
                showLyricsError("Couldn’t Import Lyrics", error: error)
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    private func exportLyrics() {
        guard let snapshot = model.lyricsExportSnapshot() else { return }
        let panel = NSSavePanel()
        panel.title = AppLocalization.string(
            "Export Synced Lyrics",
            language: model.appLanguage
        )
        panel.message = AppLocalization.string(
            "Save the currently displayed lyrics as a UTF-8 LRC file.",
            language: model.appLanguage
        )
        panel.prompt = AppLocalization.string(
            "Export",
            language: model.appLanguage
        )
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        panel.nameFieldStringValue = snapshot.suggestedFilename
        panel.canCreateDirectories = true

        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try snapshot.write(to: url)
            } catch {
                showLyricsError("Couldn’t Export Lyrics", error: error)
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }
}

private struct LyricsRemovalRequest {
    let kind: CustomLyricsStore.Kind
    let target: LyricTrackTarget
}

private struct LyricsFileAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private struct LyricCandidateRow: View {
    let candidate: LyricCandidate
    let isRecommended: Bool
    let isSelected: Bool
    let language: AppLanguage

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(candidate.title)
                        .font(.headline)
                        .lineLimit(1)
                    if isRecommended {
                        Text("Recommended")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(candidateSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(
                AppLocalization.string(
                    candidate.script.displayName,
                    language: language
                )
            )
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var candidateSubtitle: String {
        let album = candidate.album.isEmpty
            ? AppLocalization.string("Unknown album", language: language)
            : candidate.album
        return "\(candidate.artist) · \(album) · "
            + PlaybackTimeFormatter.string(seconds: candidate.duration)
    }
}

private struct MetadataSettingsView: View {
    @ObservedObject var model: PlayerModel

    var body: some View {
        Form {
            Section("App and Now Playing Panel") {
                MetadataSourcePicker(
                    selection: $model.displayMetadataSource,
                    language: model.appLanguage
                )
                Text(
                    AppLocalization.string(
                        model.displayMetadataSource.helpText,
                        language: model.appLanguage
                    )
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Available Data") {
                if model.hasNowPlaying {
                    MetadataPreviewRow(
                        title: "YouTube Music screen",
                        track: model.youtubeMusicNowPlaying,
                        unavailableText: model.hasExactMetadataAccess
                            ? "Reading the player bar…"
                            : "Screen access is not enabled.",
                        language: model.appLanguage
                    )
                    MetadataPreviewRow(
                        title: "macOS playback info",
                        track: model.sourceNowPlaying,
                        unavailableText: "Unavailable",
                        language: model.appLanguage
                    )
                } else {
                    SettingsEmptyState(
                        title: "Nothing Playing",
                        systemImage: "music.note",
                        description: "Start a song to compare the available metadata.",
                        language: model.appLanguage
                    )
                }
            }

            if !model.hasExactMetadataAccess {
                Section {
                    HStack {
                        Label(
                            "Screen access lets the app read the exact labels visible in YouTube Music.",
                            systemImage: "accessibility"
                        )
                        Spacer()
                        Button("Enable Access…") { model.requestExactMetadataAccess() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct DiscordSettingsView: View {
    private enum EditorMode: String, CaseIterable, Identifiable {
        case live = "Live"
        case manual = "Manual"

        var id: Self { self }
    }

    @ObservedObject var model: PlayerModel
    @State private var draft: DiscordPresenceConfiguration
    @State private var observedConfiguration: DiscordPresenceConfiguration
    @State private var manualDraft: ManualDiscordPresence
    @State private var editorMode = EditorMode.live
    @State private var manualError: String?
    @State private var confirmsClearPrivacy = false

    init(model: PlayerModel) {
        self.model = model
        _draft = State(initialValue: model.discordPresenceConfiguration)
        _observedConfiguration = State(
            initialValue: model.discordPresenceConfiguration
        )
        _manualDraft = State(initialValue: Self.manualDraft(from: model.discordPreviewTrack))
    }

    var body: some View {
        Form {
            Section("Status") {
                Toggle("Enable Discord Rich Presence", isOn: $model.discordEnabled)
                    .disabled(!model.isDiscordConfigured)
                if !model.isDiscordConfigured {
                    Label(
                        "Discord is not configured in this build.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Label(
                        AppLocalization.string(
                            model.discordConnectionStatus.displayName,
                            language: model.appLanguage
                        ),
                        systemImage: model.discordConnectionStatus.systemImage
                    )
                    .foregroundStyle(.secondary)
                }
                if let session = model.manualDiscordPresenceSession {
                    LabeledContent("Active mode") {
                        Label("Manual until \(session.expiresAt.formatted(date: .omitted, time: .shortened))",
                              systemImage: "slider.horizontal.3")
                    }
                } else {
                    LabeledContent("Active mode") {
                        Label("Live playback", systemImage: "waveform")
                    }
                }
            }

            Picker("Presence editor", selection: $editorMode) {
                ForEach(EditorMode.allCases) { mode in
                    Text(
                        AppLocalization.string(
                            mode.rawValue,
                            language: model.appLanguage
                        )
                    )
                    .tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if editorMode == .live {
                liveEditor
            } else {
                manualEditor
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.discordPresenceConfiguration) { newValue in
            if draft == observedConfiguration { draft = newValue }
            observedConfiguration = newValue
        }
        .alert("Clear all private songs?", isPresented: $confirmsClearPrivacy) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                model.clearPrivateDiscordTracks()
            }
        } message: {
            Text("Songs in the privacy list will be allowed on Discord again.")
        }
    }

    @ViewBuilder
    private var liveEditor: some View {
        Section("Live Preset") {
            Picker("Preset", selection: $draft.preset) {
                ForEach(DiscordPresencePreset.allCases) { preset in
                    Text(
                        AppLocalization.string(
                            preset.displayName,
                            language: model.appLanguage
                        )
                    )
                    .tag(preset)
                }
            }
            .onChange(of: draft.preset) { newValue in
                guard newValue != .custom else { return }
                draft = newValue.applying(to: draft)
            }
            Text(
                AppLocalization.string(
                    draft.preset.helpText,
                    language: model.appLanguage
                )
            )
                .font(.caption)
                .foregroundStyle(.secondary)

            MetadataSourcePicker(
                selection: $model.discordMetadataSource,
                language: model.appLanguage
            )
            Text(
                AppLocalization.string(
                    model.discordMetadataSource.helpText,
                    language: model.appLanguage
                )
            )
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Member list status", selection: $draft.statusDisplayType) {
                ForEach(DiscordStatusDisplayType.allCases) { field in
                    Text(AppLocalization.string(field.displayName, language: model.appLanguage))
                        .tag(field)
                }
            }

            Toggle(
                "Show this artist's weekly song count on Discord",
                isOn: $draft.showsWeeklyArtistCount
            )
            Text(
                AppLocalization.string(
                    "Counts distinct songs by the current artist heard on this Mac since Monday. "
                        + "Private songs are excluded. Turning this off erases the saved counts.",
                    language: model.appLanguage
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            Picker("When playback pauses", selection: $draft.pausePolicy) {
                ForEach(DiscordPausePolicy.allCases) { policy in
                    Text(
                        AppLocalization.string(
                            policy.displayName,
                            language: model.appLanguage
                        )
                    )
                    .tag(policy)
                }
            }
        }

        Section("Text") {
            TextField("Top line", text: customText(\.detailsTemplate))
                .accessibilityHint("Supports title, artist, and album tokens")
            TextField("Second line", text: customText(\.stateTemplate))
                .accessibilityHint("Supports title, artist, and album tokens")
            TextField("Cover description", text: customText(\.imageTextTemplate))
                .accessibilityHint("Supports title, artist, and album tokens")
            Toggle("Show playback time", isOn: $draft.showsPlaybackTime)
            Toggle("Include song links", isOn: $draft.showsSongLink)

            Text(
                "Available tokens: "
                    + DiscordPresenceConfiguration.supportedTokens.joined(separator: "  ")
            )
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        }

        Section("Links and Buttons") {
            if draft.showsSongLink, let track = model.discordPreviewTrack, track.trackURL == nil {
                if model.hasExactMetadataAccess {
                    Text("Open the player page in YouTube Music to share the current song link.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Enable access for song links…") { model.requestExactMetadataAccess() }
                }
            }
            Toggle("Link the top line to the song", isOn: $draft.linksDetailsToSong)
                .disabled(!draft.showsSongLink)
            Toggle("Link the second line to the song", isOn: $draft.linksStateToSong)
                .disabled(!draft.showsSongLink)
            Toggle("Link the cover to the song", isOn: $draft.linksCoverToSong)
                .disabled(!draft.showsSongLink)
            TextField("Primary button label", text: $draft.primaryButtonLabel)
                .disabled(!draft.showsSongLink)
            TextField("Secondary button label", text: $draft.secondaryButtonLabel)
            TextField("Secondary button HTTPS URL", text: $draft.secondaryButtonURL)

            if let liveValidationMessage {
                Label(
                    AppLocalization.string(
                        liveValidationMessage,
                        language: model.appLanguage
                    ),
                    systemImage: "exclamationmark.triangle"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(
                    AppLocalization.string(
                        "Discord supports at most two buttons. Buttons appear to other "
                            + "people, so your own profile card may not show them.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }

        Section("Privacy") {
            Toggle(
                "Hide this song from Discord",
                isOn: Binding(
                    get: { model.isCurrentDiscordTrackPrivate },
                    set: { model.setCurrentDiscordTrackPrivate($0) }
                )
            )
            .disabled(model.discordPreviewTrack == nil)

            HStack {
                Text(
                    AppLocalization.string(
                        model.discordPreviewTrack == nil
                            ? "Start a song to add it to the private list."
                            : "Only a one-way fingerprint is saved; the title and URL are not stored.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Clear \(model.privateDiscordTrackCount) Private Songs…") {
                    confirmsClearPrivacy = true
                }
                .disabled(model.privateDiscordTrackCount == 0)
            }
        }

        Section("Preview") {
            LabeledContent("Member list status") {
                Text(verbatim: memberStatusPreview)
                    .lineLimit(2)
            }
            if draft.showsWeeklyArtistCount && model.discordPreviewWeeklyArtistCount == nil {
                Text(
                    AppLocalization.string(
                        model.discordPreviewTrack == nil
                            ? "Play a song to begin this week's count."
                            : "No eligible songs recorded for this artist this week.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            DiscordPresencePreview(
                activity: livePreviewActivity,
                artwork: model.nowPlayingArtwork,
                remoteCoverURL: nil,
                modeLabel: "Live",
                usesExample: model.discordPreviewTrack == nil,
                language: model.appLanguage
            )
        }

        Section {
            HStack {
                Spacer()
                Button("Revert Changes") {
                    draft = model.discordPresenceConfiguration
                }
                .disabled(!hasUnsavedChanges)

                Button("Reset to Defaults") {
                    draft = .standard
                    model.resetDiscordPresenceConfiguration()
                }
                .disabled(!hasCustomization)

                Button("Apply") {
                    model.applyDiscordPresenceConfiguration(draft)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasUnsavedChanges || liveValidationMessage != nil)
            }
        }
    }

    @ViewBuilder
    private var manualEditor: some View {
        Section("Manual Presence") {
            TextField("Song title", text: $manualDraft.title)
            TextField("Artist", text: $manualDraft.artist)
            TextField("Album", text: $manualDraft.album)
            TextField("Cover image HTTPS URL", text: $manualDraft.coverURL)
            TextField("Song HTTPS URL", text: $manualDraft.songURL)

            Stepper(
                "Song duration: \(manualDraft.durationMinutes) min",
                value: $manualDraft.durationMinutes,
                in: 1 ... 1_440
            )
            Toggle("Show playback time", isOn: $manualDraft.showsPlaybackTime)
            Picker("Return to live after", selection: $manualDraft.lifetime) {
                ForEach(ManualPresenceLifetime.allCases) { lifetime in
                    Text(
                        AppLocalization.string(
                            lifetime.displayName,
                            language: model.appLanguage
                        )
                    )
                    .tag(lifetime)
                }
            }
        }

        Section("Optional Second Button") {
            TextField("Button label", text: $manualDraft.secondaryButtonLabel)
            TextField("Button HTTPS URL", text: $manualDraft.secondaryButtonURL)

            Text(
                AppLocalization.string(
                    "Manual presence is clearly marked inside the app, expires automatically, "
                        + "and is not restored after the app quits.",
                    language: model.appLanguage
                )
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Section("Preview") {
            DiscordPresencePreview(
                activity: manualPreviewActivity,
                artwork: nil,
                remoteCoverURL: DiscordURLValidator.httpsURL(manualDraft.coverURL),
                modeLabel: "Manual",
                usesExample: false,
                language: model.appLanguage
            )
        }

        Section {
            if let message = manualDraft.validationMessage ?? manualError {
                Label(
                    AppLocalization.string(
                        message,
                        language: model.appLanguage
                    ),
                    systemImage: "exclamationmark.triangle"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Use Current Song") {
                    manualDraft = Self.manualDraft(from: model.discordPreviewTrack)
                    manualError = nil
                }
                .disabled(model.discordPreviewTrack == nil)

                Spacer()

                Button("Return to Live") {
                    model.returnToLiveDiscordPresence()
                    manualError = nil
                }
                .disabled(model.manualDiscordPresenceSession == nil)

                Button("Publish Manual") {
                    manualError = model.publishManualDiscordPresence(manualDraft)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(
                    manualDraft.validationMessage != nil
                        || !model.discordEnabled
                        || !model.isDiscordConfigured
                )
            }
        }
    }

    private var hasUnsavedChanges: Bool {
        draft != model.discordPresenceConfiguration
    }

    private var hasCustomization: Bool {
        draft != .standard || model.discordPresenceConfiguration != .standard
    }

    private var liveValidationMessage: String? {
        let primary = draft.primaryButtonLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.showsSongLink && primary.isEmpty {
            return "Enter a primary button label or turn off song links."
        }
        if primary.count > 32 {
            return "Button labels can contain up to 32 characters."
        }

        let secondaryLabel = draft.secondaryButtonLabel
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let secondaryURL = draft.secondaryButtonURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if secondaryLabel.isEmpty != secondaryURL.isEmpty {
            return "Enter both a secondary button label and URL."
        }
        if secondaryLabel.count > 32 {
            return "Button labels can contain up to 32 characters."
        }
        if !DiscordURLValidator.optionalURLIsValid(secondaryURL) {
            return "The secondary button URL must be a valid HTTPS URL."
        }
        return nil
    }

    private var memberStatusPreview: String {
        let activity = livePreviewActivity
        switch draft.statusDisplayType {
        case .name, .titleAndArtist: return activity.name
        case .details: return activity.details
        case .state: return activity.state
        }
    }

    private var livePreviewActivity: PresenceActivity {
        let track = model.discordPreviewTrack ?? Self.exampleTrack
        let content = draft.content(
            for: track,
            weeklyArtistCount: model.discordPreviewTrack == nil
                ? nil : model.discordPreviewWeeklyArtistCount,
            weeklyArtist: model.sourceNowPlaying?.artist,
            language: model.appLanguage
        )
        let links = draft.links(for: track)
        let start = draft.showsPlaybackTime
            ? Date().addingTimeInterval(-track.elapsed)
            : nil
        return PresenceActivity(
            name: draft.activityName(for: track),
            details: content.details,
            state: content.state,
            start: start,
            end: start.flatMap {
                track.duration > 0 ? $0.addingTimeInterval(track.duration) : nil
            },
            largeImage: YouTubeMusicSource.discordAssetKey,
            largeImageText: content.imageText,
            smallImage: YouTubeMusicSource.discordAssetKey,
            smallImageText: YouTubeMusicSource.displayName,
            detailsURL: links.detailsURL,
            stateURL: links.stateURL,
            largeImageURL: links.coverURL,
            smallImageURL: nil,
            buttons: links.buttons,
            statusDisplayType: draft.statusDisplayType
        )
    }

    private var manualPreviewActivity: PresenceActivity {
        manualDraft.activity(
            startedAt: model.manualDiscordPresenceSession?.startedAt ?? Date()
        ) ?? PresenceActivity(
            name: "Manual Presence",
            details: manualDraft.title.isEmpty ? "Song Title" : manualDraft.title,
            state: manualDraft.artist.isEmpty ? "Artist" : manualDraft.artist,
            start: nil,
            end: nil,
            largeImage: YouTubeMusicSource.discordAssetKey,
            largeImageText: manualDraft.album,
            smallImage: YouTubeMusicSource.discordAssetKey,
            smallImageText: "Manual presence · YT Music Companion"
        )
    }

    private func customText(
        _ keyPath: WritableKeyPath<DiscordPresenceConfiguration, String>
    ) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: {
                draft[keyPath: keyPath] = $0
                draft.preset = .custom
            }
        )
    }

    private static let exampleTrack = NowPlaying(
        title: "Song Title",
        artist: "Artist",
        album: "Album",
        duration: 180,
        elapsed: 30,
        timestamp: 0,
        isPlaying: true,
        rate: 1,
        sourceBundle: "",
        sourcePID: 0,
        trackURL: URL(string: "https://music.youtube.com/")
    )

    private static func manualDraft(from track: NowPlaying?) -> ManualDiscordPresence {
        guard let track else { return .example }
        return ManualDiscordPresence(
            title: track.title,
            artist: track.artist,
            album: track.album,
            coverURL: "",
            songURL: track.trackURL?.absoluteString ?? "",
            durationMinutes: max(1, Int(ceil(track.duration / 60))),
            showsPlaybackTime: true,
            lifetime: .thirtyMinutes,
            secondaryButtonLabel: "",
            secondaryButtonURL: ""
        )
    }
}

private struct DiagnosticsSettingsView: View {
    @ObservedObject var model: PlayerModel
    @State private var confirmsCacheClear = false

    var body: some View {
        let diagnostics = model.runtimeDiagnostics
        Form {
            Section("Playback Engine") {
                LabeledContent("Polling") {
                    Text(
                        AppLocalization.format(
                            "%@ · %@ seconds",
                            language: model.appLanguage,
                            arguments: AppLocalization.string(
                                diagnostics.pollMode.displayName,
                                language: model.appLanguage
                            ),
                            format(diagnostics.nextPollInterval)
                        )
                    )
                    .monospacedDigit()
                }
                LabeledContent("Last poll") {
                    if let date = diagnostics.lastPollDate {
                        Text(date, style: .time)
                    } else {
                        Text("Not yet")
                    }
                }
                LabeledContent("Last poll duration") {
                    Text(
                        diagnostics.lastPollDuration.map {
                            "\(Int(($0 * 1_000).rounded())) ms"
                        } ?? "—"
                    )
                    .monospacedDigit()
                }
                LabeledContent("Active work") {
                    Text(
                        diagnostics.activeOperations.isEmpty
                            ? AppLocalization.string(
                                "None",
                                language: model.appLanguage
                            )
                            : diagnostics.activeOperations.joined(separator: ", ")
                    )
                }
            }

            Section("Child Processes") {
                LabeledContent("Currently running") {
                    Text("\(diagnostics.subprocesses.activeCount)")
                }
                LabeledContent("Launched this session") {
                    Text("\(diagnostics.subprocesses.totalLaunches)")
                }
                LabeledContent("Cancelled after track change") {
                    Text("\(diagnostics.subprocesses.cancelledCount)")
                }
                LabeledContent("Timed out") {
                    Text("\(diagnostics.subprocesses.timedOutCount)")
                }
            }

            Section("Session Cache") {
                LabeledContent("Metadata") {
                    Text("\(diagnostics.metadataCacheEntries) / \(SessionCacheLimits.metadata)")
                }
                LabeledContent("Artwork") {
                    Text("\(diagnostics.artworkCacheEntries) / \(SessionCacheLimits.artwork)")
                }
                LabeledContent("Lyrics") {
                    Text("\(diagnostics.lyricsCacheEntries) / \(SessionCacheLimits.lyrics)")
                }
                LabeledContent("Lyric choices") {
                    Text(
                        "\(diagnostics.lyricCandidateCacheEntries) / "
                            + "\(SessionCacheLimits.lyricCandidates)"
                    )
                }
                LabeledContent("Saved lyrics on disk") {
                    Text(
                        "\(model.lyricsDiskCacheStatistics.fileCount) files · "
                            + model.lyricsDiskCacheStatistics.formattedSize
                    )
                }
                LabeledContent("Saved translations on disk") {
                    Text(
                        "\(model.translationDiskCacheStatistics.fileCount) files · "
                            + model.translationDiskCacheStatistics.formattedSize
                    )
                }
                HStack {
                    Text("Saved lyrics and translations are reproducible and safe to clear.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Caches…") {
                        confirmsCacheClear = true
                    }
                    .disabled(
                        model.lyricsDiskCacheStatistics.fileCount == 0
                            && model.translationDiskCacheStatistics.fileCount == 0
                    )
                }
            }

            Section("Discord") {
                Label(
                    AppLocalization.string(
                        diagnostics.discordStatus.displayName,
                        language: model.appLanguage
                    ),
                    systemImage: diagnostics.discordStatus.systemImage
                )
            }

            Section {
                Text(
                    AppLocalization.string(
                        "Diagnostics stay on this Mac. Track titles are not written "
                            + "to the diagnostic counters shown here.",
                        language: model.appLanguage
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .alert("Clear saved lyrics and translations?", isPresented: $confirmsCacheClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                model.clearSavedLyricsCache()
            }
        } message: {
            Text(
                AppLocalization.string(
                    "Lyrics will be downloaded again and translations will be regenerated "
                        + "when those songs are played.",
                    language: model.appLanguage
                )
            )
        }
    }

    private func format(_ interval: TimeInterval) -> String {
        interval.rounded() == interval
            ? String(Int(interval))
            : String(format: "%.1f", interval)
    }
}

private struct MetadataSourcePicker: View {
    @Binding var selection: MetadataSourcePreference
    let language: AppLanguage

    var body: some View {
        Picker("Metadata source", selection: $selection) {
            ForEach(MetadataSourcePreference.allCases) { source in
                Text(
                    AppLocalization.string(
                        source.displayName,
                        language: language
                    )
                )
                .tag(source)
            }
        }
        .pickerStyle(.radioGroup)
    }
}

private struct DiscordPresencePreview: View {
    let activity: PresenceActivity
    let artwork: NowPlayingArtwork?
    let remoteCoverURL: URL?
    let modeLabel: String
    let usesExample: Bool
    let language: AppLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    AppLocalization.string(modeLabel, language: language),
                    systemImage: modeLabel == "Manual"
                        ? "slider.horizontal.3"
                        : "waveform"
                )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if usesExample {
                    Text("Example")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if activity.start != nil {
                    Label("Time", systemImage: "clock")
                }
                if activity.detailsURL != nil || activity.stateURL != nil
                    || activity.largeImageURL != nil
                {
                    Label("Linked fields", systemImage: "link")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                cover
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(activity.details)
                        .font(.headline)
                        .lineLimit(1)
                    Text(activity.state)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let imageText = activity.largeImageText, !imageText.isEmpty {
                        Text(imageText)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
            }

            if !activity.buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(activity.buttons.enumerated()), id: \.offset) { _, button in
                        Label(button.label, systemImage: "arrow.up.right")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
    }

    @ViewBuilder
    private var cover: some View {
        if let artwork, let image = NSImage(data: artwork.data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else if let remoteCoverURL {
            AsyncImage(url: remoteCoverURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    coverPlaceholder
                }
            }
        } else {
            coverPlaceholder
        }
    }

    private var coverPlaceholder: some View {
        Image(systemName: "music.note")
            .font(.system(size: 28, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary)
    }

    private var accessibilityDescription: String {
        let time = activity.start == nil ? "playback time hidden" : "playback time shown"
        return "\(modeLabel) Discord preview, \(activity.details), \(activity.state), \(time), \(activity.buttons.count) buttons"
    }
}

private struct MetadataPreviewRow: View {
    let title: String
    let track: NowPlaying?
    let unavailableText: String
    let language: AppLanguage

    var body: some View {
        LabeledContent(
            AppLocalization.string(title, language: language)
        ) {
            if let track {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(track.title).fontWeight(.medium)
                    Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            } else {
                Text(
                    AppLocalization.string(
                        unavailableText,
                        language: language
                    )
                )
                    .foregroundStyle(.secondary)
            }
        }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void
    private var languageCancellable: AnyCancellable?

    init(model: PlayerModel, showPlayerSetup: @escaping () -> Void, onClose: @escaping () -> Void = {}) {
        self.onClose = onClose
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 650),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init(window: panel)

        panel.delegate = self
        panel.title = AppLocalization.string(
            "Settings",
            language: model.appLanguage
        )
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.animationBehavior = .documentWindow
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 680, height: 600)
        panel.contentView = NSHostingView(rootView: CompanionSettingsView(model: model, showPlayerSetup: showPlayerSetup))
        languageCancellable = model.$appLanguage
            .removeDuplicates()
            .sink { [weak panel] language in
                panel?.title = AppLocalization.string(
                    "Settings",
                    language: language
                )
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible != true { window?.center() }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        onClose()
    }
}
