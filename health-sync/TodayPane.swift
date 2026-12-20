import SwiftUI

enum TodayTarget: Hashable {
    case energy(Int = EnergyDataController.historyDays)
    case section(String, Int = DashboardScreenRequest.sectionDays)
    case sleep

    init?(_ navigation: ScreenNavigation?) {
        guard let navigation, case .screen(_, let params) = navigation.target else { return nil }
        let days = params["days"].flatMap(Int.init)
        switch ScreenNavigationMapper.destination(navigation) {
        case .push(.energy): self = .energy(days ?? EnergyDataController.historyDays)
        case .push(.section(let key)): self = .section(key, days ?? DashboardScreenRequest.sectionDays)
        case .tab(.sleep): self = .sleep
        default: return nil
        }
    }
}

struct TodayChoice: Equatable {
    let id: String
    let target: TodayTarget

    static let builtIn: [TodayChoice] = [
        .init(id: "energy", target: .energy()),
        .init(id: "recovery", target: .section("recovery")),
        .init(id: "sleep", target: .sleep)
    ]

    static func resolve(_ selection: String?, in choices: [TodayChoice]) -> TodayChoice? {
        if let selected = choices.first(where: { $0.id == selection }) { return selected }
        return choices.first {
            if case .section("recovery", _) = $0.target { return true }
            return $0.id == "recovery"
        } ?? choices.first
    }
}

// Retain the existing screens' models, never hidden views or their running tasks.
// TodayView's account identity bounds the lifetime of the sessions.
@MainActor
final class TodaySessions {
    private lazy var sleep = SleepContent.Session()
    private var energy: [Int: EnergyView.Session] = [:]
    private var sections: [TodayTarget: SectionDetailView.Session] = [:]

    @ViewBuilder
    func detail(_ target: TodayTarget, inline: Bool) -> some View {
        switch target {
        case .energy(let days):
            EnergyView(session: energySession(days), inline: inline)
        case .section(let key, let days):
            SectionDetailView(sectionKey: key, session: sectionSession(key, days), inline: inline)
        case .sleep:
            SleepContent(session: sleep, inline: inline)
        }
    }

    private func energySession(_ days: Int) -> EnergyView.Session {
        if let session = energy[days] { return session }
        let session = EnergyView.Session(days: days)
        energy[days] = session
        return session
    }

    private func sectionSession(_ key: String, _ days: Int) -> SectionDetailView.Session {
        let target = TodayTarget.section(key, days)
        if let session = sections[target] { return session }
        let session = SectionDetailView.Session(key, days: days)
        sections[target] = session
        return session
    }
}

struct TodayPane {
    let split: Bool
    let selected: TodayChoice?
    let choose: @MainActor (String) -> Void
    let push: @MainActor (AnyView) -> Void
    let sessions: TodaySessions

    @MainActor @ViewBuilder var inlineDetail: some View {
        if !split, let selected {
            sessions.detail(selected.target, inline: true)
                .id(selected.target)
                .environment(\.todayPane, nil)
                .environment(\.previousNativeGate, .waiting)
        }
    }
}

extension EnvironmentValues {
    @Entry var todayPane: TodayPane? = nil
}

struct TodayLink<Destination: View, Label: View>: View {
    @Environment(\.todayPane) private var pane
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let pane, pane.split {
            Button { pane.push(AnyView(destination())) } label: { label() }
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

struct TodayRingCard<Gauge: View, Caption: View>: View {
    let pane: TodayPane
    let choiceID: String?
    let identifier: String
    @ViewBuilder let gauge: () -> Gauge
    @ViewBuilder let caption: () -> Caption

    var body: some View {
        let active = choiceID != nil && choiceID == pane.selected?.id
        HStack(spacing: .dsSpacingSm) {
            if let choiceID {
                Button { pane.choose(choiceID) } label: { gauge() }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier(identifier)
            } else {
                gauge()
            }
            VStack(alignment: .leading, spacing: 3) { caption() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.dsSpacingSm)
        .horizonSurface()
        .overlay {
            if active {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(Color.dsHorizonAccent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(TapGesture().onEnded {
            if let choiceID { pane.choose(choiceID) }
        }, isEnabled: choiceID != nil)
        .accessibilityElement(children: .contain)
    }
}
