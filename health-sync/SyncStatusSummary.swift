import Foundation

/// Plain-language reading of the engine's typed sync snapshot for people who
/// do not know what a channel, an acknowledgement or a transport is. It only
/// rephrases `SyncUIState`; it never infers delivery from timestamps.
struct SyncStatusSummary: Equatable {
    /// What went wrong, in words a non-technical person recognises.
    enum Cause: Equatable, Sendable {
        case noConnection
        case serverBusy
        case serverDown
        case serverRejected
        case partlyAccepted
        case deviceLocked
        case serverSettings
        case healthUnavailable
        case progressNotSaved
        case interrupted
    }

    /// When the app tries again by itself, relative to `now`.
    enum RetryTiming: Equatable, Sendable {
        case soon
        case inMinutes(Int)
        case today(Date)
        case tomorrow(Date)
        /// A `Retry-After` can be days away.
        case later(Date)
    }

    let status: SyncStatus
    let cause: Cause?
    /// Earliest automatic retry of any channel waiting for one.
    let retryAt: Date?
    let lastAcceptedAt: Date?
    let primaryAction: SyncPrimaryAction
    let canSync: Bool
    let viewerOnly: Bool

    init(state: SyncUIState, viewerOnly: Bool? = nil) {
        status = state.status
        self.viewerOnly = (viewerOnly ?? ViewerMode.isOn) && state.status == .disabled
        primaryAction = state.primaryAction
        canSync = state.canSync
        // A disabled channel keeps its saved retry and failure, but the engine
        // never uploads it: it must not promise an attempt or hide the real issue.
        let channels = [state.metrics, state.workouts].filter { $0.status != .disabled }
        retryAt = channels.compactMap(\.retryAt).min()
        lastAcceptedAt = channels.compactMap(\.lastAcceptedAt).max()
        // A failure the engine will not retry by itself comes first, so a
        // pending retry elsewhere never hides a needed action; then the
        // failure that owns the pending retry; then any failure.
        let failures = channels.compactMap(\.failure)
        let failure = failures.first(where: Self.blocksAutomaticRetry)
            ?? channels.first(where: { $0.retryAt != nil && $0.failure != nil })?.failure
            ?? failures.first
        switch state.status {
        case .partial, .retryPending, .error:
            cause = failure.map { Self.cause(for: $0) }
        default:
            cause = nil
        }
    }

    /// The engine defers these until a manual sync (`SyncEngine.sendWorkouts`).
    static func blocksAutomaticRetry(_ failure: SyncFailure) -> Bool {
        switch failure.code {
        case .partialAck, .configuration, .authorization: return true
        default: return false
        }
    }

    static func cause(for failure: SyncFailure) -> Cause {
        let reason = SyncFailureReason(diagnosticMessage: failure.message)
        switch failure.code {
        case .transport:
            if case .httpStatus(let code) = reason {
                return code == 429 ? .serverBusy : .serverDown
            }
            return .noConnection
        case .rejectedAck:
            return .serverRejected
        case .partialAck:
            return .partlyAccepted
        case .locked, .credentialsUnavailable:
            return .deviceLocked
        case .configuration, .authorization:
            return .serverSettings
        case .healthData:
            return .healthUnavailable
        case .statePersistence:
            return .progressNotSaved
        case .cancelled:
            return .interrupted
        }
    }

    /// The person has to act before sync can continue.
    var needsUserAction: Bool {
        if status == .notConfigured || primaryAction == .configure { return true }
        // The engine holds the rest of a partly accepted upload for a manual try.
        if cause == .partlyAccepted { return true }
        guard retryAt == nil else { return false }
        return status == .error && cause != .interrupted
    }

    var isHealthy: Bool {
        switch status {
        case .accepted, .noData, .sending: return true
        default: return false
        }
    }

