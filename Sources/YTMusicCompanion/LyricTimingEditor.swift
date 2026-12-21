import SwiftUI

struct LyricTimingDraft: Identifiable {
    let id = UUID()
    let target: LyricTrackTarget
    let originalLines: [LyricLine]
    private(set) var times: [String]

    init(target: LyricTrackTarget, lines: [LyricLine]) {
        self.target = target
        self.originalLines = lines
        self.times = lines.map { String($0.time) }
    }

    var hasChanges: Bool {
        zip(times, originalLines).contains { time, line in
            Self.parseTime(time) != line.time
        }
    }

    func time(at index: Int) -> Double? {
        Self.parseTime(times[index])
    }

    mutating func setTime(_ value: String, at index: Int) {
        times[index] = value
    }

    mutating func setTime(_ value: Double, at index: Int) {
        guard value.isFinite else { return }
        let millisecondTime = (max(0, value) * 1_000).rounded() / 1_000
        setTime(String(millisecondTime), at: index)
    }

    func sortedLines() throws -> [LyricLine] {
        let edited = try originalLines.enumerated().map { index, original in
            guard let time = time(at: index) else { throw LyricsFileError.invalidLineTime }
            return LyricLine(time: time, text: original.text, words: original.words)
        }
        return edited.sorted { $0.time < $1.time }
    }

    private static func parseTime(_ input: String) -> Double? {
        guard let time = Double(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              time.isFinite, time >= 0, time <= Double(Int32.max) else { return nil }
        return time
    }
}

@MainActor
struct LyricTimingEditor: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LyricTimingDraft
    @State private var selectedLine: Int?
    @State private var errorMessage: String?
    @State private var showsError = false

    init(model: PlayerModel, draft: LyricTimingDraft) {
        self.model = model
        _draft = State(initialValue: draft)
        _selectedLine = State(initialValue: draft.originalLines.indices.contains(model.currentIndex)
            ? model.currentIndex : draft.originalLines.indices.first)
    }

    var body: some View {
        let isCurrentTrack = model.isCurrentLyricTrack(draft.target)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(localized("Edit Lyric Timing"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(draft.target.name)
                    .foregroundStyle(.secondary)
            }

            List(selection: $selectedLine) {
                ForEach(draft.originalLines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline) {
                        Text(draft.originalLines[index].text.isEmpty ? "♪" : draft.originalLines[index].text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(draft.times[index])
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .tag(index)
                }
            }
            .frame(minHeight: 220)

            if let selectedLine {
                HStack {
                    TextField(
                        localized("Start time (seconds)"),
                        text: Binding(
                            get: { draft.times[selectedLine] },
                            set: { draft.setTime($0, at: selectedLine) }
                        )
                    )
                    .monospacedDigit()
                    .frame(maxWidth: 220)
                    Button("−0.05 s") { nudgeLine(selectedLine, by: -0.05) }
                    Button("+0.05 s") { nudgeLine(selectedLine, by: 0.05) }
                    Spacer()
                    Button(localized("Use Current Position")) {
                        guard model.isCurrentLyricTrack(draft.target) else { return }
                        draft.setTime(model.playbackElapsed, at: selectedLine)
                    }
                }
                .disabled(!isCurrentTrack)
            }

            if !isCurrentTrack {
                Text(localized("The song changed. Reopen this action for the current song."))
                    .foregroundStyle(.secondary)
            } else if model.syncOffset != 0 {
                Text(localized("The song’s overall timing adjustment still applies."))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(localized("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(localized("Save Timing Edits")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isCurrentTrack || !draft.hasChanges)
            }
        }
        .padding(20)
        .frame(minWidth: 590, idealWidth: 650, minHeight: 390, idealHeight: 480)
        .alert(localized("Couldn’t Save Timing Edits"), isPresented: $showsError) {
            Button(localized("OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func nudgeLine(_ index: Int, by delta: Double) {
        guard let time = draft.time(at: index) else { return }
        draft.setTime(time + delta, at: index)
    }

    private func save() {
        do {
            try model.saveLyricTimingEdits(draft)
            dismiss()
        } catch {
            errorMessage = localized(error.localizedDescription)
            showsError = true
        }
    }

    private func localized(_ key: String) -> String {
        AppLocalization.string(key, language: model.appLanguage)
    }
}
