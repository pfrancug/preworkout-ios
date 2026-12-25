import Charts
import SwiftUI

/// Steps from Apple Health: hourly bars for one day (like the Health app) or
/// daily bars for a week / month, with the daily average.
struct StepsView: View {
    @Environment(AppState.self) private var appState
    @State private var hours: [HealthStepsHour] = []
    @State private var mode: Mode = .day
    @State private var day = DayString.today
    @State private var loaded = false
    @State private var loadError: String?

    private static let loadDays = 35

    enum Mode: String, CaseIterable, Identifiable {
        case day
        case week
        case month

        var id: String { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .day: return "Day"
            case .week: return "period.week"
            case .month: return "period.month"
            }
        }

        var days: Int {
            switch self {
            case .day: return 1
            case .week: return 7
            case .month: return 30
            }
        }
    }

    private struct Bar: Identifiable {
        let date: Date
        let steps: Int
        var id: Date { date }
    }

    /// Apple Health on this phone belongs to the account owner.
    private var isHealthOwner: Bool { HealthSync.syncPersonId() == appState.activePersonId }

    var body: some View {
        List {
            if !isHealthOwner {
                ContentUnavailableView {
                    Label("No step data", systemImage: "figure.walk")
                } description: {
                    Text("Steps come from Apple Health on this phone and belong to the account owner.")
                }
            } else if showsInitialLoading {
                Section {
                    ProgressView().frame(maxWidth: .infinity)
                }
            } else if showsInitialError {
                Section {
                    if let loadError {
                        LoadErrorBanner(message: loadError, retry: load)
                    }
                }
            } else {
            if let loadError {
                Section {
                    LoadErrorBanner(message: loadError, retry: load)
                }
            }
            Section {
                Picker("Range", selection: $mode) {
                    ForEach(Mode.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                header
                chart
                if mode == .day {
                    dayNavigation
                }
            }

            Section {
                if dailyTotals.isEmpty {
                    Text("No step data")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(dailyTotals.reversed(), id: \.self) { item in
                        Button {
                            day = item.date
                            mode = .day
                        } label: {
                            LabeledContent {
                                Text(verbatim: item.steps.formatted())
                                    .monospacedDigit()
                            } label: {
                                Text(verbatim: DayString.short(item.date))
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            } header: {
                Text("Recent days")
            } footer: {
                Text("Steps from the Health app (iPhone and Apple Watch without double counting). They sync automatically.")
            }
            }
        }
        .navigationTitle("Steps")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: appState.activePersonId) { await load() }
        .screenRefresh(
            loadOnAppear: false,
            refresh: load,
            pullToRefresh: {
                await HealthSync.shared.sync(reason: "steps")
                await load()
            },
            onHealthSync: load
        )
    }

    /// Cached/fetched hours are shown as soon as any exists; loading and
    /// error+retry only replace the content when there is nothing cached.
    private var showsInitialLoading: Bool { !loaded && hours.isEmpty }
    private var showsInitialError: Bool { loaded && hours.isEmpty && loadError != nil }

    // MARK: Header and chart

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            if mode == .day {
                Text(day == DayString.today ? String(localized: "Today") : DayString.label(day))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: dayTotal(day).formatted())
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Text("Average \(average(days: 7).formatted()) steps per day (7 days)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text("steps.average")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: average(days: mode.days).formatted())
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                Text("steps per day")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var chart: some View {
        let data = bars
        let mean = mode == .day ? nil : Double(average(days: mode.days))
        Chart {
            ForEach(data) { bar in
                BarMark(
                    x: .value(String(localized: "common.time"), bar.date, unit: mode == .day ? .hour : .day),
                    y: .value(String(localized: "Steps"), bar.steps)
                )
                .foregroundStyle(LV.ember.gradient)
                .cornerRadius(2)
            }
            if let mean, mean > 0 {
                RuleMark(y: .value(String(localized: "steps.average"), mean))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) {
                        Text("steps.average")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .chartXAxis {
            if mode == .day {
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour())
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: mode == .week ? 7 : 5)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: mode == .week ? .dateTime.weekday(.narrow) : .dateTime.day())
                }
            }
        }
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
        .frame(height: 200)
        .padding(.vertical, 8)
    }

    private var dayNavigation: some View {
        HStack {
            Button {
                shiftDay(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel(Text("Previous day"))
            Spacer()
            Text(verbatim: DayString.dayLong(day))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                shiftDay(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(day >= DayString.today)
            .accessibilityLabel(Text("Next day"))
        }
        .buttonStyle(.borderless)
    }

    // MARK: Data

    private var bars: [Bar] {
        let calendar = Calendar.current
        if mode == .day {
            guard let start = DayString.date(from: day) else { return [] }
            let byHour = Dictionary(hours.filter { $0.date == day }.map { ($0.hour, $0.steps) }, uniquingKeysWith: +)
            return (0..<24).compactMap { hour in
                guard let date = calendar.date(byAdding: .hour, value: hour, to: start) else { return nil }
                return Bar(date: date, steps: byHour[hour] ?? 0)
            }
        }
        let totals = Dictionary(dailyTotals.map { ($0.date, $0.steps) }, uniquingKeysWith: +)
        let today = calendar.startOfDay(for: Date())
        return (0..<mode.days).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return Bar(date: date, steps: totals[DayString.string(from: date)] ?? 0)
        }
    }

    private struct DayTotal: Hashable {
        let date: String
        let steps: Int
    }

    private var dailyTotals: [DayTotal] {
        var totals: [String: Int] = [:]
        for hour in hours { totals[hour.date, default: 0] += hour.steps }
        return totals.keys.sorted().map { DayTotal(date: $0, steps: totals[$0] ?? 0) }
    }

    private func dayTotal(_ key: String) -> Int {
        hours.filter { $0.date == key }.reduce(0) { $0 + $1.steps }
    }

    /// Mean of the last `days` days that have steps, today included.
    private func average(days: Int) -> Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return 0 }
        let key = DayString.string(from: start)
        let values = dailyTotals.filter { $0.date >= key && $0.steps > 0 }.map(\.steps)
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / values.count
    }

    private func shiftDay(_ delta: Int) {
        guard let date = DayString.date(from: day),
              let next = Calendar.current.date(byAdding: .day, value: delta, to: date) else { return }
        let key = DayString.string(from: next)
        if key <= DayString.today { day = key }
    }

    private func load() async {
        let person = appState.activePersonId
        guard isHealthOwner else {
            hours = []
            loaded = false
            loadError = nil
            return
        }
        if hours.isEmpty, let cached: [HealthStepsHour] = DiskCache.read("health-steps", person: person) {
            hours = cached
        }
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: -Self.loadDays, to: Date()) else {
            loadError = String(localized: "Couldn't load")
            loaded = true
            return
        }
        do {
            let fresh = try await APIClient.shared.healthSteps(
                person: person,
                from: DayString.string(from: start),
                to: DayString.today
            )
            guard person == appState.activePersonId else { return }
            hours = fresh
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            // Keep the cached/current hours on failure.
            loadError = error.localizedDescription
        }
        loaded = true
    }
}
