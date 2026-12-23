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
}

@propertyWrapper
struct ViewerSetting: DynamicProperty {
    @AppStorage(ViewerMode.defaultsKey) private var preference = false

    var wrappedValue: Bool { ViewerMode.resolve(preference) }
}
