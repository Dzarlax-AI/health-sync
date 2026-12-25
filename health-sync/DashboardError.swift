import SwiftUI

/// User-facing presentation of a failed dashboard request. The message is
/// localized chrome; `detail` keeps a short technical hint for support and is
/// never an HTML body. Mapping only classifies transport and HTTP failures:
/// it carries no health or business rules.
nonisolated struct DashboardError: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case missingConfig, invalidURL, configurationChanged, viewerOnly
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

    static func isTemporary(_ error: Error) -> Bool {
        if let url = error as? URLError {
            switch url.code {
            case .cancelled, .badURL, .unsupportedURL, .httpTooManyRedirects, .redirectToNonExistentLocation,
                 .userAuthenticationRequired, .cannotDecodeContentData, .cannotDecodeRawData, .cannotParseResponse:
                return false
            default: return true
            }
        }
        if case ServerError.http(let code, _) = error {
            return code == 429 || (500...599).contains(code) || (code == 404 && !ServerError.isMissingScreen(error))
        }
        return false
    }

    /// Only a transient failure behind visible data can go unnoticed.
    static func shouldPublish(_ error: Error, quiet: Bool, hasData: Bool) -> Bool {
        if isCancellation(error) { return false }
        guard quiet && hasData else { return true }
        if case ServerError.http(408, _) = error { return false }
        return !isTemporary(error)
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
        String(localized: "The server no longer accepts this sign-in. Sign in again in Settings.")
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
        case .viewerOnly:
            return .init(kind: .viewerOnly, message: error.localizedDescription, detail: nil)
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

extension DashboardError {
    /// Failures that only a change in Settings can fix: retrying the same
    /// request cannot help, so the UI offers the way to Settings instead.
    var needsSettings: Bool {
        switch kind {
        case .missingConfig, .invalidURL, .unauthorized: return true
        default: return false
        }
    }
}

/// Opens the server connection fields in Settings. ContentView installs it;
/// without it (previews, pushed screens outside the tab view) the shared
/// blocks fall back to Retry only.
struct OpenServerSettingsAction {
    let action: @MainActor () -> Void
    @MainActor func callAsFunction() { action() }
}

extension EnvironmentValues {
    @Entry var openServerSettings: OpenServerSettingsAction?
}

/// Shared "no server yet" state for every dashboard tab: a neutral icon, one
/// sentence and a "Connect server" action that opens Settings.
struct DashboardNotConfiguredBlock: View {
    var message: LocalizedStringKey = "Connect a server to see your health data."
    var minHeight: CGFloat = 240
    var connectIdentifier = "dashboard-connect-server"
    @Environment(\.openServerSettings) private var openServerSettings

    var body: some View {
        DashboardStateBlock(symbol: "server.rack", minHeight: minHeight) {
            Text(message)
        } actions: {
            if let openServerSettings {
                Button("Connect server", systemImage: "server.rack") { openServerSettings() }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .accessibilityIdentifier(connectIdentifier)
            }
        }
    }
}

/// Shared empty state: neutral icon and one sentence of chrome.
struct DashboardEmptyBlock: View {
    let message: LocalizedStringKey
    var symbol = "tray"
    var minHeight: CGFloat = 240

    var body: some View {
        DashboardStateBlock(symbol: symbol, minHeight: minHeight) {
            Text(message)
        } actions: {
            EmptyView()
        }
    }
}

/// Shared loading state for a whole page or card.
struct DashboardLoadingBlock: View {
    var minHeight: CGFloat = 240

    var body: some View {
        ProgressView()
            .accessibilityLabel("Loading")
            .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}

/// Layout shared by the empty, not-configured and error blocks so they keep
/// one icon size, font and spacing on every screen.
struct DashboardStateBlock<Message: View, Actions: View>: View {
    let symbol: String
    var tint: Color = .dsHorizonTextSecondary
    var minHeight: CGFloat = 240
    @ViewBuilder let message: () -> Message
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: .dsSpacingSm) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            message()
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            actions()
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }
}

/// Error state with the technical detail as a secondary caption. A missing
/// configuration renders the shared not-configured block; other settings
/// failures offer "Open Settings" instead of a Retry that cannot help.
/// Dynamic text is rendered verbatim: it is never a localization key.
struct DashboardErrorBlock: View {
    let error: DashboardError
    var minHeight: CGFloat = 240
    var retryIdentifier = "dashboard-error-retry"
    var connectIdentifier = "dashboard-connect-server"
    let retry: () -> Void
    @Environment(\.openServerSettings) private var openServerSettings

    var body: some View {
        if error.kind == .missingConfig {
            DashboardNotConfiguredBlock(minHeight: minHeight, connectIdentifier: connectIdentifier)
        } else {
            DashboardStateBlock(symbol: "exclamationmark.triangle", tint: .dsDanger, minHeight: minHeight) {
                VStack(spacing: .dsSpacingXs) {
                    Text(verbatim: error.message)
                    if let detail = error.detail {
                        Text(verbatim: detail).font(.dsCaption)
                    }
                }
            } actions: {
                if error.needsSettings, let openServerSettings {
                    Button("Open Settings") { openServerSettings() }
                        .buttonStyle(DSSecondaryButtonStyle())
                        .accessibilityIdentifier("dashboard-open-settings")
                } else {
                    Button("Retry", action: retry)
                        .buttonStyle(DSSecondaryButtonStyle())
                        .accessibilityIdentifier(retryIdentifier)
                }
            }
        }
    }
}
