import SwiftUI

/// Where a freshly picked exercise goes. A sheet with clear rows instead
/// of a dialog (on iOS 26 dialogs became popovers with an arrow).
struct AddPlacementSheet: View {
    let exerciseName: String
    let currentName: String
    let hasCurrent: Bool
    let onPick: (AddMode, Bool) -> Void
    @State private var asSession = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("Where to add it?").lvCaps()
                Text(verbatim: exerciseName)
                    .font(.system(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.top, 22)

            Toggle(isOn: $asSession) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Session (time block)")
                        .font(.system(.callout, weight: .semibold))
                    Text("One timed entry, no sets or rest")
                        .font(.system(.footnote))
                        .foregroundStyle(LV.muted)
                }
            }
            .tint(LV.lime)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .lvGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))

            VStack(spacing: 8) {
                if hasCurrent {
                    row(.next, icon: "arrow.turn.down.right", title: Text("Right after the current one"), detail: Text("Right after: \(currentName)"))
                }
                row(.end, icon: "text.append", title: Text("At the end"), detail: Text("Last exercise of the workout"))
                if hasCurrent && !asSession {
                    row(.superset, icon: "arrow.left.arrow.right", title: Text("Superset with the current one"), detail: Text("Alternating with: \(currentName), rest after the round"))
                    row(.combo, icon: "link", title: Text("Into the current combo"), detail: Text("Next movement of the same set, no rest"))
                }
            }

            Button("Cancel") { dismiss() }
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(LV.muted)
                .frame(height: 44)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .foregroundStyle(LV.text)
        .lvSheet([.medium, .large])
    }

    private func row(_ mode: AddMode, icon: String, title: Text, detail: Text) -> some View {
        Button {
            onPick(mode, asSession)
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(.body, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.08), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.system(.callout, weight: .semibold))
                    detail.font(.system(.footnote)).foregroundStyle(LV.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(LV.faint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lvGlass(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(LVPress(scale: 0.97))
    }
}

extension View {
    /// The live stage swipe zone: the whole view is a hit area for `gesture`,
    /// recognised together with the buttons inside it.
    func browsable<G: Gesture>(_ gesture: G) -> some View {
        contentShape(Rectangle()).simultaneousGesture(gesture)
    }
}
