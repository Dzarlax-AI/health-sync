import SwiftUI
import Charts

/// Renders a decoded server-driven screen. The server words and computes
/// everything; this only lays blocks out. No networking or caching here.
struct ScreenContentView: View {
    let response: ScreenResponse
    /// Content for an `insight_slot` key (sleep, recovery, energy); nil draws nothing.
    let insight: (String) -> AnyView?
    let onAction: (ScreenAction) -> Void
    /// Period control placed under the hero (or first without one).
    var rangeControl: AnyView?
    var statusFirst = false
    @Environment(\.todayPane) private var pane
    @Environment(\.trendsLayout) private var trendsLayout
    @Environment(\.focusedWorkoutID) private var focusedWorkoutID

    var body: some View {
        Group {
            if response.key == "trends", let page = trendsLayout, page.twoColumns {
                WideTrends(page: page, response: response, rangeControl: rangeControl,
                           insight: insight, onAction: onAction) {
                    if !response.panels.isEmpty { panels }
                }
            } else {
                standardContent
            }
        }
        .modifier(ScreenRoutesDestinationModifier())
    }

    private var standardContent: some View {
        let combined = response.key == "today" && (response.catalog ?? 1) >= 5 &&
            response.renderableBlocks.contains(where: { $0.id == "today.verdict" }) ? insight("day_summary") : nil
        let blocks = ScreenBlockPresentation.renderedBlocks(response, statusFirst: statusFirst).filter { combined == nil || $0.id != "today.insight" }
        let detailIndex = response.key == "today" && pane?.split == false ? ScreenBlockPresentation.inlineDetailIndex(in: blocks) : nil
        let controlIndex = min(ScreenBlockPresentation.rangeControlIndex(response), blocks.count)
        let panelIndex = response.panels.isEmpty ? nil : response.panelIndex
        return DashboardStack {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                if index == panelIndex { panels }
                if index == controlIndex, let rangeControl { rangeControl }
                if index == 0, let ring = response.sleepDurationRing, let panel = response.sleepHeaderPanel {
                    SleepHeader(ring: response.sleepQualityRing ?? ring, panel: panel, labels: response.labels)
                } else if panelIndex != nil, response.panelReplaces(block) {
                    EmptyView()
                } else if block.id == "today.verdict", let combined {
                    combined
                } else if index == 0, response.catalog == 9, response.key == "section",
                          case .ring(let ring) = block, ring.fraction == nil,
                          ring.common.action == nil, ring.common.navigation == nil {
                    VStack(alignment: .leading, spacing: .dsSpacingXs) {
                        ScreenBlockHeader(common: ring.common, response: response)
                        DSAdaptiveRow {
                            Text(verbatim: ring.caption).font(.dsBodySm)
                        } trailing: {
                            Text(verbatim: ring.valueText).font(.dsHeading.bold()).monospacedDigit()
                                .foregroundStyle(DomainAppearance(key: response.params?["section"] ?? "").accent)
                        }
                    }
                    .padding(.dsSpacing)
                    .horizonSurface()
                    .accessibilityIdentifier("section-reading")
                } else if index == 0, let explanation = response.explanation, case .ring(let ring) = block {
                    ScoreDetailScreen(response: response, ring: ring, explanation: explanation)
                } else {
                    ScreenBlockView(block: block, response: response, insight: insight, onAction: onAction)
                        .dashboardCard(block.id != response.hero?.id && DashboardLayout.isCard(block))
                }
                if index == detailIndex { pane?.inlineDetail }
            }
            if panelIndex == blocks.count { panels }
            if controlIndex >= blocks.count, let rangeControl { rangeControl }
        }
    }

    @ViewBuilder
    private var panels: some View {
        ScreenPanels(response: response)
        if let feed = response.workouts, focusedWorkoutID == nil {
            WorkoutHistoryView(feed: feed, target: nil)
        }
    }
}

