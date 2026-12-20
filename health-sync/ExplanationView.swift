import SwiftUI

// Renders the server's explanation blocks. The client computes nothing:
// every number is a ready-made string, `value` only sizes a bar.

extension ExplanationTone {
    var color: Color {
        switch self {
        case .positive: return .dsGood
        case .negative: return .dsDanger
        case .warning:  return .dsWarn
        case .info:     return .dsCardio
        case .neutral:  return .dsTextSecondary
        }
    }

    /// Text-safe variant: the status fills measure about 3.1:1 as small text.
    var textColor: Color {
        switch self {
        case .positive: return .dsGoodText
        case .negative: return .dsDangerText
        case .warning:  return .dsWarnText
        case .info, .neutral: return color
        }
    }
}

/// Signed bar geometry. `scale` is the absolute value that fills half of the
/// bar; larger values saturate. Returns -1...1.
enum ExplanationBarGeometry {
    static func fraction(value: Double?, scale: Double?) -> Double {
        guard let value, value.isFinite, let scale, scale.isFinite, scale > 0 else { return 0 }
        return max(-1, min(1, value / scale))
    }
}

extension EnvironmentValues {
    /// Date of the explanation being shown, passed on to linked explanations.
    @Entry var explanationDate: String? = nil
}

struct ExplanationBlocksView: View {
    let blocks: [ExplanationBlock]

    @State private var showTechnical = false

    private var known: [ExplanationBlock] { blocks.filter { $0.kind.isKnown } }

    var body: some View {
        let visible = known.filter { !$0.isTechnical }
        let technical = known.filter(\.isTechnical)
        VStack(alignment: .leading, spacing: .dsSpacingLg) {
            ForEach(Array(visible.enumerated()), id: \.offset) { _, block in
                ExplanationBlockView(block: block)
            }
            if !technical.isEmpty {
                DisclosureGroup(isExpanded: $showTechnical) {
                    VStack(alignment: .leading, spacing: .dsSpacingLg) {
                        ForEach(Array(technical.enumerated()), id: \.offset) { _, block in
                            ExplanationBlockView(block: block)
                        }
                    }
                    .padding(.top, .dsSpacingSm)
                } label: {
                    Text("More details")
                        .font(.dsBodySm.weight(.semibold))
                        .foregroundStyle(Color.dsAccent)
                        // On the label only: an identifier on the group would
                        // override the identifiers of the content inside it.
                        .accessibilityIdentifier("explanation-more-details")
                }
            }
        }
    }
}

