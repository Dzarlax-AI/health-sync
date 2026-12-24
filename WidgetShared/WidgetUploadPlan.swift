#if os(iOS) // The watch only shows values.
import Foundation

/// What the app lets the widget send. The app writes it, the widget reads it.
/// No plan means the widget sends nothing: view only, background sync turned
/// off, or signed out.
nonisolated struct WidgetUploadPlan: Codable, Equatable, Sendable {
    /// `MetricGroup` raw values, never sleep: a night needs the app's journal.
    var groups: [String]
    /// When the app last sent readings.
    var appSentAt: Date?

    /// Several widgets run at almost the same moment, and the app may have just synced.
    static let pause: TimeInterval = 15 * 60
    /// Readings that a watch or ring hands over late still get through.
    static let overlap: TimeInterval = 2 * 60 * 60
    /// The extension has little time and memory; the app sends the rest.
    static let longest: TimeInterval = 12 * 60 * 60

    func allows(_ sent: Set<MetricGroup>) -> Bool { sent.isSubset(of: groups.compactMap(MetricGroup.init(rawValue:))) }

    /// The start of the readings to send now, nil while it is too early.
    /// `sentAt` and `triedAt` belong to the widget.
    func start(now: Date, sentAt: Date?, triedAt: Date?) -> Date? {
        guard !groups.isEmpty else { return nil }
        for moment in [appSentAt, triedAt] {
            if let moment, moment <= now, now.timeIntervalSince(moment) < Self.pause { return nil }
        }
        let known = [appSentAt, sentAt].compactMap { $0 }.filter { $0 <= now }.max()
        return max(known?.addingTimeInterval(-Self.overlap) ?? .distantPast, now.addingTimeInterval(-Self.longest))
    }
}

extension WidgetStore {
    private var shared: UserDefaults? { UserDefaults(suiteName: Self.group) }

    private func value<T: Decodable>(_ key: String) -> T? {
        shared?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    var uploadPlan: WidgetUploadPlan? { value("uploadPlan") }

    func setUploadPlan(_ plan: WidgetUploadPlan?) {
        shared?.set(plan.flatMap { try? JSONEncoder().encode($0) }, forKey: "uploadPlan")
        // Another account or a new permission starts anew.
        if plan == nil { shared?.removeObject(forKey: "uploadSentAt") }
    }

    var uploadSentAt: Date? {
        get { shared?.object(forKey: "uploadSentAt") as? Date }
        nonmutating set { shared?.set(newValue, forKey: "uploadSentAt") }
    }

    var uploadTriedAt: Date? {
        get { shared?.object(forKey: "uploadTriedAt") as? Date }
        nonmutating set { shared?.set(newValue, forKey: "uploadTriedAt") }
    }
}
#endif
