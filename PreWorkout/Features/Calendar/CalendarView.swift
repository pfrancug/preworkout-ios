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
    /// the person they belong to. A new period inside the window needs no
    /// refetch; outside it, only that window is requested (`?from=&to=`).
    @State private var entriesWindow: (from: String, to: String)?
    @State private var entriesPerson: String?
    @State private var notes: [String: String] = [:]
    @State private var categories: [ActivityCategory] = []
    @State private var items: [String: [CalendarItem]] = [:]
    @State private var loading = false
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
    private var showsInitialError: Bool { hasLoaded && items.isEmpty && loadError != nil }

    var body: some View {
        NavigationStack {
            List {
                if showsInitialLoading {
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
                    Picker("View", selection: $mode) {
                        Text("period.month").tag(CalendarMode.month)
                        Text("period.week").tag(CalendarMode.week)
                    }
                    .pickerStyle(.segmented)
                    CalendarPeriodHeader(title: periodTitle) { shift($0) }
                    if mode == .month {
                        CalendarWeekdayRow(symbols: weekdaySymbols)
                        CalendarMonthGrid(cells: cells, selected: selected, today: DayString.today, items: items, notes: notes) { selected = $0 }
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
            .screenRefresh(refresh: load, onOutboxFlushed: load, onHealthSync: load)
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
            isToday: day == DayString.today,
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

    /// Fetches only the needed window when the current one does not cover it,
    /// then merges it in. Throws so `load()` can fold the failure into its
    /// banner; navigation-triggered calls use `loadEntriesIfNeeded`.
    private func fetchCalendarEntries(person: String) async throws {
        if entriesPerson != person {
            entries = [:]
            entriesWindow = nil
            entriesPerson = person
        }
        let needed = neededEntriesWindow()
        if let window = entriesWindow, window.from <= needed.from, window.to >= needed.to {
            return
        }
        let fetched = try await APIClient.shared.calendarEntries(person: person, from: needed.from, to: needed.to)
        applyCalendarEntries(fetched, from: needed.from, to: needed.to)
    }

    private func applyCalendarEntries(_ fetched: CalendarEntries, from: String, to: String) {
        let merged = CalendarLogic.mergedEntries(current: entries, fetched: fetched, from: from, to: to)
        entries = merged.entries
        entriesWindow = merged.window
    }

    private func loadEntriesIfNeeded(person: String) async {
        do {
            try await fetchCalendarEntries(person: person)
        } catch {
            if !Task.isCancelled {
                loadError = error.localizedDescription
            }
        }
        rebuild()
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let person = appState.activePersonId
        if entriesPerson != person {
            entries = [:]
            entriesWindow = nil
            entriesPerson = person
        }
        if workouts.isEmpty, let cached: [WorkoutSummary] = DiskCache.read("workouts", person: person) {
            workouts = cached
        }
        if entries.isEmpty, let cached: CalendarEntries = DiskCache.read("calendar-entries", person: person) {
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
        do { categories = try await APIClient.shared.categories(person: person) } catch { failure = error.localizedDescription }
        do { try await fetchCalendarEntries(person: person) } catch { failure = error.localizedDescription }
        do { notes = try await APIClient.shared.calendarNotes(person: person) } catch { failure = error.localizedDescription }
        do { workouts = try await APIClient.shared.workouts(person: person) } catch { failure = error.localizedDescription }
        if healthPerson {
            do {
                healthWorkouts = try await APIClient.shared.healthWorkouts(person: person)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        } else {
            healthWorkouts = []
        }
        rebuild()
        // Keep cached/current data on failure; the inline banner (not the
        // mutation alert) reports a failed load, with retry.
        if !Task.isCancelled {
            loadError = failure
            hasLoaded = true
        }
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
            ? (category?.name ?? entry.activityId ?? String(localized: "Activity"))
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
            return error.localizedDescription
        }
    }

    private func saveEntry(_ target: CalendarEntryTarget, _ draft: CalendarEntryDraft) async {
        let person = appState.activePersonId
        do {
            if let entry = target.item?.entry {
                try await APIClient.shared.updateCalendarEntry(
                    entry.id,
                    patch: CalendarEntryPatch(note: draft.note, time: draft.time, timeEnd: draft.timeEnd),
                    person: person
                )
            } else {
                let input: CalendarEntryInput
                if let categoryId = draft.categoryId {
                    input = CalendarEntryInput(
                        type: "activity", activityId: categoryId,
                        time: draft.time, timeEnd: draft.timeEnd,
                        note: draft.note.isEmpty ? nil : draft.note
                    )
                } else {
                    input = CalendarEntryInput(
                        type: "custom", name: draft.name, icon: "other", color: "slate",
                        time: draft.time, timeEnd: draft.timeEnd,
                        note: draft.note.isEmpty ? nil : draft.note
                    )
                }
                _ = try await APIClient.shared.createCalendarEntry(date: draft.date, entry: input, person: person)
                Analytics.send("Calendar.activityAdded")
            }
            // The window may not cover a just-created entry's date; refetch it.
            entriesWindow = nil
            try await fetchCalendarEntries(person: person)
            rebuild()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func deleteEntry(_ entry: CalendarEntry) async {
        let person = appState.activePersonId
        do {
            try await APIClient.shared.deleteCalendarEntry(entry.id, person: person)
            entriesWindow = nil
            for (date, byId) in entries where byId[entry.id] != nil {
                entries[date]?[entry.id] = nil
            }
            rebuild()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveNote(day: String, text: String) async {
        let person = appState.activePersonId
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await APIClient.shared.saveCalendarNote(date: day, note: trimmed, person: person)
            notes[day] = trimmed.isEmpty ? nil : trimmed
            if !trimmed.isEmpty {
                Analytics.send("Calendar.noteAdded")
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
