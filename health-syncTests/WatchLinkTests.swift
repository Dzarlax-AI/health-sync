import Foundation
import Testing
@testable import health_sync

struct WatchLinkTests {
    private typealias Account = WatchMessage.Account
    private let a = WidgetConnection(endpoint: URL(string: "https://health.example.test")!, key: "test-key-a")
    private let b = WidgetConnection(endpoint: URL(string: "https://health.example.test")!, key: "test-key-b")

    /// The watch with a reachable iPhone and `a` stored and reported.
    private func connected() -> WatchLinkState {
        var state = WatchLinkState()
        state.reachable = true
        #expect(state.heard(Account(a), stored: .ready(a)) == .none)
        return state
    }

    // MARK: iPhone

    @Test func iPhoneTellsTheStateWithoutTheKey() {
        #expect(WatchLink.account(.ready(a)) == Account(a))
        #expect(WatchLink.account(.signedOut) == Account(nil))
        #expect(WatchLink.account(.locked) == nil)
        #expect(!Account(a).message.values.contains { "\($0)".contains(a.key) })
    }

    @Test func iPhoneAnswersOnlyWhatItCanRead() {
        func reply(_ stored: WidgetStore.Connection) -> WatchMessage.Reply? {
            WatchMessage.Reply(WatchLink.answer(to: WatchMessage.request, stored: stored))
        }
        #expect(reply(.ready(a)) == .connection(a))
        #expect(reply(.signedOut) == .signedOut)
        #expect(WatchLink.answer(to: WatchMessage.request, stored: .locked).isEmpty)
        #expect(WatchLink.answer(to: ["v": 1, "ask": "other"], stored: .ready(a)).isEmpty)
    }

    @Test func aRequestForReadingsIsNotAQuestionForTheKey() {
        #expect(WatchMessage.isSyncRequest(WatchMessage.syncRequest))
        #expect(!WatchMessage.isSyncRequest(WatchMessage.request))
        // An iPhone app without this request answers it with nothing, and never with the key.
        #expect(WatchLink.answer(to: WatchMessage.syncRequest, stored: .ready(a)).isEmpty)
        #expect(WatchMessage.hasSent(WatchMessage.syncReply(sent: true)))
        #expect(!WatchMessage.hasSent(WatchMessage.syncReply(sent: false)))
        #expect(!WatchMessage.hasSent([:]))
    }

    @Test func theWatchRereadsUnlessNothingWasSentForSure() {
        let failed = SyncFailure(code: .transport, message: "")
        #expect(SyncOutcome.accepted(points: 1, workouts: 0).mayHaveReachedServer)
        #expect(SyncOutcome.partial(accepted: 3, failed: failed).mayHaveReachedServer)
        #expect(SyncOutcome.deferred(failed).mayHaveReachedServer, "the upload may have come before the failure")
        #expect(SyncOutcome.cancelled.mayHaveReachedServer)
        #expect(!SyncOutcome.locked.mayHaveReachedServer)
        #expect(!SyncOutcome.disabled.mayHaveReachedServer)
        #expect(!SyncOutcome.deferred(SyncFailure(code: .locked, message: "")).mayHaveReachedServer)
        #expect(!SyncOutcome.deferred(SyncFailure(code: .credentialsUnavailable, message: "")).mayHaveReachedServer)
    }

    // MARK: Watch