private struct ExplanationSummaryView: View {
    let text: String?
    let action: String?
    let tone: ExplanationTone

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            if let text, !text.isEmpty {
                Text(verbatim: text)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(Color.dsText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let action, !action.isEmpty {
                Text(verbatim: action)
                    .font(.dsBodySm.weight(.semibold))
                    .foregroundStyle(tone.textColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, .dsSpacing)
        .padding(.leading, .dsSpacing + 8)
        .padding(.trailing, .dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(tone.color.opacity(0.10)))
        .overlay(alignment: .leading) {
            Capsule().fill(tone.color).frame(width: 4).padding(.vertical, 10)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("explanation-summary")
    }
}

struct ExplanationBlockView: View {
    let block: ExplanationBlock

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            if let title = block.title, !title.isEmpty {
                Text(verbatim: title)
                    .font(.dsBodySm.weight(.semibold))
                    .foregroundStyle(Color.dsText)
            }
            if let subtitle = block.subtitle, !subtitle.isEmpty, subtitle != block.title {
                Text(verbatim: subtitle).font(.dsBodySm).foregroundStyle(Color.dsTextSecondary)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .summary:       ExplanationSummaryView(text: block.text, action: block.action, tone: block.tone)
        case .equation:      ExplanationEquationView(terms: block.terms)
        case .contributions: ExplanationContributionsView(items: block.items, scale: block.scale)
        case .changes:
            if let scale = block.scale, scale > 0, block.items.contains(where: { $0.value != nil }) {
                ExplanationContributionsView(items: block.items, scale: scale)
            } else {
                ExplanationChangesView(items: block.items)
            }
        case .facts:         ExplanationFactsView(items: block.items)
        case .notes:         ExplanationNotesView(items: block.items, blockTone: block.tone)
        case .text:
            if let text = block.text, !text.isEmpty {
                Text(verbatim: text)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .unknown:       EmptyView()
        }
    }
}

private struct ExplanationEquationView: View {
    let terms: [ExplanationTerm]

    var body: some View {
        if !terms.isEmpty {
            FlowLayout(spacing: .dsSpacingSm) {
                ForEach(Array(terms.enumerated()), id: \.offset) { index, term in
                    if term.isResult {
                        Text(verbatim: "=").font(.dsBody).foregroundStyle(Color.dsTextSecondary)
                    } else if index > 0 {
                        Text(verbatim: "+").font(.dsBody).foregroundStyle(Color.dsTextSecondary)
                    }
                    VStack(spacing: 2) {
                        Text(verbatim: term.text)
                            .font(.system(.title3, design: .rounded).weight(term.isResult ? .bold : .semibold))
                            .foregroundStyle(term.isResult ? Color.dsText : term.tone.textColor)
                        Text(verbatim: term.label)
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsTextSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, .dsSpacingSm)
                    .padding(.vertical, .dsSpacingXs)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(term.isResult ? Color.dsSurface2 : Color.dsSurface)
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("explanation-equation-term")
                }
            }
        }
    }
}

private struct ExplanationContributionsView: View {
    let items: [ExplanationItem]
    let scale: Double?
    @Environment(\.explanationDate) private var date

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if let key = item.explanationKey {
                    NavigationLink {
                        ExplanationPage(key: key, date: date)
                    } label: {
                        HStack(alignment: .center, spacing: .dsSpacingSm) {
                            row(item)
                            Image(systemName: "chevron.right")
                                .font(.dsCaption.weight(.semibold))
                                .foregroundStyle(Color.dsTextSecondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Shows the explanation"))
                    .accessibilityIdentifier("explanation-link-\(key)")
                } else {
                    row(item)
                }
            }
        }
    }

    private func row(_ item: ExplanationItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if let label = item.label, !label.isEmpty {
                    Text(verbatim: label).font(.dsBodySm.weight(.medium)).foregroundStyle(Color.dsText)
                }
                Spacer(minLength: .dsSpacingSm)
                Text(verbatim: item.text).font(.dsBodySm.weight(.semibold)).foregroundStyle(item.tone.textColor)
            }
            if item.value != nil {
                SignedBar(fraction: ExplanationBarGeometry.fraction(value: item.value, scale: scale),
                          color: item.tone.color)
            }
            if let detail = item.detail, !detail.isEmpty {
                Text(verbatim: detail).font(.dsCaption).foregroundStyle(Color.dsTextSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SignedBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2
            let length = half * abs(fraction)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.dsSurface2)
                Capsule()
                    .fill(color)
                    .frame(width: max(length, fraction == 0 ? 0 : 2))
                    .offset(x: fraction >= 0 ? half : half - length)
                Rectangle().fill(Color.dsBorder).frame(width: 1).offset(x: half)
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

private struct ExplanationChangesView: View {
    let items: [ExplanationItem]

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        if let label = item.label, !label.isEmpty {
                            Text(verbatim: label).font(.dsBodySm).foregroundStyle(Color.dsText)
                        }
                        Spacer(minLength: .dsSpacingSm)
                        Text(verbatim: item.text).font(.dsBodySm.weight(.semibold)).foregroundStyle(item.tone.textColor)
                    }
                    if let detail = item.detail, !detail.isEmpty {
                        Text(verbatim: detail).font(.dsCaption).foregroundStyle(Color.dsTextSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ExplanationFactsView: View {
    let items: [ExplanationItem]

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: .dsSpacingXs) {
                    DSAdaptiveRow(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                        if let label = item.label, !label.isEmpty {
                            Text(verbatim: label).font(.dsBodySm).foregroundStyle(Color.dsTextSecondary)
                        }
                    } trailing: {
                        Text(verbatim: item.text)
                            .font(.dsBodySm.weight(.medium))
                            .foregroundStyle(Color.dsText)
                            .multilineTextAlignment(.trailing)
                    }
                    if let detail = item.detail, !detail.isEmpty {
                        Text(verbatim: detail).font(.dsCaption).foregroundStyle(Color.dsTextSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ExplanationNotesView: View {
    let items: [ExplanationItem]
    let blockTone: ExplanationTone

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let tone = item.tone == .neutral ? blockTone : item.tone
                HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                    Circle().fill(tone.color).frame(width: 6, height: 6)
                    Text(verbatim: item.text)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Wraps children onto new lines when a row is full.
private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                  proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowHeight), origins)
    }
}

// MARK: - Sheet

@MainActor
@Observable
final class ExplanationLoader {
    enum Phase: Equatable { case loading, loaded(ExplanationResponse), failed }

    private(set) var phase: Phase = .loading
    let key: String
    let date: String?

    init(key: String, date: String? = nil) {
        self.key = key
        self.date = date
    }

    func load() async {
        phase = .loading
        do {
            let response = try await ServerClient.shared.explanation(key: key, date: date)
            guard !Task.isCancelled else { return }
            phase = .loaded(response)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed
        }
    }
}

/// Loading, error and loaded states of one explanation; shared by the sheet
/// and by pushed (linked) explanations.
struct ExplanationContent: View {
    @State private var loader: ExplanationLoader

    let embedded: ExplanationResponse?

    init(key: String, date: String? = nil, embedded: ExplanationResponse? = nil) {
        self.embedded = embedded
        _loader = State(initialValue: ExplanationLoader(key: key, date: date))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                switch embedded.map(ExplanationLoader.Phase.loaded) ?? loader.phase {
                case .loading:
                    ProgressView().accessibilityLabel("Loading").frame(maxWidth: .infinity).padding(.top, 60)
                case .failed:
                    VStack(spacing: .dsSpacing) {
                        Text("Couldn't load the explanation.")
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsTextSecondary)
                        Button("Try again") { Task { await loader.load() } }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 60)
                case .loaded(let response):
                    header(response)
                    ExplanationBlocksView(blocks: response.blocks)
                }
            }
            .padding(.dsSpacing)
            .readableDashboard()
        }
        .environment(\.explanationDate, embedded?.date ?? loader.date)
        .background(Color.dsBackground)
        .navigationBarTitleDisplayMode(.inline)
        .task { if embedded == nil { await loader.load() } }
    }

    @ViewBuilder
    private func header(_ response: ExplanationResponse) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            if !response.title.isEmpty {
                Text(verbatim: response.title)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(Color.dsText)
            }
            // Embedded score titles already state the value and scale.
            if let value = response.value, !value.text.isEmpty,
               embedded == nil || !response.title.contains(value.text) {
                Text(verbatim: value.text)
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .foregroundStyle(Color.dsText)
            }
        }
    }
}

/// A linked explanation pushed inside the sheet's navigation stack.
struct ExplanationPage: View {
    let key: String
    var date: String?

    var body: some View {
        ExplanationContent(key: key, date: date)
            .accessibilityIdentifier("explanation-page-\(key)")
    }
}

struct ExplanationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let key: String
    var date: String?

    let embedded: ExplanationResponse?

    init(key: String, date: String? = nil, embedded: ExplanationResponse? = nil) {
        self.embedded = embedded
        self.key = key
        self.date = date
    }

    var body: some View {
        NavigationStack {
            ExplanationContent(key: key, date: date, embedded: embedded)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("explanation-done")
                    }
                }
        }
        .presentationDetents(embedded == nil ? [.medium, .large] : [.large])
        .accessibilityIdentifier("explanation-sheet")
    }
}

