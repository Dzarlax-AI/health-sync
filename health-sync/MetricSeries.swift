import SwiftUI
import Charts

nonisolated struct MetricSeries: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable { case bar, line, points, records }
    struct Point: Decodable, Equatable, Sendable, Identifiable {
        var id: String { date }
        let date: String
        let value: Double
        let text: String
    }
    let kind: Kind
    let unit, from, to, coverage: String
    let points: [Point]
    let reference: String?
    struct Band: Decodable, Equatable, Sendable {
        let low, high: Double
        let label: String
    }
    let band: Band?
    let trend: String?

    let signed: Bool?
    let lastAvailable: String?

    private enum CodingKeys: String, CodingKey {
        case kind, unit, from, to, coverage, points, reference, band, trend, signed
        case lastAvailable = "last_available"
    }

    // Swift Charts can invert a single fractional observation or hide a constant axis.
    @MainActor func explicitDomain(metric: String) -> ClosedRange<Double>? {
        let valence = metric == "mood_valence" || metric == "mood_valence_daily"
        guard kind == .points || kind == .line, let first = points.first,
              valence || points.allSatisfy({ $0.value == first.value }) else { return nil }
        var values = points.map(\.value)
        if let band { values += [band.low, band.high] }
        return DashboardChartScale.domain(for: metric, values: values, isBar: false,
                                          axis: valence ? .init(min: -1, max: 1) : nil)
    }

    @MainActor func valid(days: Int, catalog: Int) -> Bool {
        guard MetricDateWindow(from: from, to: to)?.dayCount == days,
              points.count <= days, !unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !coverage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              catalog == 7 || (kind != .records && signed != true && lastAvailable == nil)
        else { return false }
        if kind == .records && (band != nil || signed == true || trend != nil || reference != nil) {
            return false
        }
        if let lastAvailable {
            return points.isEmpty && MetricDateWindow.date(lastAvailable) != nil && lastAvailable < from &&
                band == nil && reference == nil && trend == nil
        }
        guard !points.isEmpty else { return false }
        if let band {
            guard band.low.isFinite, band.high.isFinite, signed == true || band.low >= 0, band.high > band.low,
                  !band.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        var previous = ""
        for point in points {
            guard point.date > previous, point.date >= from, point.date <= to,
                  MetricDateWindow.date(point.date) != nil, point.value.isFinite, signed == true || point.value >= 0,
                  !point.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            previous = point.date
        }
        return true
    }
}

extension MetricSeries {
    @MainActor static func waitLimit(quiet: Bool) -> Duration {
        quiet ? .seconds(ServerClient.requestTimeout) : ServerScreenContainerModel.nativeWaitLimit
    }

    /// A failed request is not an empty series. A server without this screen
    /// answers 404: there is nothing to retry.
    @MainActor static func failure(_ error: Error) -> DashboardError? {
        if case ServerError.http(404, _) = error { return nil }
        return DashboardError.make(error)
    }
}

extension ScreenResponse {
    @MainActor func retainedMetricDay(_ day: String?) -> String? {
        guard let day else { return nil }
        for case .metricSeries(_, let series) in blocks where series.points.contains(where: { $0.date == day }) {
            return day
        }
        return nil
    }

    @MainActor func matchesMetric(_ metric: String, days: Int) -> Bool {
        guard enabled, key == "metric", title?.isEmpty == false, let catalog, [6, 7].contains(catalog), params?["metric"] == metric,
              params?["days"] == String(days), range?.selected == days,
              range?.options == [7, 30, 90], !heroOnWire,
              Set(renderableBlocks.map(\.id)).count == renderableBlocks.count else { return false }
        let series = blocks.compactMap { block -> MetricSeries? in
            if case .metricSeries(_, let series) = block { return series }
            return nil
        }
        return series.count == 1 && series[0].valid(days: days, catalog: catalog) &&
            (series[0].points.last?.date ?? series[0].lastAvailable) == date
    }
}

/// The metric screen keeps only the visible page, never a second on-disk copy.
struct MetricScreenView<Legacy: View>: View {
    let metric: String
    let title: String
    let variant: String?
    @Binding var days: Int
    @ViewBuilder let legacy: (String?) -> Legacy
    @State private var response: ScreenResponse?
    @State private var fallback = false
    @State private var failure: DashboardError?
    @State private var reads = RefreshGate()
    @State private var selection: String?
    @State private var explanation: ScreenExplanationTarget?