    static func retryTiming(_ retryAt: Date, now: Date, calendar: Calendar = .current) -> RetryTiming {
        let seconds = retryAt.timeIntervalSince(now)
        // Only a retry that is already due is "soon"; while retryAt is still
        // ahead, the text must name it as the earliest moment.
        if seconds <= 0 { return .soon }
        if seconds < 3600 { return .inMinutes(max(1, Int((seconds / 60).rounded(.up)))) }
        if calendar.isDate(retryAt, inSameDayAs: now) { return .today(retryAt) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(retryAt, inSameDayAs: tomorrow) { return .tomorrow(retryAt) }
        return .later(retryAt)
    }

    // MARK: Text

    /// One short line for the Today pill.
    func pillText(now: Date = .now) -> String {
        if viewerOnly { return String(localized: "View only") }
        switch status {
        case .accepted: return String(localized: "Updated")
        case .noData: return String(localized: "No new Health data")
        case .sending: return String(localized: "Sending")
        case .notConfigured: return String(localized: "Connect server")
        case .disabled: return String(localized: "Sync disabled")
        case .error: return String(localized: "Sync issue")
        case .partial, .retryPending:
            guard let retryAt else { return String(localized: "Partly sent") }
            return Self.retryText(Self.retryTiming(retryAt, now: now), retryAt: retryAt)
        }
    }

    /// `retryAt` is the earliest moment the engine may try again, not a
    /// scheduled attempt: the next timer or background run does it. The
    /// text therefore says "after", never "at".
    static func retryText(_ timing: RetryTiming, retryAt: Date) -> String {
        switch timing {
        case .soon: return String(localized: "Will retry")
        case .inMinutes, .today: return String(localized: "Retry after \(time(retryAt))")
        case .tomorrow(let date): return String(localized: "Retry tomorrow after \(time(date))")
        case .later(let date): return String(localized: "Retry after \(dayAndTime(date))")
        }
    }

    /// "Not before 14:20 (in 10 min)" style value for the next-attempt row.
    static func nextAttemptText(_ retryAt: Date, now: Date = .now) -> String {
        switch retryTiming(retryAt, now: now) {
        case .soon: return String(localized: "At the next check")
        case .inMinutes(let minutes): return String(localized: "Not before \(time(retryAt)) (in \(minutes) min)")
        case .today(let date): return String(localized: "Not before \(time(date))")
        case .tomorrow(let date): return String(localized: "Not before tomorrow, \(time(date))")
        case .later(let date): return String(localized: "Not before \(dayAndTime(date))")
        }
    }

    private static func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: DisplayFormat.locale))
    }

    private static func dayAndTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: DisplayFormat.locale))
    }

    /// Headline of the detail sheet.
    var headline: String {
        if viewerOnly { return String(localized: "View only") }
        if let cause { return Self.headline(for: cause) }
        switch status {
        case .accepted: return String(localized: "Everything is sent")
        case .noData: return String(localized: "Nothing new to send")
        case .sending: return String(localized: "Sending your data")
        case .notConfigured: return String(localized: "Server not connected yet")
        case .disabled: return String(localized: "Sync is turned off")
        case .partial: return String(localized: "Not everything was sent")
        case .retryPending: return String(localized: "Can't reach the server")
        case .error: return String(localized: "Sync needs a look")
        }
    }

    static func headline(for cause: Cause) -> String {
        switch cause {
        case .noConnection: return String(localized: "Can't reach the server")
        case .serverBusy: return String(localized: "The server is busy")
        case .serverDown: return String(localized: "The server is temporarily down")
        case .serverRejected: return String(localized: "The upload wasn't confirmed")
        case .partlyAccepted: return String(localized: "Only part of the data was saved")
        case .deviceLocked: return String(localized: "iPhone is locked")
        case .serverSettings: return String(localized: "Check the server settings")
        case .healthUnavailable: return String(localized: "Can't read Apple Health")
        case .progressNotSaved: return String(localized: "Progress couldn't be saved")
        case .interrupted: return String(localized: "The last sync stopped early")
        }
    }

    /// What happened, in one or two plain sentences.
    var explanation: String {
        if viewerOnly { return String(localized: "This device shows the dashboard. It does not read Apple Health or send data.") }
        if let cause { return Self.explanation(for: cause) }
        switch status {
        case .accepted: return String(localized: "Your Health data reached the server.")
        case .noData: return String(localized: "There was no new Health data since the last time.")
        case .sending: return String(localized: "The app is sending new Health data to the server right now.")
        case .notConfigured: return String(localized: "Add the server address and key in Settings to start sending data.")
        case .disabled: return String(localized: "Sending is turned off for every kind of data in Settings.")
        case .partial, .retryPending, .error: return String(localized: "The last attempt didn't finish.")
        }
    }

    static func explanation(for cause: Cause) -> String {
        switch cause {
        case .noConnection:
            return String(localized: "The app couldn't reach your server. This usually happens with a weak connection or while the server restarts.")
        case .serverBusy:
            return String(localized: "The server asked the app to wait a little before sending more.")
        case .serverDown:
            return String(localized: "The server isn't answering right now. It's usually being updated.")
        case .serverRejected:
            return String(localized: "The app couldn't confirm that the server saved this data, so it will send it again. This can happen while the server is being updated.")
        case .partlyAccepted:
            return String(localized: "Some data was saved. The rest needs one more try.")
        case .deviceLocked:
            return String(localized: "Health data can only be read while your iPhone is unlocked.")
        case .serverSettings:
            return String(localized: "The server address or access key doesn't work.")
        case .healthUnavailable:
            return String(localized: "The app couldn't read data from Apple Health.")
        case .progressNotSaved:
            return String(localized: "The app couldn't save its progress on this iPhone.")
        case .interrupted:
            return String(localized: "The last attempt stopped before it finished.")
        }
    }

    /// Answers "do I need to do anything?".
    var whatToDo: String {
        if viewerOnly && ViewerMode.isRequired { return String(localized: "This iPad shows data from your server. Your iPhone sends the data.") }
        if viewerOnly { return String(localized: "Nothing. To send data from this device, turn off view only in Account & server.") }
        if status == .notConfigured || primaryAction == .configure || cause == .serverSettings {
            return String(localized: "Yes: open the server settings and check the address and key.")
        }
        guard let cause else {
            if status == .disabled { return String(localized: "Turn on the data you want to send in Settings.") }
            return String(localized: "Nothing. The app sends new data by itself.")
        }
        switch cause {
        case .deviceLocked:
            return String(localized: "Just unlock your iPhone. Sending continues by itself.")
        case .healthUnavailable:
            return String(localized: "Usually not. If it keeps happening, check this app's access in the Health app.")
        case .partlyAccepted:
            // Name the button the sheet actually shows for this state.
            return primaryAction == .retry
                ? String(localized: "Yes: tap Try again now to send the rest.")
                : String(localized: "Yes: tap Sync now to send the rest.")
        case .noConnection, .serverBusy, .serverDown, .serverRejected:
            return String(localized: "No. Your data is safe on this iPhone and will be sent automatically.")
        case .serverSettings, .progressNotSaved, .interrupted:
            return retryAt != nil
                ? String(localized: "No. Your data is safe on this iPhone and will be sent automatically.")
                : String(localized: "Usually not. You can try again now.")
        }
    }
}
