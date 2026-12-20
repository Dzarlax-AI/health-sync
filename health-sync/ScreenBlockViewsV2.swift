import SwiftUI
import Charts

// Views of the catalog v2 blocks. They look like their native counterparts
// (Today hero rings and monitor tiles, verdict card, section charts) and show
// server strings verbatim; the client formats axis labels only.

// MARK: - Shared pieces

/// The "Why?" mark of an element with an explanation action. `compact` is the
/// quiet "?" next to a caption (as `ExplanationWhyButton(compact:)`); otherwise
/// a capsule carrying the server's label.
struct ScreenWhyButton: View {
    let action: ScreenAction
    var subject: String?
    var compact = false
    let onAction: (ScreenAction) -> Void

    var body: some View {
        Button { onAction(action) } label: {
            if compact {
                Image(systemName: "questionmark.circle")
                    .font(.caption)
                    .imageScale(.small)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(8)
                    .contentShape(Rectangle())
                    .padding(-8)
            } else {
                Label { Text(verbatim: action.label) } icon: { Image(systemName: "questionmark.circle") }
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(Color.dsAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.dsSurface2))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [action.label, subject].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")))
        .accessibilityIdentifier("explanation-why-\(action.key)")
    }
}

/// A tone badge: a capsule in the tone color.
struct ScreenBadgeView: View {
    let badge: ScreenBadge

    var body: some View {
        Text(verbatim: badge.text)
            .font(.dsCaption.weight(.semibold))
            .foregroundStyle(ScreenBlockPresentation.toneTextColor(badge.tone))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(
                badge.tone == .neutral ? Color.dsHorizonSurfaceTint
                    : ScreenBlockPresentation.toneColor(badge.tone).opacity(0.16),
                in: Capsule())
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ScreenChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.dsCaption.weight(.semibold))
            .foregroundStyle(Color.dsHorizonTextSecondary)
            .accessibilityHidden(true)
    }
}

// MARK: - Ring row

/// One to three rings, as the Today hero: the gauge, then the title with an
/// inline "?" when the ring has an explanation, then the server's caption.
struct ScreenRingRowView: View {
    @Environment(\.todayPane) private var todayPane
    private var pane: TodayPane? { response.key == "today" ? todayPane : nil }
    let block: ScreenRingRowBlock
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width: CGFloat = 330

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ScreenBlockHeader(common: block.common, response: response)
            let layout = pane?.split == true || dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                ForEach(block.items, id: \.id) { item in
                    if let pane, item.navigation == nil || TodayTarget(item.navigation) != nil {
                        ringCard(item, pane: pane)
                    } else {
                        ringColumn(item)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityIdentifier("screen-ring-row")
    }

    private func ringCard(_ item: ScreenRingItem, pane: TodayPane) -> some View {
        TodayRingCard(pane: pane, choiceID: block.choice(for: item)?.selectionID, identifier: "screen-ring-\(item.id)") {
            DomainGauge(value: item.valueText, label: Text(verbatim: item.title), fraction: item.fraction,
                        appearance: ScreenBlockPresentation.ringAppearance(id: item.id),
                        size: 76, compact: true, showsCaption: false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: item.title))
                .accessibilityValue(Text(verbatim: ScreenBlockPresentation.ringAccessibilityValue(item)))
        } caption: {
            Text(verbatim: item.title).font(.dsBodySm.weight(.semibold))
            if let caption = item.caption {
                Text(verbatim: caption).font(.dsCaption)
                    .foregroundStyle(ScreenBlockPresentation.ringCaptionColor(item.tone))
            }
            if let date = ScreenBlockPresentation.asOfText(item.asOf, screenDate: response.date) {
                Text(verbatim: date).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
            }
            if let action = item.action {
                ScreenWhyButton(action: action, subject: item.title, compact: true, onAction: onAction)
            }
        }
    }

