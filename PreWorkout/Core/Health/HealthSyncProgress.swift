import Foundation

extension Notification.Name {
    /// Posted once at the end of a full Health sync, and by a weight sync that runs on its own
    /// when it finishes, pauses or imports a batch (screens reload).
    static let healthSyncDidUpdate = Notification.Name("preworkout.healthSyncDidUpdate")
}

/// Visible steps of a two-way Health body-weight sync.
struct HealthSyncProgress: Equatable {
    enum Phase: Equatable {
        case reading
        case resuming
        case importing
        case writing
        case paused
        case done
    }

    var phase: Phase
    var done: Int
    var total: Int

    var fraction: Double {
        guard total > 0 else { return phase == .done ? 1 : 0 }
        return Double(done) / Double(total)
    }
}
