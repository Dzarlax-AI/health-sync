import Foundation

/// We don't want URLSession to silently follow `302 → /login` (HTML page) on
/// auth failure — that turns "you're not logged in" into "decode error" by the
/// time we read the body. Returning nil from this delegate aborts the redirect
/// and surfaces the original 302 to the caller.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
