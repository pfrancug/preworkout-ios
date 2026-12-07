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
                Text("Gdzie dodać?").lvCaps()
                Text(verbatim: exerciseName)
                    .font(.system(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.top, 22)

            Toggle(isOn: $asSession) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sesja (blok czasu)")
                        .font(.system(.callout, weight: .semibold))
                    Text("Jedno wejście na czas, bez serii i przerw")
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
                    row(.next, icon: "arrow.turn.down.right", title: Text("Zaraz po bieżącym"), detail: Text("Następne po: \(currentName)"))
                }
                row(.end, icon: "text.append", title: Text("Na koniec"), detail: Text("Ostatnie ćwiczenie treningu"))
                if hasCurrent && !asSession {
                    row(.superset, icon: "arrow.left.arrow.right", title: Text("Superseria z bieżącym"), detail: Text("Na zmianę z: \(currentName), przerwa po rundzie"))
                    row(.combo, icon: "link", title: Text("Do bieżącej kombinacji"), detail: Text("Kolejny ruch tej samej serii, bez przerwy"))
                }
            }

            Button("Anuluj") { dismiss() }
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