    private func ringColumn(_ item: ScreenRingItem) -> some View {
        let asOf = ScreenBlockPresentation.asOfText(item.asOf, screenDate: response.date)
        return VStack(spacing: 2) {
            ScreenTap(navigation: item.navigation) {
                DomainGauge(value: item.valueText, label: Text(verbatim: item.title), fraction: item.fraction,
                            appearance: ScreenBlockPresentation.ringAppearance(id: item.id),
                            size: DashboardLayout.ringSize(width: width), compact: true, showsCaption: false)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: item.title))
                    .accessibilityValue(Text(verbatim: ScreenBlockPresentation.ringAccessibilityValue(item)))
            }
            .accessibilityIdentifier("screen-ring-\(item.id)")
            captionLine(item)
            if !dynamicTypeSize.isAccessibilitySize, let caption = item.caption, !caption.isEmpty {
                Text(verbatim: caption)
                    .font(.caption2)
                    .foregroundStyle(ScreenBlockPresentation.ringCaptionColor(item.tone))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let asOf {
                Text(verbatim: asOf).font(.caption2).foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Title under the ring with the "?" glued to its last word. At
    /// accessibility sizes the gauge already reads the title, so only the "?" stays.
    @ViewBuilder
    private func captionLine(_ item: ScreenRingItem) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                if let action = item.action {
                    ScreenWhyButton(action: action, subject: item.title, compact: true, onAction: onAction)
                }
            } else if let action = item.action {
                Button { onAction(action) } label: {
                    Text("\(Text(verbatim: item.title).foregroundStyle(Color.dsHorizonText))\u{00A0}\(Text(Image(systemName: "questionmark.circle")).foregroundStyle(Color.dsHorizonTextSecondary))")
                        .font(.system(.caption).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "\(action.label) \(item.title)"))
                .accessibilityIdentifier("explanation-why-\(action.key)")
            } else {
                Text(verbatim: item.title)
                    .font(.system(.caption).weight(.semibold)).foregroundStyle(Color.dsHorizonText)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .trailing : .center)
    }
}

// MARK: - Line and bar charts

struct ScreenValueChartView: View {
    let block: ScreenValueChartBlock
    let response: ScreenResponse
    let isBar: Bool
    @Environment(\.trendsLayout) private var trendsLayout
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var axisLocale: Locale { ScreenBlockPresentation.axisLocale(lang: response.lang) }

    var body: some View {
        let series = ScreenBlockPresentation.uniqueSeries(block)
        let marks = ScreenBlockPresentation.valueMarks(block)
        let dates = Array(Set(marks.map(\.date))).sorted()
        let colors = Dictionary(uniqueKeysWithValues: series.indices.map { (series[$0].id, ScreenBlockPresentation.seriesColor(series, at: $0)) })
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ScreenBlockHeader(common: block.common, response: response)

            if marks.isEmpty {
                Text("No data in this range.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: block.compact ? 44 : 100)
            } else {
                chart(marks: marks, series: series, colors: colors, dates: dates)
                    .frame(height: block.compact ? 44 : (trendsLayout?.twoColumns == true && response.key == "trends" ? 220 : 160))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: ScreenBlockPresentation.valueChartAccessibilityLabel(block)))
            }

