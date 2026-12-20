import SwiftUI

@MainActor extension ScreenResponse {
    /// Keep the original action unless the matching duration panel can present
    /// the same night's explanation directly.
    var sleepDurationRing: ScreenRingBlock? {
        guard key == "sleep", case .ring(let ring) = hero,
              let panel = panels.first(where: { $0.key == "sleep_duration" }),
              ring.common.navigation == nil, ring.common.asOf == panel.date,
              ring.common.action.map({ $0.key == panel.key && $0.date == panel.date }) ?? true,
              // The panel can only show the hero's value as a ring (fraction) or
              // through its own value; otherwise keep the hero rendered.
              ring.fraction != nil || panel.value?.text.isEmpty == false else { return nil }
        return ring
    }

    /// The Sleep header shows the same number as the Today ring: the quality
    /// of the hero's night. Nil when the server sent no score for that night,
    /// or when the duration could not be shown in its own card instead.
    var sleepQualityRing: ScreenRingBlock? {
        guard let duration = sleepDurationRing,
              panels.contains(where: { $0.key == "sleep_duration" && $0.value?.text.isEmpty == false }),
              let panel = panels.first(where: { $0.key == "sleep_score" }), panel.date == duration.common.asOf,
              let text = panel.value?.text, let score = Int(text), (0...100).contains(score) else { return nil }
        return ScreenRingBlock(common: duration.common, valueText: text, caption: panel.title,
                               fraction: Double(score) / 100, tone: duration.tone, accessibilityLabel: nil)
    }

    /// The panel shown as the page header: the quality, else the duration.
    var sleepHeaderPanel: ExplanationResponse? {
        guard sleepDurationRing != nil else { return nil }
        let key = sleepQualityRing == nil ? "sleep_duration" : "sleep_score"
        return panels.first { $0.key == key }
    }

    /// Panels drawn as cards: all but the one already in the header.
    var cardPanels: [ExplanationResponse] {
        let header = sleepHeaderPanel?.key
        return panels.filter { $0.key != header }
    }

    var sectionReading: ScreenRingBlock? {
        guard key == "section", case .ring(let ring) = hero, !panels.isEmpty,
              ring.common.navigation == nil, ring.common.action == nil,
              ring.fraction == nil else { return nil }
        return ring
    }

    var panelIndex: Int {
        if key == "energy" {
            let ordered = ScreenBlockPresentation.renderedBlocks(self)
            if let i = ordered.firstIndex(where: { $0.id == "energy.load" }) { return i }
        }
        return hasRenderableHero ? 1 : 0
    }

    /// A panel keeps the "preliminary" state of the ring or tile it replaces.
    func panelState(_ key: String?) -> ScreenState {
        if key == "sleep_duration" { return .ready }
        if let ring = sectionReading { return ring.common.state }
        guard let block = renderableBlocks.first(where: { $0.id == "energy.load" }), panelReplaces(block),
              case .valueCards(let group) = block else { return .ready }
        let icon: ScreenIcon = key == "strain" ? .activity : .waveform
        let item = group.items.first { $0.icon == icon }
        return group.common.state == .ready ? item?.state ?? .ready : group.common.state
    }

    func panelReplaces(_ block: ScreenBlock) -> Bool {
        if block.id == sleepDurationRing?.common.id || block.id == sectionReading?.common.id { return true }
        guard key == "energy", block.id == "energy.load", case .valueCards(let group) = block,
              group.common.navigation == nil, group.common.action == nil, !panels.isEmpty,
              !group.items.isEmpty,
              // One panel cannot stand for two tiles of the same kind.
              Set(group.items.map(\.icon)).count == group.items.count else { return false }
        // The paired v9 panels replace the two legacy index tiles only when
        // both are available. Preserve linked or richer versions of those tiles.
        return group.items.allSatisfy { item in
            guard item.action == nil, item.navigation == nil, item.subtitle == nil,
                  item.icon == .activity || item.icon == .waveform else { return false }
            let id = item.icon == .activity ? "strain" : "stress"
            return panels.contains { $0.key == id && $0.date == group.common.asOf && $0.value?.text.isEmpty == false }
        }
    }
}

struct ScreenPanels: View {
    let response: ScreenResponse

    var body: some View {
        if response.sleepQualityRing != nil, let panel = response.sleepHeaderPanel,
           let block = panel.partsBlock, let title = block.title {
            PanelParts(key: "sleep_score", title: title, block: block, date: panel.date)
                .padding(.dsSpacing)
                .horizonSurface()
                .dashboardCard()
        }
        ForEach(response.cardPanels, id: \.key) { panel in
            PanelCard(panel: panel, ring: panel.key == "sleep_duration" ? nil : response.sectionReading,
                      state: response.panelState(panel.key), labels: response.labels)
                .dashboardCard()
        }
    }
}

private extension ExplanationResponse {
    /// What the score is made of, when the server names it.
    var partsBlock: ExplanationBlock? {
        blocks.first { $0.kind == .contributions && !$0.isTechnical && !$0.items.isEmpty && $0.title?.isEmpty == false }
    }
}

