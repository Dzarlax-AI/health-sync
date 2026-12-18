import SwiftUI
import Charts

struct ScoreDetailScreen: View {
    let response: ScreenResponse
    let ring: ScreenRingBlock
    let explanation: ExplanationResponse

    var body: some View {
        let energy = response.key == "energy"
        let accent: Color = energy ? .dsHorizonEnergyStart : .dsHorizonActivityStart
        let verdict = ScreenBlockPresentation.energyVerdict(response)
        let summary = explanation.blocks.first { $0.kind == .summary || $0.level == 1 }
        VStack(alignment: .leading, spacing: .dsSpacing) {
            ScoreHeader(hero: ring, explanation: explanation,
                        headline: verdict?.title ?? summary?.text,
                        preliminary: ScreenBlockPresentation.preliminaryText(state: ring.common.state, labels: response.labels),
                        guidance: verdict == nil ? summary?.action : verdict?.body,
                        accent: accent, highlight: energy ? .dsRingEnergyStart : .dsRingActivityStart)
            if let days = response.timeline, !days.isEmpty {
                ScoreTimeline(days: days, accent: accent)
            }
            let choices = explanation.scoreFactors
            if !choices.isEmpty {
                ScoreFactors(choices: choices)
                    .environment(\.explanationDate, explanation.date)
            }
        }
        .foregroundStyle(Color.dsHorizonText)
        .tint(accent)
    }
}

extension ExplanationResponse {
    var scoreFactors: [ExplanationBlock] {
        let ids = key == "energy" ? ["energy.drain", "energy.balance"] : ["readiness.baseline", "readiness.previous"]
        let choices = ids.compactMap { id in
            blocks.first { $0.id == id && !$0.isTechnical && (!$0.items.isEmpty || $0.text?.isEmpty == false) }
        }
        return key == "energy" ? Array(choices.prefix(1)) : choices
    }
}

/// The Sleep page header: the same ring, date, "Why?" and conclusion as Energy,
/// with the night's quality in the ring, or its duration when there is no
/// score. Every text comes from the server.
struct SleepHeader: View {
    let ring: ScreenRingBlock
    let panel: ExplanationResponse
    let labels: ScreenLabels?

    private var isScore: Bool { panel.key == "sleep_score" }
    private var summary: String? { panel.blocks.first?.text }

    var body: some View {
        ScoreHeader(hero: ring, explanation: panel, headline: isScore ? summary : DisplayFormat.sentenceStart(ring.caption),
                    preliminary: ScreenBlockPresentation.preliminaryText(state: ring.common.state, labels: labels),
                    guidance: isScore ? nil : summary, accent: .dsHorizonSleepStart, highlight: .dsRingSleepStart,
                    isScore: isScore)
            .foregroundStyle(Color.dsHorizonText)
            .tint(Color.dsHorizonSleepStart)
    }
}