            if series.count > 1, !block.compact {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .leading),
                                         count: dynamicTypeSize >= .xxxLarge ? 1 : 2),
                          alignment: .leading, spacing: .dsSpacingSm) {
                    ForEach(series, id: \.id) { s in
                        HStack(spacing: 6) {
                            Circle().fill(colors[s.id] ?? Color.dsHorizonAccent).frame(width: 8, height: 8)
                            Text(verbatim: s.label)
                                .font(.dsCaption)
                                .foregroundStyle(Color.dsHorizonTextSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityHidden(true)
                    }
                }
            }
            if let caption = block.caption, !caption.isEmpty {
                Text(verbatim: caption)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let coverage = block.coverageText, !coverage.isEmpty {
                Text(verbatim: coverage)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chart-coverage")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(block.compact ? .dsSpacingSm : .dsSpacing)
        .horizonSurface()
    }

    @ViewBuilder
    private func chart(marks: [ScreenBlockPresentation.ValueMark], series: [ScreenValueSeries],
                       colors: [String: Color], dates: [Date]) -> some View {
        let domain = ScreenBlockPresentation.valueDomain(block, isBar: isBar)
        let firstID = series.first?.id
        let isolated = ScreenBlockPresentation.isolatedMarks(marks)
        let base = Chart {
            if let band = block.band, band.low.isFinite, band.high.isFinite, let first = dates.first, let last = dates.last {
                RectangleMark(xStart: .value("Start", first), xEnd: .value("End", last),
                              yStart: .value("Low", band.low), yEnd: .value("High", band.high))
                    .foregroundStyle(Color.dsHorizonTextSecondary.opacity(0.14))
            }
            ForEach(marks) { m in
                let color = colors[m.series] ?? Color.dsHorizonAccent
                if isBar {
                    if block.stacked {
                        BarMark(x: .value("Date", m.date, unit: .day, calendar: MetricDateWindow.calendar),
                                y: .value("Value", m.value), width: .ratio(0.8))
                            .foregroundStyle(by: .value("Series", m.series))
                    } else {
                        BarMark(x: .value("Date", m.date, unit: .day, calendar: MetricDateWindow.calendar),
                                y: .value("Value", m.value), width: .ratio(0.8))
                            .foregroundStyle(by: .value("Series", m.series))
                            .position(by: .value("Series", m.series))
                    }
                } else {
                    LineMark(x: .value("Date", m.date), y: .value("Value", m.value),
                             series: .value("Run", m.segment))
                        .foregroundStyle(color)
                        .interpolationMethod(.catmullRom)
                    if block.area, m.series == firstID {
                        AreaMark(x: .value("Date", m.date), y: .value("Value", m.value),
                                 series: .value("Run", m.segment))
                            .foregroundStyle(color.opacity(0.10))
                            .interpolationMethod(.catmullRom)
                    }
                }
            }
            ForEach(isolated) { m in
                if !isBar {
                    PointMark(x: .value("Date", m.date), y: .value("Value", m.value))
                        .foregroundStyle(colors[m.series] ?? Color.dsHorizonAccent)
                        .symbolSize(24)
                }
            }
        }
        let styled = base
            .chartForegroundStyleScale(domain: series.map(\.id), range: series.indices.map { colors[series[$0].id] ?? Color.dsHorizonAccent })
            .chartLegend(.hidden)
            .chartPlotStyle { plot in plot.clipped() }
        let scaled = Group {
            if let domain { styled.chartYScale(domain: domain) } else { styled }
        }
        let xScaled = Group {
            if !isBar, let xDomain = ScreenBlockPresentation.paddedDateDomain(dates) {
                scaled.chartXScale(domain: xDomain)
            } else { scaled }
        }
        if block.compact {
            xScaled.chartXAxis(.hidden).chartYAxis(.hidden)
        } else {
            xScaled
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.dsHorizonBorder)
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(verbatim: ScreenBlockPresentation.axisLabel(v, unit: block.unit, locale: axisLocale))
                            }
                        }
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                .chartXAxis {
                    dashboardDateAxis(ticks: DashboardChartAxis.ticks(dates, accessibilitySize: dynamicTypeSize.isAccessibilitySize,
                                                                      centered: isBar),
                                      style: dynamicTypeSize.isAccessibilitySize ? .numeric : .short,
                                      locale: axisLocale)
                }
                .dashboardYAxisUnit(ScreenBlockPresentation.unitLabel(block.unit))
                .dynamicTypeSize(...DashboardChartAxis.labelSizeLimit)
        }
    }
}

// MARK: - Text

struct ScreenTextView: View {
    let block: ScreenTextBlock
    let response: ScreenResponse

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = block.title ?? block.common.title, !title.isEmpty {
                Text(verbatim: title)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(ScreenBlockPresentation.paragraphs(block).enumerated()), id: \.offset) { _, paragraph in
                Text(verbatim: paragraph)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScreenCaptionLine(asOf: ScreenBlockPresentation.asOfText(block.common.asOf, screenDate: response.date),
                              preliminary: ScreenBlockPresentation.preliminaryText(state: block.common.state, labels: response.labels))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }
}

// MARK: - Stat

struct ScreenStatView: View {
    let block: ScreenStatBlock
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void
    var fillRow = false

    var body: some View {
        let asOf = ScreenBlockPresentation.asOfText(block.asOf ?? block.common.asOf, screenDate: response.date)
        ScreenTap(navigation: block.common.navigation) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: block.label)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let action = block.common.action {
                        ScreenWhyButton(action: action, subject: block.label, compact: true, onAction: onAction)
                    }
                    if block.common.navigation?.isNavigable == true { ScreenChevron() }
                }
                Text(verbatim: block.valueText)
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText).monospacedDigit()
                    .minimumScaleFactor(0.7)
                if let badge = block.badge { ScreenBadgeView(badge: badge) }
                if let caption = block.caption, !caption.isEmpty {
                    Text(verbatim: caption)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScreenCaptionLine(asOf: asOf, preliminary: ScreenBlockPresentation.preliminaryText(state: block.common.state, labels: response.labels))
            }
            .frame(maxWidth: .infinity, maxHeight: fillRow ? .infinity : nil, alignment: .leading)
            .padding(.dsSpacing)
            .horizonSurface(cornerRadius: 18)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Callout

/// The verdict card: badge, title, body, lines, note, with an optional
/// explanation action and a tap target.
struct ScreenCalloutView: View {
    let block: ScreenCalloutBlock
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void

