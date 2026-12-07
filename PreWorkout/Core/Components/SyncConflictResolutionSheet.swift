import SwiftUI

/// One side of a sync-conflict pair, as plain lines for the resolution
/// sheet. Built by the owning list (diary/calendar) from its record, so
/// the sheet itself stays table-agnostic.
struct SyncConflictRecordDisplay {
    var title: String
    var lines: [String]
}

extension SyncConflictRecordDisplay {
    /// Diary row: day, body weight when logged, kcal/macros when present.
    static func diary(_ row: DiaryRow) -> SyncConflictRecordDisplay {
        var lines: [String] = []
        if let kg = row.displayWeight {
            lines.append("\(kg.short()) kg")
        }
        if row.hasNutrition {
            let values = NutritionValues(
                kcal: row.kcal, protein: row.protein, fat: row.fat, carbs: row.carbs
            )
            lines.append(NutritionText.summary(values))
        }
        return SyncConflictRecordDisplay(
            title: DayString.label(String(row.date.prefix(10))), lines: lines
        )
    }

    /// Calendar entry: title (resolved by the owner, e.g. category name),
    /// day, time span and note when present.
    static func calendar(date: String, entry: CalendarEntry, title: String) -> SyncConflictRecordDisplay {
        var lines = [DayString.label(String(date.prefix(10)))]
        let time = [entry.time, entry.timeEnd]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " – ")
        if !time.isEmpty { lines.append(time) }
        if let note = entry.note, !note.isEmpty { lines.append(note) }
        return SyncConflictRecordDisplay(title: title, lines: lines)
    }
}

/// Resolution sheet for one divergent sync-conflict pair: both records
/// side by side with explicit keep choices. Keeping a record deletes the
/// OTHER one on the server, so "Keep other" carries the destructive role
/// (it is the choice that destroys the tapped record). Actions stay
/// disabled while a resolve request is in flight; a failure keeps the
/// sheet open with an inline error and local state untouched. Each
/// callback returns nil on success (the owner has already applied the
/// server outcome) or the error message to show.
struct SyncConflictResolutionSheet: View {
    @Environment(\.dismiss) private var dismiss
    var first: SyncConflictRecordDisplay
    var second: SyncConflictRecordDisplay
    var onKeepFirst: () async -> String?
    var onKeepSecond: () async -> String?

    @State private var inFlight = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Two versions of this record were kept. Keep one — the other will be deleted.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("This record") {
                    recordLines(first)
                    Button("Keep this") { keep(using: onKeepFirst) }
                        .disabled(inFlight)
                }
                Section("Other record") {
                    recordLines(second)
                    Button("Keep other", role: .destructive) { keep(using: onKeepSecond) }
                        .disabled(inFlight)
                }
                if let error {
                    Section {
                        ErrorText(message: error)
                    }
                }
                if inFlight {
                    Section {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("Sync conflict")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(inFlight)
                }
            }
        }
        .appSheet()
    }

    private func recordLines(_ record: SyncConflictRecordDisplay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: record.title)
                .font(.headline)
            ForEach(Array(record.lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func keep(using action: @escaping () async -> String?) {
        guard !inFlight else { return }
        inFlight = true
        error = nil
        Task {
            if let message = await action() {
                error = message
                inFlight = false
            } else {
                dismiss()
            }
        }
    }
}
