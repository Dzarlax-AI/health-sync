import Foundation
import WatchConnectivity

/// The iPhone side of the link with the watch: it leaves the state of the
/// account for the watch, answers its question with the widget's copy of the
/// connection, and sends new readings when the watch asks for them.
@MainActor
final class WatchLink: NSObject {
    static let shared = WatchLink()

    /// Call at every launch: the watch may wake the app in the background.
    func start() {
        guard !SyncRuntime.isTestMode, WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Call whenever the connection may have changed. Does nothing before
    /// activation, which publishes by itself.
    func publish() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated,
              let account = Self.account(WidgetStore.shared.connection()),
              account != WatchMessage.Account(session.applicationContext)
                || ViewerMode.isOn != WatchMessage.isViewOnly(session.applicationContext) else { return }
        // Fails without a watch app; `sessionWatchStateDidChange` tries again.
        try? session.updateApplicationContext(WatchMessage.state(account, viewOnly: ViewerMode.isOn))
    }

    /// Nil while the Keychain is locked.
    nonisolated static func account(_ stored: WidgetStore.Connection) -> WatchMessage.Account? {
        switch stored {
        case .ready(let connection): WatchMessage.Account(connection)
        case .signedOut: WatchMessage.Account(nil)
        case .locked: nil
        }
    }

    /// Empty, so unreadable for the watch, when there is nothing safe to say.
    nonisolated static func answer(to message: [String: Any], stored: WidgetStore.Connection) -> [String: Any] {
        guard WatchMessage.isRequest(message) else { return [:] }
        return switch stored {
        case .ready(let connection): WatchMessage.Reply.connection(connection).message
        case .signedOut: WatchMessage.Reply.signedOut.message
        case .locked: [:]
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        DispatchQueue.main.async { self.publish() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.publish() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The person switched to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        guard WatchMessage.isSyncRequest(message) else {
            return replyHandler(Self.answer(to: message, stored: WidgetStore.shared.connection()))
        }
        nonisolated(unsafe) let reply = replyHandler
        DispatchQueue.main.async {
            guard !ViewerMode.isOn else {
                let request = BackgroundSyncDiagnostics.shared.watchAsked()
                BackgroundSyncDiagnostics.shared.watchRequestEnded(request, .disabled)
                return reply(WatchMessage.syncReply(sent: false))
            }
            BackgroundSyncManager.shared.handleSyncWake(from: .watchWake) { reply(WatchMessage.syncReply(sent: $0)) }
        }
    }
}