    var body: some View {
        // Block-level navigation/action (the wire's common fields) back up the payload's own.
        let navigation = block.navigation ?? block.common.navigation
        let action = block.action ?? block.common.action
        let tone = block.tone ?? .neutral
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
        ScreenTap(navigation: navigation) {
            VStack(alignment: .leading, spacing: .dsSpacingSm) {
                if let badge = block.badge { ScreenBadgeView(badge: badge) }
                HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                    Text(verbatim: block.title)
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .foregroundStyle(Color.dsHorizonText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if navigation?.isNavigable == true { ScreenChevron() }
                }
                if let body = block.body, !body.isEmpty {
                    Text(verbatim: body)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(block.lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 5))
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                            .accessibilityHidden(true)
                        Text(verbatim: line)
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsHorizonText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let note = block.note, !note.isEmpty {
                    Text(verbatim: note)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ScreenCaptionLine(asOf: ScreenBlockPresentation.asOfText(block.common.asOf, screenDate: response.date),
                                  preliminary: ScreenBlockPresentation.preliminaryText(state: block.common.state, labels: response.labels))
            }
            .padding(.dsSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .horizonSurface(cornerRadius: 26)
            .overlay {
                if tone != .neutral {
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(ScreenBlockPresentation.toneColor(tone).opacity(0.5), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        if let action {
            ScreenWhyButton(action: action, subject: block.title, onAction: onAction)
        }
        }
    }
}

// MARK: - Tile grid

/// The monitor: two columns, one at accessibility sizes.
struct ScreenTileGridView: View {
    let block: ScreenTileGridBlock
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ScreenBlockHeader(common: block.common, response: response)
            let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
            VStack(spacing: .dsSpacingSm) {
                ForEach(Self.rows(block.tiles, columns: columns), id: \.first?.id) { row in
                    EqualHeightGrid(items: row, id: \.id, columns: columns) { tile in
                        ScreenTap(navigation: tile.navigation) {
                            ScreenTileView(tile: tile, response: response, onAction: onAction)
                        }
                    }
                    .equalCardHeaders(columns > 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func rows(_ tiles: [ScreenTile], columns: Int) -> [[ScreenTile]] {
        let count = max(columns, 1)
        return stride(from: 0, to: tiles.count, by: count).map { Array(tiles[$0..<min($0 + count, tiles.count)]) }
    }
}

struct ScreenTileView: View {
    let tile: ScreenTile
    let response: ScreenResponse
    let onAction: (ScreenAction) -> Void
    @Environment(\.cardHeaderHeight) private var headerHeight

    var body: some View {
        let tone = ScreenBlockPresentation.tileTone(tile.tone)
        let asOf = ScreenBlockPresentation.tileAsOfText(tile, screenDate: response.date, lang: response.lang)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                MonitorTileLabel(title: tile.title, symbol: ScreenBlockPresentation.symbol(tile.icon))
                Spacer(minLength: 0)
                if let action = tile.action {
                    ScreenWhyButton(action: action, subject: tile.title, compact: true, onAction: onAction)
                }
            }
            .background(GeometryReader { proxy in
                Color.clear.preference(key: CardHeaderHeightKey.self, value: proxy.size.height)
            })
            .frame(minHeight: headerHeight, alignment: .topLeading)

            Text(verbatim: tile.valueText)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            if let position = ScreenBlockPresentation.rangeBar(tile.range) {
                TodayMonitorRangeBar(low: position.low, high: position.high, dot: position.dot, tone: tone)
                    .frame(height: 10)
                    .accessibilityHidden(true)
            }
            if let state = tile.stateText, !state.isEmpty {
                Text(verbatim: state)
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(tone.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = ScreenBlockPresentation.tileNote(tile) {
                Text(verbatim: DisplayFormat.keepingUnits(note))
                    .font(.caption2)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let asOf {
                Text(verbatim: asOf).font(.caption2).foregroundStyle(Color.dsHorizonTextSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .horizonSurface(cornerRadius: 18)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: ScreenBlockPresentation.tileAccessibilityText(tile)))
        .accessibilityIdentifier("screen-tile-\(tile.id)")
    }
}


// MARK: - Comparison (catalog v10)

/// Period comparison: one row per metric, "now / before" values, the change,
/// a status capsule and day coverage. Every string comes from the server.
struct ScreenComparisonView<LeadingCards: View>: View {
    let block: ScreenComparisonBlock
    let response: ScreenResponse
    var trendsColumns: Int? = nil
    @ViewBuilder let leadingCards: () -> LeadingCards
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            let groups = ScreenBlockPresentation.comparisonGroups(block.rows)
            let headline = trendsColumns == nil && groups.cards.isEmpty ? ScreenBlockPresentation.steadyHeadline(response) : nil
            if headline == nil {
                ScreenBlockHeader(common: block.common, response: response)
            } else {
                ScreenCaptionLine(asOf: ScreenBlockPresentation.asOfText(block.common.asOf, screenDate: response.date),
                                  preliminary: ScreenBlockPresentation.preliminaryText(state: block.common.state, labels: response.labels))
            }
            VStack(spacing: .dsSpacingSm) {
                if let trendsColumns {
                    TrendsCards(columns: trendsColumns) {
                        leadingCards()
                        cards(groups.cards)
                    }
                } else {
                    cards(groups.cards)
                }
                if let first = groups.steady.first {
                    ScreenComparisonSteadyGroup(title: headline?.title ?? first.statusText,
                                                detail: headline?.body,
                                                subtitle: headline == nil ? nil : block.common.title,
                                                isHeadline: headline != nil, rows: groups.steady)
                }
            }
            // Which days are compared is a footnote, not a second heading.
            Text(verbatim: [block.periodText, block.note].compactMap { $0 }.joined(separator: " · "))
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("screen-comparison")
    }

    private func cards(_ rows: [ScreenComparisonRow]) -> some View {
        ForEach(rows, id: \.id) { row in
            ScreenTap(navigation: row.navigation) {
                ScreenComparisonRowView(row: row, stacked: dynamicTypeSize.isAccessibilitySize,
                                        fillRow: (trendsColumns ?? 1) > 1)
            }
        }
    }
}

/// Metrics that did not noticeably change: one line each instead of a card.
struct ScreenComparisonSteadyGroup: View {
    let title: String
    /// The headline's own explanation.
    var detail: String?
    var subtitle: String?
    /// The title is the conclusion of the whole period, not a group label.
    var isHeadline = false
    let rows: [ScreenComparisonRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(isHeadline ? .system(.title3, design: .rounded).weight(.semibold) : .dsCaption.weight(.semibold))
                    .foregroundStyle(isHeadline ? Color.dsHorizonText : Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(verbatim: detail)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, isHeadline ? 8 : 4)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                ScreenTap(navigation: row.navigation) { line(row) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface(cornerRadius: 18)
    }

    private func line(_ row: ScreenComparisonRow) -> some View {
        let baseline = [row.baselineLabel, row.baselineText].compactMap { $0 }.joined(separator: " ")
        let details = [row.baselineText == nil ? nil : baseline, ScreenBlockPresentation.visibleCoverage(row)]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 1) {
            DSAdaptiveRow {
                Text(verbatim: row.label)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                if let value = row.valueText {
                    Text(verbatim: value)
                        .font(.dsBodySm.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Color.dsHorizonText)
                }
            }
            if !details.isEmpty {
                Text(verbatim: details)
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ScreenBlockPresentation.comparisonAccessibilityText(row)))
        .accessibilityIdentifier("screen-comparison-\(row.id)")
    }
}

struct ScreenComparisonRowView: View {
    let row: ScreenComparisonRow
    let stacked: Bool
    var fillRow = false

    /// A number with its optional small caption underneath.
    private func comparisonCell(_ text: String, caption: String?, font: Font, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: text)
                .font(font)
                .foregroundStyle(color).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if let caption {
                Text(verbatim: caption)
                    .font(.caption2)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var body: some View {
        let color = ScreenBlockPresentation.comparisonColor(row)
        VStack(alignment: .leading, spacing: 6) {
            DSAdaptiveRow {
                Text(verbatim: row.label)
                    .font(.dsBody.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
            } trailing: {
                Text(verbatim: row.statusText)
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(color.opacity(0.15)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if row.valueText != nil || row.baselineText != nil || row.changeText != nil {
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                     : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                layout {
                    if let value = row.valueText {
                        comparisonCell(value, caption: row.valueLabel,
                                       font: .system(.title3, design: .rounded).weight(.semibold),
                                       color: Color.dsHorizonText)
                    }
                    if let baseline = row.baselineText {
                        comparisonCell(baseline, caption: row.baselineLabel, font: .dsBodySm,
                                       color: Color.dsHorizonTextSecondary)
                    }
                    if let change = row.changeText {
                        comparisonCell(change, caption: row.changeLabel, font: .dsBodySm.weight(.semibold), color: color)
                    }
                }
            }
            if let coverage = ScreenBlockPresentation.visibleCoverage(row) {
                Text(verbatim: coverage)
                    .font(.caption2)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: fillRow ? .infinity : nil, alignment: .leading)
        .horizonSurface(cornerRadius: 18)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: ScreenBlockPresentation.comparisonAccessibilityText(row)))
        .accessibilityIdentifier("screen-comparison-\(row.id)")
    }
}