/// One block. `.unsupported` yields nothing.
struct ScreenBlockView: View {
    @State private var metricDay: String?
    let block: ScreenBlock
    let response: ScreenResponse
    let insight: (String) -> AnyView?
    let onAction: (ScreenAction) -> Void

    var body: some View {
        switch block {
        case .ring(let b): ScreenRingView(block: b, response: response, onAction: onAction)
        case .valueCards(let b): ScreenValueCardsView(block: b, response: response, onAction: onAction)
        case .breakdown(let b): ScreenBreakdownView(block: b, response: response)
        case .chartStacked(let b): ScreenChartStackedView(block: b, response: response)
        case .list(let b): ScreenListView(block: b, response: response, onAction: onAction)
        case .insightSlot(let b):
            if let view = insight(b.slot) { view }
        case .ringRow(let b): ScreenRingRowView(block: b, response: response, onAction: onAction)
        case .chartLine(let b): ScreenValueChartView(block: b, response: response, isBar: false)
        case .chartBar(let b): ScreenValueChartView(block: b, response: response, isBar: true)
        case .metricSeries(_, let series): MetricSeriesCard(series: series, title: response.title ?? "", selection: $metricDay, catalog: response.catalog, metric: response.params?["metric"] ?? "")
        case .text(let b): ScreenTextView(block: b, response: response)
        case .stat(let b): ScreenStatView(block: b, response: response, onAction: onAction)
        case .callout(let b): ScreenCalloutView(block: b, response: response, onAction: onAction)
        case .tileGrid(let b): ScreenTileGridView(block: b, response: response, onAction: onAction)
        case .comparison(let b): ScreenComparisonView(block: b, response: response) { EmptyView() }
        case .unsupported:
            EmptyView()
        }
    }
}

// MARK: - Shared chrome

/// Optional block title, `as_of` date and preliminary caption.
struct ScreenBlockHeader: View {
    let common: ScreenBlockCommon
    let response: ScreenResponse

    var body: some View {
        let asOf = ScreenBlockPresentation.asOfText(common.asOf, screenDate: response.date)
        let prelim = ScreenBlockPresentation.preliminaryText(state: common.state, labels: response.labels)
        if common.title != nil || asOf != nil || prelim != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let title = common.title {
                    Text(verbatim: title)
                        .font(.dsBody.weight(.semibold))
                        .foregroundStyle(Color.dsHorizonText)
                        .accessibilityAddTraits(.isHeader)
                }
                ScreenCaptionLine(asOf: asOf, preliminary: prelim)
            }
        }
    }
}

struct ScreenCaptionLine: View {
    let asOf: String?
    let preliminary: String?

    var body: some View {
        if asOf != nil || preliminary != nil {
            HStack(spacing: .dsSpacingSm) {
                if let asOf {
                    Text(verbatim: asOf)
                }
                if let preliminary {
                    Text(verbatim: preliminary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.dsHorizonSurfaceTint, in: Capsule())
                }
            }
            .font(.dsCaption)
            .foregroundStyle(Color.dsHorizonTextSecondary)
        }
    }
}

// MARK: - Ring

struct ScreenRingView: View {
    let block: ScreenRingBlock
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void

