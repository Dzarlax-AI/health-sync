import SwiftUI

extension EnvironmentValues {
    @Entry var focusedWorkoutID: String? = nil
}
import Observation

/// State of a `ServerScreenContainer`: the host of the current screen identity
/// (`key` + params) and, while a period switch is loading, the host whose
/// content stays on screen until the new one has something to show.
@MainActor
@Observable
final class ServerScreenContainerModel {
    typealias HostFactory = @MainActor (_ key: String, _ params: [String: String]) -> ServerScreenHost

    static let nativeWaitLimit: Duration = .seconds(3)
    private var waitExpired = false

    let key: String
    private(set) var host: ServerScreenHost
    /// Bumps on every new host; the view restarts its loading task on it.
    private(set) var generation = 0
    /// The period the user picked (nil until they pick one).
    private(set) var selectedRange: Int?
    @ObservationIgnored private var previous: ServerScreenHost?
    @ObservationIgnored private let makeHost: HostFactory

    init(key: String, params: [String: String] = [:], makeHost: HostFactory? = nil) {
        self.key = key
        let factory: HostFactory = makeHost ?? { key, params in ServerScreenHost(key: key, params: params) }
        self.makeHost = factory
        self.host = factory(key, params)
    }

    /// What to draw: the current host's content, else (during a period
    /// switch) what the previous host showed.
    var renderable: (ScreenResponse, savedAt: Date?)? { host.renderable ?? previous?.renderable }

    var bannerDate: Date? {
        guard host.refreshFailed else { return nil }
        return host.snapshotDate ?? previous?.snapshotDate
    }

    /// True while server content is on screen; the legacy view skips its own loaders then.
    var isShowingServerScreen: Bool { renderable != nil }

    func nativeGate(previous: LegacyLoadGate) -> LegacyLoadGate {
        previous.updated(showing: isShowingServerScreen, state: host.state, waitExpired: waitExpired)
    }

    /// Owned by the waiting view. Leaving it cancels the timer independently of the host request.
    func waitForNativeFallback(
        sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        let waitingHost = host
        do { try await sleep(Self.nativeWaitLimit) } catch { return }
        guard !Task.isCancelled, host === waitingHost, nativeGate(previous: .waiting) == .waiting else { return }
        waitExpired = true
    }

    /// The period to mark in the control: the current response's own once it
    /// is in, else the user's pick.
    func displayedRange(_ range: ScreenRange) -> Int {
        if host.renderable != nil { return range.selected }
        return selectedRange ?? range.selected
    }

    /// Re-points the screen at another period. Cached content of that
    /// identity shows at once; otherwise the previous content stays until
    /// the new request answers.
    func selectRange(_ range: ScreenRange, value: Int) {
        guard range.options.contains(value), value != displayedRange(range) else { return }
        var params = host.params
        params[range.param] = String(value)
        if host.renderable != nil { previous = host }
        selectedRange = value
        host = makeHost(key, params)
        generation += 1
        host.start()
        if host.renderable != nil { previous = nil }
    }

    /// Runs the host's load loop (snapshot, request, refresh hint); cancelled with the view.
    func run(poll: Bool = true) async {
        await host.run(poll: poll)
        if host.renderable != nil { previous = nil }
    }

    func refresh(quiet: Bool = false) async {
        await host.refresh(quiet: quiet)
        if host.renderable != nil { previous = nil }
    }
}

/// A content screen driven by `GET /api/screens/{key}`: the header, the
/// cached banner, the hero and blocks, the period control and the caller's
/// insight slots. Without renderable server content it shows `legacy`.
///
/// The caller owns the scroll view and the page background. Attach
/// `.refreshable { await model.refresh() }` to the scroll view (hand the
/// container a model to keep a reference) and skip the legacy loaders while
/// `showsServerScreen` is true.
struct ServerScreenContainer<Legacy: View, Empty: View>: View {
    @ViewerSetting private var viewer
    @Environment(\.scenePhase) private var phase
    @Environment(\.dashboardTabSelected) private var tabSelected
    @State private var model: ServerScreenContainerModel
    @Environment(\.previousNativeGate) private var previousGate
    @State private var explanation: ScreenExplanationTarget?
    let appearance: DomainAppearance
    /// Nil when the caller provides its own native header.
    let fallbackTitle: String?
    let insight: (String) -> AnyView?
    @Binding var showsServerScreen: Bool
    let legacy: Legacy
    let empty: Empty

