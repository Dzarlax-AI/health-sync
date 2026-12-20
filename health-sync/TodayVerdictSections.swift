import SwiftUI

// Today v2 (insights v2, semantic plan §12): verdict of the day, findings
// ("what to look at") and the health monitor. Everything shown here comes
// from `/api/today-insights` as the server sent it; the client only lays it
// out. The rings stay in `TodayHeroBlock`.

// MARK: - Verdict

struct TodayVerdictCard: View {
    let verdict: TodayVerdict
    var evening: TodayEvening?
    var summary: DaySummary?
    var partialEvidence = false
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            if let update = verdict.updateLabel {
                Label(update, systemImage: "arrow.triangle.2.circlepath")
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.dsHorizonSurfaceTint, in: Capsule())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today-verdict-update")
            }
            if summary?.ai == true {
                InsightHeading(partialEvidence: partialEvidence)
            }
            if summary == nil, let assessed = verdict.assessedLabel {
                Text(assessed)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityIdentifier("today-verdict-assessed")
            }
            if verdict.isReady || verdict.isPreliminary {
                readyContent
            } else if verdict.isNight {
                nightContent
            } else {
                statusContent
            }
            if let evening, !evening.text.isEmpty {
                Divider().overlay(Color.dsHorizonBorder)
                Label(evening.text, systemImage: "moon.zzz")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("today-evening-line")
            }
            if stale {
                Label("Showing previous data. Pull to refresh.", systemImage: "clock.arrow.circlepath")
                    .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface(cornerRadius: 26)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today-verdict")
    }

    @ViewBuilder
    private var readyContent: some View {
        if verdict.isPreliminary, let badge = verdict.badge {
            Text(badge)
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.dsHorizonSurfaceTint, in: Capsule())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today-verdict-badge")
        }
        let title = summary?.presentation.title ?? verdict.title
        if !title.isEmpty {
            Text(title)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        if let summary {
            DaySummaryBody(story: summary, assessed: verdict.assessedLabel).id(summary.text)
        } else if let reason = verdict.reason {
            Text(reason)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let action = verdict.action, !action.text.isEmpty {
            Label(action.text, systemImage: "arrow.forward.circle.fill")
                .font(.dsBodySm.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .labelStyle(TodayVerdictActionLabelStyle())
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today-verdict-action")
        }
    }

    /// Night: the server title (it carries its own emoji) and one calm line.
    @ViewBuilder
    private var nightContent: some View {
        if !verdict.title.isEmpty {
            Text(verdict.title)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("today-verdict-status-night")
        }
        if let reason = verdict.reason {
            Text(reason)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Not ready yet: a calm status, never an error. The server's title wins;
    /// the local text only covers a server that sent none.
    @ViewBuilder
    private var statusContent: some View {
        HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
            Image(systemName: statusIcon)
                .font(.dsBody.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
            Group {
                if verdict.title.isEmpty {
                    Text(Self.fallbackTitle(verdict.state))
                } else {
                    Text(verdict.title)
                }
            }
            .font(.system(.headline, design: .rounded))
            .foregroundStyle(Color.dsHorizonText)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("today-verdict-status-\(verdict.state)")
        if let reason = verdict.reason {
            Text(reason)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let action = verdict.action, !action.text.isEmpty {
            Text(action.text)
                .font(.dsBodySm.weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var statusIcon: String {
        switch verdict.state {
        case "waiting_sleep": return "moon.zzz"
        case "stale_watch": return "applewatch.slash"
        case "no_measurements": return "waveform.path"
        case "updating": return "arrow.triangle.2.circlepath"
        default: return "hourglass"
        }
    }

    /// Literal keys so each one is localized.
    static func fallbackTitle(_ state: String) -> LocalizedStringKey {
        switch state {
        case "waiting_sleep": return "Waiting for last night’s sleep data"
        case "stale_watch": return "No recent resting heart rate or HRV data"
        case "no_measurements": return "No measurements yet today"
        case "updating": return "Today’s assessment is updating"
        default: return "Today’s assessment is not ready yet"
        }
    }
}

private struct TodayVerdictActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(Color.dsAccent).accessibilityHidden(true)
            configuration.title
        }
    }
}

// MARK: - What to look at

/// Shown only when the server has something to say: at most two signals or
/// one positive trend, plus chronic items compressed to a line.
struct TodayFindingsBlock: View {
    let findings: [TodayFinding]
    let lines: [TodayFinding]
    let date: String
    @Binding var selection: TabSelection

    var body: some View {
        if !findings.isEmpty || !lines.isEmpty {
            DashboardStack(spacing: .dsSpacingSm) {
                Text("What to look at")
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsHorizonText)
                    .accessibilityAddTraits(.isHeader)
                ForEach(findings) { finding in
                    TodayFindingLink(finding: finding, date: date, compact: false, selection: $selection)
                        .dashboardCard()
                }
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            TodayFindingLink(finding: line, date: date, compact: true, selection: $selection)
                        }
                    }
                    .padding(.horizontal, .dsSpacing)
                    .padding(.vertical, .dsSpacingXs)
                    .horizonSurface(cornerRadius: 18)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("today-findings")
        }
    }
}

private struct TodayFindingLink: View {
    let finding: TodayFinding
    let date: String
    let compact: Bool
    @Binding var selection: TabSelection
    @State private var showsExplanation = false

    private var destination: InsightDestination { finding.resolvedDestination }
    private var isNavigable: Bool { destination != .none || finding.explanationKey != nil }

    var body: some View {
        Group {
            switch destination {
            case .sleep:
                Button { selection = .sleep } label: { content }.buttonStyle(.plain)
            case .energy:
                NavigationLink { EnergyView() } label: { content }.buttonStyle(.plain)
            case .section(let key):
                NavigationLink { SectionDetailView(sectionKey: key) } label: { content }.buttonStyle(.plain)
            case .none:
                if let key = finding.explanationKey {
                    Button { showsExplanation = true } label: { content }
                        .buttonStyle(.plain)
                        .sheet(isPresented: $showsExplanation) { ExplanationSheet(key: key, date: date) }
                } else {
                    content
                }
            }
        }
        .accessibilityIdentifier("today-finding-\(finding.key)")
    }

    @ViewBuilder
    private var content: some View {
        if compact { line } else { card }
    }

    private var card: some View {
        HStack(alignment: .top, spacing: .dsSpacingSm) {
            Image(systemName: icon)
                .font(.dsBodySm.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                Text(finding.text)
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = finding.detail {
                    Text(detail)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            chevron
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .horizonSurface(cornerRadius: 18)
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
            Text(finding.text)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            chevron
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var chevron: some View {
        if isNavigable {
            Image(systemName: "chevron.right")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
        }
    }

    private var icon: String {
        if finding.safety { return "cross.case" }
        switch finding.kind {
        case "trend_positive": return "chart.line.uptrend.xyaxis"
        case "multiday": return "calendar"
        case "combined": return "square.stack.3d.up"
        default: return "waveform.path.ecg"
        }
    }
}

// MARK: - Health monitor

/// Always on screen: an ordinary day is carried by the monitor.
struct TodayMonitorBlock: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let tiles: [TodayMonitorTile]
    let date: String
    @Binding var selection: TabSelection

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text("Health monitor")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityAddTraits(.isHeader)
            if tiles.isEmpty {
                Text("Today’s measurements will appear here as they arrive.")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(.dsSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .horizonSurface(cornerRadius: 18)
            } else {
                // One grid per row: label lines are equalized within a row
                // only, so a two-line label never pads the other rows.
                let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
                VStack(spacing: .dsSpacingSm) {
                    ForEach(Self.rows(tiles, columns: columns), id: \.first?.key) { row in
                        EqualHeightGrid(items: row, id: \.key, columns: columns) { tile in
                            TodayMonitorTileLink(tile: tile, date: date, selection: $selection)
                        }
                        .equalCardHeaders(columns > 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("today-monitor")
    }

    static func rows(_ tiles: [TodayMonitorTile], columns: Int) -> [[TodayMonitorTile]] {
        let count = max(columns, 1)
        return stride(from: 0, to: tiles.count, by: count).map { Array(tiles[$0..<min($0 + count, tiles.count)]) }
    }
}

/// A monitor tile as a button: it opens the two-week chart of its measure
/// (the Sleep tab for sleep duration). A tile with an unknown key stays a
/// plain card.
private struct TodayMonitorTileLink: View {
    let tile: TodayMonitorTile
    let date: String
    @Binding var selection: TabSelection

    var body: some View {
        switch tile.destination {
        case .metric(let metric):
            NavigationLink {
                MetricDetailView(metric: metric, displayName: tile.label,
                                 monitor: tile.chartContext(date: date))
            } label: { TodayMonitorTileView(tile: tile, date: date) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the two-week chart"))
                .accessibilityIdentifier("today-monitor-tile-\(tile.key)")
        case .sleep:
            Button { selection = .sleep } label: { TodayMonitorTileView(tile: tile, date: date) }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the Sleep tab"))
                .accessibilityIdentifier("today-monitor-tile-\(tile.key)")
        case nil:
            TodayMonitorTileView(tile: tile, date: date)
        }
    }
}

/// Tile name with its symbol. A slightly long name shrinks to stay on one line
/// before it wraps, so it leaves no gap under its neighbour's name.
struct MonitorTileLabel: View {
    let title: String
    let symbol: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            label(.dsCaption).fixedSize()
            label(.caption2).fixedSize()
            label(.dsCaption).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.dsHorizonTextSecondary)
    }

    private func label(_ font: Font) -> some View {
        Label {
            Text(verbatim: title)
        } icon: {
            if let symbol { Image(systemName: symbol) }
        }
        .font(font)
    }
}

/// A compact card in the `DomainValueCard` family: a plain label line
/// (icon, label, "?") without a tinted band, then the value, the
/// personal-range bar, the status word and the server's range caption.
struct TodayMonitorTileView: View {
    let tile: TodayMonitorTile
    let date: String
    @Environment(\.cardHeaderHeight) private var headerHeight

    private var tone: TodayMonitorTone { tile.tone }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                MonitorTileLabel(title: tile.label, symbol: icon)
                Spacer(minLength: 0)
                if let key = tile.explanationKey {
                    ExplanationWhyButton(key: key, date: date, subject: tile.label, compact: true)
                }
            }
            // Tiles side by side share the taller label height, so values
            // line up across the row.
            .background(GeometryReader { proxy in
                Color.clear.preference(key: CardHeaderHeightKey.self, value: proxy.size.height)
            })
            .frame(minHeight: headerHeight, alignment: .topLeading)

            // Long server units ("16,8 вдохов/мин") shrink a little rather
            // than wrap and double the tile height.
            Text(verbatim: tile.displayValue)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(Color.dsHorizonText).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
            if let position = tile.rangePosition {
                TodayMonitorRangeBar(low: position.low, high: position.high, dot: position.dot, tone: tone)
                    .frame(height: 10)
                    .accessibilityHidden(true)
            }
            Text(verbatim: tile.stateLabel)
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(tone.text)
                .fixedSize(horizontal: false, vertical: true)
            if let note = noteLine {
                Text(verbatim: note)
                    .font(.caption2)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .horizonSurface(cornerRadius: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: accessibilityText))
        .accessibilityIdentifier("today-monitor-\(tile.key)")
    }

    private var noteLine: String? {
        let parts = [tile.rangeText, tile.note].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : DisplayFormat.keepingUnits(parts.joined(separator: " · "))
    }

    private var accessibilityText: String {
        [tile.label, tile.displayValue, tile.stateLabel, tile.rangeText, tile.note]
            .compactMap { $0 }.filter { !$0.isEmpty && $0 != "—" }.joined(separator: ", ")
    }

    private var icon: String {
        switch tile.key {
        case "resting_hr": return "heart.fill"
        case "hrv": return "waveform.path.ecg"
        case "respiratory_rate": return "lungs.fill"
        case "wrist_temp": return "thermometer.medium"
        case "spo2": return "drop.fill"
        case "sleep_duration": return "bed.double.fill"
        default: return "circle.dashed"
        }
    }
}

/// Personal range of the last 30 days as a band on a track, with today's
/// value as a dot. Positions are given in 0...1 of the track.
extension TodayMonitorTile {
    /// A deviation is coloured by its direction: adverse in amber (never
    /// red), favourable in green. Usual, partial and insufficient tiles and
    /// metrics without a good direction stay neutral.
    var tone: TodayMonitorTone {
        guard state == "above" || state == "below" else { return .neutral }
        if adverse { return .adverse }
        if favorable { return .favorable }
        return .neutral
    }
}

enum TodayMonitorTone {
    case neutral, adverse, favorable

    var dot: Color {
        switch self {
        case .neutral: return .dsHorizonText
        case .adverse: return .dsWarn
        case .favorable: return .dsGood
        }
    }

    var text: Color {
        switch self {
        case .neutral: return .dsHorizonTextSecondary
        case .adverse: return .dsWarnText
        case .favorable: return .dsGoodText
        }
    }
}

struct TodayMonitorRangeBar: View {
    let low: Double
    let high: Double
    let dot: Double
    let tone: TodayMonitorTone

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let dotSize: CGFloat = 10
            ZStack(alignment: .leading) {
                Capsule().fill(Color.dsHorizonGaugeTrack)
                    .frame(height: 4)
                Capsule().fill(Color.dsHorizonTextSecondary.opacity(0.35))
                    .frame(width: max(4, width * (high - low)), height: 4)
                    .offset(x: width * low)
                Circle()
                    .fill(tone.dot)
                    .overlay(Circle().stroke(Color.dsHorizonSurface, lineWidth: 1.5))
                    .frame(width: dotSize, height: dotSize)
                    .offset(x: min(max(0, width * dot - dotSize / 2), width - dotSize))
            }
            .frame(height: proxy.size.height)
        }
    }
}
