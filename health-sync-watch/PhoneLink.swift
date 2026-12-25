import Foundation
import WatchConnectivity
import WatchKit
import WidgetKit

/// The watch side of the link with the iPhone. It alone writes the connection
/// of the watch to `WidgetStore`; the rest of the app only reads it there.
@MainActor
final class PhoneLink: NSObject {
    static let shared = PhoneLink()

    /// Called after the stored connection has changed, also when it was removed.
    var onChange: (() -> Void)?
    var onViewOnlyChange: (() -> Void)?

    private static let reportKey = "phone.report"
    nonisolated private static let viewOnlyKey = "phone.viewOnly"
    /// "View only" of the iPhone: then the watch answers no questions either.
    nonisolated static var isViewOnly: Bool { UserDefaults.standard.bool(forKey: viewOnlyKey) }
    private var state = WatchLinkState(report: UserDefaults.standard.dictionary(forKey: reportKey).flatMap(WatchMessage.Account.init))
    private var started = false
    private static let syncAskKey = "phone.syncAskedAt"
    private var syncAsk = WatchSyncAsk(askedAt: UserDefaults.standard.object(forKey: syncAskKey) as? Date)
    private var onSent: (() -> Void)?

    /// Call once when the app starts.
    func start() {
        guard !started, WCSession.isSupported() else { return }
        started = true
        NotificationCenter.default.addObserver(forName: WKApplication.willEnterForegroundNotification,
                                               object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                // A state that came while the Keychain was locked still counts.
                PhoneLink.shared.heard()
                PhoneLink.shared.handle { $0.reopened(stored: $1) }
            }
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Asks the iPhone for the connection. `rejected`: the server refused the
    /// stored one (401 or 403).
    func ask(rejected: Bool = false) {
        handle { $0.asked(rejected: rejected, stored: $1) }
    }

    /// The watch app was opened: asks the iPhone to send its new readings.
    /// `sent` is called when the server has them.
    func askForReadings(sent: @escaping () -> Void) {
        onSent = sent
        if syncAsk.opened(at: Date(), possible: canAskForReadings) { sendSyncRequest() }
    }

    /// The app may open before the session is ready, the iPhone is in reach, or the account has come.
    private func askForReadingsIfDue() {
        if canAskForReadings, syncAsk.becamePossible(at: Date()) { sendSyncRequest() }
    }

    private var canAskForReadings: Bool {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable,
              case .ready = WidgetStore.shared.connection() else { return false }
        return true
    }

    /// Without an answer, or with a locked iPhone, the watch keeps what the server has.
    private func sendSyncRequest() {
        UserDefaults.standard.set(syncAsk.askedAt, forKey: Self.syncAskKey)
        WCSession.default.sendMessage(WatchMessage.syncRequest, replyHandler: { @Sendable message in
            guard WatchMessage.hasSent(message) else { return }
            DispatchQueue.main.async { PhoneLink.shared.onSent?() }
        }, errorHandler: { @Sendable _ in })
    }

    private func handle(_ event: (inout WatchLinkState, WidgetStore.Connection) -> WatchLinkState.Action) {
        let session = WCSession.default
        state.reachable = session.activationState == .activated && session.isReachable
        let report = state.report
        let action = event(&state, WidgetStore.shared.connection())
        // Without the key: only signed in or not, and the fingerprint.
        if let new = state.report, new != report { UserDefaults.standard.set(new.message, forKey: Self.reportKey) }
        switch action {
        case .none: break
        case .ask: send()
        case .store(let connection):
            guard WidgetStore.shared.setConnection(connection),
                  // A Keychain that refused the write would make the app ask forever.
                  WidgetStore.shared.connection() == connection.map(WidgetStore.Connection.ready) ?? .signedOut else { return }
            WidgetCenter.shared.reloadAllTimelines()
            onChange?()
            askForReadingsIfDue()
            // Another account: the old connection is gone, now ask for the new one.
            if connection == nil { handle { $0.reachabilityChanged(stored: $1) } }
        }
    }

    /// Reads the last state of the iPhone, waiting a little for the system to hand it over.
    func catchUp() async {
        start()
        for _ in 0..<10 where WCSession.default.activationState != .activated {
            try? await Task.sleep(for: .milliseconds(100))
        }
        heard()
    }

    private func heard(fresh: Bool = false) {
        guard WCSession.default.activationState == .activated else { return }
        let context = WCSession.default.receivedApplicationContext
        if let viewOnly = WatchMessage.isViewOnly(context), viewOnly != Self.isViewOnly {
            UserDefaults.standard.set(viewOnly, forKey: Self.viewOnlyKey)
            onViewOnlyChange?()
        }
        let account = WatchMessage.Account(context)
        handle { $0.heard(account, fresh: fresh, stored: $1) }
    }

    private func send() {
        WCSession.default.sendMessage(WatchMessage.request, replyHandler: { @Sendable message in
            let reply = WatchMessage.Reply(message)
            DispatchQueue.main.async { PhoneLink.shared.answered(reply) }
        }, errorHandler: { @Sendable _ in
            DispatchQueue.main.async { PhoneLink.shared.answered(nil) }
        })
    }

    private func answered(_ reply: WatchMessage.Reply?) {
        // A newer state of the iPhone may be here already.
        heard()
        handle { $0.answered(reply, stored: $1) }
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        DispatchQueue.main.async {
            self.heard()
            self.askForReadingsIfDue()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        DispatchQueue.main.async { self.heard(fresh: true) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async {
            self.heard()
            self.handle { $0.reachabilityChanged(stored: $1) }
            self.askForReadingsIfDue()
        }
    }
}
