import Foundation

/// Requests of the parts that live outside the app: widgets, the watch and the
/// notification extension.
nonisolated enum ServerRequest {
    static func make(_ connection: WidgetConnection, path: String, query: [URLQueryItem] = [],
                     timeout: TimeInterval = 10) -> URLRequest {
        var url = connection.endpoint.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(connection.key, forHTTPHeaderField: "X-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// `limit`: for the whole request; its own timeout only limits a pause in it.
    static func send(_ request: URLRequest, limit: TimeInterval? = nil) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        if let limit { configuration.timeoutIntervalForResource = limit }
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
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
