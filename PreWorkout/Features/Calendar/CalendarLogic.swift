import Foundation

/// Month/week mode of `CalendarView`, persisted via `@AppStorage`.
enum CalendarMode: String, CaseIterable, Identifiable {
    case month, week
    var id: String { rawValue }
}

/// Pure calendar derivations: period geometry, the month grid, the
/// entries fetch window and the merging of entries/workouts into day
/// items. No view state — every input arrives as a parameter.
enum CalendarLogic {
    /// Both "HH:mm". Equal times are allowed (zero length).
    static func endsBeforeStart(start: String?, end: String?) -> Bool {
        guard let start, let end, !start.isEmpty, !end.isEmpty else { return false }
        return end < start
    }

    /// An hour after `start`, but never past midnight.
    static func defaultEnd(start: Date, calendar: Calendar) -> Date {
        let next = start.addingTimeInterval(3600)
        if calendar.isDate(next, inSameDayAs: start) { return next }
        return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: start) ?? start
    }

    static func monthStart(anchor: Date, calendar: Calendar) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)) ?? anchor
    }

    static func weekStart(anchor: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? calendar.startOfDay(for: anchor)
    }

    static func weekDays(weekStart: Date, calendar: Calendar) -> [Date] {
        (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
    }

    static func periodTitle(mode: CalendarMode, anchor: Date, calendar: Calendar) -> String {
        if mode == .month {
            return monthStart(anchor: anchor, calendar: calendar).formatted(.dateTime.month(.wide).year())
        }
        let start = weekStart(anchor: anchor, calendar: calendar)
        guard let last = weekDays(weekStart: start, calendar: calendar).last else { return "" }
        let first = start.formatted(.dateTime.day().month(.abbreviated))
        let end = last.formatted(.dateTime.day().month(.abbreviated))
        return first + " – " + end
    }

    static func weekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...]) + Array(symbols[..<first])
    }

    static func cells(monthStart: Date, calendar: Calendar) -> [Date?] {
        let start = monthStart
        guard let range = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let weekday = calendar.component(.weekday, from: start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var days: [Date?] = Array(repeating: nil, count: leading)
        for day in range {
            days.append(calendar.date(byAdding: .day, value: day - 1, to: start))
        }
        while days.count % 7 != 0 {
            days.append(nil)
        }
        return days
    }

    /// The selected day after shifting the period by one step: in month
    /// mode it stays put while it still falls in the shown month,
    /// otherwise it becomes today or the period start (the week-mode
    /// rule is the same on the week's days).
    static func selectionAfterShift(
        mode: CalendarMode, selected: String, monthStart: Date, weekDays: [Date], today: String
    ) -> String {
        if mode == .month {
            let key = String(DayString.string(from: monthStart).prefix(7))
            if selected.hasPrefix(key) { return selected }
            return today.hasPrefix(key) ? today : DayString.string(from: monthStart)
        }
        let days = weekDays.map { DayString.string(from: $0) }
        return days.contains(today) ? today : (days.first ?? today)
    }

    /// Merges entries, logged workouts and Health workouts into the
    /// per-day items shown in the calendar.
    static func items(
        entries: CalendarEntries, workouts: [WorkoutSummary],
        healthWorkouts: [HealthWorkout], categories: [ActivityCategory]
    ) -> [String: [CalendarItem]] {
        var entryById: [String: (date: String, entry: CalendarEntry)] = [:]
        for (date, byId) in entries {
            for entry in byId.values {
                entryById[entry.id] = (date, entry)
            }
        }
        let merged = Set(workouts.compactMap(\.calendarEntryId).filter { entryById[$0] != nil })
        var result: [String: [CalendarItem]] = [:]

        for (date, byId) in entries {
            for entry in byId.values where !merged.contains(entry.id) {
                let category = entry.type == "activity" ? categories.first { $0.id == entry.activityId } : nil
                let title = entry.type == "activity"
                    ? (category?.displayName ?? entry.activityId ?? String(localized: "Activity"))
                    : (entry.name ?? String(localized: "Activity"))
                result[date, default: []].append(
                    CalendarItem(
                        id: "entry-" + entry.id,
                        date: date,
                        title: title,
                        symbol: ActivityStyle.symbol(category?.icon ?? entry.icon),
                        colorId: category?.color ?? entry.color,
                        time: entry.time,
                        timeEnd: entry.timeEnd,
                        note: entry.note,
                        workout: nil,
                        entry: entry,
                        syncConflictAt: entry.syncConflictAt
                    )
                )
            }
        }

        for workout in workouts {
            let linked = workout.calendarEntryId.flatMap { entryById[$0] }
            let date = linked?.date ?? workout.date
            let category = categories.first { $0.id == workout.categoryId }
            let title = !workout.title.isEmpty
                ? workout.title
                : (category?.displayName ?? workout.planDayName ?? String(localized: "Workout"))
            result[date, default: []].append(
                CalendarItem(
                    id: "workout-" + workout.id,
                    date: date,
                    title: title,
                    symbol: "dumbbell",
                    colorId: nil,
                    time: linked?.entry.time,
                    timeEnd: linked?.entry.timeEnd,
                    note: linked?.entry.note,
                    workout: workout,
                    entry: nil,
                    syncConflictAt: linked?.entry.syncConflictAt
                )
            )
        }

        for health in healthWorkouts {
            let start = health.startDate
            let end = health.endDate
            result[health.date, default: []].append(
                CalendarItem(
                    id: "health-" + health.uuid,
                    date: health.date,
                    title: health.title,
                    symbol: health.symbol,
                    colorId: nil,
                    time: start.map { TimeText.string(from: $0) },
                    timeEnd: end.map { TimeText.string(from: $0) },
                    note: health.sourceName.isEmpty ? nil : health.sourceName,
                    workout: nil,
                    entry: nil,
                    healthWorkout: health
                )
            )
        }

        for key in result.keys {
            result[key]?.sort { ($0.time ?? "99:99", $0.title) < ($1.time ?? "99:99", $1.title) }
        }
        return result
    }

    /// `entries` with `entry` on `day` and nowhere else.
    static func placing(_ entry: CalendarEntry, on day: String, in entries: CalendarEntries) -> CalendarEntries {
        var result = entries.mapValues { $0.filter { $0.key != entry.id } }.filter { !$0.value.isEmpty }
        result[day, default: [:]][entry.id] = entry
        return result
    }

    // MARK: Entries fetch window (S17)

    /// The visible period expanded by about two months each way, as inclusive
    /// `YYYY-MM-DD` bounds for `?from=&to=`. Shifting one period at a time
    /// stays inside the previously fetched window; larger jumps refetch.
    static func neededEntriesWindow(
        mode: CalendarMode, anchor: Date, calendar: Calendar
    ) -> (from: String, to: String) {
        let start: Date
        let end: Date
        if mode == .month {
            start = monthStart(anchor: anchor, calendar: calendar)
            let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 30
            end = calendar.date(byAdding: .day, value: max(days - 1, 0), to: start) ?? start
        } else {
            start = weekStart(anchor: anchor, calendar: calendar)
            end = weekDays(weekStart: start, calendar: calendar).last ?? start
        }
        let from = calendar.date(byAdding: .day, value: -62, to: start) ?? start
        let to = calendar.date(byAdding: .day, value: 62, to: end) ?? end
        return (DayString.string(from: from), DayString.string(from: to))
    }

    /// Merges a fetched entries window into the current ones: a ranged
    /// answer replaces that window's dates and keeps everything outside
    /// it (the returned window records what was fetched).
    static func mergedEntries(
        current: CalendarEntries, fetched: CalendarEntries, from: String, to: String
    ) -> (entries: CalendarEntries, window: (from: String, to: String)?) {
        if fetched.keys.contains(where: { $0 < from || $0 > to }) {
            // Safe fallback: the server ignored `?from=&to=` and answered with
            // the full history — take it wholesale (the previous behavior) and
            // leave the window unknown so the next load retries the range.
            return (fetched, nil)
        }
        // Ranged answer: replace this window's dates, keep everything outside
        // except activities that moved into the window.
        let answered = Set(fetched.values.flatMap { Array($0.keys) })
        var result = current
            .filter { $0.key < from || $0.key > to }
            .mapValues { $0.filter { !answered.contains($0.key) } }
        for (date, byId) in fetched {
            result[date] = byId
        }
        return (result, (from: from, to: to))
    }
}
