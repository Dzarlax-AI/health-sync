import Foundation

/// One-time history backfill for HealthKit types that were added after a user's
/// first sync. The sync cursor is shared across groups, so a type that appears
/// in a later release would otherwise only receive the regular three-day window.
nonisolated enum HealthKitBackfill {
    static let days = 365
    static let chunkDays = 30

    /// Quantity metrics introduced together with the category and State of Mind keys.
    static let newQuantityKeys: Set<String> = [
        "breathing_disturbances", "workout_effort_score",
        "estimated_workout_effort_score", "basal_body_temperature",
        "environmental_sound_reduction",
    ]

    /// Every key introduced in this release: the new quantities plus all
    /// cycle, symptom and mood keys (those are exactly `eventGrains`).
    static var introducedKeys: Set<String> {
        newQuantityKeys.union(HealthKitIngress.eventGrains.keys)
    }

    /// Every key the app reads, across all groups.
    static var allKeys: Set<String> {
        HealthKitManager.readKeys(for: Set(MetricGroup.allCases))
    }

    /// Keys the previous release already synced. Seeded once as "backfilled"
    /// so they are not fetched again.
    static var preexistingKeys: Set<String> {
        allKeys.subtracting(introducedKeys)
    }

    /// Keys still waiting for their 365-day backfill in the enabled groups.
    static func pendingKeys(done: Set<String>, groups: Set<MetricGroup>) -> Set<String> {
        HealthKitManager.readKeys(for: groups).subtracting(done)
    }

    /// Consecutive windows covering `days` days up to `end`, oldest first.
    static func windows(endingAt end: Date, calendar: Calendar = .current) -> [DateInterval] {
        var out: [DateInterval] = []
        var windowEnd = end
        let floor = calendar.date(byAdding: .day, value: -days, to: end) ?? end
        while windowEnd > floor {
            let start = max(calendar.date(byAdding: .day, value: -chunkDays, to: windowEnd) ?? floor, floor)
            out.append(DateInterval(start: start, end: windowEnd))
            windowEnd = start
        }
        return out.reversed()
    }
}
