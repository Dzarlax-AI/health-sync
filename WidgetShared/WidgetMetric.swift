import AppIntents

/// What can be the main number of the widget. The raw values are the ids of the
/// server's answer; its order decides what stands beside the main number.
nonisolated enum WidgetMetric: String, CaseIterable, AppEnum {
    case energy, recovery, sleep, steps, exercise

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Main number", table: "Widget"))
    static let caseDisplayRepresentations: [WidgetMetric: DisplayRepresentation] = [
        .energy: DisplayRepresentation(title: LocalizedStringResource("Energy", table: "Widget")),
        .recovery: DisplayRepresentation(title: LocalizedStringResource("Recovery", table: "Widget")),
        .sleep: DisplayRepresentation(title: LocalizedStringResource("Sleep", table: "Widget")),
        .steps: DisplayRepresentation(title: LocalizedStringResource("Steps", table: "Widget")),
        .exercise: DisplayRepresentation(title: LocalizedStringResource("Exercise minutes", table: "Widget")),
    ]
}
