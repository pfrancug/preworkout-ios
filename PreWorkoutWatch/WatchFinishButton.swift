import SwiftUI

/// Ends the workout from the watch, after a confirmation. The phone saves it.
struct WatchFinishButton: View {
    var loggedSets: Int
    var isDisabled = false
    /// The phone answered that it could not save.
    var isRefused = false
    var onFinish: () -> Void = {}

    @State private var confirming = false

    var body: some View {
        VStack(spacing: WV.innerGap) {
            Button {
                confirming = true
            } label: {
                Label("Finish workout", systemImage: "flag.checkered")
                    .frame(maxWidth: .infinity, minHeight: WV.hit)
            }
            .buttonStyle(.bordered)
            .disabled(isDisabled)
            .accessibilityIdentifier("watch.finish")
            if isRefused {
                Text("Not saved. Check your iPhone.")
                    .font(.caption2)
                    .foregroundStyle(WV.gold)
                    .multilineTextAlignment(.center)
            }
        }
        .confirmationDialog("Finish workout?", isPresented: $confirming, titleVisibility: .visible) {
            // With nothing logged there is nothing to save.
            if loggedSets > 0 {
                Button("Save workout", action: onFinish)
            }
            Button("Keep training", role: .cancel) {}
        } message: {
            if loggedSets > 0 {
                Text("Logged sets: \(loggedSets)")
            } else {
                Text("No sets logged yet. Discard it on your iPhone.")
            }
        }
    }
}
