import SwiftUI

struct InsightDisclosureState {
    private var serverOverride: Bool?
    private(set) var aiExpanded = true

    func serverExpanded(hasVisibleAI: Bool) -> Bool { serverOverride ?? !hasVisibleAI }
    mutating func toggleServer(hasVisibleAI: Bool) { serverOverride = !serverExpanded(hasVisibleAI: hasVisibleAI) }
    mutating func toggleAI() { aiExpanded.toggle() }
}

struct InsightPairView: View {
    let snapshot: TodayInsightsResponse
    var slot = "overall"
    var stale = false
    var appearance: DomainAppearance?
    @State private var disclosure = InsightDisclosureState()

    private var hasVisibleAI: Bool { snapshot.visibleAI(for: slot).map { !$0.text.isEmpty } ?? false }
    private var serverExpanded: Bool { disclosure.serverExpanded(hasVisibleAI: hasVisibleAI) }
    private var aiExpanded: Bool { disclosure.aiExpanded }

    private var insight: TodayInsight? { slot == "overall" ? snapshot.primary : snapshot.domain(slot)?.insight }

    /// A ternary of literals would pick `String` and skip localization, so the
    /// keys are resolved explicitly.
    static func stateNote(_ state: String) -> LocalizedStringKey {
        if state == "failed" { return "AI refresh failed" }
        if ["cold", "generating"].contains(state) { return "AI insight is updating" }
        return "Previous context"
    }

