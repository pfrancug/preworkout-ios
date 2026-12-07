import SwiftUI

/// Sheets for adding/editing calendar activities and for editing a
/// day's note, presented from `CalendarView`.
struct CalendarEntryTarget: Identifiable {
    let id = UUID()
    var date: String
    var item: CalendarItem?
}

struct CalendarEntryDraft {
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
    var onSave: (CalendarEntryDraft) async -> Void

    @State private var date: Date
    @State private var categoryId: String
    @State private var name = ""
    @State private var hasTime: Bool
    @State private var start: Date
    @State private var hasEnd: Bool
    @State private var end: Date
    @State private var note: String
    @State private var saving = false

    init(target: CalendarEntryTarget, categories: [ActivityCategory], onSave: @escaping (CalendarEntryDraft) async -> Void) {
        self.target = target
        self.categories = categories
        self.onSave = onSave
        let entry = target.item?.entry
        _date = State(initialValue: DayString.date(from: target.date) ?? Date())
        _categoryId = State(initialValue: categories.first?.id ?? "")
        _hasTime = State(initialValue: entry?.time != nil)
        let startDate = TimeText.date(from: entry?.time)
        _start = State(initialValue: startDate)
        _hasEnd = State(initialValue: (entry?.timeEnd ?? "").isEmpty == false)
        _end = State(initialValue: TimeText.date(from: entry?.timeEnd, fallback: startDate.addingTimeInterval(3600)))
        _note = State(initialValue: entry?.note ?? "")
    }

    private var canSave: Bool {
        if target.item != nil { return true }
        return !categoryId.isEmpty || !name.trimmingCharacters(in: .whitespaces).isEmpty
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
                        LabeledContent("Date") { Text(verbatim: DayString.label(item.date)) }
                    }
                } else {
                    Section {
                        Picker("Activity", selection: $categoryId) {
                            ForEach(categories) { category in
                                Label(category.name, systemImage: ActivityStyle.symbol(category.icon))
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
                        .maxLength($note, 1000)
                        .lineLimit(2...6)
                }
            }
            .navigationTitle(target.item == nil ? String(localized: "Add activity") : String(localized: "Edit activity"))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(
                title: "Save",
                message: canSave ? nil : String(localized: "Choose an activity or enter a name to save."),
                isEnabled: canSave,
                isSaving: saving
            ) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .appSheet([.large])
    }

    private func save() {
        guard canSave, !saving else { return }
        saving = true
        let draft = CalendarEntryDraft(
            date: DayString.string(from: date),
            categoryId: categoryId.isEmpty ? nil : categoryId,
            name: name.trimmingCharacters(in: .whitespaces),
            time: hasTime ? TimeText.string(from: start) : nil,
            timeEnd: hasTime && hasEnd ? TimeText.string(from: end) : nil,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        Task {
            await onSave(draft)
            saving = false
            dismiss()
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
    var onSave: (String) async -> Void
    @State private var text: String
    @State private var saving = false

    init(target: DayNoteTarget, onSave: @escaping (String) async -> Void) {
        self.target = target
        self.onSave = onSave
        _text = State(initialValue: target.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Day note", text: $text, axis: .vertical)
                        .maxLength($text, 2000)
                        .lineLimit(4...12)
                } footer: {
                    Text("An empty note removes this day's note.")
                }
            }
            .navigationTitle(Text(verbatim: DayString.dayLong(target.day)))
            .navigationBarTitleDisplayMode(.inline)
            .bottomSaveBar(title: "Save", isSaving: saving) { save() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .appSheet([.medium, .large])
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let value = text
        Task {
            await onSave(value)
            saving = false
            dismiss()
        }
    }
}