/// What a score is made of is a detail: one tap away.
private struct PanelParts: View {
    let key: String
    let title: String
    let block: ExplanationBlock
    let date: String?
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            PanelBlock(block: block, title: nil, date: date).padding(.top, .dsSpacingSm)
        } label: {
            Text(verbatim: title).font(.dsBodySm.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityIdentifier("panel-parts-" + key)
        }
        .tint(Color.dsHorizonTextSecondary)
    }
}

private struct PanelBlock: View {
    let block: ExplanationBlock
    let title: String?
    let date: String?

    var body: some View {
        ExplanationBlocksView(blocks: [
            ExplanationBlock(kind: block.kind, title: title, tone: block.tone,
                             scale: block.scale, items: Array(block.items.prefix(3)), subtitle: block.subtitle)
        ])
        .environment(\.explanationDate, date)
    }
}

private struct PanelCard: View {
    let panel: ExplanationResponse
    let ring: ScreenRingBlock?
    let state: ScreenState
    let labels: ScreenLabels?

    private var heading: String {
        switch panel.key {
        case "sleep_duration": String(localized: "Sleep duration")
        case "sleep_score": String(localized: "Sleep quality")
        default: panel.title
        }
    }

    private var style: (symbol: String, color: Color) {
        switch panel.key {
        case "sleep_duration": ("moon.stars.fill", .dsHorizonSleepStart)
        case "sleep_need": ("bed.double.fill", .dsHorizonSleepStart)
        case "sleep_score": ("moon.zzz.fill", .dsHorizonSleepStart)
        case "cardio": ("heart.fill", .dsHorizonCardioStart)
        case "stress": ("waveform.path.ecg", .dsHorizonCardioStart)
        case "strain": ("bolt.fill", .dsHorizonEnergyStart)
        default: ("figure.walk", .dsHorizonActivityStart)
        }
    }

    private var dateLine: some View {
        let preliminary = ScreenBlockPresentation.preliminaryText(state: state, labels: labels)
        return ScreenCaptionLine(asOf: panel.date.map { DisplayFormat.day($0) }, preliminary: preliminary)
    }

    @ViewBuilder private var summary: some View {
        if let text = panel.blocks.first?.text {
            Text(verbatim: text).font(.dsBodySm).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("panel-summary-" + (panel.key ?? ""))
        }
    }

    private var repeatsFirstFact: Bool {
        guard panel.key == "cardio", let ring,
              let item = panel.blocks.first(where: { $0.kind == .facts && !$0.isTechnical })?.items.first else { return false }
        // Cardio facts already include the measurement date and any personal
        // range. Keep that localized detail verbatim instead of parsing it.
        return ring.caption == item.label && ring.valueText == item.text && item.detail?.isEmpty == false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            DSAdaptiveRow(spacing: .dsSpacingSm) {
                Label {
                    Text(verbatim: heading)
                        .font(.system(.headline, design: .rounded)).accessibilityAddTraits(.isHeader)
                } icon: {
                    Image(systemName: style.symbol).foregroundStyle(style.color)
                }
            } trailing: {
                ExplanationWhyButton(key: panel.key ?? "", date: panel.date, subject: heading, embedded: panel)
                    .fixedSize()
            }
            Group {
                if let ring, !repeatsFirstFact {
                    DSAdaptiveRow {
                        Text(verbatim: ring.caption).font(.dsBodySm.weight(.medium))
                    } trailing: {
                        Text(verbatim: ring.valueText).font(.system(.title2, design: .rounded).bold())
                            .foregroundStyle(style.color).monospacedDigit()
                    }
                    if let date = ring.common.asOf, date != panel.date {
                        ScreenCaptionLine(asOf: DisplayFormat.day(date), preliminary: nil)
                    }
                }
                DSAdaptiveRow(spacing: .dsSpacingSm) {
                    if let value = panel.value?.text, !value.isEmpty, !heading.contains(value),
                       ring?.valueText != value || ring?.common.asOf != panel.date {
                        Text(verbatim: panel.key == "sleep_score" ? value + " " + String(localized: "of 100") : value)
                            .font(.system(.title2, design: .rounded).bold())
                            .foregroundStyle(style.color).monospacedDigit()
                    }
                } trailing: {
                    dateLine
                }
                summary
            }
            if panel.key == "activity",
               let context = panel.blocks.first(where: { $0.kind == .text && !$0.isTechnical })?.text {
                Text(verbatim: context).font(.dsBodySm).foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if panel.key != "sleep_duration", let block = panel.blocks.first(where: { !$0.isTechnical && !$0.items.isEmpty &&
                ($0.kind == .facts || $0.kind == .changes || $0.kind == .contributions) }) {
                Divider()
                if block.kind == .contributions, let title = block.title, !title.isEmpty {
                    PanelParts(key: panel.key ?? "", title: title, block: block, date: panel.date)
                } else {
                    PanelBlock(block: block, title: block.title, date: panel.date)
                }
            }
        }
        .foregroundStyle(Color.dsHorizonText)
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface()
    }
}
