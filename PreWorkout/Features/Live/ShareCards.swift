import SwiftUI
import UIKit

/// Everything the share cards show; computed once when the share sheet opens.
struct ShareData {
    let dayText: String
    let duration: String
    let volume: Double
    /// 0...1 per muscle group, relative to the most worked group.
    let muscles: [MuscleGroup: Double]
    /// YYYY-MM-DD -> workouts that day (history plus this workout).
    let workoutDays: [String: Int]
    /// The day the card is “as of”: today on a live finish, the workout date in history.
    let asOf: Date
}

enum ShareStats {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = 2
        return c
    }

    static func weekStart(_ date: Date) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    }

    /// Consecutive weeks (Monday start) with at least one workout, ending this week.
    static func streakWeeks(days: [String: Int], asOf: Date) -> Int {
        let starts = Set(days.keys.compactMap { DayString.date(from: $0) }.map(weekStart))
        var cursor = weekStart(asOf)
        var count = 0
        while starts.contains(cursor) {
            count += 1
            guard let previous = calendar.date(byAdding: .weekOfYear, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }
}

private let cardSize = CGSize(width: 360, height: 450)

/// Shared look of every card: pure black, orange glow, PreWorkout wordmark.
private struct CardFrame<Content: View>: View {
    let caption: String
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [LV.ember.opacity(0.30), .clear], center: UnitPoint(x: 0.2, y: 0.0), startRadius: 0, endRadius: 320)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "dumbbell.fill")
                        .font(.system(size: 15, weight: .bold))
                    Text(verbatim: "PreWorkout")
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                    Spacer()
                }
                .foregroundStyle(LV.ember)
                Spacer(minLength: 8)
                content
                Spacer(minLength: 8)
                Text(verbatim: caption)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(24)
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .environment(\.colorScheme, .dark)
    }
}

private func shareCaption(_ d: ShareData) -> String {
    var parts = [d.dayText]
    if !d.duration.isEmpty { parts.append(d.duration) }
    if d.volume > 0 { parts.append("\(d.volume.short(0)) kg") }
    return parts.joined(separator: " · ")
}

// MARK: Card 1: body map

struct BodyMapCard: View {
    let data: ShareData

    var body: some View {
        CardFrame(caption: shareCaption(data)) {
            VStack(spacing: 14) {
                Text("Mięśnie w tym treningu")
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(1.2)
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                if data.muscles.isEmpty {
                    Text("Brak danych o mięśniach dla tego treningu")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .frame(height: 260)
                } else {
                    HStack(spacing: 16) {
                        BodyFigure(back: false, intensity: data.muscles)
                        BodyFigure(back: true, intensity: data.muscles)
                    }
                    .frame(height: 280)
                }
            }
        }
    }
}

/// Stylised front or back silhouette; worked groups glow orange by relative volume.
struct BodyFigure: View {
    let back: Bool
    let intensity: [MuscleGroup: Double]

    private enum Kind { case ellipse, capsule }

    private struct Region {
        let group: MuscleGroup?
        let kind: Kind
        let x: Double, y: Double, w: Double, h: Double
        let mirror: Bool
    }

    private static let front: [Region] = [
        Region(group: nil, kind: .ellipse, x: 40, y: 2, w: 20, h: 24, mirror: false),
        Region(group: nil, kind: .capsule, x: 31, y: 34, w: 38, h: 60, mirror: false),
        Region(group: .neck, kind: .capsule, x: 45, y: 24, w: 10, h: 12, mirror: false),
        Region(group: .trapezius, kind: .ellipse, x: 30, y: 30, w: 17, h: 8, mirror: true),
        Region(group: .deltoidsSide, kind: .ellipse, x: 13, y: 36, w: 9, h: 17, mirror: true),
        Region(group: .deltoidsFront, kind: .ellipse, x: 21, y: 34, w: 13, h: 16, mirror: true),
        Region(group: .chest, kind: .ellipse, x: 34, y: 38, w: 16, h: 15, mirror: true),
        Region(group: .abs, kind: .capsule, x: 43, y: 55, w: 14, h: 32, mirror: false),
        Region(group: .obliques, kind: .capsule, x: 35, y: 57, w: 8, h: 30, mirror: true),
        Region(group: .biceps, kind: .capsule, x: 12, y: 52, w: 9, h: 26, mirror: true),
        Region(group: .forearm, kind: .capsule, x: 8, y: 80, w: 8, h: 32, mirror: true),
        Region(group: .abductors, kind: .ellipse, x: 27, y: 90, w: 8, h: 16, mirror: true),
        Region(group: .hipFlexors, kind: .ellipse, x: 38, y: 88, w: 11, h: 10, mirror: true),
        Region(group: .quadriceps, kind: .capsule, x: 31, y: 98, w: 16, h: 42, mirror: true),
        Region(group: .adductors, kind: .capsule, x: 45, y: 100, w: 6, h: 34, mirror: true),
        Region(group: .tibialis, kind: .capsule, x: 33, y: 144, w: 8, h: 40, mirror: true),
    ]

