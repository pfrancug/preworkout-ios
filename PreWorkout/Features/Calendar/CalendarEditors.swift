import SwiftUI

/// Sheets for adding/editing calendar activities and for editing a
/// day's note, presented from `CalendarView`.
struct CalendarEntryTarget: Identifiable {
    let id = UUID()
    var date: String
    var item: CalendarItem?
}

struct CalendarEntryDraft: Equatable {
    var date: String
    /// nil = custom activity named `name`
    var categoryId: String?
    var name: String
    var time: String?
    var timeEnd: String?
    var note: String
}

struct CalendarEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: CalendarEntryTarget
    let categories: [ActivityCategory]
    /// Returns a failure message; the sheet then stays open with the input.
    var onSave: (CalendarEntryDraft) async -> String?

    @State private var saveError: String?
    @State private var date: Date
    @State private var categoryId: String
    @State private var name = ""
    @State private var hasTime: Bool
    @State private var start: Date
    @State private var hasEnd: Bool
    @State private var end: Date
    @State private var note: String
    @State private var original: CalendarEntryDraft
    @State private var confirmDiscard = false
    @State private var saving = false

    init(target: CalendarEntryTarget, categories: [ActivityCategory], onSave: @escaping (CalendarEntryDraft) async -> String?) {
        self.target = target
        self.categories = categories
        self.onSave = onSave
        let entry = target.item?.entry
        let day = DayString.date(from: target.date) ?? Date()
        _date = State(initialValue: day)
        let category = categories.first?.id ?? ""
        _categoryId = State(initialValue: category)
        let timed = entry?.time != nil
        _hasTime = State(initialValue: timed)
        let startDate = TimeText.date(from: entry?.time)
        _start = State(initialValue: startDate)
        let ends = (entry?.timeEnd ?? "").isEmpty == false
        _hasEnd = State(initialValue: ends)
        let endDate = TimeText.date(from: entry?.timeEnd, fallback: startDate.addingTimeInterval(3600))
        _end = State(initialValue: endDate)
        _note = State(initialValue: entry?.note ?? "")
        _original = State(initialValue: Self.draft(
            day: day, categoryId: category, name: "", start: timed ? startDate : nil,
            end: timed && ends ? endDate : nil, note: entry?.note ?? ""
        ))
    }

    private static func draft(
        day: Date, categoryId: String, name: String, start: Date?, end: Date?, note: String
    ) -> CalendarEntryDraft {
        CalendarEntryDraft(
            date: DayString.string(from: day),
            categoryId: categoryId.isEmpty ? nil : categoryId,
            name: name.trimmingCharacters(in: .whitespaces),
            time: start.map { TimeText.string(from: $0) },
            timeEnd: end.map { TimeText.string(from: $0) },
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var currentDraft: CalendarEntryDraft {
        Self.draft(
            day: date, categoryId: categoryId, name: name, start: hasTime ? start : nil,
            end: hasTime && hasEnd ? end : nil, note: note
        )
    }

    private var isDirty: Bool { currentDraft != original }

    private var endBeforeStart: Bool {
        hasTime && hasEnd && CalendarLogic.endsBeforeStart(
            start: TimeText.string(from: start), end: TimeText.string(from: end)
        )
    }

    private var hasActivity: Bool {
        target.item != nil || !categoryId.isEmpty || !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var canSave: Bool { hasActivity && !endBeforeStart }

    private var blockedMessage: String? {
        if !hasActivity { return String(localized: "Choose an activity or enter a name to save.") }
        if endBeforeStart { return String(localized: "The end time is earlier than the start time.") }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let item = target.item {
                    Section {
                        Label {
                            Text(verbatim: item.title)
                        } icon: {
                            Image(systemName: item.symbol).foregroundStyle(item.color)
                        }
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                    }
                } else {
                    Section {
                        Picker("Activity", selection: $categoryId) {
                            ForEach(categories) { category in
                                Label(category.displayName, systemImage: ActivityStyle.symbol(category.icon))
                                    .tag(category.id)
                            }
                            Label("calendar.otherCategory", systemImage: "ellipsis.circle").tag("")
                        }
                        if categoryId.isEmpty {
                            TextField("common.name", text: $name)
                                .maxLength($name, 120)
                        }
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                    }
                }
                Section {
                    Toggle("common.clockTime", isOn: $hasTime.animation())
                    if hasTime {
                        DatePicker("calendar.startTime", selection: $start, displayedComponents: .hourAndMinute)
                        Toggle("End time", isOn: $hasEnd.animation())
                        if hasEnd {
                            DatePicker("End", selection: $end, displayedComponents: .hourAndMinute)
                        }
                    }
                }
                Section {
                    TextField("Note", text: $note, axis: .vertical)
                        .keyboardDone()
                        .maxLength($note, 1000)
                        .lineLimit(2...6)
                }
                if let saveError {
                    Section { ErrorText(message: saveError) }
                }
            }
            .onChange(of: hasEnd) { _, on in
                // A new end time starts after the start time, not past midnight.
                if on && endBeforeStart { end = CalendarLogic.defaultEnd(start: start, calendar: .current) }
            }
            .navigationTitle(target.item == nil ? String(localized: "Add activity") : String(localized: "Edit activity"))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(
                title: "Save",
                message: blockedMessage,
                isEnabled: canSave,
                isSaving: saving
            ) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                }
            }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
        }
        .appSheet([.large])
    }

    private func save() {
        guard canSave, !saving else { return }
        saving = true
        let draft = currentDraft
        saveError = nil
        Task {
            saveError = await onSave(draft)
            saving = false
            if saveError == nil { dismiss() }
        }
    }
}

struct DayNoteTarget: Identifiable {
    let id = UUID()
    var day: String
    var text: String
}

struct DayNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: DayNoteTarget
    /// Returns a failure message; the sheet then stays open with the text.
    var onSave: (String) async -> String?
    @State private var saveError: String?
    @State private var text: String
    @State private var confirmDiscard = false
    @State private var saving = false

    init(target: DayNoteTarget, onSave: @escaping (String) async -> String?) {
        self.target = target
        self.onSave = onSave
        _text = State(initialValue: target.text)
    }

    private var isDirty: Bool { text != target.text }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Day note", text: $text, axis: .vertical)
                        .keyboardDone()
                        .maxLength($text, 2000)
                        .lineLimit(4...12)
                } footer: {
                    Text("An empty note removes this day's note.")
                }
                if let saveError {
                    Section { ErrorText(message: saveError) }
                }
            }
            .navigationTitle(Text(verbatim: DayString.dayLong(target.day)))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(title: "Save", isSaving: saving) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if isDirty { confirmDiscard = true } else { dismiss() }
                    }
                }
            }
            .discardChangesAlert(isPresented: $confirmDiscard) { dismiss() }
            .interactiveDismissDisabled(isDirty || saving)
        }
        .appSheet([.medium, .large])
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let value = text
        saveError = nil
        Task {
            saveError = await onSave(value)
            saving = false
            if saveError == nil { dismiss() }
        }
    }
}
