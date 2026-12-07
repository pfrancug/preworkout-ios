import SwiftUI

/// Sheet: every exercise of the session. Tap to jump, swipe to skip or
/// remove, hold for order and supersets; add and finish at the bottom.
struct LiveQueueSheet: View {
    let onAdd: (String?) -> Void
    let onFinish: () -> Void

    @Environment(LiveStore.self) private var live
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRemove: Int?

    var body: some View {
        NavigationStack {
            Group {
                if let session = live.session {
                    list(session)
                }
            }
            .navigationTitle("Workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("common.doneButton") { dismiss() } }
            }
        }
        .alert(
            "Remove with its sets?",
            isPresented: Binding(get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } }),
            presenting: pendingRemove
        ) { index in
            Button("Delete", role: .destructive) { live.update { s, _ in s.removeExercise(index) } }
            Button("Cancel", role: .cancel) {}
        }
        .lvSheet([.medium, .large])
    }

    private func restoreAction(_ index: Int) -> () -> Void {
        {
            live.tap()
            live.update { s, _ in s.restoreExercise(index) }
            dismiss()
        }
    }

    private func list(_ session: LiveSession) -> some View {
        let labels = session.groupLabels
        return List {
            Section {
                ForEach(Array(session.exercises.enumerated()), id: \.element.id) { index, e in
                    QueueRow(
                        exercise: e,
                        name: live.name(of: e),
                        groupLabel: e.item.groupId.flatMap { labels[$0] },
                        isCurrent: index == session.current,
                        onRestore: e.status == .skipped ? restoreAction(index) : nil
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        live.tap()
                        live.update { s, _ in s.goTo(index) }
                        dismiss()
                    }
                    .listRowBackground(index == session.current ? LV.ember.opacity(0.12) : LV.surface)
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash") { pendingRemove = index }
                            .tint(LV.danger)
                        if e.isOpen {
                            Button("Skip", systemImage: "forward") { live.update { s, _ in s.skipExercise(index) } }
                        } else if e.status == .skipped {
                            Button("Restore", systemImage: "arrow.uturn.backward") { live.update { s, _ in s.restoreExercise(index) } }
                        } else {
                            Button("Back to it", systemImage: "arrow.uturn.backward") { live.update { s, _ in s.reopenExercise(index) } }
                        }
                    }
                    .contextMenu {
                        Button("liveQueue.moveUp", systemImage: "arrow.up") { live.update { s, _ in s.moveExercise(index, by: -1) } }
                            .disabled(index == 0)
                        Button("liveQueue.moveDown", systemImage: "arrow.down") { live.update { s, _ in s.moveExercise(index, by: 1) } }
                            .disabled(index == session.exercises.count - 1)
                        if let g = e.item.groupId {
                            Button("Add to superset", systemImage: "plus.rectangle.on.rectangle") { onAdd(g) }
                            Button("Remove from superset", systemImage: "rectangle.badge.minus") { live.update { s, _ in s.ungroup(index) } }
                        }
                        if e.item.sequence.count > 1 {
                            Button("Split combo", systemImage: "scissors") { live.update { s, _ in s.splitCombo(index) } }
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingRemove = index }
                    }
                }
            } footer: {
                Text("Tap to go there. Touch and hold to reorder or change the superset.")
            }
            Section {
                Button { onAdd(nil) } label: {
                    Label("Add exercise", systemImage: "plus").foregroundStyle(LV.text)
                }
                .listRowBackground(LV.surface)
            }
            Section {
                LVCta(mood: .done, height: 52) { onFinish() } content: {
                    Image(systemName: "flag.checkered")
                    Text("Finish workout")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

private struct QueueRow: View {
    let exercise: LiveExercise
    let name: String
    let groupLabel: String?
    let isCurrent: Bool
    var onRestore: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(.title3))
                .foregroundStyle(color)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let groupLabel {
                        LVBadge(text: Text("Superset \(groupLabel)"), colors: [LV.violet, LV.flame])
                    }
                    Text(verbatim: name)
                        .font(.system(.callout, weight: isCurrent ? .bold : .regular))
                        .foregroundStyle(exercise.status == .skipped ? LV.faint : LV.text)
                        .lineLimit(2)
                }
                Text(verbatim: exercise.item.isSession
                     ? (exercise.status == .done ? SessionFormat.summary(exercise.item) : String(localized: "Session"))
                     : "\(exercise.item.sets.count) / \(max(exercise.plannedSets, exercise.item.sets.count))")
                    .font(.system(.footnote))
                    .foregroundStyle(LV.muted)
                    .monospacedDigit()
            }
            Spacer()
            if let onRestore {
                Button(action: onRestore) {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                        .font(.system(.footnote, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(LV.ember.opacity(0.18), in: Capsule())
                        .foregroundStyle(LV.text)
                }
                .buttonStyle(.borderless)
            } else if isCurrent {
                Text("Now").lvCaps(LV.ember)
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch exercise.status {
        case .done: return "checkmark.circle.fill"
        case .skipped: return "forward.circle"
        case .active: return "play.circle.fill"
        case .pending: return isCurrent ? "play.circle" : "circle"
        }
    }

    private var color: Color {
        switch exercise.status {
        case .done: return LV.lime
        case .skipped: return LV.faint
        default: return isCurrent ? LV.ember : LV.muted
        }
    }
}
