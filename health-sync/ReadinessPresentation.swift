import Foundation

/// Presentation of server points only; scores and bands remain server-owned.
enum ReadinessPresentation {
    static func title(date: String, today: String) -> String {
        if MetricDateWindow.date(date) != nil, date == today {
            return String(localized: "Today’s readiness")
        }
        return String(localized: "Latest value")
    }

    static func dateCaption(_ value: String) -> String {
        guard let date = MetricDateWindow.date(value) else { return String(localized: "Date unavailable") }
        return DisplayFormat.day(date)
    }

    /// Describes the server's `change` across the range. When the server did
    /// not send one, a window with fewer than two points says there is no trend
    /// yet; otherwise nothing is shown (the app does not derive the delta).
    static func comparison(change: ReadinessChange?, pointCount: Int) -> String? {
        guard let change else {
            return pointCount < 2 ? String(localized: "No trend yet") : nil
        }
        let delta = change.delta
        if delta == 0 { return String(localized: "Unchanged from the start of this range") }
        // Whole-sentence keys keep agreement correct in ru/sr.
        return delta > 0
            ? String(localized: "\(abs(delta)) points higher than the start of this range")
            : String(localized: "\(abs(delta)) points lower than the start of this range")
    }
}
