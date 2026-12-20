import SwiftUI

struct TrendsWeek {
    struct Mark {
        let value: Double
        let text: String
    }

    struct Row {
        let chart: ScreenValueChartBlock
        let series: ScreenValueSeries
        let bars: Bool
        let marks: [Mark?]
        let domain: ClosedRange<Double>

        var connections: [Int] {
            bars ? [] : marks.indices.dropFirst().filter { marks[$0 - 1] != nil && marks[$0] != nil }
        }

        func fraction(_ index: Int) -> CGFloat? {
            guard let mark = marks[index] else { return nil }
            return (mark.value - domain.lowerBound) / (domain.upperBound - domain.lowerBound)
        }
    }

    let dates: [Date]
    let days: [String]
    var rows: [Row] = []

    init?(end: String?, period: Int?) {
        guard period == 7, let end, let date = MetricDateWindow.date(end) else { return nil }
        dates = (-6...0).compactMap {
            MetricDateWindow.calendar.date(byAdding: .day, value: $0, to: date)
        }
        days = dates.map { MetricDateWindow.iso($0) }
        guard days.count == 7 else { return nil }
    }

    // The wire carries one text per date. Ambiguous points stay in the original chart.
    func rows(for block: ScreenBlock) -> [Row]? {
        let chart: ScreenValueChartBlock
        switch block {
        case .chartLine(let value), .chartBar(let value): chart = value
        default: return nil
        }
        guard chart.unambiguousPoints, !chart.compact, !chart.stacked, chart.band == nil,
              !chart.series.isEmpty else { return nil }
        let bars: Bool
        switch chart.unit {
        case .hours, .minutes: bars = true
        case .score, .percent: bars = false
        default: return nil
        }
        var columns = [String: [Mark?]]()
        var seen = Set<String>()
        for point in chart.points {
            guard let i = days.firstIndex(of: point.date), seen.insert(point.date).inserted else { return nil }
            if point.values.isEmpty && point.text == nil { continue }
            guard point.values.count == 1, let (id, value) = point.values.first,
                  chart.series.contains(where: { $0.id == id }), value.isFinite, value >= 0,
                  let text = point.text, !text.isEmpty else { return nil }
            columns[id, default: Array(repeating: nil, count: 7)][i] = Mark(value: value, text: text)
        }
        var result: [Row] = []
        for series in chart.series {
            guard let marks = columns[series.id] else { return nil }
            let values = marks.compactMap { $0?.value }
            guard let low = values.min(), let high = values.max() else { return nil }
            let bottom = bars ? 0 : min(chart.axis?.min ?? low, low)
            let top = max(chart.axis?.max ?? high, high)
            let domain = top > bottom ? bottom...top : (bars ? 0...1 : (bottom - 1)...(top + 1))
            guard domain.upperBound > domain.lowerBound else { return nil }
            result.append(Row(chart: chart, series: series, bars: bars, marks: marks, domain: domain))
        }
        return result
    }

    // Only the first index of a run draws the table. Empty entries consume the
    // remaining charts without moving range controls or neighbouring blocks.
    func groups(_ blocks: [ScreenBlock]) -> [Int: TrendsWeek] {
        var result: [Int: TrendsWeek] = [:]
        var start = 0
        for (index, block) in blocks.enumerated() {
            guard let rows = rows(for: block) else { start = index + 1; continue }
            result[start, default: self].rows.append(contentsOf: rows)
            if index != start { result[index] = self }
        }
        return result
    }

    static func toggle(_ index: Int, in selected: [Int]) -> [Int] {
        if selected.contains(index) { return selected.filter { $0 != index } }
        return Array(selected.suffix(1)) + [index]
    }
}

struct TrendsWeekView: View {
    let week: TrendsWeek
    let response: ScreenResponse
    @State private var selected: [Int] = []

