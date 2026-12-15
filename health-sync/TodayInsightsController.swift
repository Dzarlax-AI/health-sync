import Foundation

/// Keeps optional server content independent of core charts and rejects late
/// responses after navigation, configuration changes, or a newer refresh.
@MainActor
@Observable
final class TodayInsightsController {
    private(set) var response: TodayInsightsResponse?
    private(set) var isStale = false
    // Retained data can be displayed, but must never advance the core freshness clock.
    var freshBriefing: BriefingResponse? { isStale ? nil : response?.briefing }
    private(set) var unavailable = false
    private(set) var contentIdentity = UUID()
    /// Newest request started; requests are numbered in start order.
    private var requestSeq = 0
    /// Newest request whose answer was applied, or the reset floor: anything
    /// at or below it is late and dropped.
    private var appliedSeq = 0
    /// Requests at or below this were left behind by navigation: their
    /// errors are not shown, but a successful answer for the same context is
    /// still kept, so leaving and returning never empties the screen.
    private var invalidatedSeq = 0
    private var appliedContext: String?
    private var lastAttemptContext: String?
    private let loader: @MainActor () async throws -> TodayInsightsResponse
    private let context: @MainActor () throws -> String
    private let prepare: @MainActor () async -> Void
    private let sleep: @MainActor (Int) async throws -> Void

    init(loader: @escaping @MainActor () async throws -> TodayInsightsResponse = { try await ServerClient.shared.todayInsights() },
         context: @escaping @MainActor () throws -> String = { try ServerClient.shared.dashboardContext() },
         prepare: @escaping @MainActor () async -> Void = { await ServerClient.shared.refreshServerLang() },
         sleep: @escaping @MainActor (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.loader = loader
        self.context = context
        self.prepare = prepare
        self.sleep = sleep
    }

    func reset() {
        appliedSeq = requestSeq
        contentIdentity = UUID()
        response = nil
        appliedContext = nil
        lastAttemptContext = nil
        isStale = false
        unavailable = false
    }

    func invalidateRequest() { invalidatedSeq = requestSeq }

    func refresh() async {
        requestSeq += 1
        let id = requestSeq
        await prepare()
        guard id == requestSeq, id > appliedSeq, !Task.isCancelled else { return }
        lastAttemptContext = try? context()
        do {
            let requestedContext = try context()
            if appliedContext != requestedContext {
                contentIdentity = UUID()
                response = nil
                isStale = false
            }
            let value = try await loader()
            // A received answer is kept even if its task was cancelled or a
            // newer request is still running; only a newer applied answer or
            // a reset makes it late.
            guard id > appliedSeq else { return }
            guard try context() == requestedContext else { reset(); return }
            response = value
            appliedSeq = id
            appliedContext = requestedContext
            isStale = false
            unavailable = false
        } catch {
            guard id == requestSeq, id > appliedSeq, id > invalidatedSeq, !Task.isCancelled else { return }
            if (try? context()) != appliedContext || Self.invalidatesContent(error) {
                response = nil
                appliedContext = nil
            }
            isStale = response != nil
            unavailable = true
        }
    }

    /// Runs only for a visible, active screen. Preview stories can change after sync.
    func run() async {
        await refresh()
        var attempts = 0
        while !Task.isCancelled {
            let scheduledFor = appliedSeq
            let delay = response.flatMap { Self.pollDelay($0, attempts: attempts) }
            do { try await sleep(delay ?? 60) } catch { return }
            guard !Task.isCancelled else { return }
            if (try? context()) != lastAttemptContext {
                reset()
                attempts = 0
                await refresh()
            } else if scheduledFor != appliedSeq {
                // A manual refresh supplied a new retry window while we slept.
                attempts = 0
                continue
            } else if delay != nil || (response == nil && attempts < 10) {
                if response.map(Self.spendsBudget) ?? true { attempts += 1 }
                await refresh()
                if let response, !Self.spendsBudget(response) { attempts = 0 }
            }
        }
    }

    private static func spendsBudget(_ value: TodayInsightsResponse) -> Bool {
        if value.generation.slots?.contains(where: { ["cold", "generating", "failed"].contains($0.state) || !$0.freshForSnapshot }) == true { return true }
        return !["ready", "disabled"].contains(value.generation.state) || !value.generation.freshForSnapshot
    }

    static func pollDelay(_ value: TodayInsightsResponse, attempts: Int) -> Int? {
        let generation = value.generation
        let pending = generation.slots?.filter { ["cold", "generating", "failed"].contains($0.state) || !$0.freshForSnapshot } ?? []
        if generation.state == "disabled", pending.isEmpty { return 60 }
        if generation.narrativeMode == "preview", generation.state == "ready",
           generation.freshForSnapshot, pending.isEmpty { return max(120, generation.retryAfterSeconds ?? 0) }
        if generation.narrativeMode == "preview", ["cold", "generating"].contains(generation.state), attempts < 3 {
            return max(5, generation.retryAfterSeconds ?? 0, pending.compactMap(\.retryAfterSeconds).max() ?? 0)
        }
        // Keep occasional refreshes after the active budget; retain visible prose.
        if attempts >= 10, !pending.isEmpty || ["cold", "generating", "failed"].contains(generation.state) {
            let retry = max(generation.retryAfterSeconds ?? 0, pending.compactMap(\.retryAfterSeconds).max() ?? 0)
            return max(300, retry)
        }
        guard ["cold", "generating", "failed"].contains(generation.state)
                || !generation.freshForSnapshot || !pending.isEmpty else {
            guard let interval = value.screen?.refreshInterval else { return nil }
            return max(Int(interval), generation.retryAfterSeconds ?? 0)
        }
        // Honor the longest retry window. Never shorten a provider backoff.
        let retry = max(generation.retryAfterSeconds ?? 0, pending.compactMap(\.retryAfterSeconds).max() ?? 0)
        return max(60, retry)
    }

    private static func invalidatesContent(_ error: Error) -> Bool {
        guard let error = error as? ServerError else { return false }
        switch error {
        case .missingConfig, .configurationChanged, .redirected: return true
        case .http(let code, _): return code == 401 || code == 403
        default: return false
        }
    }
}