private struct ScoreHeader: View {
    let hero: ScreenRingBlock
    let explanation: ExplanationResponse
    let headline: String?
    let preliminary: String?
    let guidance: String?
    let accent, highlight: Color
    /// A 0–100 score ("of 100" under it); false for a duration.
    var isScore = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 18)) : AnyLayout(HStackLayout(spacing: 19))
        layout {
            ZStack {
                Circle().stroke(accent.opacity(0.12), lineWidth: 10)
                if let fraction = hero.fraction, fraction > 0 {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(AngularGradient(colors: [highlight, accent, highlight], center: .center),
                                style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                VStack(spacing: 1) {
                    Text(verbatim: isScore ? hero.valueText : DisplayFormat.breakingBetweenUnits(hero.valueText))
                        .font(.system(size: isScore ? 40 : 24, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center).lineLimit(isScore ? 1 : 2).minimumScaleFactor(0.6)
                    if isScore {
                        Text("of 100")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.dsHorizonTextSecondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
                .frame(width: 92)
            }
            .frame(width: 112, height: 112)
            .padding(5)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: hero.accessibilityLabel ?? "\(hero.valueText), \(hero.caption)"))
            .accessibilityIdentifier("score-gauge")
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let date = explanation.date {
                        Text(verbatim: DisplayFormat.day(date)).font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                    Spacer()
                    ExplanationWhyButton(key: explanation.key ?? "", date: explanation.date,
                                         subject: explanation.title, embedded: explanation)
                }
                if let text = headline {
                    Text(verbatim: text)
                        .font(.subheadline.weight(.semibold)).lineSpacing(1)
                        .accessibilityIdentifier("score-headline")
                }
                if let action = guidance, !action.isEmpty {
                    Text(verbatim: action).font(.subheadline).foregroundStyle(Color.dsHorizonText)
                }
                if let preliminary {
                    Text(verbatim: preliminary).font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        .accessibilityIdentifier("score-preliminary")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

private struct ScorePanel<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title).font(.system(.title3, design: .rounded).bold()).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .horizonSurface()
    }
}

private struct ScoreFactors: View {
    let choices: [ExplanationBlock]
    @State private var selected = 0

    var body: some View {
        let block = choices.indices.contains(selected) ? choices[selected] : choices[0]
        let title = String(localized: "What changed")
        VStack(alignment: .leading, spacing: 12) {
            if choices.count > 1 {
                Text(verbatim: title).font(.system(.title3, design: .rounded).bold()).accessibilityAddTraits(.isHeader)
                Picker(title, selection: $selected) {
                    ForEach(choices.indices, id: \.self) { index in
                        Text(verbatim: choices[index].tabLabel ?? choices[index].title ?? "").tag(index)
                    }
                }
                .pickerStyle(.segmented)
            }
            ExplanationBlocksView(blocks: [block])
        }
        .padding(.dsSpacing)
        .horizonSurface()
    }
}

private struct ScoreTimeline: View {
    private let title = String(localized: "Energy throughout the day")
    let days: [ScoreDetail.Day]
    let accent: Color
    @State private var selected = 0
    @State private var minute: Int?

    var body: some View {
        let day = days.indices.contains(selected) ? days[selected] : days[0]
        let marks = day.marks
        ScorePanel(title) {
            if days.count > 1 {
                Picker(title, selection: $selected) {
                    ForEach(days.indices, id: \.self) { i in
                        Text(verbatim: days[i].label).tag(i)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selected) { minute = nil }
            }
            if let last = marks.last, let first = marks.first {
                let active = minute.flatMap { target in
                    marks.min { abs($0.minute - target) < abs($1.minute - target) }
                } ?? last
                let low = max(0, (marks.map(\.sample.value).min() ?? 0).rounded(.down) - 6)
                let high = min(100, (marks.map(\.sample.value).max() ?? 100).rounded(.up) + 6)
                HStack {
                    Text(verbatim: DisplayFormat.day(day.date)).foregroundStyle(Color.dsHorizonTextSecondary)
                    Spacer()
                    Text(verbatim: active.sample.time).accessibilityIdentifier("score-time")
                    Text(active.sample.value, format: .number.precision(.fractionLength(0)))
                        .font(.dsHeading.bold()).foregroundStyle(accent)
                }
                .font(.subheadline).monospacedDigit()
                Chart {
                    ForEach(marks) { mark in
                        let x = PlottableValue.value("Time", mark.minute)
                        let y = PlottableValue.value("Score", mark.sample.value)
                        LineMark(x: x, y: y, series: .value("Group", mark.segment))
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                        PointMark(x: x, y: y)
                            .symbolSize(active.id == mark.id ? 88 : 31)
                            .foregroundStyle(accent)
                            .accessibilityLabel(Text(verbatim: mark.sample.time))
                            .accessibilityValue(Text(mark.sample.value, format: .number))
                    }
                    RuleMark(x: .value("Time", active.minute))
                        .foregroundStyle(accent.opacity(0.5)).lineStyle(StrokeStyle(dash: [4, 4]))
                        .accessibilityHidden(true)
                }
                .chartYScale(domain: low...high)
                .chartXScale(domain: (first.minute - 5)...(last.minute + 5))
                .chartXAxis {
                    AxisMarks(values: Self.ticks(first.minute, last.minute)) { tick in
                        if let time = tick.as(Int.self) {
                            AxisValueLabel(anchor: time == first.minute ? .topLeading : time == last.minute ? .topTrailing : .top) {
                                Text(verbatim: String(format: "%02d:%02d", time / 60, time % 60))
                            }
                        }
                    }
                }
                .chartXSelection(value: $minute)
                .chartGesture { proxy in
                    SpatialTapGesture().onEnded { proxy.selectXValue(at: $0.location.x) }
                        // A vertical swipe should still scroll the surrounding screen.
                        .simultaneously(with: LongPressGesture(minimumDuration: 0.2)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { phase in
                                if case .second(true, let drag?) = phase {
                                    proxy.selectXValue(at: drag.location.x)
                                }
                            })
                }
                .accessibilityIdentifier("score-timeline")
                .frame(height: 164)
            } else {
                Text("No data in this range.")
            }
        }
    }

    static func ticks(_ start: Int, _ end: Int) -> [Int] {
        guard start < end else { return [start] }
        let step = [15, 30, 60, 120, 180, 240, 360].first { $0 * 4 >= end - start } ?? 360
        let margin = max(1, (end - start) / 6)
        let middle = stride(from: (start / step + 1) * step, to: end, by: step)
            .filter { $0 - start >= margin && end - $0 >= margin }
        return [start] + middle + [end]
    }
}
