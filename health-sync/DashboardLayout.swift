import SwiftUI

struct DashboardLayout {
    nonisolated static let maximumWidth: CGFloat = 960
    let available: CGFloat
    let width: CGFloat
    let twoColumns: Bool

    init(viewport: CGFloat, typeSize: DynamicTypeSize) {
        available = min(1400, max(0, viewport - 2 * .dsSpacing))
        width = min(Self.maximumWidth, available)
        twoColumns = width >= 680 && !typeSize.isAccessibilitySize
    }

    var splitToday: Bool { twoColumns && available >= 1040 }
    var summaryWidth: CGFloat { splitToday ? min(420, available * 0.33) : width }
    var metricListWidth: CGFloat { min(390, available * 0.39) }

    static func ringSize(width: CGFloat) -> CGFloat {
        min(160, max(76, (width - 48) / 3))
    }

    static func isCard(_ block: ScreenBlock) -> Bool {
        switch block {
        case .stat, .insightSlot: true
        case .valueCards(let group): group.items.count == 1
        case .list(let list): list.collapsed || list.rows.count <= 3
        case .text(let text): (1...2).contains(text.paragraphs.count)
        case .callout(let callout):
            callout.lines.count <= 3 && !["today.verdict", "trends.headline", "energy.verdict"].contains(callout.common.id)
        case .ring, .ringRow, .breakdown, .chartStacked, .chartLine, .chartBar,
             .metricSeries, .tileGrid, .comparison, .unsupported: false
        }
    }

    // Only pair neighbours. Keep a short trailing card aligned with the pair above it.
    nonisolated static func frames(width: CGFloat, spacing: CGFloat, cards: [Bool],
                       height: (Int, CGFloat) -> CGFloat) -> [CGRect] {
        let column = max(0, (width - .dsSpacing) / 2)
        var result: [CGRect] = []
        var y: CGFloat = 0
        while result.count < cards.count {
            let i = result.count
            if cards[i], i + 1 < cards.count, cards[i + 1] {
                let left = height(i, column), right = height(i + 1, column)
                if left > 0, right > 0, abs(left - right) <= 80 {
                    result.append(CGRect(x: 0, y: y, width: column, height: left))
                    result.append(CGRect(x: column + .dsSpacing, y: y, width: column, height: right))
                    y += max(left, right) + spacing
                    continue
                }
            }
            let trailing = cards[i] && i >= 2 && result[i - 1].minX > 0 &&
                (i + 1 == cards.count || !cards[i + 1])
            let w = trailing && height(i, column) <= 200 ? column : width
            let h = height(i, w)
            result.append(CGRect(x: 0, y: h > 0 ? y : max(0, y - spacing), width: w, height: h))
            if h > 0 { y += h + spacing }
        }
        return result
    }
}

extension EnvironmentValues {
    @Entry var dashboardTwoColumns = false
}

struct DashboardViewport<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { viewport in
            let page = DashboardLayout(viewport: viewport.size.width, typeSize: typeSize)
            content(page.width).environment(\.dashboardTwoColumns, page.twoColumns)
        }
    }
}

nonisolated private struct CardKey: LayoutValueKey {
    static let defaultValue = false
}

extension View {
    @ViewBuilder
    func dashboardCard(_ enabled: Bool = true) -> some View {
        if enabled {
            accessibilityElement(children: .contain).layoutValue(key: CardKey.self, value: true)
        } else {
            self
        }
    }
}

struct DashboardStack<Content: View>: View {
    @Environment(\.dashboardTwoColumns) private var twoColumns
    var alignment: HorizontalAlignment = .leading
    var spacing: CGFloat = .dsSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = twoColumns
            ? AnyLayout(DashboardRows(spacing: spacing))
            : AnyLayout(VStackLayout(alignment: alignment, spacing: spacing))
        layout { content() }
    }
}

private struct DashboardRows: Layout {
    let spacing: CGFloat

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        DashboardLayout.frames(width: width, spacing: spacing, cards: subviews.map { $0[CardKey.self] }) {
            subviews[$0].sizeThatFits(.init(width: $1, height: nil)).height
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? DashboardLayout.maximumWidth, DashboardLayout.maximumWidth)
        let height = frames(width, subviews).map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: .init(width: frame.width, height: nil))
        }
    }
}

extension View {
    func readableDashboard() -> some View {
        frame(maxWidth: 700 + 2 * CGFloat.dsSpacing).frame(maxWidth: .infinity)
    }
}
