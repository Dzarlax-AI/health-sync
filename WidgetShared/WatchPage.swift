import Foundation

/// Every number of the watch: the ids of the server's answer. `WidgetMetric`
/// has the same ones, but only on the watch.
nonisolated enum WatchMetric: String, CaseIterable, Sendable {
    case energy, recovery, sleep, steps, exercise, load, pulse = "resting_hr", hrv, oxygen = "spo2"

    /// The server says something about these: "as usual", "more than usual".
    var isTile: Bool { [.load, .pulse, .hrv, .oxygen].contains(self) }

    func value(in content: WidgetContent) -> WidgetContent.Value? {
        (content.values + content.tiles).first { $0.id == rawValue }
    }
}

/// The pages of the watch app and the values on each of them. A value the
/// server does not send is left out; the server's order of pages does not matter here.
nonisolated enum WatchPage: String, CaseIterable, Sendable {
    case today, night, vitals, movement

    var metrics: [WatchMetric] {
        switch self {
        case .today: [.energy]
        case .night: [.recovery, .sleep]
        case .vitals: [.pulse, .hrv, .oxygen]
        case .movement: [.load, .steps, .exercise]
        }
    }

    /// Where a tap on the complication with this number leads.
    init(showing metric: WatchMetric) {
        self = Self.allCases.first { $0.metrics.contains(metric) } ?? .today
    }

    func values(of content: WidgetContent) -> [WidgetContent.Value] {
        metrics.compactMap { $0.value(in: content) }
    }

    /// The link from a number on the watch face to its page.
    static func link(to metric: WatchMetric) -> URL {
        URL(string: "healthsync-watch://metric/\(metric.rawValue)")!
    }

    /// Nil for any other link.
    init?(link: URL) {
        let path = link.pathComponents
        guard link.scheme == "healthsync-watch", link.host() == "metric", path.count == 2,
              let metric = WatchMetric(rawValue: path[1]) else { return nil }
        self.init(showing: metric)
    }
}
