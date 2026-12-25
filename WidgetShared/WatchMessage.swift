import Foundation

/// What the iPhone and the watch say to each other. The key travels only in
/// `Reply`, which goes straight to the Keychain of the watch; `Account` is kept
/// by the system on both devices and must never hold it. Do not log a `Reply`.
nonisolated enum WatchMessage {
    static let version = 1

    /// The state the iPhone leaves for the watch (`applicationContext`).
    struct Account: Equatable, Sendable {
        /// Nil: signed out on the iPhone.
        let fingerprint: String?

        init(_ connection: WidgetConnection?) { fingerprint = connection?.fingerprint }

        init?(_ message: [String: Any]) {
            guard WatchMessage.isKnown(message), let signedIn = message["signedIn"] as? Bool else { return nil }
            guard signedIn else { fingerprint = nil; return }
            guard let text = message["fingerprint"] as? String, !text.isEmpty else { return nil }
            fingerprint = text
        }

        var message: [String: Any] {
            var message: [String: Any] = ["v": version, "signedIn": fingerprint != nil]
            message["fingerprint"] = fingerprint
            return message
        }
    }

    /// The state with what the watch may do. Kept out of `Account`, which only
    /// says whose connection it is.
    static func state(_ account: Account, viewOnly: Bool) -> [String: Any] {
        account.message.merging(["viewOnly": viewOnly]) { $1 }
    }

    /// Nil: nothing readable. An iPhone app without this field allows answers.
    static func isViewOnly(_ message: [String: Any]) -> Bool? {
        isKnown(message) ? message["viewOnly"] as? Bool ?? false : nil
    }

    /// The question of the watch (`sendMessage`).
    static let request: [String: Any] = ["v": version, "ask": "connection"]

    static func isRequest(_ message: [String: Any]) -> Bool {
        isKnown(message) && message["ask"] as? String == "connection"
    }

    /// The watch asks the iPhone to send new readings to the server.
    static let syncRequest: [String: Any] = ["v": version, "ask": "sync"]

    static func isSyncRequest(_ message: [String: Any]) -> Bool {
        isKnown(message) && message["ask"] as? String == "sync"
    }

    /// `sent`: the server may have something new, so the watch reads it again.
    static func syncReply(sent: Bool) -> [String: Any] { ["v": version, "sent": sent] }

    /// False also for the empty answer of an iPhone app that does not know the request.
    static func hasSent(_ reply: [String: Any]) -> Bool { isKnown(reply) && reply["sent"] as? Bool == true }

    /// The answer of the iPhone.
    enum Reply: Equatable, Sendable {
        case connection(WidgetConnection)
        case signedOut

        init(_ connection: WidgetConnection?) { self = connection.map(Reply.connection) ?? .signedOut }

        /// Nil for anything unreadable: it must not look like a sign-out.
        init?(_ message: [String: Any]) {
            guard WatchMessage.isKnown(message) else { return nil }
            if message["signedIn"] as? Bool == false {
                self = .signedOut
            } else if let text = message["endpoint"] as? String, let endpoint = URL(string: text), endpoint.host() != nil,
                      let key = message["key"] as? String, !key.isEmpty {
                self = .connection(WidgetConnection(endpoint: endpoint, key: key))
            } else {
                return nil
            }
        }

        var message: [String: Any] {
            switch self {
            case .connection(let value): ["v": version, "endpoint": value.endpoint.absoluteString, "key": value.key]
            case .signedOut: ["v": version, "signedIn": false]
            }
        }
    }

    /// A newer iPhone app may speak another version; the watch then keeps what it has.
    private static func isKnown(_ message: [String: Any]) -> Bool { message["v"] as? Int == version }
}
