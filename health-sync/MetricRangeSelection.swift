import Foundation

/// Date-only API bounds use calendar days, independently of device DST/offset.
struct MetricDateWindow: Hashable {
    let from: String
    let to: String

    init?(from: String, to: String) {
        guard Self.date(from) != nil, Self.date(to) != nil, from <= to else { return nil }
        self.from = from
        self.to = to
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    static func date(_ value: String) -> Date? {
        guard value.count == 10 else { return nil }
        let pieces = value.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.count == 3, pieces[0].count == 4, pieces[1].count == 2, pieces[2].count == 2,
              let year = Int(pieces[0]), year > 0, let month = Int(pieces[1]), let day = Int(pieces[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              iso(date) == value else { return nil }
        return date
    }

    static func iso(_ date: Date, timeZone: TimeZone = .gmt) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func ending(at end: String, days: Int, minimum: String? = nil) -> Self? {
        guard days > 0, let endDate = date(end),
              let start = calendar.date(byAdding: .day, value: -(days - 1), to: endDate) else { return nil }
        if let minimum, date(minimum) == nil || minimum > end { return nil }
        return Self(from: max(iso(start), minimum ?? iso(start)), to: end)
    }

    var caption: String {
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        guard let start = Self.date(from), let end = Self.date(to) else { return "" }
        return from == to ? start.formatted(format) : "\(start.formatted(format)) – \(end.formatted(format))"
    }
}

@MainActor
@Observable
final class MetricDetailController {
    private(set) var points: [DataPoint] = []
    private(set) var aggregation: String?
    private(set) var displayedWindow: MetricDateWindow?
    private(set) var availableRange: MetricDateWindow?
    private(set) var isLoading = false
    private(set) var loadError: DashboardError?
    private var requestID = UUID()
    private var appliedIdentity: String?
    private let data: @MainActor (String, MetricDateWindow) async throws -> MetricDataResponse
    private let range: @MainActor (String) async throws -> MetricDateRange
    private let context: @MainActor () throws -> String

    init(data: @escaping @MainActor (String, MetricDateWindow) async throws -> MetricDataResponse = {
        try await ServerClient.shared.metricData(name: $0, from: $1.from, to: $1.to, bucket: "day")
    }, range: @escaping @MainActor (String) async throws -> MetricDateRange = {
        try await ServerClient.shared.metricRange(name: $0)
    }, context: @escaping @MainActor () throws -> String = { try ServerClient.shared.dashboardContext() }) {
        self.data = data
        self.range = range
        self.context = context
    }

    func load(metric: String, window: MetricDateWindow) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        isLoading = true
        defer { if requestID == id { isLoading = false } }
        loadError = nil
        availableRange = nil
        do {
            let requestedContext = try context()
            let identity = requestedContext + "|" + metric
            if appliedIdentity != identity {
                clearChart()
                appliedIdentity = identity
            }
            func mayPublish() -> Bool {
                guard requestID == id, !Task.isCancelled else { return false }
                guard (try? context()) == requestedContext else {
                    clearChart()
                    loadError = DashboardError.make(ServerError.configurationChanged)
                    return false
                }
                return true
            }
            let response: MetricDataResponse
            do {
                response = try await data(metric, window)
            } catch {
                if mayPublish() { loadError = DashboardError.make(error) }
                return
            }
            guard mayPublish() else { return }
            points = response.points ?? []
            aggregation = response.agg
            displayedWindow = window
            isLoading = false
            // Bounds enrich both the stats card and empty history navigation.
            let bounds = await readRange(metric)
            if mayPublish() { availableRange = bounds }
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            if let mapped = DashboardError.make(error) {
                clearChart()
                loadError = mapped
            }
        }
    }

    private func clearChart() {
        points = []
        aggregation = nil
        availableRange = nil
        displayedWindow = nil
        appliedIdentity = nil
    }

    private func readRange(_ metric: String) async -> MetricDateWindow? {
        guard let value = try? await range(metric) else { return nil }
        return MetricDateWindow(from: value.min, to: value.max)
    }
}