    @Test func asksForReadingsWhenOpenedButNotTooOften() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var ask = WatchSyncAsk()
        #expect(ask.opened(at: start, possible: true) == true)
        #expect(ask.opened(at: start + 60, possible: true) == false)
        #expect(ask.becamePossible(at: start + 61) == false)
        #expect(ask.opened(at: start + WatchSyncAsk.interval, possible: true) == true)
        var relaunched = WatchSyncAsk(askedAt: ask.askedAt)
        #expect(relaunched.opened(at: start + WatchSyncAsk.interval + 60, possible: true) == false, "the pause outlives the app")
        #expect(ask.opened(at: start - 3600, possible: true) == true, "the clock was set back")
    }

    @Test func asksForReadingsWhenTheIPhoneComesIntoReach() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var ask = WatchSyncAsk()
        #expect(ask.becamePossible(at: start) == false, "nobody opened the app")
        #expect(ask.opened(at: start, possible: false) == false)
        #expect(ask.becamePossible(at: start + 5) == true)
        #expect(ask.becamePossible(at: start + 6) == false)
        #expect(ask.opened(at: start + 1000, possible: false) == false)
        #expect(ask.becamePossible(at: start + 1000 + WatchSyncAsk.patience + 1) == false, "opened too long ago")
    }

    @Test func signIn() {
        var state = WatchLinkState()
        state.reachable = true
        #expect(state.heard(Account(a), stored: .signedOut) == .ask)
        #expect(state.answered(.connection(a), stored: .signedOut) == .store(a))
        #expect(state.heard(Account(a), stored: .ready(a)) == .none)
    }

    @Test func asksWithoutAStoredConnectionOrAReport() {
        var state = WatchLinkState()
        state.reachable = true
        #expect(state.heard(nil, stored: .signedOut) == .ask)
    }

    @Test func signOut() {
        var state = connected()
        #expect(state.heard(Account(nil), stored: .ready(a)) == .store(nil))
        #expect(state.heard(Account(nil), stored: .signedOut) == .none)
    }

    @Test func signOutFromTheAnswer() {
        var state = connected()
        #expect(state.asked(rejected: true, stored: .ready(a)) == .ask)
        #expect(state.answered(.signedOut, stored: .ready(a)) == .store(nil))
    }

    @Test func otherAccount() {
        var state = connected()
        // The previous account goes first, even while the iPhone is out of reach.
        state.reachable = false
        #expect(state.heard(Account(b), stored: .ready(a)) == .store(nil))
        #expect(state.reachabilityChanged(stored: .signedOut) == .none)
        state.reachable = true
        #expect(state.reachabilityChanged(stored: .signedOut) == .ask)
        #expect(state.answered(.connection(b), stored: .signedOut) == .store(b))
    }

    @Test func aFreshSignOutBeatsAnAnswerOnItsWay() {
        var state = WatchLinkState()
        state.reachable = true
        #expect(state.heard(Account(nil), stored: .signedOut) == .none)
        #expect(state.reopened(stored: .signedOut) == .ask)
        // Signed in and out again meanwhile: the same state, but news.
        #expect(state.heard(Account(nil), fresh: true, stored: .signedOut) == .none)
        #expect(state.answered(.connection(a), stored: .signedOut) == .none)
    }

    @Test func anOldStateReadAfterARestartRemovesNothing() {
        // `a` came with an answer, the state still says signed out or `b`.
        for old in [Account(nil), Account(b)] {
            var state = WatchLinkState(report: old)
            #expect(state.heard(old, stored: .ready(a)) == .none)
            state.reachable = true
            #expect(state.reachabilityChanged(stored: .ready(a)) == .ask)
            #expect(state.answered(.connection(a), stored: .ready(a)) == .store(a))
        }
        // A state that came while the app was not running is news.
        var state = WatchLinkState(report: Account(a))
        #expect(state.heard(Account(nil), stored: .ready(a)) == .store(nil))
    }

    @Test func aStoredAccountAfterAReportedSignOutIsCheckedAgain() {
        var state = WatchLinkState()
        state.reachable = true
        #expect(state.heard(Account(nil), stored: .signedOut) == .none)
        #expect(state.reopened(stored: .signedOut) == .ask)
        #expect(state.answered(.connection(a), stored: .signedOut) == .store(a))
        #expect(state.heard(Account(nil), stored: .ready(a)) == .ask)
        #expect(state.answered(.signedOut, stored: .ready(a)) == .store(nil))
    }

    @Test func errorOrUnreadableAnswerKeepsTheStateAndAsksLater() {
        var state = connected()
        #expect(state.asked(rejected: true, stored: .ready(a)) == .ask)
        #expect(state.answered(nil, stored: .ready(a)) == .none)
        #expect(state.reachabilityChanged(stored: .ready(a)) == .ask)
        #expect(state.answered(.connection(b), stored: .ready(a)) == .store(b))
        #expect(state.reachabilityChanged(stored: .ready(b)) == .none)
    }

    @Test func rejectedKeyWithTheSameFingerprintIsRemovedWithoutALoop() {
        var state = connected()
        #expect(state.asked(rejected: true, stored: .ready(a)) == .ask)
        #expect(state.answered(.connection(a), stored: .ready(a)) == .store(nil))
        #expect(state.heard(Account(a), stored: .signedOut) == .none)
        #expect(state.asked(rejected: false, stored: .signedOut) == .none)
        #expect(state.asked(rejected: true, stored: .signedOut) == .none)
        #expect(state.reachabilityChanged(stored: .signedOut) == .none)
    }

    @Test func oneNewTryWhenTheAppIsOpenedAgain() {
        var state = connected()
        _ = state.asked(rejected: true, stored: .ready(a))
        _ = state.answered(.connection(a), stored: .ready(a))
        #expect(state.reopened(stored: .signedOut) == .ask)
        #expect(state.answered(.connection(a), stored: .signedOut) == .store(a))
        #expect(state.asked(rejected: true, stored: .ready(a)) == .ask)
        #expect(state.answered(.connection(a), stored: .ready(a)) == .store(nil))
        #expect(state.heard(Account(a), stored: .signedOut) == .none)
    }

    @Test func newReportAfterARefusalIsAskedFor() {
        var state = connected()
        _ = state.asked(rejected: true, stored: .ready(a))
        _ = state.answered(.connection(a), stored: .ready(a))
        #expect(state.heard(Account(b), stored: .signedOut) == .ask)
        #expect(state.answered(.connection(b), stored: .signedOut) == .store(b))
    }

    @Test func rejectedKeyWithANewFingerprint() {
        var state = connected()
        #expect(state.asked(rejected: true, stored: .ready(a)) == .ask)
        #expect(state.answered(.connection(b), stored: .ready(a)) == .store(b))
        // The old context is read again before the new one arrives: asking is harmless.
        #expect(state.heard(Account(a), stored: .ready(b)) == .ask)
        #expect(state.answered(.connection(b), stored: .ready(b)) == .store(b))
    }

    @Test func lateReplyDoesNotRestoreASignedOutAccount() {
        var state = connected()
        #expect(state.asked(rejected: false, stored: .ready(a)) == .ask)
        #expect(state.heard(Account(nil), stored: .ready(a)) == .store(nil))
        #expect(state.answered(.connection(a), stored: .signedOut) == .none)
    }

    @Test func lateReplyDoesNotRestoreThePreviousAccount() {
        var state = connected()
        #expect(state.asked(rejected: false, stored: .ready(a)) == .ask)
        #expect(state.heard(Account(b), stored: .ready(a)) == .store(nil))
        #expect(state.answered(.connection(a), stored: .signedOut) == .ask)
        #expect(state.answered(.connection(b), stored: .signedOut) == .store(b))
    }

    @Test func lateReplyWithTheReportedAccountIsAccepted() {
        var state = connected()
        _ = state.asked(rejected: false, stored: .ready(a))
        _ = state.heard(Account(b), stored: .ready(a))
        #expect(state.answered(.connection(b), stored: .signedOut) == .store(b))
    }

    @Test func duplicateEventsSendOneRequest() {
        var state = connected()
        #expect(state.heard(Account(b), stored: .ready(a)) == .store(nil))
        #expect(state.heard(Account(b), stored: .signedOut) == .ask)
        #expect(state.heard(Account(b), stored: .signedOut) == .none)
        #expect(state.asked(rejected: false, stored: .signedOut) == .none)
        #expect(state.reachabilityChanged(stored: .signedOut) == .none)
        #expect(state.reopened(stored: .signedOut) == .none)
    }

    @Test func lockedStoreChangesNothing() {
        var state = connected()
        #expect(state.heard(Account(nil), stored: .locked) == .none)
        #expect(state.asked(rejected: true, stored: .locked) == .none)
        #expect(state.reopened(stored: .locked) == .none)
        #expect(state.reachabilityChanged(stored: .locked) == .none)
        #expect(state.answered(.signedOut, stored: .locked) == .none)
        // The sign-out still counts once the store opens.
        #expect(state.heard(Account(nil), stored: .ready(a)) == .store(nil))
    }
}