    private static let rear: [Region] = [
        Region(group: nil, kind: .ellipse, x: 40, y: 2, w: 20, h: 24, mirror: false),
        Region(group: nil, kind: .capsule, x: 31, y: 34, w: 38, h: 60, mirror: false),
        Region(group: .neck, kind: .capsule, x: 45, y: 24, w: 10, h: 12, mirror: false),
        Region(group: .trapezius, kind: .ellipse, x: 34, y: 28, w: 32, h: 26, mirror: false),
        Region(group: .deltoidsRear, kind: .ellipse, x: 19, y: 34, w: 14, h: 16, mirror: true),
        Region(group: .upperBack, kind: .ellipse, x: 33, y: 50, w: 16, h: 26, mirror: true),
        Region(group: .triceps, kind: .capsule, x: 12, y: 52, w: 9, h: 26, mirror: true),
        Region(group: .forearm, kind: .capsule, x: 8, y: 80, w: 8, h: 32, mirror: true),
        Region(group: .lowerBack, kind: .capsule, x: 42, y: 74, w: 16, h: 20, mirror: false),
        Region(group: .gluteal, kind: .ellipse, x: 32, y: 92, w: 18, h: 17, mirror: true),
        Region(group: .hamstring, kind: .capsule, x: 31, y: 110, w: 16, h: 38, mirror: true),
        Region(group: .adductors, kind: .capsule, x: 45, y: 108, w: 6, h: 28, mirror: true),
        Region(group: .calves, kind: .capsule, x: 32, y: 150, w: 14, h: 36, mirror: true),
    ]

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 100
            let regions = back ? Self.rear : Self.front
            for region in regions {
                let value = region.group.flatMap { intensity[$0] }
                let color: Color
                if let value {
                    color = LV.ember.opacity(0.3 + 0.7 * min(1, max(0, value)))
                } else {
                    color = Color.white.opacity(region.group == nil ? 0.05 : 0.09)
                }
                var rects = [CGRect(x: region.x * scale, y: region.y * scale, width: region.w * scale, height: region.h * scale)]
                if region.mirror {
                    rects.append(CGRect(x: (100 - region.x - region.w) * scale, y: region.y * scale, width: region.w * scale, height: region.h * scale))
                }
                for rect in rects {
                    let path: Path
                    switch region.kind {
                    case .ellipse: path = Path(ellipseIn: rect)
                    case .capsule: path = Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2)
                    }
                    context.fill(path, with: .color(color))
                }
            }
        }
        .aspectRatio(100 / 190, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MARK: Card 2: streak + heatmap

struct StreakCard: View {
    let data: ShareData
    private let weeks = 12

    var body: some View {
        let streak = ShareStats.streakWeeks(days: data.workoutDays, asOf: data.asOf)
        CardFrame(caption: data.dayText) {
            VStack(spacing: 18) {
                VStack(spacing: 2) {
                    Text(verbatim: "\(streak)")
                        .font(.system(size: 88, weight: .heavy, design: .rounded))
                        .foregroundStyle(LV.heroGradient)
                        .monospacedDigit()
                    Text(streak == 1 ? LocalizedStringKey("tydzień z rzędu") : LocalizedStringKey("tygodni z rzędu"))
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(1.2)
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.7))
                }
                heatmap
                Text("Ostatnie 12 tygodni")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private var heatmap: some View {
        let calendar = ShareStats.calendar
        let start = calendar.date(byAdding: .weekOfYear, value: -(weeks - 1), to: ShareStats.weekStart(data.asOf)) ?? data.asOf
        let asOfKey = DayString.string(from: data.asOf)
        return HStack(spacing: 4) {
            ForEach(0..<weeks, id: \.self) { week in
                VStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { day in
                        cell(calendar.date(byAdding: .day, value: week * 7 + day, to: start), asOfKey: asOfKey)
                    }
                }
            }
        }
    }

    private func cell(_ date: Date?, asOfKey: String) -> some View {
        let key = date.map { DayString.string(from: $0) } ?? ""
        let future = (date ?? .distantPast) > data.asOf && key != asOfKey
        let count = data.workoutDays[key] ?? 0
        let fill: Color = future ? .clear : (count == 0 ? Color.white.opacity(0.07) : LV.ember.opacity(count == 1 ? 0.6 : 1))
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(key == asOfKey ? Color.white : Color.clear, lineWidth: 1.5))
            .frame(width: 22, height: 22)
    }
}

