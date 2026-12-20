import SwiftUI

// Navigation of server-driven blocks (catalog v2). A block carries a
// `ScreenNavigation`; this file maps it to what the app does:
//
// - a tab screen (`sleep`, `today`, `trends`) switches the tab through the
//   `selectTab` environment action that `ContentView` installs;
// - everything else is a push of an existing native screen, as a
//   `NavigationLink(value: ScreenRoute)`. `ScreenContentView` registers the
//   one `navigationDestination` of `ScreenRoute`, so any content screen that
//   owns a `NavigationStack` can host blocks without wiring of its own.

/// A native screen a block pushes. The destinations are the existing views.
nonisolated enum ScreenRoute: Hashable, Sendable {
    case energy
    case section(String)
    case metric(metric: String, title: String?, monitor: ScreenMonitor?)
}

/// What a tap does.
nonisolated enum ScreenDestination: Equatable, Sendable {
    case tab(TabSelection)
    case push(ScreenRoute)
}

nonisolated enum ScreenNavigationMapper {
    static func tab(for key: String) -> TabSelection? {
        switch key {
        case "today": .today
        case "sleep": .sleep
        case "trends": .trends
        default: nil
        }
    }

    /// The destination of a navigation, or nil when it points nowhere known
    /// (an unknown screen, a missing required parameter, an empty metric).
    static func destination(_ navigation: ScreenNavigation) -> ScreenDestination? {
        switch navigation.target {
        case .screen(let key, let params):
            guard ScreenNavigationTargets.isValid(screen: key, params: params) else { return nil }
            if let tab = tab(for: key) { return .tab(tab) }
            switch key {
            case "energy": return .push(.energy)
            case "section":
                guard let section = params["section"], !section.isEmpty else { return nil }
                return .push(.section(section))
            default: return nil
            }
        case .metric(let key, let monitor):
            guard !key.isEmpty else { return nil }
            return .push(.metric(metric: key, title: monitor?.title ?? nonEmpty(navigation.label), monitor: monitor))
        }
    }

    /// The monitor-mode context of a metric detail, built from the navigation
    /// fields. A missing band means no band: the header still shows the range text.
    static func monitorContext(_ monitor: ScreenMonitor, fallbackTitle: String?) -> MonitorChartContext {
        var band: ClosedRange<Double>?
        if let b = monitor.band, b.low.isFinite, b.high.isFinite, b.low <= b.high { band = b.low...b.high }
        return MonitorChartContext(
            key: monitor.key,
            label: monitor.title ?? fallbackTitle ?? monitor.key,
            valueText: monitor.valueText ?? "",
            stateLabel: monitor.stateText ?? "",
            rangeText: monitor.rangeText,
            band: band,
            explanationKey: monitor.explanationKey,
            date: monitor.explanationDate,
            asOf: monitor.asOf)
    }

    private static func nonEmpty(_ s: String) -> String? { s.isEmpty ? nil : s }
}

// MARK: - Tab switching

/// Switches the root tab when installed by ContentView.
struct SelectTabAction {
    let action: @MainActor (TabSelection) -> Void
    static let noop = SelectTabAction { _ in }
    @MainActor func callAsFunction(_ tab: TabSelection) { action(tab) }
}

extension EnvironmentValues {
    @Entry var selectTab: SelectTabAction = .noop
}

// MARK: - Views

private struct ScreenRoutesRegisteredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True below a `ScreenContentView`, which already registers the
    /// `ScreenRoute` destination of its navigation stack.
    var screenRoutesRegistered: Bool {
        get { self[ScreenRoutesRegisteredKey.self] }
        set { self[ScreenRoutesRegisteredKey.self] = newValue }
    }
}

/// Registers the `ScreenRoute` destination for screens that render server
/// blocks outside `ScreenContentView`, unless an ancestor already did (a
/// duplicate registration on one stack is ignored with a warning).
struct ScreenRoutesDestinationModifier: ViewModifier {
    @Environment(\.screenRoutesRegistered) private var registered

    func body(content: Content) -> some View {
        if registered {
            content
        } else {
            content
                .navigationDestination(for: ScreenRoute.self) { ScreenRouteDestination(route: $0) }
                .environment(\.screenRoutesRegistered, true)
        }
    }
}

/// The pushed screen of a route.
struct ScreenRouteDestination: View {
    let route: ScreenRoute

    var body: some View {
        switch route {
        case .energy:
            EnergyView()
        case .section(let key):
            SectionDetailView(sectionKey: key)
        case .metric(let metric, let title, let monitor):
            MetricDetailView(metric: metric, displayName: title,
                             monitor: monitor.map { ScreenNavigationMapper.monitorContext($0, fallbackTitle: title) })
        }
    }
}

/// Makes `content` tappable when the element carries a valid navigation;
/// otherwise it is just the content. A tab navigation is a button, a push a
/// `NavigationLink(value:)`.
struct ScreenTap<Content: View>: View {
    @Environment(\.todayPane) private var pane
    let navigation: ScreenNavigation?
    @ViewBuilder let content: Content
    @Environment(\.selectTab) private var selectTab

    var body: some View {
        if let navigation, let destination = ScreenNavigationMapper.destination(navigation) {
            switch destination {
            case .tab(let tab):
                Button { selectTab(tab) } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityHint(hint(navigation))
            case .push(let route):
                Group {
                    if let pane, pane.split {
                        Button { pane.push(AnyView(ScreenRouteDestination(route: route))) } label: { content }
                    } else {
                        NavigationLink(value: route) { content }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint(hint(navigation))
            }
        } else {
            content
        }
    }

    /// The server's own label of the tap target.
    private func hint(_ navigation: ScreenNavigation) -> Text {
        navigation.label.isEmpty ? Text(verbatim: "") : Text(verbatim: navigation.label)
    }
}

extension ScreenNavigation {
    /// True when a tap would do something.
    var isNavigable: Bool { ScreenNavigationMapper.destination(self) != nil }
}
