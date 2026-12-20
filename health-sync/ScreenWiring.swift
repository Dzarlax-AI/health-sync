import SwiftUI

enum DashboardScreenRequest {
    case energy, section(String), trends

    nonisolated static let sectionDays = 30
    static let trendsDays = 30

    func model(days: Int, makeHost: ServerScreenContainerModel.HostFactory? = nil) -> ServerScreenContainerModel {
        let key: String
        var params: [String: String] = [:]
        let period: Int
        switch self {
        case .energy:
            key = "energy"
            period = [7, 14, 30].contains(days) ? days : EnergyDataController.historyDays
        case .section(let section):
            key = "section"
            params["section"] = section
            period = [7, 30, 90].contains(days) ? days : Self.sectionDays
        case .trends:
            key = "trends"
            period = [7, 30, 90].contains(days) ? days : Self.trendsDays
        }
        params["days"] = String(period)
        return ServerScreenContainerModel(key: key, params: params, makeHost: makeHost)
    }
}

/// The insights snapshot selects Today's layout. Wait for its first answer
/// before starting either the verdict screen request or the native core load.
enum TodayScreenLayout {
    case pending, native, verdict

    init(usesVerdict: Bool?, unavailable: Bool) {
        switch usesVerdict {
        case true: self = .verdict
        case false: self = .native
        case nil: self = unavailable ? .native : .pending
        }
    }

    static func makeModel(makeHost: ServerScreenContainerModel.HostFactory? = nil) -> ServerScreenContainerModel {
        ServerScreenContainerModel(key: "today", makeHost: makeHost)
    }

    func serverModel(_ model: ServerScreenContainerModel) -> ServerScreenContainerModel? {
        self == .verdict ? model : nil
    }

    static func headerDate(showingServer: Bool, screen: String?, briefing: String?, insights: String?) -> String? {
        showingServer ? screen : (briefing ?? insights)
    }

    func refresh(_ model: ServerScreenContainerModel, bundled: Bool = false, gate: @MainActor () -> LegacyLoadGate,
                 insights: @MainActor () async -> Void, native: @MainActor () async -> Void) async {
        if bundled {
            await insights()
            if !Task.isCancelled, gate().isNative { await native() }
            return
        }
        let previous = gate()
        async let insightRefresh: Void = insights()
        await serverModel(model)?.refresh()
        if gate().shouldRefresh(from: previous), !Task.isCancelled { await native() }
        await insightRefresh
    }

    func nativeGate(previous: LegacyLoadGate, model: ServerScreenContainerModel) -> LegacyLoadGate {
        switch self {
        case .pending: .waiting
        case .native: .initial
        case .verdict: model.nativeGate(previous: previous)
        }
    }
}

/// Keep the current native task during a refresh. A cold start waits for the
/// first host decision; a purge of displayed content immediately restores native.
enum LegacyLoadGate: Equatable {
    case waiting, initial, server, restored

    var isNative: Bool { self == .initial || self == .restored }

    func updated(showing: Bool, state: ScreenLoadState, waitExpired: Bool) -> Self {
        if showing { return .server }
        if self == .server { return .restored }
        if state == .loading && !waitExpired { return self }
        return isNative ? self : .initial
    }

    func shouldLoad(hasData: Bool) -> Bool {
        self == .initial || (self == .restored && !hasData)
    }

    // On a switch to native, the visibility task owns the load.
    func shouldRefresh(from previous: Self) -> Bool { previous.isNative && isNative }
}

extension EnvironmentValues {
    @Entry var previousNativeGate: LegacyLoadGate = .waiting
}

struct NativeScreenLifecycle: ViewModifier {
    let model: ServerScreenContainerModel
    let showsServerScreen: Bool
    let active: Bool
    let insights: TodayInsightsController?
    let hasData: Bool
    let run: @MainActor (_ loadImmediately: Bool) async -> Void
    /// `quiet`: keep what is shown until new data arrives (a refresh nobody asked for).
    let refresh: @MainActor (_ quiet: Bool) async -> Void

    @State private var gate = LegacyLoadGate.waiting
    init(model: ServerScreenContainerModel, showsServerScreen: Bool, active: Bool = true,
         insights: TodayInsightsController? = nil, hasData: Bool,
         run: @escaping @MainActor (Bool) async -> Void,
         refresh: @escaping @MainActor (_ quiet: Bool) async -> Void) {
        self.model = model
        self.showsServerScreen = showsServerScreen
        self.active = active
        self.insights = insights
        self.hasData = hasData
        self.run = run
        self.refresh = refresh
    }

    private var next: LegacyLoadGate {
        model.nativeGate(previous: gate)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.previousNativeGate, gate)
            .onChange(of: next, initial: true) { _, decision in gate = decision }
            .task(id: active ? next : .waiting) {
                let decision = next
                guard active, decision.isNative, !Task.isCancelled else { return }
                await run(decision.shouldLoad(hasData: hasData))
            }
            .background {
                if let insights, next.isNative, !showsServerScreen {
                    Color.clear.insightLifecycle(insights)
                }
            }
            .refreshAfterSync(manual: {
                let previous = next
                await model.refresh()
                if next.shouldRefresh(from: previous), !Task.isCancelled {
                    async let values: Void = refresh(false)
                    await insights?.refresh()
                    await values
                }
            }) {
                let previous = next
                let owner = ServerClient.shared.screenAccountKey()
                let generation = model.generation
                await model.refresh(quiet: true)
                guard !Task.isCancelled, generation == model.generation,
                      owner == ServerClient.shared.screenAccountKey() else { return }
                // In view only mode the insight slot already runs its own timer.
                let native = next.shouldRefresh(from: previous)
                async let values: Void = native ? refresh(true) : ()
                if !ViewerMode.isOn, native || !next.isNative { await insights?.refresh() }
                await values
            }
    }
}
