import Foundation
import UIKit

/// Live state of a Diagnostics history export, owned by the engine.
struct HistoryExportProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// Waiting for the HealthKit read-access request to return.
        case requestingAccess
        /// "All time" discovery and planning.
        case discovering
        /// Reading one chunk: its channel and start.
        case reading(HistoryChunk.Channel, Date)
        case finished
        case cancelled
        /// Stopped because the app went to the background.
        case interrupted
        case failed
    }

    var phase: Phase
    /// Chunks processed (written or empty), of `planned`.
    var done = 0
    /// Planned windows × channels.
    var planned = 0
    /// Requests written to the archive.
    var written = 0
    /// Archive bytes written so far.
    var bytes: Int64 = 0
    /// The job's time zone, for month labels.
    var timeZoneID: String?

    var isRunning: Bool {
        switch phase {
        case .requestingAccess, .discovering, .reading: return true
        case .finished, .cancelled, .interrupted, .failed: return false
        }
    }
}

/// Why an export stopped before it finished.
enum HistoryExportStop: Error, Equatable, Sendable { case user, background }

/// Localized progress texts shared by the export and the history upload.
enum HistoryProgressText {
    static func channel(_ channel: HistoryChunk.Channel, bundle: Bundle = .main, locale: Locale = .current) -> String {
        switch channel {
        case .sleep: return String(localized: "Sleep", bundle: bundle, locale: locale)
        case .metrics: return String(localized: "Metrics", bundle: bundle, locale: locale)
        case .workouts: return String(localized: "Workouts", bundle: bundle, locale: locale)
        }
    }

    /// "March 2019" in the given locale and time zone.
    static func month(_ date: Date, timeZone: TimeZone, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("LLLLyyyy")
        return formatter.string(from: date)
    }

    /// "Metrics · March 2019": what is being read now.
    static func detail(_ channel: HistoryChunk.Channel, _ start: Date, timeZone: TimeZone,
                       bundle: Bundle = .main, locale: Locale = .current) -> String {
        "\(self.channel(channel, bundle: bundle, locale: locale)) · \(month(start, timeZone: timeZone, locale: locale))"
    }

    /// "37 of ~390".
    static func count(done: Int, planned: Int, bundle: Bundle = .main, locale: Locale = .current) -> String {
        String(localized: "\(done) of ~\(planned)", bundle: bundle, locale: locale)
    }

    /// "12.3 MB written".
    static func bytes(_ bytes: Int64, bundle: Bundle = .main, locale: Locale = .current) -> String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "\(size) written", bundle: bundle, locale: locale)
    }

    /// The headline of a running export.
    static func headline(_ progress: HistoryExportProgress, bundle: Bundle = .main, locale: Locale = .current) -> String {
        switch progress.phase {
        case .requestingAccess: return String(localized: "Waiting for Health access…", bundle: bundle, locale: locale)
        case .discovering: return String(localized: "Reading HealthKit…", bundle: bundle, locale: locale)
        case .reading: return count(done: progress.done, planned: progress.planned, bundle: bundle, locale: locale)
        case .finished: return String(localized: "\(progress.written) requests exported", bundle: bundle, locale: locale)
        case .cancelled: return String(localized: "Export cancelled.", bundle: bundle, locale: locale)
        case .interrupted:
            return String(localized: "Export stopped: the app went to the background.", bundle: bundle, locale: locale)
        case .failed: return String(localized: "Export failed.", bundle: bundle, locale: locale)
        }
    }
}

/// Keeps the screen on while a long foreground job runs.
@MainActor
protocol ScreenAwakeControlling: AnyObject {
    func begin()
    func end()
}

/// Disables the idle timer and restores the previous value afterwards.
@MainActor
final class IdleTimerScreenAwake: ScreenAwakeControlling {
    private var previous: Bool?

    func begin() {
        guard previous == nil else { return }
        previous = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func end() {
        guard let previous else { return }
        UIApplication.shared.isIdleTimerDisabled = previous
        self.previous = nil
    }
}

/// Does nothing (injected engines and tests record it instead).
@MainActor
final class NoScreenAwake: ScreenAwakeControlling {
    private(set) var beginCount = 0
    private(set) var endCount = 0
    var isAwake: Bool { beginCount > endCount }
    func begin() { beginCount += 1 }
    func end() { endCount += 1 }
}
