import SwiftUI

extension EnvironmentValues {
    @Entry var trendsLayout: DashboardLayout? = nil
}

struct TrendsPlacement {
    var headlines: [ScreenBlock] = []
    var main: [ScreenBlock] = []
    var stats: [ScreenStatBlock] = []
    var comparisons: [ScreenComparisonBlock] = []
    var sections: [ScreenBlock] = []
    var split = false

    init(_ blocks: [ScreenBlock], page: DashboardLayout) {
        for block in blocks {
            switch block {
            case .callout: headlines.append(block)
            case .stat(let stat): stats.append(stat)
            case .comparison(let comparison): comparisons.append(comparison)
            case .list: sections.append(block)
            default: main.append(block)
            }
        }
        split = page.splitToday && !main.isEmpty && main.count < blocks.count
    }

    // Pair adjacent history charts only. An intervening block keeps its position.
    func rows(width: CGFloat, period: Int?) -> [Range<Int>] {
        let pair = (period == 30 || period == 90) && width >= 2 * 340 + CGFloat.dsSpacing
        var rows: [Range<Int>] = []
        var i = 0
        while i < main.count {
            let start = i
            i += 1
            if pair, i < main.count, case .chartLine = main[start], case .chartLine = main[i] {
                i += 1
            }
            rows.append(start..<i)
        }
        return rows
    }
}

struct WideTrends<Panels: View>: View {
    let page: DashboardLayout
    let response: ScreenResponse
    let rangeControl: AnyView?
    let insight: (String) -> AnyView?
    let onAction: (ScreenAction) -> Void
    @ViewBuilder let panels: () -> Panels

    var body: some View {
        let placement = TrendsPlacement(response.renderableBlocks, page: page)
        let width = placement.split ? page.available - page.summaryWidth - .dsSpacing : page.width
        if placement.split {
            HStack(alignment: .top, spacing: .dsSpacing) {
                main(placement, width: width)
                VStack(alignment: .leading, spacing: .dsSpacingSm) {
                    headlines(placement)
                    figures(placement, columns: 1)
                }
                .frame(width: page.summaryWidth, alignment: .leading)
                .environment(\.dashboardTwoColumns, false)
            }
        } else {
            VStack(alignment: .leading, spacing: .dsSpacing) {
                headlines(placement)
                main(placement, width: width)
                figures(placement, columns: width >= 3 * 300 + 2 * CGFloat.dsSpacingSm ? 3 : 2)
            }
            .frame(width: width)
            .frame(maxWidth: .infinity)
        }
    }

    private func headlines(_ placement: TrendsPlacement) -> some View {
        ForEach(placement.headlines.indices, id: \.self) { i in
            block(placement.headlines[i])
                .accessibilityElement(children: .contain)
                .accessibilitySortPriority(3)
        }
    }

    private func main(_ placement: TrendsPlacement, width: CGFloat) -> some View {
        let period = response.range?.selected ?? response.params?["days"].flatMap(Int.init)
        let groups = TrendsWeek(end: response.date, period: period)?.groups(placement.main) ?? [:]
        let rows = placement.rows(width: width, period: period)
        return VStack(alignment: .leading, spacing: .dsSpacing) {
            rangeControl?.accessibilitySortPriority(2)
            VStack(alignment: .leading, spacing: .dsSpacing) {
                if let hero = response.hero { block(hero) }
                panels()
                ForEach(rows, id: \.lowerBound) { row in
                    if let week = groups[row.lowerBound] {
                        if !week.rows.isEmpty {
                            TrendsWeekView(week: week, response: response).id(week.days)
                        }
                    } else {
                        HStack(alignment: .top, spacing: .dsSpacing) {
                            ForEach(row, id: \.self) { i in
                                block(placement.main[i])
                                    .frame(width: row.count == 2 ? (width - .dsSpacing) / 2 : width,
                                           alignment: .leading)
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(1)
        }
        .frame(width: width, alignment: .leading)
    }

    private func block(_ block: ScreenBlock) -> some View {
        ScreenBlockView(block: block, response: response, insight: insight, onAction: onAction)
    }

    @ViewBuilder
    private func figures(_ placement: TrendsPlacement, columns: Int) -> some View {
        if (placement.split || placement.comparisons.isEmpty) && !placement.stats.isEmpty {
            TrendsCards(columns: columns) {
                stats(placement.stats, fillRow: columns > 1)
            }
        }
        ForEach(placement.comparisons.indices, id: \.self) { i in
            ScreenComparisonView(block: placement.comparisons[i], response: response, trendsColumns: columns) {
                if !placement.split && i == 0 { stats(placement.stats, fillRow: true) }
            }
        }
        ForEach(placement.sections.indices, id: \.self) { i in
            block(placement.sections[i])
        }
    }

    private func stats(_ stats: [ScreenStatBlock], fillRow: Bool) -> some View {
        ForEach(stats.indices, id: \.self) { i in
            ScreenStatView(block: stats[i], response: response, onAction: onAction, fillRow: fillRow)
        }
    }
}

// Each row sizes to its tallest card. A partial row shares all available width.
struct TrendsCards<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content

    var body: some View {
        Group(subviews: content) { cards in
            let starts = Array(stride(from: 0, to: cards.count, by: columns))
            ForEach(starts, id: \.self) { start in
                HStack(alignment: .top, spacing: .dsSpacingSm) {
                    ForEach(cards[start..<min(start + columns, cards.count)]) { card in
                        card.frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