    init(key: String,
         params: [String: String] = [:],
         model: ServerScreenContainerModel? = nil,
         appearance: DomainAppearance,
         fallbackTitle: String?,
         showsServerScreen: Binding<Bool> = .constant(false),
         insight: @escaping (String) -> AnyView? = { _ in nil },
         @ViewBuilder legacy: () -> Legacy,
         @ViewBuilder empty: () -> Empty) {
        _model = State(initialValue: model ?? ServerScreenContainerModel(key: key, params: params))
        self.appearance = appearance
        self.fallbackTitle = fallbackTitle
        _showsServerScreen = showsServerScreen
        self.insight = insight
        self.legacy = legacy()
        self.empty = empty()
    }

    var body: some View {
        // In view only mode a host that follows the server refresh hint stops while hidden.
        let poll = !viewer || model.key == "today"
        let active = !viewer || !poll || (phase == .active && tabSelected)
        VStack(spacing: .dsSpacingLg) {
            if let (response, savedAt) = model.renderable {
                serverScreen(response, savedAt: savedAt)
            } else if model.nativeGate(previous: previousGate) == .waiting {
                if let fallbackTitle, !titleInBar {
                    DomainPageHeader(title: fallbackTitle).domainHero(appearance)
                }
                DashboardLoadingBlock()
                    .task { await model.waitForNativeFallback() }
            } else {
                legacy
            }
        }
        .toolbar {
            if titleInBar, let fallbackTitle {
                DomainBarTitle(title: model.renderable?.0.title ?? fallbackTitle)
            }
        }
        // NativeScreenLifecycle owns viewer polling. Today has its own lifecycle.
        .task(id: [model.generation, viewer ? 1 : 0, active ? 1 : 0]) {
            guard active else { return }
            await model.run(poll: poll)
        }
        .onChange(of: model.isShowingServerScreen, initial: true) { _, showing in showsServerScreen = showing }
        .sheet(item: $explanation) { ExplanationSheet(key: $0.key, date: $0.date) }
    }

    @Environment(\.focusedWorkoutID) private var focusedWorkoutID
    /// Set by pushed pages: the title sits beside the back button.
    @Environment(\.domainTitleInBar) private var titleInBar

    @ViewBuilder
    private func serverScreen(_ response: ScreenResponse, savedAt: Date?) -> some View {
        let isEmpty = response.renderableBlocks.isEmpty && !response.hasRenderableHero && response.workouts == nil && response.panels.isEmpty
        let control = response.range.map { range in
            AnyView(ScreenRangeControl(range: range, selected: model.displayedRange(range), appearance: appearance) {
                model.selectRange(range, value: $0)
            })
        }
        VStack(spacing: .dsSpacingLg) {
            let date = SleepScreenController.headerDate(response, savedAt: savedAt)
            if let fallbackTitle, !titleInBar || date != nil {
                DomainPageHeader(title: titleInBar ? nil : response.title ?? fallbackTitle, date: date)
                    .domainHero(appearance)
            }
            if let savedAt = model.bannerDate {
                SyncRefreshBanner(message: String(localized: "Showing previous data. Pull to refresh."), lastLoadedAt: savedAt) {
                    Task { await model.refresh() }
                }
            }
            if let feed = response.workouts, response.panels.isEmpty || focusedWorkoutID != nil {
                WorkoutHistoryView(feed: feed, target: focusedWorkoutID)
            }
            if isEmpty {
                if let control { control }
                empty
            }
            ScreenContentView(response: response, insight: insight,
                              onAction: { explanation = ScreenExplanationTarget($0) },
                              rangeControl: isEmpty ? nil : control)
        }
    }
}

extension ServerScreenContainer where Empty == EmptyView {
    init(key: String,
         params: [String: String] = [:],
         model: ServerScreenContainerModel? = nil,
         appearance: DomainAppearance,
         fallbackTitle: String,
         showsServerScreen: Binding<Bool> = .constant(false),
         insight: @escaping (String) -> AnyView? = { _ in nil },
         @ViewBuilder legacy: () -> Legacy) {
        self.init(key: key, params: params, model: model, appearance: appearance, fallbackTitle: fallbackTitle,
                  showsServerScreen: showsServerScreen, insight: insight, legacy: legacy, empty: { EmptyView() })
    }
}

extension EnvironmentValues {
    @Entry var domainTitleInBar = false
}

/// The segmented period switch of a screen with `range`.
struct ScreenRangeControl: View {
    let range: ScreenRange
    let selected: Int
    let appearance: DomainAppearance
    let onSelect: (Int) -> Void

    var body: some View {
        Picker("Chart range", selection: Binding(get: { selected }, set: onSelect)) {
            ForEach(range.options, id: \.self) { days in
                Text(verbatim: ScreenBlockPresentation.rangeLabel(days)).tag(days)
            }
        }
        .pickerStyle(.segmented)
        .tint(appearance.accent)
        .accessibilityIdentifier("screen-range-control")
    }
}