// MARK: Card 3: minimal stats

struct MinimalCard: View {
    let data: ShareData

    var body: some View {
        CardFrame(caption: data.dayText) {
            VStack(spacing: 26) {
                if !data.duration.isEmpty {
                    stat(data.duration, "Czas")
                }
                if data.volume > 0 {
                    stat("\(data.volume.short(0)) kg", "Objętość")
                }
            }
        }
    }

    private func stat(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value)
                .font(.system(size: 64, weight: .heavy, design: .rounded))
                .foregroundStyle(LV.heroGradient)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}

// MARK: Share sheet (swipe between cards, share the selected one)

struct ShareCardsSheet: View {
    enum Source {
        case live(LiveSession)
        case saved(Workout)
    }

    let source: Source

    init(session: LiveSession) { source = .live(session) }
    init(workout: Workout) { source = .saved(workout) }

    @Environment(ExerciseStore.self) private var library
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var data: ShareData?
    @State private var page = 0
    @State private var images: [Int: UIImage] = [:]

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let data {
                    TabView(selection: $page) {
                        BodyMapCard(data: data).tag(0)
                        StreakCard(data: data).tag(1)
                        MinimalCard(data: data).tag(2)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                    .frame(height: cardSize.height + 36)
                    if let image = images[page] {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(String(localized: "Mój trening"), image: Image(uiImage: image))
                        ) {
                            Label("Udostępnij", systemImage: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(LiveMood.active.cta, in: Capsule())
                        }
                        .padding(.horizontal, 24)
                    } else {
                        ProgressView().frame(height: 52)
                    }
                } else {
                    ProgressView()
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .navigationTitle("Udostępnij trening")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Gotowe") { dismiss() } }
            }
        }
        .presentationBackground(Color.black)
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    private func load() async {
        let date: String
        let duration: String
        let items: [(id: String, sets: [WorkoutSet])]
        let includeUnsaved: Bool
        switch source {
        case .live(let session):
            date = session.date
            duration = Clock.elapsed(session.elapsedMs(LiveSession.nowMs))
            items = session.exercises.map { (id: $0.item.exerciseId, sets: $0.item.sets) }
            includeUnsaved = true
        case .saved(let workout):
            date = workout.date
            duration = workout.durationMin.map { Clock.text(Double($0) * 60) } ?? ""
            items = workout.exercises.map { (id: $0.exerciseId, sets: $0.sets) }
            includeUnsaved = false
        }

        let person = appState.activePersonId
        var days: [String: Int] = [:]
        let cached: [WorkoutSummary]? = DiskCache.read("workouts", person: person)
        let list = (try? await APIClient.shared.workouts(person: person)) ?? cached ?? []
        for workout in list { days[String(workout.date.prefix(10)), default: 0] += 1 }
        if includeUnsaved { days[date, default: 0] += 1 }

        var raw: [MuscleGroup: Double] = [:]
        for item in items {
            let sets = item.sets.filter { !$0.isWarmup }.count
            guard sets > 0, let info = library.byId[item.id] else { continue }
            for (group, weight) in MuscleMap.weights(muscles: info.muscles, primary: info.musclesPrimary) {
                raw[group, default: 0] += weight * Double(sets)
            }
        }
        let top = raw.values.max() ?? 0
        let muscles: [MuscleGroup: Double] = top > 0 ? raw.mapValues { $0 / top } : [:]

        let volume = items.flatMap(\.sets)
            .filter { !$0.isWarmup }
            .reduce(0.0) { $0 + Double($1.reps ?? 0) * ($1.weightKg ?? 0) }
        let asOf = DayString.date(from: String(date.prefix(10))) ?? Date()
        let built = ShareData(
            dayText: DayString.dayLong(date),
            duration: duration,
            volume: volume,
            muscles: muscles,
            workoutDays: days,
            asOf: asOf
        )
        data = built
        render(built)
    }

    private func render(_ d: ShareData) {
        let views: [AnyView] = [AnyView(BodyMapCard(data: d)), AnyView(StreakCard(data: d)), AnyView(MinimalCard(data: d))]
        for (index, view) in views.enumerated() {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            if let image = renderer.uiImage { images[index] = image }
        }
    }
}
