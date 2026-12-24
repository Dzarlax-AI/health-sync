import Foundation

/// The decisions of the watch about the connection. `PhoneLink` passes each
/// event with the stored connection and carries out the returned action.
nonisolated struct WatchLinkState {
    enum Action: Equatable {
        case none
        /// Send the request; `answered` must follow, also after an error.
        case ask
        case store(WidgetConnection?)
    }

    var reachable = false
    /// The last state the iPhone left, and how many times it has changed.
    private(set) var report: WatchMessage.Account?
    private var changes = 0
    /// `changes` when the request in flight was sent.
    private var sent: Int?
    /// A question that could not be asked or got no readable answer.
    private var owed = false
    /// The connection the server refused; it is not accepted again.
    private var refused: String?

    /// `report`: the one of the previous run. Without it an old state, read again
    /// after a restart, would remove a connection that came later.
    init(report: WatchMessage.Account? = nil) { self.report = report }

    /// The state the iPhone left, read again or `fresh` from it. Nil: nothing readable.
    mutating func heard(_ account: WatchMessage.Account?, fresh: Bool = false, stored: WidgetStore.Connection) -> Action {
        guard stored != .locked else { return .none }
        // A state read again is not news: a later answer may be newer than it.
        if let account, fresh || account != report {
            report = account
            changes += 1
            if account.fingerprint != refused { refused = nil }
            if account.fingerprint == nil {
                owed = false
                return stored == .signedOut ? .none : .store(nil)
            }
            // The values of the previous account go at once, not with the answer.
            if case .ready(let current) = stored, current.fingerprint != account.fingerprint {
                owed = true
                return .store(nil)
            }
        }
        return owed || isOutOfStep(stored) ? request() : .none
    }

    /// The watch app asks. `rejected`: the server refused the stored connection.
    mutating func asked(rejected: Bool, stored: WidgetStore.Connection) -> Action {
        switch stored {
        case .locked: return .none
        case .signedOut: return refused == nil ? request() : .none
        case .ready(let current):
            if rejected { refused = current.fingerprint }
            return request()
        }
    }

    /// The person opens the app again: one new try after a refusal.
    mutating func reopened(stored: WidgetStore.Connection) -> Action {
        if stored == .signedOut {
            refused = nil
            return request()
        }
        return stored != .locked && (owed || isOutOfStep(stored)) ? request() : .none
    }

    mutating func reachabilityChanged(stored: WidgetStore.Connection) -> Action {
        stored != .locked && owed ? request() : .none
    }

    /// Nil: an error or an unreadable answer.
    mutating func answered(_ reply: WatchMessage.Reply?, stored: WidgetStore.Connection) -> Action {
        let sentAt = sent
        sent = nil
        guard stored != .locked, let reply else {
            owed = true
            return .none
        }
        let connection: WidgetConnection? = if case .connection(let value) = reply { value } else { nil }
        // The iPhone reported something else while the answer was on its way.
        if sentAt != changes, WatchMessage.Account(connection) != report {
            return isOutOfStep(stored) ? request() : .none
        }
        owed = false
        if let connection, connection.fingerprint == refused { return stored == .signedOut ? .none : .store(nil) }
        refused = nil
        return .store(connection)
    }

    private func isOutOfStep(_ stored: WidgetStore.Connection) -> Bool {
        switch stored {
        case .locked: false
        case .signedOut: refused == nil && report != WatchMessage.Account(nil)
        case .ready(let current):
            current.fingerprint == refused || report.map { $0 != WatchMessage.Account(current) } == true
        }
    }

    private mutating func request() -> Action {
        guard sent == nil else { return .none }
        owed = !reachable
        guard reachable else { return .none }
        sent = changes
        return .ask
    }
}

/// When the opened watch app asks the iPhone to send new readings. Each request
/// wakes the iPhone app, so there is a pause between them.
nonisolated struct WatchSyncAsk {
    static let interval: TimeInterval = 5 * 60
    /// The iPhone may come into reach, or give the account, a moment after the app was opened.
    static let patience: TimeInterval = 60

    private var openedAt: Date?
    /// The watch keeps it between launches.
    private(set) var askedAt: Date?

    init(askedAt: Date? = nil) { self.askedAt = askedAt }

    /// Whether to send the request now.
    mutating func opened(at now: Date, possible: Bool) -> Bool {
        openedAt = now
        return possible && ask(now)
    }

    mutating func becamePossible(at now: Date) -> Bool { ask(now) }

    private mutating func ask(_ now: Date) -> Bool {
        guard let openedAt, (0...Self.patience).contains(now.timeIntervalSince(openedAt)) else { return false }
        // After the clock was set back the last request says nothing.
        if let askedAt, (0..<Self.interval).contains(now.timeIntervalSince(askedAt)) { return false }
        self.openedAt = nil
        askedAt = now
        return true
    }
}
