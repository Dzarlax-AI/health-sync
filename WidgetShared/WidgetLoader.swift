import Foundation

/// One run of the widget: asks the server, falls back to the last answer.
nonisolated struct WidgetLoader: Sendable {
    struct Result: Equatable, Sendable {
        enum Source: Equatable, Sendable { case content(WidgetContent), signedOut, empty }
        let source: Source
        let refreshAfter: TimeInterval

        func state(on date: Date, leading metric: WidgetMetric) -> WidgetState {
            switch source {
            case .content(let content): .content(content.shown(on: date).leading(with: metric))
            case .signedOut: .signedOut
            case .empty: .empty
            }
        }
    }

    static let refresh: TimeInterval = 30 * 60, retry: TimeInterval = 15 * 60

    /// What the loader needs from the store; tests replace it.
    var connection: @Sendable () -> WidgetStore.Connection = { WidgetStore.shared.connection() }
    var stored: @Sendable () -> WidgetContent? = { WidgetStore.shared.content() }
    var save: @Sendable (Data, WidgetConnection) -> Void = { WidgetStore.shared.saveContent($0, for: $1) }
    var clear: @Sendable () -> Void = { WidgetStore.shared.clearContent() }
    var fetch: @Sendable (URLRequest) async throws -> (Data, Int) = { try await WidgetLoader.send($0) }

    func load() async -> Result {
        let connection: WidgetConnection
        switch self.connection() {
        case .ready(let value): connection = value
        case .locked: return fallback()
        // The app asks for a refresh as soon as someone signs in.
        case .signedOut: return Result(source: .signedOut, refreshAfter: 6 * 60 * 60)
        }
        let answer = try? await fetch(Self.request(connection))
        // The answer belongs to the account that asked; it may have changed meanwhile.
        guard self.connection() == .ready(connection) else { return Result(source: .empty, refreshAfter: Self.retry) }
        guard let (data, status) = answer else { return fallback() }
        switch status {
        case 200:
            switch WidgetContent.reply(data) {
            case .content(let content):
                save(data, connection)
                return Result(source: .content(content), refreshAfter: Self.refresh)
            case .off:
                clear()
                return Result(source: .empty, refreshAfter: Self.refresh)
            case .unreadable: return fallback()
            }
        case 401, 403:
            clear()
            return Result(source: .signedOut, refreshAfter: Self.refresh)
        case 404: // A server without this screen.
            clear()
            return Result(source: .empty, refreshAfter: 6 * 60 * 60)
        default: return fallback()
        }
    }

    private func fallback() -> Result {
        Result(source: stored().map(Result.Source.content) ?? .empty, refreshAfter: Self.retry)
    }

    /// No `lang`: the server answers in the language of the reports.
    static func request(_ connection: WidgetConnection) -> URLRequest {
        var request = URLRequest(url: connection.endpoint.appending(path: "api/screens/widget")
            .appending(queryItems: [URLQueryItem(name: "catalog", value: "5")]),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(connection.key, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The key must not follow a redirect to another address.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
