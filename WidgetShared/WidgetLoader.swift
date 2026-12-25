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
    var fetch: @Sendable (URLRequest) async throws -> (Data, Int) = { try await ServerRequest.send($0) }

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
        case 404:
            // The proxy answers 404 too while the server is being updated.
            guard Self.isFromServer(data) else { return fallback() }
            // A server without this screen.
            clear()
            return Result(source: .empty, refreshAfter: 6 * 60 * 60)
        default: return fallback()
        }
    }

    private func fallback() -> Result {
        Result(source: stored().map(Result.Source.content) ?? .empty, refreshAfter: Self.retry)
    }

    /// The server explains a refusal in JSON, a proxy in plain text or HTML.
    private static func isFromServer(_ data: Data) -> Bool {
        struct Refusal: Decodable { let error: String }
        return (try? JSONDecoder().decode(Refusal.self, from: data)) != nil
    }

    /// No `lang`: the server answers in the language of the reports.
    static func request(_ connection: WidgetConnection) -> URLRequest {
        ServerRequest.make(connection, path: "api/screens/widget", query: [URLQueryItem(name: "catalog", value: "5")])
    }
}
