import SwiftUI
import UIKit

/// "View only": this device shows the dashboard and changes nothing. It does
/// not read Apple Health, upload, register for push or write settings.
///
/// The setting feeds two layers. `SyncConfiguration.viewerOnly` keeps the sync
/// engine and background work idle; the network clients also refuse every
/// write, so a missed button cannot send anything.
@MainActor
enum ViewerMode {
    @TaskLocal static var deviceOverride: UIUserInterfaceIdiom?

    static var isRequired: Bool {
        (deviceOverride ?? UIDevice.current.userInterfaceIdiom) == .pad
    }

    static let defaultsKey = "viewerMode"

    /// Test seam: parallel tests must not share `UserDefaults.standard`.
    @TaskLocal static var override: Bool?

    static var isOn: Bool { isOn(in: .standard) }

    static func isOn(in defaults: UserDefaults) -> Bool {
        resolve(defaults.bool(forKey: defaultsKey))
    }

    static func resolve(_ preference: Bool) -> Bool {
        isRequired || (override ?? preference)
    }

    /// Whether a request may leave this device. Reads always may.
    static func allows(method: String?) -> Bool {
        guard isOn else { return true }
        return ["GET", "HEAD"].contains(method?.uppercased() ?? "GET")
    }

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

@propertyWrapper
struct ViewerSetting: DynamicProperty {
    @AppStorage(ViewerMode.defaultsKey) private var preference = false

    var wrappedValue: Bool { ViewerMode.resolve(preference) }
}
