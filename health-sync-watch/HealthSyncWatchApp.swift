import SwiftUI

@main
struct HealthSyncWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = WatchModel()

    // The system may start the app only to hand it an action of a notification.
    init() { WatchNotifications.shared.start() }

    var body: some Scene {
        WindowGroup {
            WatchRootView(model: model)
                .task { await model.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await model.activate() } }
                }
        }
    }
}
