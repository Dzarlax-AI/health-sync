import SwiftUI

/// Keep complete stage names together as the available width and text size change.
struct SleepStageLegend: View {
    let hasUnspecified: Bool
    var nightStyle = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), alignment: .leading), count: dynamicTypeSize >= .xxxLarge ? 1 : 2),
                  alignment: .leading, spacing: .dsSpacingSm) {
            item("Deep")
            item("Core")
            item("REM")
            if hasUnspecified { item(SleepNight.unspecifiedStage) }
            item("Awake")
        }
    }

    /// Visible name of a stage series key. The unstaged band is "Unspecified
    /// sleep", never "Asleep", which is the word of the Sleep tab itself.
    static func label(for stage: String) -> LocalizedStringKey {
        switch stage {
        case "Deep": return "Deep"
        case "Core": return "Core"
        case "REM": return "REM"
        case SleepNight.unspecifiedStage: return "Unspecified sleep"
        default: return "Awake"
        }
    }

    static func color(for stage: String) -> Color {
        switch stage {
        case "Deep": return .dsSleep
        case "Core": return .dsSleepStageCore
        case "REM": return .dsCardio
        case SleepNight.unspecifiedStage: return .dsSleepUnspecified
        default: return .dsSleepStageAwake
        }
    }

    private func item(_ stage: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Self.color(for: stage)).frame(width: 8, height: 8)
            Text(Self.label(for: stage))
                .font(.dsCaption)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(nightStyle ? Color.dsSleepNightTextSecondary : Color.dsHorizonTextSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("stage-legend-\(stage)")
    }
}