    private func generationDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    var body: some View {
        if let insight {
            VStack(alignment: .leading, spacing: 12) {
                if let ai = snapshot.visibleAI(for: slot), !ai.text.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 4) {
                            Button { disclosure.toggleAI() } label: {
                                HStack(spacing: 8) {
                                    Label("AI Insight", systemImage: "sparkles").font(.dsBodySm.weight(.semibold))
                                    Spacer(minLength: 0)
                                    Image(systemName: aiExpanded ? "chevron.up" : "chevron.down")
                                        .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("ai-insight-\(slot)")
                            .accessibilityValue(aiExpanded ? Text("Expanded") : Text("Collapsed"))
                            if ai.partialEvidence == true { PartialInsightButton() }
                        }
                        if ai.stale == true || stale {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Previous AI insight")
                                if let date = ai.sourceDate { Text(verbatim: DisplayFormat.day(date)).font(.dsCaption) }
                                if let generatedAt = ai.generatedAt,
                                   let date = generationDate(generatedAt) {
                                    Text(date, style: .time).font(.dsCaption)
                                }
                                Text(Self.stateNote(snapshot.state(for: slot)))
                            }.font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                        if aiExpanded {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(ai.text)
                                if let action = ai.alternativeAction, !action.isEmpty {
                                    Text("Alternative action").font(.dsCaption.weight(.semibold))
                                    Text(action)
                                }
                            }
                            .font(.dsBodySm)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("ai-insight-details-\(slot)")
                        }
                    }
                    .padding(16).horizonSurface(tinted: true, cornerRadius: 20)
                } else if !stale {
                    switch snapshot.state(for: slot) {
                    case "cold", "generating":
                        Label("AI insight is updating", systemImage: "sparkles")
                            .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                            .padding(16).horizonSurface(tinted: true, cornerRadius: 20)
                    case "failed":
                        Text("AI insight is unavailable.")
                            .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                            .padding(16).horizonSurface(tinted: true, cornerRadius: 20)
                    default: EmptyView()
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    if stale {
                        Label("Showing previous data. Pull to refresh.", systemImage: "clock.arrow.circlepath")
                            .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                    Button { disclosure.toggleServer(hasVisibleAI: hasVisibleAI) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Server Insight").font(.dsCaption.weight(.semibold))
                                Spacer()
                                Image(systemName: serverExpanded ? "chevron.up" : "arrow.up.left.and.arrow.down.right")
                            }.foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("server-insight-\(slot)")
                    .accessibilityValue(serverExpanded ? Text("Expanded") : Text("Collapsed"))
                    if serverExpanded {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(insight.title).font(.system(.headline, design: .rounded))
                            if !insight.observation.isEmpty {
                                Text(insight.observation).fixedSize(horizontal: false, vertical: true)
                            }
                            if !insight.meaning.isEmpty, insight.meaning != insight.observation { Text(insight.meaning) }
                            if let action = insight.nextStep, !action.text.isEmpty {
                                Text(action.text).font(.dsBodySm.weight(.semibold))
                            }
                        }
                        .font(.dsBodySm)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("server-insight-details-\(slot)")
                    }
                }
                .padding(16).horizonSurface(cornerRadius: 20)
            }
            .foregroundStyle(Color.dsHorizonText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Mount independently of charts so optional insight requests never hold up
/// the rest of the page, and stop all polling when the screen is hidden.
///
/// `.task` already starts on appear and is cancelled on disappear, so the id
/// is the scene phase alone. Keying it on an `onAppear` flag as well started
/// every appearance twice: the first run (with the flag still false at body
/// time) was cancelled a frame later, aborting its `/api/settings` or
/// `/api/today-insights` request.
private struct InsightLifecycle: ViewModifier {
    let controller: TodayInsightsController
    @Environment(\.scenePhase) private var phase
    @Environment(\.dashboardTabSelected) private var tabSelected
    func body(content: Content) -> some View {
        let active = phase == .active && tabSelected
        content
            .onDisappear { controller.invalidateRequest() }
            .task(id: active) {
                guard active else { return }
                await controller.run()
            }
    }
}
extension View {
    func insightLifecycle(_ controller: TodayInsightsController) -> some View {
        modifier(InsightLifecycle(controller: controller))
    }
}

struct DomainInsightSection: View {
    let controller: TodayInsightsController
    let slot: String
    var appearance: DomainAppearance?
    private var headerColor: Color { .dsHorizonTextSecondary }
    var body: some View {
        if let snapshot = controller.response, snapshot.domain(slot) != nil {
            VStack(alignment: .leading, spacing: .dsSpacingSm) {
                // This date is explicit: a current-day opinion never describes
                // the independently selected historical chart range.
                HStack {
                    Text("Today's insight").font(.dsCaption.weight(.semibold))
                    Spacer()
                    Text(verbatim: DisplayFormat.day(snapshot.date)).font(.dsCaption)
                }.foregroundStyle(headerColor)
                InsightPairView(snapshot: snapshot, slot: slot, stale: controller.isStale, appearance: appearance)
                    .id("\(controller.contentIdentity)-\(snapshot.date)-\(slot)")
            }
        }
    }
}

extension TodayInsightsResponse {
    var currentDayStory: String? {
        guard verdict?.state == "ready", generation.narrativeMode == "preview",
              generation.freshForSnapshot, generation.state == "ready",
              let ai = visibleAI(for: "overall"), ai.stale != true,
              ai.sourceDate == nil || ai.sourceDate == date, !ai.text.isEmpty else { return nil }
        return ai.text
    }
}

struct DayStoryView: View {
    var partialEvidence = false
    let text: String

    static func parts(_ text: String) -> (lead: String, rest: String) {
        guard let boundary = text.range(of: #"[.!?…]\s+"#, options: .regularExpression) else {
            return (text, "")
        }
        return (String(text[..<boundary.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines),
                String(text[boundary.upperBound...]))
    }

    var body: some View {
        let parts = Self.parts(text)
        VStack(alignment: .leading, spacing: 10) {
            InsightHeading(partialEvidence: partialEvidence)
            Text(parts.lead).font(.dsBodySm).fixedSize(horizontal: false, vertical: true)
            if !parts.rest.isEmpty {
                DisclosureGroup {
                    Text(parts.rest).font(.dsBodySm).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("More details").font(.dsBodySm.weight(.semibold))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).horizonSurface(tinted: true, cornerRadius: 20)
    }
}

struct InsightHeading: View {
    let partialEvidence: Bool

    var body: some View {
        HStack(spacing: 4) {
            Label("AI Insight", systemImage: "sparkles").font(.dsCaption.weight(.semibold))
            if partialEvidence { PartialInsightButton() }
        }
    }
}

private struct PartialInsightButton: View {
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Image(systemName: "exclamationmark.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.dsWarnText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Incomplete insight data")
        .accessibilityIdentifier("partial-insight-info")
        .popover(isPresented: $presented) {
            Text("Some data is missing. AI may have missed details. Check the metrics for this day.")
                .font(.body)
                .padding()
                .frame(idealWidth: 280)
                .fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
        }
    }
}
