import SwiftUI

enum DashboardScreenRequest {
    case energy, section(String), trends

    static let sectionDays = 30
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

/// Keep the current native task during a refresh. A cold start waits for the
/// first host decision; a purge of displayed content immediately restores native.
enum LegacyLoadGate: Equatable {
    case waiting, initial, server, restored

    var isNative: Bool { self == .initial || self == .restored }

    func updated(showing: Bool, state: ScreenLoadState) -> Self {
        if showing { return .server }
        if self == .server { return .restored }
        if state == .loading { return self }
        return isNative ? self : .initial
    }

    func shouldLoad(hasData: Bool) -> Bool {
        self == .initial || (self == .restored && !hasData)
    }

    // On a switch to native, the visibility task owns the load.
    func shouldRefresh(from previous: Self) -> Bool { previous.isNative && isNative }
}

struct NativeScreenLifecycle: ViewModifier {
    let model: ServerScreenContainerModel
    let showsServerScreen: Bool
    let active: Bool
    let insights: TodayInsightsController?
    let hasData: Bool
    let run: @MainActor (_ loadImmediately: Bool) async -> Void
    let refresh: @MainActor () async -> Void

    @State private var gate = LegacyLoadGate.waiting
    init(model: ServerScreenContainerModel, showsServerScreen: Bool, active: Bool = true,
         insights: TodayInsightsController? = nil, hasData: Bool,
         run: @escaping @MainActor (Bool) async -> Void,
         refresh: @escaping @MainActor () async -> Void) {
        self.model = model
        self.showsServerScreen = showsServerScreen
        self.active = active
        self.insights = insights
        self.hasData = hasData
        self.run = run
        self.refresh = refresh
    }

    private var next: LegacyLoadGate {
        gate.updated(showing: model.isShowingServerScreen, state: model.host.state)
    }

    func body(content: Content) -> some View {
        content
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
            .refreshable {
                let previous = next
                await model.refresh()
                if next.shouldRefresh(from: previous), !Task.isCancelled { await refresh() }
            }
    }
}
