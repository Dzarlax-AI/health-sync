import UIKit
import HealthKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        guard !ViewerMode.isRequired else { return true }
        // Foreground presentation rules and interactive category for morning check-ins.
        UNUserNotificationCenter.current().delegate = self
        PushRegistrationManager.registerNotificationCategories()

        guard !SyncRuntime.isTestMode else { return true }

        // Must register before app finishes launching
        BackgroundSyncManager.shared.registerBGTask()

        refreshPushRegistrationIfEnabled(application)

        guard HKHealthStore.isHealthDataAvailable() else { return true }

        // Register queries synchronously without requiring an unlocked API key.
        BackgroundSyncManager.shared.recoverAfterUnlock()

        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        guard !ViewerMode.isRequired else { return }
        BackgroundSyncManager.shared.recoverAfterUnlock(retryPending: true)
        Task { await PushRegistrationManager.shared.drainPendingDeregistrations() }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        guard !ViewerMode.isRequired else { return }
        PushRegistrationManager.shared.handleDeviceToken(deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Non-fatal: Inbox and Today remain functional without remote push.
    }

    /// The server sends a silent push when it has not heard from the app for a
    /// while. iOS gives about 30 seconds, and none at all to a force-quit app.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard !SyncRuntime.isTestMode, !ViewerMode.isOn, PushNotificationConstants.isSyncWake(userInfo) else {
            completionHandler(.noData)
            return
        }
        BackgroundSyncManager.shared.handleSyncWake { completionHandler($0 ? .newData : .failed) }
    }

    // UNUserNotificationCenterDelegate — display notifications in foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let content = response.notification.request.content
        if let answer = PromptNotification.answer(action: actionID) {
            // iOS may suspend the app as soon as the handler returns.
            let background = UIApplication.shared.beginBackgroundTask(withName: "prompt-answer")
            Task {
                await PushRegistrationManager.shared.answerFromNotification(answer, content: content)
                completionHandler()
                UIApplication.shared.endBackgroundTask(background)
            }
            return
        }
        defer { completionHandler() }
        // Also the "Answer" button of an earlier version, which had another id.
        guard actionID != UNNotificationDismissActionIdentifier else { return }
        _ = PushRegistrationManager.shared.routeNotification(userInfo: content.userInfo)
    }

    private func refreshPushRegistrationIfEnabled(_ application: UIApplication) {
        Task { await PushRegistrationManager.shared.drainPendingDeregistrations() }
        guard ViewerMode.pushEnabled else {
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard ViewerMode.pushEnabled,
                  settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            else { return }
            application.registerForRemoteNotifications()

            if await BadgeAuthorizationUpgrade.requestIfNeeded(
                authorization: settings.authorizationStatus,
                badgeSetting: settings.badgeSetting,
                previouslyRequested: UserDefaults.standard.bool(forKey: BadgeAuthorizationUpgrade.defaultsKey),
                request: { try await center.requestAuthorization(options: [.badge]) }
            ) {
                UserDefaults.standard.set(true, forKey: BadgeAuthorizationUpgrade.defaultsKey)
            }
        }
    }
}

@MainActor
enum BadgeAuthorizationUpgrade {
    static let defaultsKey = "health-sync.push.badge-authorization-requested"

    // Existing installations can have alert and sound permission without badges.
    // Respect a completed request, even when the user chose to leave badges off.
    static func requestIfNeeded(
        authorization: UNAuthorizationStatus,
        badgeSetting: UNNotificationSetting,
        previouslyRequested: Bool,
        request: () async throws -> Bool
    ) async -> Bool {
        guard !previouslyRequested, badgeSetting == .disabled,
              authorization == .authorized || authorization == .provisional
        else { return false }
        do {
            _ = try await request()
            return true
        } catch {
            return false
        }
    }
}
