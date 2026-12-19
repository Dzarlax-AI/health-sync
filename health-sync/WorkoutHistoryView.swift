import SwiftUI

nonisolated struct WorkoutFeed: Decodable, Equatable, Sendable {
    struct Metric: Decodable, Equatable, Sendable {
        let label: String
        let value: String
    }

    struct Session: Decodable, Equatable, Identifiable, Sendable {
        let id, date, time, sport, duration: String
        let metrics, zones: [Metric]?
        let comparison, analysis: String?
    }

    let title, empty: String
    let sessions: [Session]

    func initialSelection(_ target: String?) -> String? {
        if let target, sessions.contains(where: { $0.id == target }) { return target }
        return sessions.first?.id
    }

    /// Selection after a refresh changed the first session. A session the user
    /// opened, or closing all of them, stays; only a removed one is replaced.
    func selectionAfterRefresh(_ expanded: String?, previousFirst: String?, target: String?, userChose: Bool) -> String? {
        guard let expanded else { return userChose ? nil : initialSelection(target) }
        if !contains(expanded) { return initialSelection(target) }
        return expanded == previousFirst && !userChose ? initialSelection(target) : expanded
    }

    func contains(_ id: String?) -> Bool {
        guard let id else { return false }
        return sessions.contains { $0.id == id }
    }

    func focused(_ id: String?) -> [Session] {
        guard let id, let target = sessions.first(where: { $0.id == id }) else { return sessions }
        return [target] + sessions.filter { $0.id != id }
    }
}

nonisolated struct DaySummary: Decodable, Sendable {
    struct Workout: Decodable, Sendable {
        let id, date, label: String
    }
    let title, text: String
    let ai: Bool
    let context: String?
    let workout: Workout?

    // Split only the already verified copy. Keep warning headlines intact.
    var presentation: (title: String, body: String) {
        guard ai, context?.isEmpty != false,
              let split = text.range(of: #"^\p{Extended_Pictographic}[^\r\n]*\r?\n\s*(?=\S)"#, options: .regularExpression)
        else { return (title, text) }
        return (String(text[split]).trimmingCharacters(in: .whitespacesAndNewlines),
                String(text[split.upperBound...]))
    }
}

extension TodayInsightsResponse {
    var liveSummary: DaySummary? {
        guard let summary = dayStory, verdict?.isReady == true, generation.freshForSnapshot,
              !summary.title.isEmpty, !summary.text.isEmpty,
              !summary.ai || currentDayStory == summary.text else { return nil }
        return summary
    }
}

struct DaySummaryBody: View {
    let story: DaySummary
    let assessed: String?

    var body: some View {
        let first = DayStoryView.parts(story.presentation.body)
        let second = DayStoryView.parts(first.rest)
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Text([first.lead, second.lead].filter { !$0.isEmpty }.joined(separator: " "))
                .fixedSize(horizontal: false, vertical: true)
            if let context = story.context, !context.isEmpty { Text(context) }
            if !second.rest.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: .dsSpacingSm) {
                        Text(second.rest)
                        if let assessed { Text(assessed).font(.dsCaption) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } label: { Text("More details").fontWeight(.semibold) }
            } else if let assessed {
                Text(assessed).font(.dsCaption)
            }
            if let workout = story.workout, !workout.id.isEmpty {
                NavigationLink {
                    SectionDetailView(sectionKey: "activity", workoutID: workout.id)
                } label: {
                    HStack {
                        Label(workout.label, systemImage: "figure.run")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .fontWeight(.semibold)
                    .padding(.vertical, 6)
                }
                .accessibilityIdentifier("today-workout")
            }
        }
        .font(.dsBodySm)
    }
}

struct WorkoutHistoryView: View {
    let feed: WorkoutFeed
    let target: String?
    @State private var expanded: String?
    @State private var userChose = false

    init(feed: WorkoutFeed, target: String?) {
        self.feed = feed
        self.target = target
        _expanded = State(initialValue: feed.initialSelection(target))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Text(feed.title).font(.headline).accessibilityAddTraits(.isHeader)
            if feed.sessions.isEmpty { Text(feed.empty).font(.dsBodySm) }
            ForEach(Array(feed.focused(target).enumerated()), id: \.element.id) { index, session in
                Divider()
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded == session.id },
                    set: { userChose = true; expanded = $0 ? session.id : nil }
                )) {
                    VStack(alignment: .leading, spacing: .dsSpacingSm) {
                        if let analysis = session.analysis {
                            Label("AI Insight", systemImage: "sparkles").font(.dsCaption.weight(.semibold))
                            Text(analysis)
                        }
                        if let comparison = session.comparison { Text(comparison) }
                        ForEach((session.metrics ?? []) + (session.zones ?? []), id: \.label) { metric in
                            LabeledContent(metric.label) { Text(metric.value).monospacedDigit() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .accessibilityIdentifier("workout-details-\(index)")
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(session.sport).fontWeight(.semibold)
                            Text(DisplayFormat.day(session.date) + " · " + session.time)
                                .font(.dsCaption).foregroundStyle(Color.dsHorizonTextSecondary)
                        }
                        Spacer()
                        Text(session.duration).fontWeight(.semibold)
                    }
                    .accessibilityIdentifier("workout-toggle-\(index)")
                }
                .font(.dsBodySm)
            }
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .horizonSurface()
        .onChange(of: target) { userChose = false; expanded = feed.initialSelection(target) }
        .onChange(of: feed.contains(target)) { _, available in
            // A requested workout that arrives on a later refresh opens, unless
            // the user has already picked another one.
            if available, !userChose { expanded = feed.initialSelection(target) }
        }
        .onChange(of: feed.sessions.first?.id) { old, _ in
            expanded = feed.selectionAfterRefresh(expanded, previousFirst: old, target: target, userChose: userChose)
        }
    }
}
