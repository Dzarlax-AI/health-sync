import Foundation

/// The watch side of the link with the iPhone. It alone writes the connection
/// of the watch to `WidgetStore`; the rest of the app only reads it there.
@MainActor
final class PhoneLink {
    static let shared = PhoneLink()

    /// Called after the stored connection has changed, also when it was removed.
    var onChange: (() -> Void)?

    /// Call once when the app starts.
    func start() {}

    /// Asks the iPhone for the connection. `rejected`: the server refused the
    /// stored one (401 or 403).
    func ask(rejected: Bool = false) {}
}
