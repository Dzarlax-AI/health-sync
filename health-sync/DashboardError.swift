import SwiftUI

/// User-facing presentation of a failed dashboard request. The message is
/// localized chrome; `detail` keeps a short technical hint for support and is
/// never an HTML body. Mapping only classifies transport and HTTP failures:
/// it carries no health or business rules.
struct DashboardError: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case missingConfig, invalidURL, configurationChanged
        case unauthorized, offline, serverUnavailable, unreachable
        case unexpectedResponse, other
    }

    let kind: Kind
    let message: String
    let detail: String?

    /// A superseded or cancelled load is not a failure to show the user.
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if (error as? URLError)?.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// Returns nil for cancellation so callers can simply skip publishing.
    static func make(_ error: Error) -> DashboardError? {
        if isCancellation(error) { return nil }
        if let server = error as? ServerError { return fromServer(server) }
        if let url = error as? URLError { return fromURL(url) }
        if error is DecodingError {
            return .init(kind: .unexpectedResponse, message: unexpectedMessage, detail: nil)
        }
        return .init(kind: .other,
                     message: String(localized: "Something went wrong. Please try again."),
                     detail: sanitized(error.localizedDescription))
    }

    private static var unexpectedMessage: String {
        String(localized: "The server returned an unexpected response.")
    }

    private static var authMessage: String {
        String(localized: "Access denied. Check the API key and server address in Settings.")
    }

    private static func fromServer(_ error: ServerError) -> DashboardError {
        switch error {
        case .missingConfig:
            return .init(kind: .missingConfig,
                         message: String(localized: "Server URL or API key is not configured"), detail: nil)
        case .invalidURL:
            return .init(kind: .invalidURL, message: String(localized: "Invalid server URL"), detail: nil)
        case .configurationChanged:
            return .init(kind: .configurationChanged,
                         message: String(localized: "Server configuration changed while the request was in flight"),
                         detail: nil)
        case .redirected:
            return .init(kind: .unauthorized, message: authMessage, detail: "HTTP redirect")
        case .http(let code, let body):
            let detail = ["HTTP \(code)", body.flatMap { sanitized($0) }].compactMap { $0 }.joined(separator: ": ")
            switch code {
            case 401, 403:
                return .init(kind: .unauthorized, message: authMessage, detail: detail)
            case 408:
                return .init(kind: .offline, message: offlineMessage, detail: detail)
            case 500...599:
                return .init(kind: .serverUnavailable,
                             message: String(localized: "The server is unavailable. Try again later."), detail: detail)
            default:
                return .init(kind: .unexpectedResponse, message: unexpectedMessage, detail: detail)
            }
        case .unexpectedContentType(let type, _):
            return .init(kind: .unexpectedResponse, message: unexpectedMessage,
                         detail: sanitized("Expected JSON, got \(type)"))
        case .decode(let reason, _):
            return .init(kind: .unexpectedResponse, message: unexpectedMessage, detail: sanitized(reason))
        }
    }

    private static var offlineMessage: String {
        String(localized: "No connection. Check your internet and try again.")
    }

    private static func fromURL(_ error: URLError) -> DashboardError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive:
            return .init(kind: .offline, message: offlineMessage, detail: sanitized(error.localizedDescription))
        default:
            return .init(kind: .unreachable,
                         message: String(localized: "Couldn't connect to the server. Check the server address in Settings."),
                         detail: sanitized(error.localizedDescription))
        }
    }

    /// Technical detail must never expose markup (an HTML error page) and is
    /// kept short enough for a caption.
    static func sanitized(_ text: String, limit: Int = 160) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("<") || trimmed.contains(">") { return nil }
        let oneLine = trimmed.split(whereSeparator: \.isNewline).joined(separator: " ")
        return oneLine.count > limit ? String(oneLine.prefix(limit)) + "…" : oneLine
    }
}

/// Error state with the technical detail as a secondary caption and a Retry
/// action. Dynamic text is rendered verbatim: it is never a localization key.
struct DashboardErrorBlock: View {
    let error: DashboardError
    var minHeight: CGFloat = 240
    let retry: () -> Void

    var body: some View {
        VStack(spacing: .dsSpacingSm) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 40))
                .foregroundStyle(Color.dsDanger)
            Text(verbatim: error.message)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.center)
            if let detail = error.detail {
                Text(verbatim: detail)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .multilineTextAlignment(.center)
            }
            Button("Retry", action: retry)
                .buttonStyle(DSSecondaryButtonStyle())
                .accessibilityIdentifier("dashboard-error-retry")
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}
