import UIKit

/// The parts of the mode that only the app itself needs; the widget shares the rest.
extension ViewerMode {
    /// Push as this device may use it: view only wins over a push preference
    /// left on by an interrupted switch.
    static var pushEnabled: Bool {
        !isOn && UserDefaults.standard.bool(forKey: PushNotificationConstants.enabledDefaultsKey)
    }

    /// Saves the choice and stops, or allows again, everything that writes.
    static func set(_ on: Bool) {
        guard !isRequired else { return }
        UserDefaults.standard.set(on, forKey: defaultsKey)
        SyncEngine.shared.viewerModeChanged()
        BackgroundSyncManager.shared.applyConfiguration()
        WatchLink.shared.publish()
        // Turning the mode off clears what an interrupted switch left on, so
        // push comes back only when it is chosen again.
        guard UserDefaults.standard.bool(forKey: PushNotificationConstants.enabledDefaultsKey) else { return }
        // Removing this device's own push registration is the one server
        // change view only still makes: without it the pushes would go on.
        UserDefaults.standard.set(false, forKey: PushNotificationConstants.enabledDefaultsKey)
        UIApplication.shared.unregisterForRemoteNotifications()
        Task { await PushRegistrationManager.shared.disablePushNotifications() }
    }
}