    var body: some View {
        VStack(spacing: .dsSpacing) {
            ScreenBlockHeader(common: block.common, response: response)
                .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                Circle().stroke(Color.dsHorizonGaugeTrack, lineWidth: 14)
                if let fraction = block.fraction {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(ScreenBlockPresentation.toneColor(block.tone),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Text(verbatim: block.valueText)
                    .font(.dsHeading.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 28)
            }
            .frame(width: 180, height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: block.accessibilityLabel ?? "\(block.valueText), \(block.caption)"))

            Text(verbatim: block.caption)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(block.accessibilityLabel != nil)

            if let action = block.common.action {
                Button { onAction(action) } label: {
                    Text(verbatim: action.label)
                        .font(.dsBodySm.weight(.medium))
                        .padding(.horizontal, .dsSpacing)
                        .padding(.vertical, .dsSpacingSm)
                }
                .buttonStyle(.bordered)
                .tint(Color.dsHorizonAccent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.dsSpacing)
        .horizonSurface()
    }
}

// MARK: - Value cards

struct ScreenValueCardsView: View {
    let block: ScreenValueCardsBlock
    let response: ScreenResponse
    var onAction: (ScreenAction) -> Void = { _ in }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ScreenBlockHeader(common: block.common, response: response)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: .dsSpacingSm)) : AnyLayout(HStackLayout(spacing: .dsSpacingSm))
            layout {
                ForEach(Array(block.items.enumerated()), id: \.offset) { _, item in
                    card(item)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ item: ScreenValueCard) -> some View {
        let asOf = ScreenBlockPresentation.asOfText(item.asOf, screenDate: response.date)
        let prelim = ScreenBlockPresentation.preliminaryText(state: item.state, labels: response.labels)
        return ScreenTap(navigation: item.navigation) {
          VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let symbol = ScreenBlockPresentation.cardSymbol(icon: item.icon, trend: item.trend) {
                    Image(systemName: symbol)
                        .foregroundStyle(Color.dsHorizonAccent)
                        .accessibilityHidden(true)
                }
                // Wraps at word boundaries only: the title shrinks a little
                // before a long word would be cut, and keeps the full width
                // (the "?" sits on the value line).
                Text(verbatim: item.title)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: item.valueText)
                    .font(.dsSubhead)
                    .foregroundStyle(ScreenBlockPresentation.valueColor(item.tone) ?? Color.dsHorizonText)
                    .minimumScaleFactor(0.7)
                if let action = item.action {
                    Spacer(minLength: 0)
                    ScreenWhyButton(action: action, subject: item.title, compact: true, onAction: onAction)
                }
            }
            if let subtitle = item.subtitle {
                Text(verbatim: subtitle)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScreenCaptionLine(asOf: asOf, preliminary: prelim)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .padding(.dsSpacing)
          .horizonSurface()
          .contentShape(Rectangle())
        }
        .accessibilityElement(children: item.action == nil ? .combine : .contain)
    }
}

// MARK: - Breakdown

struct ScreenBreakdownView: View {
    let block: ScreenBreakdownBlock
    let response: ScreenResponse
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            ScreenBlockHeader(common: block.common, response: response)

