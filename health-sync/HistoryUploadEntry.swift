import SwiftUI

/// Entry point for the "Upload history" row on the Settings main screen.
/// Intentionally empty: the history upload unit replaces this body with its
/// own screen, so wiring it up is a one-line change here.
struct HistoryUploadEntry: View {
    var body: some View {
        Color.dsHorizonBackground
            .ignoresSafeArea()
            .navigationTitle("Upload history")
            .navigationBarTitleDisplayMode(.inline)
    }
}
