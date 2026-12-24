import SwiftUI
import UIKit
import UserNotifications

@main
struct HealthSyncApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.scenePhase) private var scenePhase

    private var testColorSchemeOverride: ColorScheme? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--ui-test-mode") else { return nil }
        if arguments.contains("--ui-test-force-dark-mode") { return .dark }
        if arguments.contains("--ui-test-force-light-mode") { return .light }
        return nil
    }

    init() {
        // UI tests wait for every transition to finish; skip the animations.
        if ProcessInfo.processInfo.arguments.contains("--ui-test-mode") { UIView.setAnimationsEnabled(false) }
        PostSyncFixture.start()
        WatchLink.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .overlay { if PostSyncFixture.fastPolling { PostSyncFixture.ReadProbe() } }
                .preferredColorScheme(testColorSchemeOverride)

        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                SyncEngine.shared.handleAppBecameActive()
                guard !ViewerMode.isRequired else { return }
                PushRegistrationManager.registerNotificationCategories()
                if !SyncRuntime.isTestMode {
                    Task {
                        await PushRegistrationManager.shared.handleAppBecameActive {
                            UNUserNotificationCenter.current().getNotificationSettings { settings in
                                guard settings.authorizationStatus == .authorized ||
                                        settings.authorizationStatus == .provisional
                                else { return }
                                DispatchQueue.main.async {
                                    guard ViewerMode.pushEnabled else { return }
                                    UIApplication.shared.registerForRemoteNotifications()
                                }
                            }
                        }
                    }
                }
            case .background, .inactive:
                SyncEngine.shared.stopForegroundTimer()
                if phase == .background {
                    WidgetRefresh.afterLeavingApp()
                    // Deep history runs only in the foreground (D8); so does
                    // the Diagnostics export, which stops cleanly instead of hanging.
                    SyncEngine.shared.pauseHistoryUpload()
                    SyncEngine.shared.cancelHistoryExport(.background)
                    BackgroundSyncManager.shared.scheduleNextSync()
                }
            @unknown default:
                break
            }
        }
    }
}
