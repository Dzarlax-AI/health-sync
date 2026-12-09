import SwiftUI

/// Entry point for the "Upload data again" row on the Settings main screen,
/// and for the first-connection history prompt (preset to all time).
struct HistoryUploadEntry: View {
    var initialDepth: UploadDepth = .days7

    var body: some View {
        HistoryUploadView(initialDepth: initialDepth)
    }
}
