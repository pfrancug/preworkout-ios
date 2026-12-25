import SwiftUI

extension View {
    /// Confirmation shown before an editor throws away unsaved input.
    func discardChangesAlert(isPresented: Binding<Bool>, discard: @escaping () -> Void) -> some View {
        alert("Discard changes?", isPresented: isPresented) {
            Button("Discard changes", role: .destructive, action: discard)
            Button("Cancel", role: .cancel) {}
        }
    }
}