    var body: some View {
        Group {
            if fallback {
                if metric == "night_heart_rate" || failure?.needsSettings == true {
                    ScrollView {
                        ScreenRangeControl(range: ScreenRange(param: "days", options: [7, 30, 90], selected: days),
                                           selected: days, appearance: .cardio) { days = $0; retry() }
                        if let failure {
                            DashboardErrorBlock(error: failure, minHeight: 200, retry: retry)
                        } else {
                            DashboardEmptyBlock(message: "No data in this range.", symbol: "chart.xyaxis.line", minHeight: 200)
                        }
                    }
                    .padding(.dsSpacing)
                    .readableDashboard()
                    .navigationTitle(Text(verbatim: title))
                    .refreshAfterSync(manual: { await load() }) { await load(quiet: true) }
                } else {
                    legacy(nil)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let variant { Text(verbatim: variant).font(.dsCaption) }
                        if let response, let range = response.range, range.selected == days {
                            ScreenRangeControl(range: range, selected: days, appearance: .activity) { days = $0 }
                            ForEach(response.renderableBlocks) { block in
                                if case .metricSeries(_, let series) = block {
                                    if let last = series.lastAvailable {
                                        VStack(alignment: .leading, spacing: 10) {
                                            Text("No records are available for these dates.")
                                            if let window = MetricDateWindow(from: series.from, to: series.to) {
                                                Text(verbatim: window.caption).font(.dsCaption)
                                                    .foregroundStyle(Color.dsHorizonTextSecondary)
                                            }
                                            if metric == "night_heart_rate" {
                                                Text("Last record: \(DisplayFormat.day(last))")
                                            } else {
                                                NavigationLink(destination: legacy(last)) {
                                                    VStack(alignment: .leading, spacing: 4) {
                                                        Text("Show latest records")
                                                        Text(verbatim: DisplayFormat.day(last)).font(.dsCaption)
                                                    }
                                                    Spacer()
                                                    Image(systemName: "chevron.right")
                                                }
                                                .accessibilityIdentifier("metric-latest-records")
                                            }
                                        }
                                        .padding(.dsSpacing)
                                        .horizonSurface()
                                    } else {
                                        MetricSeriesCard(series: series, title: response.title ?? title, selection: $selection, catalog: response.catalog, metric: metric)
                                    }
                                } else if metric == "resting_heart_rate", case .text(let text) = block,
                                          let nav = text.common.navigation,
                                          case .metric("night_heart_rate", nil) = nav.target {
                                    ScreenTextView(block: text, response: response)
                                    NavigationLink {
                                        ScreenRouteDestination(route: .metric(metric: "night_heart_rate", title: nav.label, monitor: nil))
                                    } label: {
                                        HStack {
                                            Text(verbatim: nav.label)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                        }
                                        .frame(minHeight: 44)
                                    }
                                } else if selection == nil {
                                    ScreenBlockView(block: block, response: response, insight: { _ in nil },
                                                    onAction: { explanation = ScreenExplanationTarget($0) })
                                }
                            }
                            if metric != "night_heart_rate", !response.blocks.contains(where: {
                                if case .metricSeries(_, let series) = $0 { return series.lastAvailable != nil }
                                return false
                            }) {
                                NavigationLink(destination: legacy(nil)) {
                                    HStack {
                                        Text("More details")
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                    }
                                    .frame(minHeight: 44)
                                }
                                .accessibilityIdentifier("metric-analysis")
                            }
                        } else {
                            DashboardLoadingBlock()
                        }
                    }
                    .padding(.dsSpacing)
                    .dsTabBarPadding()
                    .readableDashboard()
                }
                .background(Color.dsHorizonBackground)
                .navigationTitle(Text(verbatim: response?.title ?? title))
                .navigationBarTitleDisplayMode(.inline)
                .task(id: days) { await load() }
                // Only the visible branch owns polling. A pushed or fallback
                // native detail has its own period and refresh task.
                .refreshAfterSync(manual: { await load() }) { await load(quiet: true) }
                .onDisappear { reads.invalidate() }
                .sheet(item: $explanation) { ExplanationSheet(key: $0.key, date: $0.date) }
            }
        }
        .modifier(ScreenRoutesDestinationModifier())
    }

    private func load(quiet: Bool = false) async {
        guard let request = await reads.begin(automatic: quiet) else { return }
        let period = days
        let hasData = response?.range?.selected == period
        let timeout = Task { @MainActor in
            try await Task.sleep(for: MetricSeries.waitLimit(quiet: quiet))
            guard reads.current == request, days == period else { return }
            reads.invalidate()
            guard DashboardError.shouldPublish(URLError(.timedOut), quiet: quiet, hasData: hasData) else { return }
            response = nil
            failure = DashboardError.make(URLError(.timedOut))
            fallback = true
        }
        defer {
            timeout.cancel()
            reads.finish(request)
        }
        var result: ScreenResponse?
        var failed: DashboardError?
        do {
            if quiet { PostSyncFixture.automaticRead("metric") }
            result = try await ServerClient.shared.metricScreen(metric: metric, days: period)
        } catch {
            guard DashboardError.shouldPublish(error, quiet: quiet, hasData: hasData) else { return }
            failed = MetricSeries.failure(error)
        }
        guard !Task.isCancelled, request == reads.current, period == days else { return }
        selection = result?.retainedMetricDay(selection)
        response = result
        failure = failed
        fallback = result == nil
    }

    /// Leaving the fallback starts the normal load again.
    private func retry() {
        failure = nil
        fallback = false
    }
}

