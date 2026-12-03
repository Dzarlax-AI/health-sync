import Foundation
import UserNotifications

enum PushNotificationOptIn {
    static let answeredDefaultsKey = "health-sync.push.inbox-opt-in-answered"

    static func canAsk(_ authorization: UNAuthorizationStatus) -> Bool {
        authorization == .notDetermined || authorization == .authorized || authorization == .provisional
    }

    static func supportsPush(_ preferences: NotificationPreferencesResponse, relaySupported: Bool) -> Bool {
        guard preferences.inboxEnabled, preferences.apnsPushEnabled, preferences.apnsPushConfigured != false else {
            return false
        }
        switch preferences.apnsTransportMode?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case nil, "", "direct":
            return true
        case "relay":
            return relaySupported && RelayOriginValidator.validatedOrigin(preferences.apnsRelayURL) != nil
        default:
            return false
        }
    }
}
