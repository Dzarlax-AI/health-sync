import Foundation
import Observation
import os
import WidgetKit

/// What the watch app has to show: the stored answer at once, then the server's.
@Observable @MainActor
final class WatchModel {
    enum State: Equatable {
        case loading
        /// No account on the watch, or the server refused it.
        case connect
        case content(WidgetContent, offline: Bool)
        /// Nothing stored, and either no answer or an answer without values.
        case noAnswer, noData
    }

    private(set) var state = State.loading
    let questions = WatchQuestions()
    /// The day the values are compared with.
    private(set) var now = Date()
    @ObservationIgnored private var answeredAt: Date?
    /// The account being asked about, and the number of the latest run.
    @ObservationIgnored private var asking: WidgetStore.Connection?
    @ObservationIgnored private var run = 0
    /// An upload came during a run, whose answer may be older than the upload.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var fixed = false
    @ObservationIgnored private var rereading: Task<Void, Never>?
    /// The server counts an upload for a while, as `PostSyncRefresh` in the iPhone app expects.
    private static let countingDelay: Duration = .seconds(45)

    init() {
        #if DEBUG
        if let fixture = WatchFixture.current {
            fixed = true
            state = fixture.state
        }
        #endif
    }

    func start() async {
        guard !fixed else { return }
        PhoneLink.shared.onChange = { [weak self] in self?.accountChanged() }
        PhoneLink.shared.onViewOnlyChange = { [weak self] in self?.loadQuestions() }
        WatchNotifications.shared.onOpen = { [weak self] in
            self?.questions.request($0)
            self?.loadQuestions()
        }
        PhoneLink.shared.start()
        showStored()
        askForReadings()
        loadQuestions()
        await load()
    }

    func activate() async {
        guard !fixed else { return }
        now = Date()
        askForReadings()
        // Not limited like the numbers: the person may come from a notification.
        loadQuestions()
        if let answeredAt, now.timeIntervalSince(answeredAt) < 60 { return }
        await load()
    }

    private func loadQuestions() { Task { await questions.load() } }

    /// The stored values and the server's answer do not wait for the iPhone.
    private func askForReadings() {
        PhoneLink.shared.askForReadings { [weak self] in self?.readingsSent() }
    }

    private func readingsSent() {
        rereading?.cancel()
        rereading = Task { [weak self] in
            await self?.reread()
            try? await Task.sleep(for: Self.countingDelay)
            guard !Task.isCancelled else { return }
            await self?.reread()
        }
    }

    /// A run in progress may have asked the server too early, so another one follows it.
    private func reread() async {
        loadQuestions()
        if asking != nil { again = true } else { await load() }
    }

    private func accountChanged() {
        rereading?.cancel()
        // An answer still on the way belongs to the previous account.
        run += 1
        asking = nil
        again = false
        answeredAt = nil
        questions.clear()
        showStored()
        loadQuestions()
        Task { await load() }
    }

    private func showStored() {
        switch WidgetStore.shared.connection() {
        case .ready: state = WidgetStore.shared.content().map { .content($0, offline: false) } ?? .loading
        case .signedOut: state = .connect
        case .locked: break
        }
    }

    func load() async {
        let connection = WidgetStore.shared.connection()
        guard !fixed, connection != .locked, connection != asking else { return }
        run += 1
        let current = run
        asking = connection
        if state == .noAnswer || state == .noData { state = .loading }
        let before = WidgetStore.shared.content()

        // The loader's result looks the same with and without an answer of the
        // server; only an answer saves or clears the stored values.
        let answered = OSAllocatedUnfairLock(initialState: false)
        var loader = WidgetLoader()
        loader.save = { data, owner in
            answered.withLock { $0 = true }
            WidgetStore.shared.saveContent(data, for: owner)
        }
        loader.clear = {
            answered.withLock { $0 = true }
            WidgetStore.shared.clearContent()
        }
        let result = await loader.load()

        guard current == run else { return }
        asking = nil
        defer {
            if again {
                again = false
                Task { await load() }
            }
        }
        guard WidgetStore.shared.connection() == connection else { return }
        now = Date()
        let reached = answered.withLock { $0 }
        if reached {
            answeredAt = now
            if WidgetStore.shared.content() != before { WidgetCenter.shared.reloadAllTimelines() }
        }
        switch result.source {
        case .content(let content): state = .content(content, offline: !reached)
        case .empty: state = reached ? .noData : .noAnswer
        case .signedOut:
            state = .connect
            PhoneLink.shared.ask(rejected: connection != .signedOut)
        }
    }
}
