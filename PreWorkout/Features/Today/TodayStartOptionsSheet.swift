import SwiftUI

/// The old start screen (orb, rest length, repeat a previous workout) in a sheet.
struct StartOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LiveStore.self) private var live
    let onStarted: () -> Void

    var body: some View {
        NavigationStack {
            LiveStartView()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close") { dismiss() }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .onChange(of: live.session != nil) { _, started in
            guard started else { return }
            dismiss()
            onStarted()
        }
    }
}