// MARK: - Entry points

/// "Why?" button opening the explanation sheet for a server-announced key.
struct ExplanationWhyButton: View {
    let key: String
    var date: String?
    /// Names what is explained, for VoiceOver ("Why? Energy").
    var subject: String?
    /// Icon-only form for tight spots such as under the Today rings.
    var compact = false
    var embedded: ExplanationResponse?
    @State private var isPresented = false

    var body: some View {
        Button { isPresented = true } label: {
            if compact {
                // Quiet inline "?" next to a caption: caption-sized, secondary
                // colour, with a ~28 pt tap target that does not shift layout.
                Image(systemName: "questionmark.circle")
                    .font(.caption)
                    .imageScale(.small)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(8)
                    .contentShape(Rectangle())
                    .padding(-8)
            } else {
                Label("Why?", systemImage: "questionmark.circle")
                    .labelStyle(WhyLabelStyle(compact: false))
                    .font(.dsCaption.weight(.semibold))
                    .foregroundStyle(Color.dsAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.dsSurface2))
                    // Compact capsule, 44 pt tap target.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(subject.map { "\(String(localized: "Why?")) \($0)" } ?? String(localized: "Why?"))
        .accessibilityIdentifier("explanation-why-\(key)")
        .sheet(isPresented: $isPresented) { ExplanationSheet(key: key, date: date, embedded: embedded) }
    }
}

private struct WhyLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 4) { configuration.icon; configuration.title }
        }
    }
}

/// Sleep entry point: asks the comparison endpoint whether the night is
/// explainable, and the briefing whether the sleep score is, and only then
/// shows "Why?".
struct SleepExplanationEntry: View {
    let date: String
    @State private var key: String?
    @State private var scoreKey: String?

    var body: some View {
        // A stack, not a Group: an empty Group has no lifecycle of its own,
        // so the `.task` below would never run and "Why?" never appeared.
        VStack(spacing: 0) {
            if key != nil || scoreKey != nil {
                HStack {
                    if let scoreKey {
                        Text("Sleep score")
                            .font(.dsBodySm.weight(.semibold))
                            .foregroundStyle(Color.dsHorizonText)
                        ExplanationWhyButton(key: scoreKey, date: date, subject: String(localized: "Sleep score"))
                    }
                    Spacer(minLength: 0)
                    if let key {
                        ExplanationWhyButton(key: key, date: date)
                    }
                }
            }
        }
        .task(id: date) {
            key = nil
            scoreKey = nil
            // Run both requests concurrently and publish each key as soon as
            // its own request completes, so a slow or failed briefing never
            // hides the sleep-duration "Why?" (and vice versa).
            let night = date
            await withTaskGroup(of: (isComparison: Bool, key: String?).self) { group in
                group.addTask {
                    let cmp = try? await ServerClient.shared.sleepComparison(date: night)
                    return (true, cmp?.explanationKey)
                }
                group.addTask {
                    let brief = try? await ServerClient.shared.healthBriefing()
                    return (false, brief?.sleepScoreExplanationKey(forNight: night))
                }
                for await result in group {
                    guard !Task.isCancelled else { return }
                    if result.isComparison { key = result.key } else { scoreKey = result.key }
                }
            }
        }
    }
}