            if !block.segments.isEmpty {
                bar
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .leading),
                                         count: dynamicTypeSize >= .xxxLarge ? 1 : 2),
                          alignment: .leading, spacing: .dsSpacingSm) {
                    ForEach(Array(block.segments.enumerated()), id: \.offset) { _, s in
                        legendRow(s)
                    }
                }
            }
            if let note = block.note {
                Text(verbatim: note)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private var bar: some View {
        let fractions = ScreenBlockPresentation.fractions(block.segments)
        return GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(Array(block.segments.enumerated()), id: \.offset) { i, s in
                    Rectangle()
                        .fill(ScreenBlockPresentation.stageColor(s.kind))
                        .frame(width: geo.size.width * fractions[i])
                }
            }
            .frame(width: geo.size.width, height: 24, alignment: .leading)
            .background(Color.dsHorizonSurfaceTint)
            .clipShape(Capsule())
        }
        .frame(height: 24)
        .accessibilityHidden(true)
    }

    private func legendRow(_ s: ScreenSegment) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(ScreenBlockPresentation.stageColor(s.kind)).frame(width: 6, height: 6)
                Text(verbatim: s.label).font(.dsCaption).fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: s.valueText)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .foregroundStyle(Color.dsHorizonText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Stacked chart

struct ScreenChartStackedView: View {
    let block: ScreenChartStackedBlock
    let response: ScreenResponse
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let series = ScreenBlockPresentation.uniqueSeries(block)
        let marks = ScreenBlockPresentation.chartMarks(block)
        let dates = Array(Set(marks.map(\.date))).sorted()
        VStack(alignment: .leading, spacing: .dsSpacing) {
            ScreenBlockHeader(common: block.common, response: response)

            Chart(marks) { m in
                BarMark(
                    x: .value("Date", m.date, unit: .day, calendar: MetricDateWindow.calendar),
                    y: .value("Value", m.value),
                    width: .ratio(0.8)
                )
                .foregroundStyle(by: .value("Stage", m.stage))
            }
            .chartForegroundStyleScale(domain: series.map(\.stage),
                                       range: series.map { ScreenBlockPresentation.stageColor($0.kind) })
            .chartLegend(.hidden)
            .chartXAxis {
                dashboardDateAxis(ticks: DashboardChartAxis.ticks(dates,
                                                                  accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                                                                  centered: true),
                                  locale: ScreenBlockPresentation.axisLocale(lang: response.lang))
            }
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Color.dsHorizonBorder)
                    AxisValueLabel().foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
            .dashboardYAxisUnit(ScreenBlockPresentation.unitLabel(block.unit))
            .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
            .frame(height: 220)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ScreenBlockPresentation.chartAccessibilityLabel(block)))

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .leading),
                                     count: dynamicTypeSize >= .xxxLarge ? 1 : 2),
                      alignment: .leading, spacing: .dsSpacingSm) {
                ForEach(series, id: \.stage) { s in
                    HStack(spacing: 6) {
                        Circle().fill(ScreenBlockPresentation.stageColor(s.kind)).frame(width: 8, height: 8)
                        Text(verbatim: s.label)
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityHidden(true)
                }
            }

            if let caption = block.caption {
                Text(verbatim: caption)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }
}

// MARK: - List

struct ScreenListView: View {
    let block: ScreenListBlock
    let response: ScreenResponse
    var onAction: (ScreenAction) -> Void = { _ in }
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            if let title = ScreenBlockPresentation.listDisclosureTitle(block) {
                DisclosureGroup(isExpanded: $isExpanded) {
                    rows
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        ScreenCaptionLine(
                            asOf: ScreenBlockPresentation.asOfText(block.common.asOf, screenDate: response.date),
                            preliminary: ScreenBlockPresentation.preliminaryText(state: block.common.state, labels: response.labels))
                    }
                }
                .tint(Color.dsHorizonTextSecondary)
            } else {
                ScreenBlockHeader(common: block.common, response: response)
                rows
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }

    private var rows: some View {
        ForEach(Array(block.rows.enumerated()), id: \.offset) { _, row in
            rowView(row)
        }
    }

    private func rowView(_ row: ScreenListRow) -> some View {
        let asOf = ScreenBlockPresentation.asOfText(row.asOf, screenDate: response.date)
        return ScreenTap(navigation: row.navigation) {
          HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
            if let symbol = ScreenBlockPresentation.symbol(row.icon) {
                Image(systemName: symbol)
                    .foregroundStyle(Color.dsHorizonAccent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.title)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = row.subtitle {
                    Text(verbatim: subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScreenCaptionLine(asOf: asOf, preliminary: nil)
            }
            Spacer(minLength: .dsSpacingSm)
            if let value = row.valueText {
                Text(verbatim: value)
                    .font(.dsBodySm.weight(.medium))
                    .foregroundStyle(ScreenBlockPresentation.valueColor(row.tone) ?? Color.dsHorizonText)
                    .multilineTextAlignment(.trailing)
            }
            if let action = row.action {
                ScreenWhyButton(action: action, subject: row.title, compact: true, onAction: onAction)
            }
            if row.navigation?.isNavigable == true {
                Image(systemName: "chevron.right")
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityHidden(true)
            }
          }
          .contentShape(Rectangle())
        }
        .accessibilityElement(children: row.action == nil ? .combine : .contain)
    }
}