    var body: some View {
        VStack(spacing: .dsSpacingSm) {
            HStack {
                Text(verbatim: DisplayFormat.dayRange(from: week.dates[0], to: week.dates[6]))
                    .font(.dsSubhead)
                Spacer()
                Button("Clear selection") { selected.removeAll() }
                    .disabled(selected.isEmpty)
                    .frame(minHeight: 44)
            }
            VStack(spacing: .dsSpacingSm) {
                HStack(spacing: 0) {
                    ForEach(week.days.indices, id: \.self) { i in header(i) }
                }
                ForEach(week.rows.indices, id: \.self) { index in
                    Divider()
                    series(week.rows[index])
                }
            }
            .background {
                HStack(spacing: 0) {
                    ForEach(week.days.indices, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.dsHorizonAccent.opacity(selected.contains(i) ? 0.15 : i == 6 ? 0.07 : 0))
                    }
                }
            }
        }
        .padding(.dsSpacing)
        .horizonSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trends-week")
    }

    private func header(_ i: Int) -> some View {
        let date = week.dates[i]
        let format = Date.FormatStyle(date: .omitted, time: .omitted, locale: DisplayFormat.locale,
                                      calendar: MetricDateWindow.calendar, timeZone: .gmt)
        return Button {
            selected = TrendsWeek.toggle(i, in: selected)
        } label: {
            VStack(spacing: 3) {
                Text(date, format: format.weekday(.abbreviated)).font(.dsCaption)
                Text(date, format: format.day()).font(.dsHeading)
                    .underline(i == 6)
                Image(systemName: "checkmark").opacity(selected.contains(i) ? 1 : 0)
            }
            .foregroundStyle(i == 6 || selected.contains(i) ? Color.dsHorizonAccent : Color.dsHorizonText)
            .frame(maxWidth: .infinity, minHeight: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: DisplayFormat.day(date, style: .header)))
        .accessibilityAddTraits(selected.contains(i) ? .isSelected : [])
        .accessibilityIdentifier("week-day-\(i)")
    }

    private func series(_ row: TrendsWeek.Row) -> some View {
        let plotHeight: CGFloat = 110
        let color = ScreenBlockPresentation.chartColor(token: row.series.colorToken)
        let multiple = row.chart.series.count > 1
        let title = multiple ? row.series.label : row.chart.common.title ?? row.series.label
        return VStack(alignment: .leading, spacing: 6) {
            if row.series == row.chart.series.first {
                ScreenBlockHeader(common: row.chart.common, response: response)
            }
            if multiple || row.chart.common.title == nil { Text(verbatim: title).font(.dsSubhead) }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(week.days.indices, id: \.self) { i in
                    let mark = row.marks[i]
                    VStack(spacing: 4) {
                        Text(verbatim: mark?.text ?? "—").font(.dsCaption.weight(.semibold))
                            .monospacedDigit().multilineTextAlignment(.center)
                        if let fraction = row.fraction(i) {
                            if row.bars {
                                RoundedRectangle(cornerRadius: 4).fill(color)
                                    .frame(width: 26, height: plotHeight * fraction)
                            } else {
                                Circle().fill(color).frame(width: 9, height: 9)
                                    .padding(.bottom, plotHeight * fraction)
                            }
                        } else {
                            Spacer().frame(height: plotHeight / 2)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: [title, DisplayFormat.day(week.days[i], style: .header),
                                                       mark?.text ?? String(localized: "No data")].joined(separator: ", ")))
                }
            }
            .background {
                if !row.bars {
                    GeometryReader { proxy in
                        Path { path in
                            let step = proxy.size.width / 7
                            for i in row.connections {
                                guard let a = row.fraction(i - 1), let b = row.fraction(i) else { continue }
                                let y = proxy.size.height - 4.5
                                path.move(to: CGPoint(x: (CGFloat(i) - 0.5) * step, y: y - plotHeight * a))
                                path.addLine(to: CGPoint(x: (CGFloat(i) + 0.5) * step, y: y - plotHeight * b))
                            }
                        }.stroke(color.opacity(0.65), lineWidth: 2)
                    }
                }
            }
            if row.series == row.chart.series.last {
                if let caption = row.chart.caption { Text(verbatim: caption).font(.dsCaption) }
                if let coverage = row.chart.coverageText { Text(verbatim: coverage).font(.dsCaption) }
            }
        }
        .accessibilityElement(children: .contain)
    }
}
