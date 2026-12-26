import SwiftUI

/// Small notes above the tab bar: changes made offline that wait to be sent, and changes the
/// server rejected.
struct OutboxBadge: View {
    private let outbox = Outbox.shared

    var body: some View {
        HStack(spacing: 8) {
            if outbox.pending > 0 {
                Button {
                    outbox.flush()
                } label: {
                    capsule(
                        outbox.flushing ? "arrow.triangle.2.circlepath" : "icloud.slash",
                        Text("Waiting to sync: \(outbox.pending)")
                    )
                }
                .accessibilityHint("Tap to try now")
            }
            if !outbox.failed.isEmpty {
                Button {
                    outbox.reviewingFailed = true
                } label: {
                    capsule("exclamationmark.triangle", Text("Not saved: \(outbox.failed.count)"))
                }
                .accessibilityHint("Shows the changes you can retry or discard")
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private func capsule(_ icon: String, _ text: Text) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            text
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(.thinMaterial, in: Capsule())
    }
}

extension View {
    func outboxBadge() -> some View {
        modifier(OutboxBadgeInset())
    }
}

/// The inset is always attached and only its content is conditional. Branching
/// around `content` would give the screen a new identity each time the queue
/// filled or emptied: navigation popped to the root, sheets closed, scroll reset.
private struct OutboxBadgeInset: ViewModifier {
    private let outbox = Outbox.shared

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if outbox.pending > 0 || !outbox.failed.isEmpty {
                OutboxBadge()
            }
        }
    }
}

/// Changes the server rejected, with the reason. Nothing is removed until the user discards it.
struct FailedChangesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let outbox = Outbox.shared
    @State private var discarding: OutboxItem?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(outbox.failed) { item in
                        row(item)
                    }
                } footer: {
                    Text("These changes are only on this phone. Retry them, or discard the ones you don't need.")
                }
            }
            .overlay {
                if outbox.failed.isEmpty {
                    ContentUnavailableView("Nothing left to review", systemImage: "checkmark.circle")
                }
            }
            .navigationTitle("Changes not saved")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Retry all") { outbox.retryAllFailed() }
                        .disabled(outbox.failed.isEmpty)
                }
            }
            .confirmationDialog(
                "Discard this change?",
                isPresented: Binding(
                    get: { discarding != nil },
                    set: { if !$0 { discarding = nil } }
                ),
                titleVisibility: .visible,
                presenting: discarding
            ) { item in
                Button("Discard change", role: .destructive) { outbox.discardFailed(item.id) }
            } message: { _ in
                Text("It can't be restored.")
            }
        }
        .appSheet()
    }

    private func row(_ item: OutboxItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.kind.title)
                .font(.headline)
            if let detail = item.detail {
                Text(verbatim: detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let message = item.message {
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button("Try again") { outbox.retryFailed(item.id) }
                Button("Discard change", role: .destructive) { discarding = item }
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

private extension OutboxKind {
    var title: LocalizedStringKey {
        switch self {
        case .diary: return "Body weight or nutrition"
        case .profile: return "Profile"
        case .workout: return "Workout"
        case .calendarNote: return "Note"
        case .calendarEntry: return "Activity"
        case .goal: return "Daily goal"
        case .exercise: return "Exercise"
        }
    }
}

private extension OutboxItem {
    /// Name and day of the change, as far as the body tells.
    var detail: String? {
        let body = OutboxRules.object(self.body) ?? [:]
        let entry = (body["entry"] as? [String: Any]) ?? [:]
        let name = [body["title"], entry["name"], kind == .exercise ? body["name"] : nil, body["note"]]
            .compactMap { $0 as? String }
            .first { !$0.isEmpty }
        let date = (body["date"] as? String).map { DayString.label(String($0.prefix(10))) }
        let parts = [name, date].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
