import SwiftUI

/// Placeholder watch root: the last live-session snapshot mirrored from
/// the phone (or an empty state until the first snapshot arrives).
/// Pure value view — the store is adapted in `PreWorkoutWatchApp`, so
/// previews never activate a real WCSession.
struct WatchRootView: View {
    var snapshot: WatchSessionSnapshot?
    var isReachable: Bool
    var isActivated: Bool

    var body: some View {
        VStack(spacing: 6) {
            if let snapshot {
                sessionView(snapshot)
            } else {
                Text("Brak aktywnej sesji")
                    .font(.headline)
                Text("Sesja pojawi się z telefonu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            Text(connectionText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4)
    }

    private func sessionView(_ snapshot: WatchSessionSnapshot) -> some View {
        VStack(spacing: 4) {
            Text(snapshot.exerciseName)
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text("Seria \(snapshot.currentSet) z \(snapshot.plannedSets)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let target = targetText(snapshot) {
                Text(target)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if snapshot.isPaused {
                Text("Pauza")
                    .font(.caption2)
            }
            if let remaining = snapshot.restPausedRemaining {
                Text("Przerwa: \(remaining) s")
                    .font(.caption)
            } else if let restEnd = snapshot.restEnd, !snapshot.isPaused {
                Text(restEnd, style: .timer)
                    .font(.caption)
            }
            (Text("Stan z ") + Text(snapshot.updatedAt, style: .relative))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func targetText(_ snapshot: WatchSessionSnapshot) -> String? {
        var parts: [String] = []
        if let reps = snapshot.reps { parts.append("\(reps) powt.") }
        if let weightKg = snapshot.weightKg { parts.append("\(String(format: "%g", weightKg)) kg") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var connectionText: String {
        if isReachable { return "Połączono z telefonem" }
        return isActivated ? "Telefon nieosiągalny" : "Łączenie z telefonem…"
    }
}

#Preview {
    WatchRootView(snapshot: .placeholder, isReachable: true, isActivated: true)
}

#Preview("Brak sesji") {
    WatchRootView(snapshot: nil, isReachable: false, isActivated: false)
}
