import SwiftUI

/// A day's section in the calendar list: its items, the note row and,
/// in month mode, the empty-day hint.
struct CalendarDaySection: View {
    let day: String
    let dayItems: [CalendarItem]
    let note: String
    let showsEmptyHint: Bool
    let isToday: Bool
    var onAdd: () -> Void
    var onEdit: (CalendarItem) -> Void
    var onResolveConflict: (CalendarItem) -> Void
    var onDelete: (CalendarEntry) -> Void
    var onEditNote: () -> Void

    var body: some View {
        Section {
            ForEach(dayItems) { item in
                CalendarItemRow(
                    item: item, onEdit: onEdit, onResolveConflict: onResolveConflict, onDelete: onDelete
                )
            }
            CalendarDayNoteRow(note: note, onEdit: onEditNote)
            if dayItems.isEmpty && note.isEmpty && showsEmptyHint {
                Text("Nothing on this day")
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text(verbatim: DayString.dayLong(day))
                if isToday {
                    Text("Today")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Button {
                    onAdd()
                } label: {
                    Image(systemName: "plus.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Add activity"))
            }
            .buttonStyle(.borderless)
        }
    }
}

/// One calendar line: navigation for logged workouts, an edit button
/// (with swipe-to-delete) for manual activities. Tapping a sync-conflict
/// row goes to the conflict owner instead (resolution sheet when the
/// pair is loaded, the row's usual action otherwise).
struct CalendarItemRow: View {
    let item: CalendarItem
    var onEdit: (CalendarItem) -> Void
    var onResolveConflict: (CalendarItem) -> Void
    var onDelete: (CalendarEntry) -> Void

    var body: some View {
        if let health = item.healthWorkout {
            NavigationLink {
                HealthWorkoutDetailView(workout: health)
            } label: {
                CalendarItemLabel(item: item)
            }
        } else if let workout = item.workout {
            if item.hasSyncConflict {
                Button {
                    onResolveConflict(item)
                } label: {
                    CalendarItemLabel(item: item)
                }
                .foregroundStyle(.primary)
            } else {
                NavigationLink {
                    WorkoutDetailView(workoutId: workout.id)
                } label: {
                    CalendarItemLabel(item: item)
                }
            }
        } else if let entry = item.entry {
            Button {
                if item.hasSyncConflict {
                    onResolveConflict(item)
                } else {
                    onEdit(item)
                }
            } label: {
                CalendarItemLabel(item: item)
            }
            .foregroundStyle(.primary)
            .swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    onDelete(entry)
                }
            }
        }
    }
}

/// The label of a calendar line: icon, title, time, exercises, note.
struct CalendarItemLabel: View {
    let item: CalendarItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .foregroundStyle(item.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.title)
                        .font(.headline)
                        .lineLimit(1)
                    if item.hasSyncConflict {
                        SyncConflictBadge()
                    }
                }
                if let text = item.timeText {
                    Text(verbatim: text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let workout = item.workout, !workout.exerciseNames.isEmpty {
                    Text(verbatim: workout.exerciseNames.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let note = item.note, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The day-note line at the bottom of a day's section.
struct CalendarDayNoteRow: View {
    let note: String
    var onEdit: () -> Void

    var body: some View {
        Button {
            onEdit()
        } label: {
            if note.isEmpty {
                Label("Add note", systemImage: "note.text.badge.plus")
                    .foregroundStyle(.secondary)
            } else {
                Label {
                    Text(verbatim: note)
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "note.text").foregroundStyle(.secondary)
                }
            }
        }
    }
}
