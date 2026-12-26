import SwiftUI

/// Sheet: the numbers of one set, big dials first, extras below.
/// Used to adjust the set about to be done, to log one, or to fix a logged one.
struct LiveLogSheet: View {
    enum Mode: Equatable { case pending, log, edit }

    let mode: Mode
    let title: String
    let setNumber: Int
    let measurement: String
    @State var set: WorkoutSet
    var sequence: [String] = []
    var nameOf: (String) -> String = { $0 }
    var measurementOf: (String) -> String = { _ in "reps" }
    let onSave: (WorkoutSet) -> Void
    var onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var extras = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 6) {
                    Group {
                        if mode == .edit {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(LV.lime)
                                Text("Done set \(setNumber)")
                            }
                        } else {
                            Text("Now: set \(setNumber)")
                        }
                    }
                    .lvCaps(mode == .edit ? LV.lime : LV.ember)
                    Text(verbatim: title)
                        .font(.system(.title2, weight: .bold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(LV.text)
                }
                .padding(.top, 28)

                if sequence.count > 1 {
                    ComboStepList(
                        sequence: sequence,
                        steps: set.steps,
                        nameOf: nameOf,
                        measurementOf: measurementOf,
                        onAdjust: { index, field, up in
                            var steps = set.steps
                            if steps.indices.contains(index) {
                                field.bumpStep(&steps[index], up: up)
                                set.steps = steps
                                set.applySteps(sequence: sequence)
                            }
                        }
                    )
                } else {
                    ForEach(SetField.primary(measurement)) { field in
                        NumberDial(field: field, set: $set)
                    }
                }

                if extras {
                    VStack(spacing: 12) {
                        ForEach(SetField.extra(measurement)) { field in
                            LVInlineStepper(field: field, set: $set)
                        }
                        Toggle("Warm-up", isOn: $set.isWarmup)
                            .tint(LV.ember)
                            .padding(.horizontal, 18)
                            .frame(height: 50)
                            .lvGlass(Capsule())
                        TextField("Set note", text: $set.notes, axis: .vertical)
                            .keyboardDone()
                            .maxLength($set.notes, 500)
                            .padding(14)
                            .lvGlass(RoundedRectangle(cornerRadius: 18))
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    LVPill(action: { withAnimation(LV.spring) { extras = true } }) {
                        Image(systemName: "slider.horizontal.3")
                        Text("More: RPE, warm-up, note")
                    }
                }

                VStack(spacing: 10) {
                    LVCta(mood: mode == .edit ? .done : .active) {
                        var saved = set
                        saved.applySteps(sequence: sequence)
                        onSave(saved)
                        dismiss()
                    } content: {
                        Image(systemName: "checkmark")
                        switch mode {
                        case .pending: Text("common.doneButton")
                        case .log: Text("Log set \(setNumber)")
                        case .edit: Text("Save changes")
                        }
                    }
                    if let onDelete {
                        Button(role: .destructive) {
                            onDelete()
                            dismiss()
                        } label: {
                            Label("Delete set", systemImage: "trash")
                                .font(.system(.subheadline, weight: .semibold))
                                .foregroundStyle(LV.danger)
                                .frame(height: 44)
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 24)
        }
        .foregroundStyle(LV.text)
        .lvSheet(mode == .edit ? [.large] : [.medium, .large])
    }
}
