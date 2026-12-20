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

    /// The window of `days` calendar days ending on the device's today. One
    /// helper for every screen that asks the server for "the last N days".
    static func endingToday(days: Int, now: Date = Date(), timeZone: TimeZone = .current) -> Self {
        let today = iso(now, timeZone: timeZone)
        return ending(at: today, days: max(1, days)) ?? Self(from: today, to: today)!
    }

    /// Number of calendar days in the window, both ends included.
    var dayCount: Int? {
        guard let start = Self.date(from), let end = Self.date(to),
              let days = Self.calendar.dateComponents([.day], from: start, to: end).day else { return nil }
        return days + 1
    }

    var caption: String {
        guard let start = Self.date(from), let end = Self.date(to) else { return "" }
        return DisplayFormat.dayRange(from: start, to: end)
    }
}

/// Detects whether a server resolved a day-count or latest-night request
/// itself (health_dashboard #350) or answered its default window.
enum ServerWindow {
    static func honors(days: Int, from: String?, to: String?) -> Bool {
        guard let from, let to, let window = MetricDateWindow(from: from, to: to) else { return false }
        return window.dayCount == days
    }

    /// `latest=1` returns at most one night and `from == to`.
    static func honorsLatest(from: String?, to: String?, nights: Int) -> Bool {
        if nights > 1 { return false }
        guard let from, let to else { return nights == 0 }
        return from == to
    }
}

@MainActor
@Observable
final class MetricDetailController {
    private(set) var points: [DataPoint] = []
    private(set) var aggregation: String?
    /// Server-computed stats for `points`; nil on servers without it.
    private(set) var summary: MetricDataSummary?
    private(set) var displayedWindow: MetricDateWindow?
    /// Server display bounds for the value axis; nil leaves the app's scale.
    private(set) var axis: DashboardChartScale.AxisHint?
    private(set) var availableRange: MetricDateWindow?
    /// The newest value and its day, looked up only when the window has no
    /// points, so the page shows the last known value instead of an empty block.
    private(set) var latest: LatestValue?
    private(set) var isLoading = false
    private(set) var loadError: DashboardError?
    private var requestID: UUID?
    private var appliedIdentity: String?
    /// Loads one window. A non-nil day count asks the server for "the last N
    /// days" in the account time zone instead of the device-computed window.
    private let data: @MainActor (String, MetricDateWindow, Int?) async throws -> MetricDataResponse
    private let range: @MainActor (String) async throws -> MetricDateRange
    private let latestLookup: @MainActor (String) async throws -> LatestValue?
    private let context: @MainActor () throws -> String

    init(data: @escaping @MainActor (String, MetricDateWindow, Int?) async throws -> MetricDataResponse = { metric, window, days in
        if let days { return try await ServerClient.shared.metricData(name: metric, days: days, bucket: "day") }
        return try await ServerClient.shared.metricData(name: metric, from: window.from, to: window.to, bucket: "day")
    }, range: @escaping @MainActor (String) async throws -> MetricDateRange = {
        try await ServerClient.shared.metricRange(name: $0)
    }, latest: @escaping @MainActor (String) async throws -> LatestValue? = {
        try await ServerClient.shared.latestMetricValue(name: $0)
    }, context: @escaping @MainActor () throws -> String = { try ServerClient.shared.dashboardContext() }) {
        self.data = data
        self.range = range
        self.latestLookup = latest
        self.context = context
    }

    /// `currentDays` marks the current period: the server resolves it and
    /// echoes the window it used, which then labels the chart.
    func load(metric: String, window: MetricDateWindow, currentDays: Int? = nil, quiet: Bool = false) async {
        guard !Task.isCancelled, !quiet || requestID == nil else { return }
        let id = UUID()
        requestID = id
        defer {
            if requestID == id {
                requestID = nil
                isLoading = false
            }
        }
        if !quiet {
            isLoading = true
            loadError = nil
            availableRange = nil
            latest = nil
        }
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
                if quiet { PostSyncFixture.automaticRead("metric") }
                response = try await data(metric, window, currentDays)
            } catch {
                if mayPublish(), !DashboardError.keepMetricOnFailure(error, quiet: quiet) {
                    availableRange = nil
                    latest = nil
                    loadError = DashboardError.make(error)
                }
                return
            }
            guard mayPublish() else { return }
            loadError = nil
            points = response.points ?? []
            if !points.isEmpty { latest = nil }
            aggregation = response.agg
            summary = response.summary
            axis = DashboardChartScale.AxisHint(min: response.axisMin, max: response.axisMax).nonEmpty
            displayedWindow = (currentDays != nil ? response.window : nil) ?? window
            isLoading = false
            // Bounds enrich both the stats card and empty history navigation.
            let bounds = await readRange(metric)
            guard mayPublish() else { return }
            if !quiet || bounds != nil { availableRange = bounds }
            if points.isEmpty {
                let value = await readLatest(metric, bounds: bounds)
                if mayPublish(), !quiet || value != nil { latest = value }
            }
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
        summary = nil
        axis = nil
        availableRange = nil
        latest = nil
        displayedWindow = nil
        appliedIdentity = nil
    }

    /// The newest known value: the server's latest lookup, else the day the
    /// server says the data ends on.
    private func readLatest(_ metric: String, bounds: MetricDateWindow?) async -> LatestValue? {
        if let value = try? await latestLookup(metric), value.value.isFinite, LatestDating.day(value.date) != nil {
            return value
        }
        guard let bounds, let one = MetricDateWindow(from: bounds.to, to: bounds.to),
              let response = try? await data(metric, one, nil),
              let point = response.points?.last, point.qty.isFinite else { return nil }
        return LatestValue(metric: metric, value: response.summary?.last ?? point.qty, unit: "", date: point.date)
    }

    private func readRange(_ metric: String) async -> MetricDateWindow? {
        guard let value = try? await range(metric) else { return nil }
        return MetricDateWindow(from: value.min, to: value.max)
    }
}

/// Formats the server's `/api/metrics/data` summary for the stats card. A
/// missing summary or field renders as "—"; nothing is derived from points.
struct MetricStatsPresentation: Equatable {
    let last: String
    let avg: String
    let min: String
    let max: String

    static let placeholder = "—"

    init(summary: MetricDataSummary?, unit: String) {
        func text(_ value: Double?) -> String {
            guard let value, value.isFinite else { return Self.placeholder }
            let number = Self.format(value)
            return unit.isEmpty ? number : "\(number) \(unit)"
        }
        last = text(summary?.last)
        avg = text(summary?.avg)
        min = text(summary?.min)
        max = text(summary?.max)
    }

    /// Compact value formatter:
    /// - Integers (e.g. step counts) → no decimals.
    /// - Sub-100 floats → 1 decimal place.
    /// - Larger floats → 0 decimals.
    static func format(_ v: Double) -> String {
        DisplayFormat.number(v)
    }
}
