import AppIntents

/// What can be the main number of the widget. The raw values are the ids of the
/// server's answer; its order decides what stands beside the main number.
nonisolated enum WidgetMetric: String, CaseIterable, AppEnum {
    case energy, recovery, sleep, steps, exercise
    // The widget of the iPhone does not offer these.
    #if os(watchOS)
    case load, pulse = "resting_hr", hrv, oxygen = "spo2"
    #endif

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: LocalizedStringResource("Main number", table: "Widget"))
    #if os(watchOS)
    static let caseDisplayRepresentations: [WidgetMetric: DisplayRepresentation] = [
        .energy: DisplayRepresentation(title: LocalizedStringResource("Energy", table: "Widget")),
        .recovery: DisplayRepresentation(title: LocalizedStringResource("Recovery", table: "Widget")),
        .sleep: DisplayRepresentation(title: LocalizedStringResource("Sleep", table: "Widget")),
        .steps: DisplayRepresentation(title: LocalizedStringResource("Steps", table: "Widget")),
        .exercise: DisplayRepresentation(title: LocalizedStringResource("Exercise minutes", table: "Widget")),
        .load: DisplayRepresentation(title: LocalizedStringResource("Load", table: "Widget")),
        .pulse: DisplayRepresentation(title: LocalizedStringResource("Heart rate during sleep", table: "Widget")),
        .hrv: DisplayRepresentation(title: LocalizedStringResource("HRV during sleep", table: "Widget")),
        .oxygen: DisplayRepresentation(title: LocalizedStringResource("SpO₂", table: "Widget")),
    ]
    #else
    static let caseDisplayRepresentations: [WidgetMetric: DisplayRepresentation] = [
        .energy: DisplayRepresentation(title: LocalizedStringResource("Energy", table: "Widget")),
        .recovery: DisplayRepresentation(title: LocalizedStringResource("Recovery", table: "Widget")),
        .sleep: DisplayRepresentation(title: LocalizedStringResource("Sleep", table: "Widget")),
        .steps: DisplayRepresentation(title: LocalizedStringResource("Steps", table: "Widget")),
        .exercise: DisplayRepresentation(title: LocalizedStringResource("Exercise minutes", table: "Widget")),
    ]
    #endif
}
