import Foundation
import Testing
@testable import health_sync

@MainActor
struct SyncStatusSummaryTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: DisplayFormat.locale))
    }

    private func channel(_ status: SyncStatus, retryIn seconds: TimeInterval? = nil,
                         failure: SyncFailure? = nil, acceptedAgo: TimeInterval? = nil) -> SyncChannelSnapshot {
        SyncChannelSnapshot(status: status,
                            lastAcceptedAt: acceptedAgo.map { now.addingTimeInterval(-$0) },
                            pendingSince: failure == nil ? nil : now.addingTimeInterval(-300),
                            retryAt: seconds.map { now.addingTimeInterval($0) },
                            acceptedCount: acceptedAgo == nil ? 0 : 10,
                            failure: failure)
    }

    private func state(_ status: SyncStatus, metrics: SyncChannelSnapshot, workouts: SyncChannelSnapshot? = nil,
                       action: SyncPrimaryAction = .retry) -> SyncUIState {
        SyncUIState(status: status, metrics: metrics, workouts: workouts ?? metrics,
                    primaryAction: action, canSync: true)
    }

    @Test(arguments: [
        (SyncFailure(.transport, .network), SyncStatusSummary.Cause.noConnection),
        (SyncFailure(.transport, .retryScheduled), .noConnection),
        (SyncFailure(.transport, .httpStatus(429)), .serverBusy),
        (SyncFailure(.transport, .httpStatus(503)), .serverDown),
        (SyncFailure(.rejectedAck, .httpStatus(400)), .serverRejected),
        (SyncFailure(.rejectedAck, .noAcknowledgement), .serverRejected),
        (SyncFailure(.partialAck, .partialWorkoutUpload), .partlyAccepted),
        (SyncFailure(.locked, .apiKeyUnavailable), .deviceLocked),
        (SyncFailure(.configuration, .configurationMissing), .serverSettings),
        (SyncFailure(.authorization, .authenticationRejected), .serverSettings),
        (SyncFailure(.healthData, .healthUnavailable), .healthUnavailable),
        (SyncFailure(.statePersistence, .stateNotSaved), .progressNotSaved),
        (SyncFailure(.cancelled, .cancelled), .interrupted),
    ])
    func everyFailureHasAPlainCause(failure: SyncFailure, cause: SyncStatusSummary.Cause) {
        #expect(SyncStatusSummary.cause(for: failure) == cause)
    }

    @Test func retryTimingIsShortAndRelative() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12)))
        #expect(SyncStatusSummary.retryTiming(noon.addingTimeInterval(-10), now: noon, calendar: calendar) == .soon)
        #expect(SyncStatusSummary.retryTiming(noon, now: noon, calendar: calendar) == .soon)
        // Still ahead, even by seconds: eligibility wording, not "at the next check".
        #expect(SyncStatusSummary.retryTiming(noon.addingTimeInterval(30), now: noon, calendar: calendar) == .inMinutes(1))
        #expect(SyncStatusSummary.nextAttemptText(noon.addingTimeInterval(30), now: noon)
                != String(localized: "At the next check"))
        #expect(SyncStatusSummary.retryTiming(noon.addingTimeInterval(60), now: noon, calendar: calendar) == .inMinutes(1))
        #expect(SyncStatusSummary.retryTiming(noon.addingTimeInterval(9 * 60 + 5), now: noon, calendar: calendar) == .inMinutes(10))
        let later = noon.addingTimeInterval(2 * 3600)
        #expect(SyncStatusSummary.retryTiming(later, now: noon, calendar: calendar) == .today(later))
        let tomorrow = noon.addingTimeInterval(14 * 3600)
        #expect(SyncStatusSummary.retryTiming(tomorrow, now: noon, calendar: calendar) == .tomorrow(tomorrow))
        // A long Retry-After is not "tomorrow".
        let twoDays = noon.addingTimeInterval(172_800)
        #expect(SyncStatusSummary.retryTiming(twoDays, now: noon, calendar: calendar) == .later(twoDays))
    }

    @Test func waitingForRetryExplainsCauseTimingAndNoActionNeeded() {
        let failure = SyncFailure(.transport, .network)
        let summary = SyncStatusSummary(state: state(.retryPending,
            metrics: channel(.retryPending, retryIn: 600, failure: failure),
            workouts: channel(.retryPending, retryIn: 1200, failure: failure)))
        #expect(summary.cause == .noConnection)
        #expect(summary.retryAt == now.addingTimeInterval(600))
        #expect(!summary.needsUserAction)
        // retryAt only gates the next run, so the pill says "after", not "at".
        #expect(summary.pillText(now: now) == String(localized: "Retry after \(clock(now.addingTimeInterval(600)))"))
        #expect(SyncStatusSummary.nextAttemptText(now.addingTimeInterval(600), now: now)
                == String(localized: "Not before \(clock(now.addingTimeInterval(600))) (in \(10) min)"))
        #expect(summary.headline == String(localized: "Can't reach the server"))
        #expect(summary.whatToDo == String(localized: "No. Your data is safe on this iPhone and will be sent automatically."))
        // The pill stays one short line: no jargon, no cause, no channel names.
        let pill = summary.pillText(now: now)
        #expect(pill.count <= 24)
        for jargon in ["ack", "transport", "channel", "pending"] {
            #expect(!pill.lowercased().contains(jargon))
            #expect(!summary.headline.lowercased().contains(jargon))
            #expect(!summary.explanation.lowercased().contains(jargon))
        }
    }

    @Test func partialUsesTheChannelThatWaitsForRetry() {
        let summary = SyncStatusSummary(state: state(.partial,
            metrics: channel(.accepted, acceptedAgo: 120),
            workouts: channel(.retryPending, retryIn: 5 * 60, failure: SyncFailure(.transport, .httpStatus(502)))))
        #expect(summary.cause == .serverDown)
        #expect(summary.lastAcceptedAt == now.addingTimeInterval(-120))
        #expect(summary.pillText(now: now) == String(localized: "Retry after \(clock(now.addingTimeInterval(300)))"))
    }

    @Test func partlyAcceptedAsksForAManualTryAndUnconfirmedIsNotDiscarded() {
        let partial = SyncStatusSummary(state: state(.partial,
            metrics: channel(.accepted, acceptedAgo: 60),
            workouts: channel(.error, failure: SyncFailure(.partialAck, .partialWorkoutUpload))))
        #expect(partial.cause == .partlyAccepted)
        #expect(partial.needsUserAction)
        #expect(partial.whatToDo == String(localized: "Yes: tap Try again now to send the rest."))

        // The engine offers Sync now (not Retry) when no retry is scheduled.
        let engineShape = SyncStatusSummary(state: state(.partial,
            metrics: channel(.accepted, acceptedAgo: 60),
            workouts: channel(.error, failure: SyncFailure(.partialAck, .partialWorkoutUpload)), action: .sync))
        #expect(engineShape.whatToDo == String(localized: "Yes: tap Sync now to send the rest."))

        // A pending metrics retry must not hide workouts that wait for a manual sync.
        let mixed = SyncStatusSummary(state: state(.retryPending,
            metrics: channel(.retryPending, retryIn: 600, failure: SyncFailure(.transport, .network)),
            workouts: channel(.error, failure: SyncFailure(.partialAck, .partialWorkoutUpload)), action: .retry))
        #expect(mixed.cause == .partlyAccepted)
        #expect(mixed.needsUserAction)
        #expect(mixed.whatToDo == String(localized: "Yes: tap Try again now to send the rest."))

        // Past eligibility the pill does not promise an imminent attempt.
        let due = SyncStatusSummary(state: state(.retryPending,
            metrics: channel(.retryPending, retryIn: -30, failure: SyncFailure(.transport, .network))))
        #expect(due.pillText(now: now) == String(localized: "Will retry"))
        #expect(SyncStatusSummary.nextAttemptText(now, now: now) == String(localized: "At the next check"))

        #expect(SyncStatusSummary.headline(for: .serverRejected) == String(localized: "The upload wasn't confirmed"))
        #expect(!SyncStatusSummary.explanation(for: .serverRejected).contains("didn't keep"))
    }

    @Test func disabledChannelNeverPromisesARetryOrMasksTheActiveFailure() {
        let stale = channel(.disabled, retryIn: 600, failure: SyncFailure(.transport, .network))
        let accepted = SyncStatusSummary(state: state(.accepted, metrics: channel(.accepted, acceptedAgo: 60),
                                                      workouts: stale, action: .sync))
        #expect(accepted.retryAt == nil)
        #expect(accepted.cause == nil)

        let error = SyncStatusSummary(state: state(.error,
            metrics: channel(.error, failure: SyncFailure(.locked, .deviceLocked)), workouts: stale, action: .sync))
        #expect(error.cause == .deviceLocked)
        #expect(error.retryAt == nil)
    }

    @Test func settingsProblemsAskForActionAndHealthyStatesDoNot() {
        let config = SyncStatusSummary(state: state(.error,
            metrics: channel(.error, failure: SyncFailure(.configuration, .configurationMissing)),
            action: .configure))
        #expect(config.needsUserAction)
        #expect(config.whatToDo == String(localized: "Yes: open the server settings and check the address and key."))
        #expect(config.pillText(now: now) == String(localized: "Sync issue"))

        let locked = SyncStatusSummary(state: state(.error,
            metrics: channel(.error, failure: SyncFailure(.locked, .deviceLocked)), action: .sync))
        #expect(locked.cause == .deviceLocked)
        #expect(locked.whatToDo == String(localized: "Just unlock your iPhone. Sending continues by itself."))

        let accepted = SyncStatusSummary(state: state(.accepted, metrics: channel(.accepted, acceptedAgo: 60), action: .sync))
        #expect(accepted.cause == nil)
        #expect(accepted.isHealthy && !accepted.needsUserAction)
        #expect(accepted.pillText(now: now) == String(localized: "Updated"))
        #expect(accepted.headline == String(localized: "Everything is sent"))

        let notConfigured = SyncStatusSummary(state: SyncUIState(status: .notConfigured, metrics: .idle, workouts: .idle,
                                                                 primaryAction: .configure, canSync: false))
        #expect(notConfigured.needsUserAction)
        #expect(notConfigured.pillText(now: now) == String(localized: "Connect server"))
    }

    @Test(arguments: [("ru", "Повтор после %@", "Нет связи с сервером"),
                      ("sr", "Novi pokušaj posle %@", "Nema veze sa serverom")])
    func statusStringsAreTranslated(language: String, retry: String, headline: String) throws {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        #expect(bundle.localizedString(forKey: "Retry after %@", value: nil, table: nil) == retry)
        #expect(bundle.localizedString(forKey: "Can't reach the server", value: nil, table: nil) == headline)
        for key in ["Do I need to do anything?", "Try again now", "Will retry", "Partly sent", "Unavailable",
                    "No. Your data is safe on this iPhone and will be sent automatically."] {
            #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key, "\(language): \(key)")
        }
        // Telegram is gone from the app.
        #expect(bundle.localizedString(forKey: "Telegram", value: "<missing>", table: nil) == "<missing>")
    }
}

