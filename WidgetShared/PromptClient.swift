import Foundation

/// A question of the server that waits for an answer, with its text and options.
nonisolated struct OpenPrompt: Codable, Equatable, Identifiable, Sendable {
    struct Option: Codable, Equatable, Identifiable, Sendable {
        let id, label: String
    }

    let id: String
    let kind: String?
    let title: String
    let options: [Option]
    var expires: String? = nil

    /// The server writes fractions of a second when there are any.
    var expiresAt: Date? {
        expires.flatMap { (try? Date($0, strategy: .iso8601)) ?? (try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) }
    }

    enum CodingKeys: String, CodingKey {
        case id = "prompt_id"
        case kind, title, options
        case expires = "expires_at"
    }
}

/// Reads and answers the questions with the shared copy of the connection.
/// The server keeps the first answer, so repeating a request is safe.
nonisolated struct PromptClient: Sendable {
    enum Outcome: Equatable, Sendable {
        /// `answer` is what the server keeps; it may have come earlier from another device.
        case saved(answer: String, unread: Int?)
        /// The question is not open any more.
        case closed
        /// The server does not accept the key.
        case refused
        case failed
    }

    enum Channel: String, Sendable { case app = "ios_app", notification = "ios_push", widget = "ios_widget" }

    /// iOS gives about 30 seconds after an action in a notification: three
    /// requests and the pauses between them have to fit.
    static let timeout: TimeInterval = 7
    static let pauses: [Duration] = [.seconds(1), .seconds(3)]

    var fetch: @Sendable (URLRequest) async throws -> (Data, Int) = { try await ServerRequest.send($0, limit: $0.timeoutInterval) }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// Before the second attempt, the third and so on.
    var pauses = Self.pauses

    /// Asked before every attempt: the account or "View only" may change in a pause.
    var mayTry: @Sendable () async -> Bool = { true }

    /// Nil: no readable answer. Without `language` the server uses the language of the reports.
    func open(_ connection: WidgetConnection, language: String? = nil) async -> [OpenPrompt]? {
        struct Reply: Decodable { let prompts: [OpenPrompt] }
        var request = ServerRequest.make(connection, path: "api/inbox/pending",
                                         query: language.map { [URLQueryItem(name: "lang", value: $0)] } ?? [])
        request.setValue("2", forHTTPHeaderField: "X-Health-Inbox-Contract")
        guard let (data, status) = try? await fetch(request), status == 200 else { return nil }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.prompts
    }

    func answer(_ answer: String, to promptID: String, from channel: Channel, _ connection: WidgetConnection) async -> Outcome {
        guard let request = Self.request(answer, to: promptID, from: channel, connection) else { return .failed }
        for attempt in 0...pauses.count {
            if attempt > 0, (try? await sleep(pauses[attempt - 1])) == nil { return .failed }
            guard await mayTry() else { return .failed }
            guard let (data, status) = try? await fetch(request) else { continue }
            switch status {
            case 200: return Self.saved(data, sent: answer)
            case 409: return .closed
            case 401, 403: return .refused
            // The server is restarting or too busy; anything else would repeat.
            // While it is being updated the proxy answers 404, the same as the
            // server does for a question it does not know.
            case 404, 429, 500...: continue
            default: return .failed
            }
        }
        return .failed
    }

    private static func request(_ answer: String, to promptID: String, from channel: Channel, _ connection: WidgetConnection) -> URLRequest? {
        // The id comes from a push and becomes a part of the address.
        guard UUID(uuidString: promptID) != nil,
              let body = try? JSONEncoder().encode(["answer": answer, "channel": channel.rawValue]) else { return nil }
        var request = ServerRequest.make(connection, path: "api/prompts/\(promptID)/answer", timeout: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "X-Health-Inbox-Contract")
        return request
    }

    private static func saved(_ data: Data, sent: String) -> Outcome {
        struct Reply: Decodable {
            let answer: String
            let unread: Int?
            enum CodingKeys: String, CodingKey { case answer, unread = "unread_count" }
        }
        // A login page in front of the server may answer 200 as well.
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return .failed }
        return .saved(answer: reply.answer, unread: reply.unread)
    }
}
