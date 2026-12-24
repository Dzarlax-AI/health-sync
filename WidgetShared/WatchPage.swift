import Foundation

/// The pages of the watch app and the values on each of them. A value the
/// server does not send is left out; the server's order of pages does not matter here.
nonisolated enum WatchPage: String, CaseIterable, Sendable {
    case today, night, movement

    var metrics: [WidgetMetric] {
        switch self {
        case .today: [.energy]
        case .night: [.recovery, .sleep]
        case .movement: [.steps, .exercise]
        }
    }

    /// Where a tap on the complication with this number leads.
    init(showing metric: WidgetMetric) {
        self = Self.allCases.first { $0.metrics.contains(metric) } ?? .today
    }

    func values(of content: WidgetContent) -> [WidgetContent.Value] {
        metrics.compactMap { metric in content.values.first { $0.id == metric.rawValue } }
    }

    /// The link from a number on the watch face to its page.
    static func link(to metric: WidgetMetric) -> URL {
        URL(string: "healthsync-watch://metric/\(metric.rawValue)")!
    }

    /// Nil for any other link.
    init?(link: URL) {
        let path = link.pathComponents
        guard link.scheme == "healthsync-watch", link.host() == "metric", path.count == 2,
              let metric = WidgetMetric(rawValue: path[1]) else { return nil }
        self.init(showing: metric)
    }
}
