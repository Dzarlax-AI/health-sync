import Foundation

/// Why a sync attempt failed. `SyncFailure.message` and sync history keep the
/// English `diagnosticMessage` for diagnostics; views show `localizedMessage`.
enum SyncFailureReason: Equatable {
    case configurationMissing
    case testModeDisabled
    case noAcknowledgement
    case partialWorkoutUpload
    case authenticationRejected
    case httpStatus(Int)
    case network
    case deviceLocked
    case healthUnavailable
    case healthSyncFailed
    case apiKeyUnavailable
    case stateNotSaved
    case cancelled
    case retryScheduled
    case oversized(Int)
    case historyNoReadableData

    var diagnosticMessage: String {
        switch self {
        case .configurationMissing: return "Configure the server URL and API key"
        case .testModeDisabled: return "Connection testing is disabled in test mode"
        case .noAcknowledgement: return "Server did not confirm the upload"
        case .partialWorkoutUpload: return "Server reported a partial workout upload"
        case .authenticationRejected: return "Server rejected authentication"
        case .httpStatus(let code): return "Server returned HTTP \(code)"
        case .network: return "Network request failed"
        case .deviceLocked: return "Device is locked"
        case .healthUnavailable: return "Health data is unavailable"
        case .healthSyncFailed: return "Health data sync failed"
        case .apiKeyUnavailable: return "API key temporarily unavailable"
        case .stateNotSaved: return "Unable to save sync state"
        case .cancelled: return "Sync was cancelled"
        case .retryScheduled: return "Retry scheduled"
        case .oversized(let count): return "Server rejected \(count) oversized upload(s); retrying later"
        case .historyNoReadableData: return "No Health data could be read for the history upload"
        }
    }

    private static let fixed: [SyncFailureReason] = [
        .configurationMissing, .testModeDisabled, .noAcknowledgement, .partialWorkoutUpload,
        .authenticationRejected, .network, .deviceLocked, .healthUnavailable, .healthSyncFailed,
        .apiKeyUnavailable, .stateNotSaved, .cancelled, .retryScheduled, .historyNoReadableData,
    ]

    /// Recognizes a stored diagnostic message, including history written by
    /// earlier app versions.
    init?(diagnosticMessage raw: String) {
        let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = Self.fixed.first(where: { $0.diagnosticMessage == message }) {
            self = match
            return
        }
        // Older builds stored this one already localized.
        if message == String(localized: "API key temporarily unavailable") {
            self = .apiKeyUnavailable
            return
        }
        if let code = Self.number(in: message, prefix: "Server returned HTTP ", suffix: "") {
            self = .httpStatus(code)
            return
        }
        if let count = Self.number(in: message, prefix: "Server rejected ",
                                   suffix: " oversized upload(s); retrying later") {
            self = .oversized(count)
            return
        }
        return nil
    }

    private static func number(in message: String, prefix: String, suffix: String) -> Int? {
        guard message.hasPrefix(prefix), message.hasSuffix(suffix),
              message.count > prefix.count + suffix.count else { return nil }
        let digits = message.dropFirst(prefix.count).dropLast(suffix.count)
        guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
    }

    var localizedMessage: String { localizedMessage(bundle: .main, locale: .current) }

    func localizedMessage(bundle: Bundle, locale: Locale) -> String {
        switch self {
        case .configurationMissing:
            return String(localized: "Add the server URL and API key in Settings.", bundle: bundle, locale: locale)
        case .testModeDisabled:
            return String(localized: "Connection testing is turned off in test mode.", bundle: bundle, locale: locale)
        case .noAcknowledgement:
            return String(localized: "The server did not confirm the upload.", bundle: bundle, locale: locale)
        case .partialWorkoutUpload:
            return String(localized: "The server accepted only part of the workout upload.", bundle: bundle, locale: locale)
        case .authenticationRejected:
            return String(localized: "The server no longer accepts this sign-in. Sign in again in Settings. Data that has not been sent is kept.", bundle: bundle, locale: locale)
        case .httpStatus(let code):
            if code == 429 { return String(localized: "The server is busy. The app will try again later.", bundle: bundle, locale: locale) }
            if code == 408 || code >= 500 {
                return String(localized: "The server is temporarily unavailable (HTTP \(code)). The app will try again.", bundle: bundle, locale: locale)
            }
            return String(localized: "The server rejected the upload (HTTP \(code)).", bundle: bundle, locale: locale)
        case .network:
            return String(localized: "Could not reach the server. Check your internet connection.", bundle: bundle, locale: locale)
        case .deviceLocked:
            return String(localized: "Unlock your iPhone to continue syncing.", bundle: bundle, locale: locale)
        case .healthUnavailable:
            return String(localized: "Apple Health data is not available right now.", bundle: bundle, locale: locale)
        case .healthSyncFailed:
            return String(localized: "Apple Health data could not be read.", bundle: bundle, locale: locale)
        case .apiKeyUnavailable:
            return String(localized: "The API key is temporarily unavailable. Unlock your iPhone and try again.", bundle: bundle, locale: locale)
        case .stateNotSaved:
            return String(localized: "Sync progress could not be saved on this device.", bundle: bundle, locale: locale)
        case .cancelled:
            return String(localized: "The sync was stopped before it finished.", bundle: bundle, locale: locale)
        case .retryScheduled:
            return String(localized: "The app will try again shortly.", bundle: bundle, locale: locale)
        case .oversized(let count):
            return String(localized: "The server rejected \(count) oversized uploads. The app will try again later.", bundle: bundle, locale: locale)
        case .historyNoReadableData:
            return String(localized: "No Apple Health data could be read. Check that Health Sync may read your data in the Health app, then try again.", bundle: bundle, locale: locale)
        }
    }
}

extension SyncFailure {
    init(_ code: Code, _ reason: SyncFailureReason) {
        self.init(code: code, message: reason.diagnosticMessage)
    }

    /// User-facing text in the app language. Unknown messages fall back to a
    /// generic text for the failure code instead of showing English.
    var localizedMessage: String {
        if let reason = SyncFailureReason(diagnosticMessage: message) { return reason.localizedMessage }
        return Self.fallbackReason(for: code).localizedMessage
    }

    static func fallbackReason(for code: Code) -> SyncFailureReason {
        switch code {
        case .configuration: return .configurationMissing
        case .authorization: return .authenticationRejected
        case .transport: return .network
        case .rejectedAck: return .noAcknowledgement
        case .partialAck: return .partialWorkoutUpload
        case .statePersistence: return .stateNotSaved
        case .healthData: return .healthSyncFailed
        case .locked: return .deviceLocked
        case .credentialsUnavailable: return .apiKeyUnavailable
        case .cancelled: return .cancelled
        }
    }
}

enum SyncFailurePresentation {
    /// Sync history stores only the diagnostic message. Known messages are
    /// localized; anything else is shown as stored.
    static func historyMessage(_ stored: String) -> String {
        SyncFailureReason(diagnosticMessage: stored)?.localizedMessage ?? stored
    }
}
