import SwiftUI

/// Tab: month and week calendar with logged workouts, other activities and day notes.
struct CalendarView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("preworkout.calendar.mode") private var mode: CalendarMode = .month
    @State private var anchor = Date()
    @State private var selected = DayString.today
    @State private var workouts: [WorkoutSummary] = []
    @State private var healthWorkouts: [HealthWorkout] = []
    @State private var entries: CalendarEntries = [:]
    /// Inclusive date window the current `entries` were fetched for (S17), and
    /// the person they belong to. Moving to a period inside the window needs no
    /// refetch; outside it, only that window is requested (`?from=&to=`).
    @State private var entriesWindow: (from: String, to: String)?
    @State private var entriesPerson: String?
    @State private var notes: [String: String] = [:]
    @State private var categories: [ActivityCategory] = []
    @State private var items: [String: [CalendarItem]] = [:]
    @State private var gate = ReloadGate()
    @State private var today = DayString.today
    /// Failure of a period-navigation fetch, cleared by the next good one.
    @State private var entriesError: String?
    @State private var editor: CalendarEntryTarget?
    @State private var conflictPair: SyncConflictResolution.CalendarPair?
    @State private var pendingWorkoutDetail: WorkoutSummary?
    @State private var noteEditor: DayNoteTarget?
    @State private var pendingDelete: CalendarEntry?
    @State private var hasLoaded = false
    @State private var loadError: String?
    @State private var error: String?

    private var calendar: Calendar { Calendar.current }

    /// Cached/fetched items are shown as soon as any exists; loading and
    /// error+retry only replace the calendar when there is nothing cached.
    /// (`error` stays reserved for save/delete alerts.)
    private var showsInitialLoading: Bool { !hasLoaded && items.isEmpty }
    private var showsInitialError: Bool { hasLoaded && items.isEmpty && bannerError != nil }
    private var bannerError: String? { loadError ?? entriesError }

    var body: some View {
        NavigationStack {
            List {
                if showsInitialLoading {
                    Section {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } else if showsInitialError {
                    Section {
                        if let bannerError {
                            LoadErrorBanner(message: bannerError, retry: load)
                        }
                    }
                } else {
                if let bannerError {
                    Section {
                        LoadErrorBanner(message: bannerError, retry: load)
                    }
                }
                Section {
                    Picker("View", selection: $mode) {
                        Text("period.month").tag(CalendarMode.month)
                        Text("period.week").tag(CalendarMode.week)
                    }
                    .pickerStyle(.segmented)
                    CalendarPeriodHeader(title: periodTitle) { shift($0) }
                    if mode == .month {
                        CalendarWeekdayRow(symbols: weekdaySymbols)
                        CalendarMonthGrid(cells: cells, selected: selected, today: today, items: items, notes: notes) { selected = $0 }
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)

                if mode == .month {
                    daySection(selected)
                } else {
                    ForEach(weekDays, id: \.self) { day in
                        daySection(DayString.string(from: day))
                    }
                }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Today") { goToday() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add activity", systemImage: "plus") {
                        editor = CalendarEntryTarget(date: selected, item: nil)
                    }
                }
            }
            .screenRefresh(
                refresh: load, onOutboxFlushed: load, onHealthSync: load, reloadOnDayChange: true
            )
            .onChange(of: mode) { _, _ in
                anchor = DayString.date(from: selected) ?? Date()
            }
            // Period navigation outside the fetched entries window refetches
            // just that window (S17); inside it this is a no-op.
            .onChange(of: anchor) { _, _ in
                Task { await loadEntriesIfNeeded(person: appState.activePersonId) }
            }
            .sheet(item: $editor) { target in
                CalendarEntrySheet(
                    target: target,
                    categories: categories.filter { !($0.archived ?? false) }
                ) { draft in
                    await saveEntry(target, draft)
                }
            }
            .sheet(item: $noteEditor) { target in
                DayNoteSheet(target: target) { text in
                    await saveNote(day: target.day, text: text)
                }
            }
            .sheet(item: $conflictPair) { pair in
                SyncConflictResolutionSheet(
                    first: calendarDisplay(date: pair.firstDate, entry: pair.first),
                    second: calendarDisplay(date: pair.secondDate, entry: pair.second),
                    onKeepFirst: {
                        await resolveCalendarConflict(
                            keepId: pair.first.id, dropId: pair.second.id, fallbackDate: pair.firstDate
                        )
                    },
                    onKeepSecond: {
                        await resolveCalendarConflict(
                            keepId: pair.second.id, dropId: pair.first.id, fallbackDate: pair.secondDate
                        )
                    }
                )
            }
            .navigationDestination(item: $pendingWorkoutDetail) { workout in
                WorkoutDetailView(workoutId: workout.id)
            }
            .alert(
                "Delete this activity?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                presenting: pendingDelete
            ) { entry in
                Button("Delete", role: .destructive) { Task { await deleteEntry(entry) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This can't be undone.")
            }
            .alert("Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
        }
        .appNavigationChrome()
        .keepsTabBarVisible("calendar")
    }

    // MARK: Period header + grid

    private var monthStart: Date { CalendarLogic.monthStart(anchor: anchor, calendar: calendar) }

    private var weekStart: Date { CalendarLogic.weekStart(anchor: anchor, calendar: calendar) }

    private var weekDays: [Date] { CalendarLogic.weekDays(weekStart: weekStart, calendar: calendar) }

    private var periodTitle: String { CalendarLogic.periodTitle(mode: mode, anchor: anchor, calendar: calendar) }

    private var weekdaySymbols: [String] { CalendarLogic.weekdaySymbols(calendar: calendar) }

    private var cells: [Date?] { CalendarLogic.cells(monthStart: monthStart, calendar: calendar) }

    // MARK: Day content

    private func daySection(_ day: String) -> some View {
        let note = notes[day] ?? ""
        return CalendarDaySection(
            day: day,
            dayItems: items[day] ?? [],
            note: note,
            showsEmptyHint: mode == .month,
            isToday: day == today,
            onAdd: {
                selected = day
                editor = CalendarEntryTarget(date: day, item: nil)
            },
            onEdit: { editor = CalendarEntryTarget(date: $0.date, item: $0) },
            onResolveConflict: { handleConflictTap($0) },
            onDelete: { pendingDelete = $0 },
            onEditNote: { noteEditor = DayNoteTarget(day: day, text: note) }
        )
    }

    // MARK: Navigation

    private func shift(_ delta: Int) {
        let component: Calendar.Component = mode == .month ? .month : .weekOfYear
        guard let next = calendar.date(byAdding: component, value: delta, to: anchor) else { return }
        anchor = next
        selected = CalendarLogic.selectionAfterShift(
            mode: mode,
            selected: selected,
            monthStart: monthStart,
            weekDays: weekDays,
            today: DayString.today
        )
    }

    private func goToday() {
        anchor = Date()
        selected = DayString.today
    }

    // MARK: Data

    private func rebuild() {
        items = CalendarLogic.items(
            entries: entries, workouts: workouts, healthWorkouts: healthWorkouts, categories: categories
        )
    }

    // MARK: Entries fetch window (S17)

    /// The visible period expanded by about two months each way, as inclusive
    /// `YYYY-MM-DD` bounds for `?from=&to=`. Shifting one period at a time
    /// stays inside the previously fetched window; larger jumps refetch.
    private func neededEntriesWindow() -> (from: String, to: String) {
        CalendarLogic.neededEntriesWindow(mode: mode, anchor: anchor, calendar: calendar)
    }

    /// Fetches the needed window and merges it in; without `force` only when the
    /// current one does not cover it. Throws so `load()` can fold the failure into
    /// its banner; navigation-triggered calls use `loadEntriesIfNeeded`.
    private func fetchCalendarEntries(person: String, force: Bool) async throws {
        if entriesPerson != person {
            entries = [:]
            entriesWindow = nil
            entriesPerson = person
        }
        let needed = neededEntriesWindow()
        if !force, let window = entriesWindow, window.from <= needed.from, window.to >= needed.to {
            return
        }
        let fetched = try await APIClient.shared.calendarEntries(person: person, from: needed.from, to: needed.to)
        guard entriesPerson == person else { return }
        applyCalendarEntries(fetched, from: needed.from, to: needed.to)
    }

    private func applyCalendarEntries(_ fetched: CalendarEntries, from: String, to: String) {
        let merged = CalendarLogic.mergedEntries(current: entries, fetched: fetched, from: from, to: to)
        entries = merged.entries
        entriesWindow = merged.window
    }

    private func loadEntriesIfNeeded(person: String) async {
        do {
            try await fetchCalendarEntries(person: person, force: false)
            entriesError = nil
        } catch {
            if !Task.isCancelled {
                entriesError = UserMessage.text(for: error)
            }
        }
        rebuild()
    }

    private func load() async {
        await gate.run { await performLoad() }
    }

    /// A new day moves the selection along if it was still on the old "today".
    private func rollOverDay() {
        let now = DayString.today
        guard now != today else { return }
        if selected == today {
            selected = now
            anchor = Date()
        }
        today = now
    }

    private func performLoad() async {
        rollOverDay()
        let person = appState.activePersonId
        if entriesPerson != person {
            entries = [:]
            entriesWindow = nil
            entriesPerson = person
        }
        if workouts.isEmpty, let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) {
            workouts = cached
        }
        if entries.isEmpty, let cached = await APIClient.shared.cachedCalendarEntries(person: person) {
            entries = cached
        }
        if notes.isEmpty, let cached: [String: String] = DiskCache.read("calendar-notes", person: person) {
            notes = cached
        }
        if categories.isEmpty, let cached: [ActivityCategory] = DiskCache.read("categories", person: person) {
            categories = cached
        }
        let healthPerson = HealthSync.syncPersonId() == person
        if healthPerson, healthWorkouts.isEmpty,
           let cached: [HealthWorkout] = DiskCache.read("health-workouts", person: person) {
            healthWorkouts = cached
        }
        rebuild()

        var failure: String?
        do { categories = try await APIClient.shared.activityCategories(person: person) } catch { failure = UserMessage.text(for: error) }
        do { try await fetchCalendarEntries(person: person, force: true) } catch { failure = UserMessage.text(for: error) }
        do { notes = try await APIClient.shared.calendarNotes(person: person) } catch { failure = UserMessage.text(for: error) }
        do { workouts = try await APIClient.shared.workouts(person: person) } catch { failure = UserMessage.text(for: error) }
        if healthPerson {
            do {
                healthWorkouts = try await APIClient.shared.healthWorkouts(person: person)
            } catch {
                if failure == nil { failure = UserMessage.text(for: error) }
            }
        } else {
            healthWorkouts = []
        }
        rebuild()
        // Keep cached/current data on failure; the inline banner (not the
        // mutation alert) reports a failed load, with retry.
        loadError = failure
        entriesError = nil
        hasLoaded = true
    }

    /// Tap on a sync-conflict row: open the resolution sheet when the
    /// entry and its twin are loaded; otherwise keep the row's usual
    /// action (entry editor, workout detail).
    private func handleConflictTap(_ item: CalendarItem) {
        let entryId = item.entry?.id ?? item.workout?.calendarEntryId
        if let entryId,
           let pair = SyncConflictResolution.calendarPair(in: entries, recordId: entryId) {
            conflictPair = pair
            return
        }
        if item.entry != nil {
            editor = CalendarEntryTarget(date: item.date, item: item)
        } else if let workout = item.workout {
            pendingWorkoutDetail = workout
        }
    }

    /// Sheet display for one entry; the title follows the same
    /// category/name resolution as the calendar rows (`CalendarLogic`).
    private func calendarDisplay(date: String, entry: CalendarEntry) -> SyncConflictRecordDisplay {
        let category = entry.type == "activity" ? categories.first { $0.id == entry.activityId } : nil
        let title = entry.type == "activity"
            ? (category?.displayName ?? entry.activityId ?? String(localized: "Activity"))
            : (entry.name ?? String(localized: "Activity"))
        return .calendar(date: date, entry: entry, title: title)
    }

    /// Server-first resolution for the sheet: only a successful answer
    /// rewrites the local entries (keeper-only, marker cleared); a
    /// failure returns the message for the sheet, state untouched.
    private func resolveCalendarConflict(keepId: String, dropId: String, fallbackDate: String) async -> String? {
        let person = appState.activePersonId
        do {
            entries = try await SyncConflictResolution.resolveCalendar(
                entries: entries, dropId: dropId, fallbackDate: fallbackDate
            ) {
                try await APIClient.shared.resolveCalendarSyncConflict(
                    person: person, keepId: keepId, dropId: dropId
                )
            }
            rebuild()
            return nil
        } catch {
            return UserMessage.text(for: error)
        }
    }

    /// Returns the failure message for the sheet, or nil once the change is
    /// saved or queued offline (both are applied locally at once).
    private func saveEntry(_ target: CalendarEntryTarget, _ draft: CalendarEntryDraft) async -> String? {
        let person = appState.activePersonId
        let note = draft.note.isEmpty ? nil : draft.note
        let savedId: String
        do {
            if let entry = target.item?.entry, let date = target.item?.date {
                let moves = draft.date != date
                try await APIClient.shared.updateCalendarEntry(
                    entry.id,
                    patch: CalendarEntryPatch(
                        note: draft.note, time: draft.time, timeEnd: draft.timeEnd,
                        date: moves ? draft.date : nil
                    ),
                    person: person
                )
                var updated = entry
                updated.note = note
                updated.time = draft.time
                updated.timeEnd = draft.timeEnd
                entries = CalendarLogic.placing(updated, on: draft.date, in: entries)
                if moves {
                    // Show the day the activity went to.
                    selected = draft.date
                    anchor = DayString.date(from: draft.date) ?? anchor
                }
                savedId = entry.id
            } else {
                let input: CalendarEntryInput
                if let categoryId = draft.categoryId {
                    input = CalendarEntryInput(
                        type: "activity", activityId: categoryId,
                        time: draft.time, timeEnd: draft.timeEnd, note: note
                    )
                } else {
                    input = CalendarEntryInput(
                        type: "custom", name: draft.name, icon: "other", color: "slate",
                        time: draft.time, timeEnd: draft.timeEnd, note: note
                    )
                }
                let created = try await APIClient.shared.createCalendarEntry(
                    date: draft.date, entry: input, person: person
                )
                Analytics.send("Calendar.activityAdded")
                entries[draft.date, default: [:]][created.id] = created
                savedId = created.id
            }
        } catch {
            return UserMessage.text(for: error)
        }
        rebuild()
        Task { await refreshEntriesQuietly(savedId: savedId, person: person) }
        return nil
    }

    /// Picks up the server's version of a sent write. A still-queued write keeps
    /// the local copy, and a failed refetch is not an error: the save worked.
    @MainActor
    private func refreshEntriesQuietly(savedId: String, person: String) async {
        guard !Outbox.shared.hasPending(kind: .calendarEntry, person: person, key: "entry:" + savedId) else { return }
        let needed = neededEntriesWindow()
        guard let fetched = try? await APIClient.shared.calendarEntries(person: person, from: needed.from, to: needed.to),
              entriesPerson == person else { return }
        applyCalendarEntries(fetched, from: needed.from, to: needed.to)
        rebuild()
    }

    private func deleteEntry(_ entry: CalendarEntry) async {
        let person = appState.activePersonId
        do {
            try await APIClient.shared.deleteCalendarEntry(entry.id, person: person)
            for (date, byId) in entries where byId[entry.id] != nil {
                entries[date]?[entry.id] = nil
            }
            rebuild()
        } catch {
            self.error = UserMessage.text(for: error)
        }
    }

    private func saveNote(day: String, text: String) async -> String? {
        let person = appState.activePersonId
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await APIClient.shared.saveCalendarNote(date: day, note: trimmed, person: person)
            notes[day] = trimmed.isEmpty ? nil : trimmed
            if !trimmed.isEmpty {
                Analytics.send("Calendar.noteAdded")
            }
            return nil
        } catch {
            return UserMessage.text(for: error)
        }
    }
}
