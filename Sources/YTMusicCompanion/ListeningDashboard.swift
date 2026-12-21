import SwiftUI
import Charts

struct ListeningDashboard: View {
    @ObservedObject var history: ListeningHistory
    @State private var period = ListeningHistory.Period.week
    @State private var confirmingErase = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep listening statistics on this Mac", isOn: Binding(
                    get: { history.isEnabled },
                    set: { enabled in
                        if enabled { history.enable() } else { confirmingErase = true }
                    }
                ))
                Text("Counts different songs and artists from the day you turn this on. Private songs are excluded. Only local identifiers for the current week and month are kept. Discord sharing is separate.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if history.isEnabled {
                Section {
                    Picker("Period", selection: $period) {
                        Text("This week").tag(ListeningHistory.Period.week)
                        Text("This month").tag(ListeningHistory.Period.month)
                    }
                    .pickerStyle(.segmented)
                    TimelineView(.everyMinute) { timeline in
                        let current = history.summary(for: period, now: timeline.date)
                        summary(current)
                            .onChange(of: timeline.date) { date in history.prune(now: date) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Turn off and erase statistics?", isPresented: $confirmingErase) {
            Button("Cancel", role: .cancel) {}
            Button("Turn Off and Erase", role: .destructive) { history.disableAndErase() }
        } message: {
            Text("This removes the local dashboard history. Your Discord settings stay the same.")
        }
    }

    private func summary(_ data: ListeningHistory.Summary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 24) {
                metric("Songs", value: data.songs)
                metric("Artists", value: data.artists)
                metric("Active days", value: data.activeDays)
            }
            Divider()
            Text("Different songs per day").font(.headline)
            if data.songs == 0 {
                Label("Play a song in YouTube Music to see it here.", systemImage: "music.note")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 112)
            } else {
                Chart(data.days) { day in
                    BarMark(x: .value("Day", day.date, unit: .day),
                            y: .value("Songs", day.songs))
                        .cornerRadius(3)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel(Text(day.date, style: .date))
                        .accessibilityValue(Text(day.songs, format: .number))
                }
                .chartXScale(domain: data.dateRange)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: period == .month ? 5 : 1)) {
                        AxisValueLabel(format: .dateTime.month(.defaultDigits).day(), centered: true)
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 4, roundLowerBound: true, roundUpperBound: true)) { mark in
                        if let value = mark.as(Double.self), value.rounded() == value {
                            AxisGridLine()
                            AxisValueLabel()
                        }
                    }
                }
                .frame(height: 158)
            }
            Text("Weeks begin on Monday. A song heard on several days counts once in the total.")
                .foregroundStyle(.secondary).font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    private func metric(_ label: LocalizedStringKey, value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value, format: .number).font(.title.bold()).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
