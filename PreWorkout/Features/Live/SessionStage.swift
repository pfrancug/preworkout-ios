import SwiftUI

/// Live screen for a session/block: one timed practice with optional attempts and a note.
struct SessionStage: View {
    let name: String
    let elapsed: Double
    let running: Bool
    let attempts: Int
    let note: String
    let onStart: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onAttempts: (Int) -> Void
    let onNote: (String) -> Void
    @ScaledMetric(relativeTo: .largeTitle) private var elapsedSize: CGFloat = 72

    private var noteText: Binding<String> {
        Binding(
            get: { note },
            set: { newValue in
                MainActor.assumeIsolated { onNote(newValue) }
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 8)
            Text("Session").lvCaps()
            Text(verbatim: name)
                .font(.system(.title, weight: .heavy))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .padding(.top, 6)
            Text(DurationText.format(elapsed))
                .font(.system(size: elapsedSize, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.45)
                .padding(.top, 18)
                .contentTransition(.numericText())
            HStack(spacing: 12) {
                if running {
                    LVPill(action: onPause) {
                        Image(systemName: "pause.fill")
                        Text("Pause")
                    }
                } else if elapsed > 0 {
                    LVPill(action: onResume) {
                        Image(systemName: "play.fill")
                        Text("Resume")
                    }
                } else {
                    LVPill(action: onStart) {
                        Image(systemName: "play.fill")
                        Text("live.start")
                    }
                }
            }
            .padding(.top, 18)
            HStack(spacing: 14) {
                Text("Attempts").font(.system(.subheadline, weight: .semibold)).foregroundStyle(LV.muted)
                Button { onAttempts(max(0, attempts - 1)) } label: {
                    Image(systemName: "minus")
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .disabled(attempts == 0)
                Text(verbatim: "\(attempts)")
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .frame(minWidth: 36)
                Button { onAttempts(attempts + 1) } label: {
                    Image(systemName: "plus")
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .accessibilityLabel(Text("Add attempt"))
            }
            .padding(.top, 22)
            TextField("Note (optional)", text: noteText, axis: .vertical)
                .maxLength(noteText, WorkoutTextLimits.setNotes)
                .lineLimit(1...3)
                .keyboardDone()
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.top, 18)
                .padding(.horizontal, 8)
            Spacer(minLength: 8)
        }
        .foregroundStyle(LV.text)
    }
}