struct MetricSeriesCard: View {
    let series: MetricSeries
    let title: String
    @Binding var selection: String?
    let catalog: Int?
    let metric: String
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var accent: Color { .dsHorizonAccent }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let point = series.points.first(where: { $0.date == selection }) ?? series.points.last {
                HStack {
                    Text(verbatim: DisplayFormat.day(point.date)).font(.subheadline)
                    Spacer()
                    if selection != nil {
                        Button("Latest") { selection = nil }
                    }
                }
                .foregroundStyle(Color.dsHorizonTextSecondary)
                Text(verbatim: point.text)
                    .font(.system(series.kind == .records || point.text.count > 18 ? .title3 : .largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .accessibilityIdentifier("metric-series-value")
                if let reference = series.reference, selection == nil {
                    Text(verbatim: reference).font(.subheadline.weight(.medium))
                        .foregroundStyle(accent)
                }
                if series.kind != .records { plot(selected: point) }
                if let band = series.band {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(accent.opacity(0.18))
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(accent.opacity(0.55)))
                            .frame(width: 16, height: 10)
                            .accessibilityHidden(true)
                        Text(verbatim: band.label).font(.subheadline)
                    }
                }
                Text(verbatim: series.coverage).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                Divider()
                if let trend = series.trend, !trend.isEmpty, catalog == 6 || selection == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        if catalog == 7 {
                            Label("What changed", systemImage: "chart.line.uptrend.xyaxis")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(accent)
                        }
                        Text(verbatim: trend)
                            .font(.subheadline).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("metric-series-trend")
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
                if series.kind == .records {
                    ForEach(series.points.dropLast().reversed().prefix(4)) { row in
                        record(row)
                    }
                    if series.points.count > 5 {
                        DisclosureGroup("Daily values", isExpanded: $expanded) {
                            ForEach(series.points.reversed().dropFirst(5)) { row in
                                record(row)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                } else {
                    DisclosureGroup("Daily values", isExpanded: $expanded) {
                        ForEach(series.points.reversed()) { row in
                            Button {
                                select(row)
                            } label: {
                                DSAdaptiveRow {
                                    Text(verbatim: DisplayFormat.day(row.date))
                                } trailing: {
                                    Text(verbatim: row.text).monospacedDigit()
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(point == row ? .isSelected : [])
                        }
                    }
                    .frame(minHeight: 44)
                }
            }
        }
        .padding(.dsSpacing)
        .horizonSurface()
        .tint(accent)
    }

    private func record(_ row: MetricSeries.Point) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: DisplayFormat.day(row.date)).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
            Text(verbatim: row.text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func select(_ row: MetricSeries.Point) {
        selection = row == series.points.last ? nil : row.date
    }

    private struct Mark: Identifiable {
        let row: MetricSeries.Point
        let day, segment: Int
        var id: String { row.date }
    }

    @ViewBuilder private func plot(selected: MetricSeries.Point) -> some View {
        if let window = MetricDateWindow(from: series.from, to: series.to),
           let start = MetricDateWindow.date(window.from), let count = window.dayCount {
            let marks = chartMarks(start: start)
            let ticks = typeSize.isAccessibilitySize ? [0, count - 1] : [0, count / 3, 2 * count / 3, count - 1]
            Chart {
                if let band = series.band {
                    RectangleMark(yStart: .value("Low", band.low), yEnd: .value("High", band.high))
                        .foregroundStyle(accent.opacity(0.16))
                        .accessibilityHidden(true)
                }
                ForEach(marks) { mark in
                    let x = PlottableValue.value("Date", Double(mark.day))
                    let y = PlottableValue.value(title, mark.row.value)
                    if series.kind == .bar && mark.row.value != 0 {
                        RectangleMark(
                            xStart: .value("Start", Double(mark.day) - 0.36),
                            xEnd: .value("End", Double(mark.day) + 0.36),
                            yStart: .value("Zero", 0.0), yEnd: y
                        )
                            .cornerRadius(count > 30 ? 1 : 3)
                            .foregroundStyle(mark.row == selected ? accent : accent.opacity(0.48))
                    } else {
                        if series.kind == .line {
                            LineMark(x: x, y: y, series: .value("Segment", mark.segment))
                                .foregroundStyle(accent)
                        }
                        PointMark(x: x, y: y)
                            .foregroundStyle(accent)
                            .symbolSize(mark.row == selected ? 80 : 22)
                    }
                }
            }
            .chartXScale(domain: -0.5...(Double(count) - 0.5))
            .metricAxis(series: series, metric: metric)
            .metricDurationAxis(unit: series.unit)
            .chartXAxis {
                AxisMarks(values: ticks.map(Double.init)) { tick in
                    if let day = tick.as(Double.self),
                       let date = MetricDateWindow.calendar.date(byAdding: .day, value: Int(day), to: start) {
                        AxisValueLabel(anchor: day == 0 ? .topLeading : day == Double(count - 1) ? .topTrailing : .top) { Text(verbatim: DisplayFormat.day(date, style: .short)) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { position in
                        guard let frame = proxy.plotFrame, geo[frame].contains(position),
                              let x: Double = proxy.value(atX: position.x - geo[frame].minX),
                              let mark = marks.first(where: { $0.day == Int(x.rounded()) }) else { return }
                        select(mark.row)
                    }
                }
            }
            .frame(height: 174)
            .dashboardChartAccessibility(DashboardChartAccessibility(
                title: title, unit: series.unit,
                series: [.init(name: title, points: marks.map { (start.addingTimeInterval(Double($0.day) * 86400), $0.row.value) })],
                isContinuous: false))
        }
    }

    private func chartMarks(start: Date) -> [Mark] {
        var previous = -1
        var segment = 0
        return series.points.compactMap { point in
            guard let date = MetricDateWindow.date(point.date),
                  let day = MetricDateWindow.calendar.dateComponents([.day], from: start, to: date).day else { return nil }
            if day > previous + 1 { segment += 1 }
            previous = day
            return Mark(row: point, day: day, segment: segment)
        }
    }
}

private extension View {
    @ViewBuilder func metricDurationAxis(unit: String) -> some View {
        if unit == "hr" || unit == "ч" {
            chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { tick in
                    AxisGridLine()
                    if let hours = tick.as(Double.self), abs(hours) < 1_000_000 {
                        AxisValueLabel {
                            Text(Duration.seconds(hours * 3600), format: .units(allowed: [.hours, .minutes], width: .abbreviated))
                        }
                    }
                }
            }
        } else {
            self
        }
    }

    @ViewBuilder func metricAxis(series: MetricSeries, metric: String) -> some View {
        if let domain = series.explicitDomain(metric: metric) {
            chartYScale(domain: domain)
        } else {
            chartYScale(domain: .automatic(includesZero: series.kind == .bar))
        }
    }
}
