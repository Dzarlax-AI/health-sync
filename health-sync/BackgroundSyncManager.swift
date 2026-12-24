import BackgroundTasks
import Foundation
import HealthKit
import UIKit

@MainActor
private final class HealthBackgroundObservers: HealthBackgroundObserving {
    private let store = HKHealthStore()
    private var queries: [HKObserverQuery] = []
    private var enabledTypes: Set<String> = []
    private let onUpdate: @MainActor @Sendable (HealthObserverCompletion, Bool, SyncReason) -> Void
    private let oxygen = HKQuantityType(.oxygenSaturation)
    private let types: [HKSampleType] = [HKQuantityType(.stepCount), HKQuantityType(.heartRate),
                                         HKQuantityType(.activeEnergyBurned), HKCategoryType(.sleepAnalysis),
                                         HKQuantityType(.oxygenSaturation)]

    init(onUpdate: @escaping @MainActor @Sendable (HealthObserverCompletion, Bool, SyncReason) -> Void) { self.onUpdate = onUpdate }

    func startObservers() {
        guard queries.isEmpty else { return }
        let onUpdate = self.onUpdate
        for type in types {
            let isOxygen = type == oxygen
            let query = HKObserverQuery(sampleType: type, predicate: nil) { @Sendable _, completion, error in
                let failed = error != nil
                let acknowledgement = HealthObserverCompletion(completion)
                Task { @MainActor [weak self] in
                    var reason = SyncReason.observer
                    if isOxygen, !failed, let self, await self.hasNewOxygenReading() { reason = .oxygenObserver }
                    onUpdate(acknowledgement, failed, reason)
                }
            }
            queries.append(query)
            store.execute(query)
        }
    }

    private func hasNewOxygenReading() async -> Bool {
        await OxygenWakeMark().hasNewReading { since, anchor in
            let query = HKAnchoredObjectQueryDescriptor(
                predicates: [.quantitySample(type: self.oxygen, predicate: HKQuery.predicateForSamples(withStart: since, end: nil))],
                // An unreadable anchor starts over, it must not look like a locked phone.
                anchor: anchor.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) })
            let result = try await query.result(for: self.store)
            return (!result.addedSamples.isEmpty,
                    try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true))
        }
    }

    func stopObservers() { queries.forEach { store.stop($0) }; queries.removeAll() }

    func enableDelivery() async -> Bool {
        for type in types where !enabledTypes.contains(type.identifier) {
            let success = await withCheckedContinuation { continuation in
                store.enableBackgroundDelivery(for: type, frequency: .immediate) { success, error in
                    continuation.resume(returning: success && error == nil)
                }
            }
            if success { enabledTypes.insert(type.identifier) }
        }
        return enabledTypes.count == types.count
    }

    func disableDelivery() async -> Bool {
        let success = await withCheckedContinuation { continuation in
            store.disableAllBackgroundDelivery { success, error in
                continuation.resume(returning: success && error == nil)
            }
        }
        // After any disable attempt, re-enable every type on the next on transition.
        enabledTypes.removeAll()
        return success
    }
}

/// Remembers up to which oxygen reading the app was woken. HealthKit also calls every
/// observer when the app launches; without the mark each launch would count as a new
/// reading. The mark is a HealthKit anchor, which follows the order in which readings
/// were stored: a reading that a ring delivers late, dated before one already known, is new too.
struct OxygenWakeMark {
    private static let anchorKey = "background.oxygenWakeAnchor", sinceKey = "background.oxygenWakeSince",
        pendingKey = "background.oxygenWakePending"
    var defaults = UserDefaults.standard
    var now = Date()

    /// `read` returns whether readings were added after the anchor, and the new anchor.
    /// It throws while the phone is locked. The reading that woke the app cannot be seen
    /// then, so the wake counts as a new one: its sync fails as locked and is repeated
    /// right after the unlock, instead of being skipped after a recent sync.
    func hasNewReading(read: (_ since: Date, _ anchor: Data?) async throws -> (added: Bool, anchor: Data)) async -> Bool {
        // An anchor belongs to one query, so its start stays fixed.
        let since = defaults.object(forKey: Self.sinceKey) as? Date ?? now.addingTimeInterval(-24 * 60 * 60)
        guard let result = try? await read(since, defaults.data(forKey: Self.anchorKey)) else { return true }
        if result.added { defaults.set(true, forKey: Self.pendingKey) }
        defaults.set(since, forKey: Self.sinceKey)
        defaults.set(result.anchor, forKey: Self.anchorKey)
        return defaults.bool(forKey: Self.pendingKey)
    }

    /// The anchor moves on before the sync runs. A reading whose sync iOS cut
    /// short stays pending, so the next oxygen wake is not skipped after a
    /// recent sync. An ordinary observer may be such a skipped run.
    func syncEnded(_ outcome: SyncOutcome, reason: SyncReason) {
        if outcome.wasAccepted, reason != .observer { defaults.removeObject(forKey: Self.pendingKey) }
    }
}

/// Completes the OS callback immediately on expiration, independent of how
/// quickly the underlying network or HealthKit operation responds to cancel.
@MainActor
final class BackgroundSyncRun {
    private var waiter: Task<Void, Never>?
    private let operation: () async -> SyncOutcome
    private let cancel: () -> Void
    private var completion: ((SyncOutcome) -> Void)?

    init(operation: @escaping () async -> SyncOutcome, cancel: @escaping () -> Void,
         completion: @escaping (SyncOutcome) -> Void) {
        self.operation = operation; self.cancel = cancel; self.completion = completion
    }
    func start() {
        guard waiter == nil, completion != nil else { return }
        waiter = Task { finish(await operation()) }
    }
    func expire() {
        guard completion != nil else { return }
        waiter?.cancel()
        cancel()
        finish(.cancelled)
    }
    private func finish(_ outcome: SyncOutcome) {
        let completion = self.completion
        self.completion = nil
        completion?(outcome)
        waiter = nil
    }
}

@MainActor
final class BackgroundSyncManager {
    static let shared = BackgroundSyncManager()
    static let taskIdentifier = "com.health-sync.background-sync"
    static let dailyResyncIdentifier = "com.health-sync.daily-resync"
    static let dailyResyncDaysBack = 7

    private lazy var observers = HealthBackgroundObservers { [weak self] completion, failed, reason in
        guard let self else { completion.finish(); return }
        self.handleObserver(completion: { _ in completion.finish() }, failed: failed, reason: reason)
    }
    private lazy var coordinator = BackgroundWorkCoordinator(scheduler: SystemBackgroundScheduler(),
                                                             observers: observers, diagnostics: .shared)
    private var settings: BackgroundSettings { UserDefaultsSyncConfiguration.shared.backgroundSettings }
    private let unlockRetry = BackgroundUnlockRetry()
    private init() {}

    func registerBGTask() {
        guard !SyncRuntime.isTestMode, !ViewerMode.isRequired else { return }
        for identifier in [Self.taskIdentifier, Self.dailyResyncIdentifier] {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
                MainActor.assumeIsolated { Self.shared.handleBGTask(task, daily: identifier == Self.dailyResyncIdentifier) }
            }
            if !registered { BackgroundSyncDiagnostics.shared.record(.registrationFailed) }
        }
    }

    func scheduleNextSync() { applyConfiguration() }
    func scheduleDailyResync() { applyConfiguration() }

    func applyConfiguration(retryDelivery: Bool = false) {
        guard !SyncRuntime.isTestMode, !ViewerMode.isRequired else { return }
        if !settings.enabled { unlockRetry.record(.disabled, intent: BackgroundRetryIntent()) }
        coordinator.apply(settings, retryDelivery: retryDelivery)
    }

    /// Called at launch, activation, and protected-data availability. Unlock
    /// notifications do not themselves guarantee that iOS launches this app.
    func recoverAfterUnlock(retryPending: Bool = true) {
        guard !SyncRuntime.isTestMode, !ViewerMode.isRequired else { return }
        if UIApplication.shared.isProtectedDataAvailable {
            do { try KeychainStore.shared.migrateAccessibility() }
            catch { BackgroundSyncDiagnostics.shared.record(.keyMigrationFailed) }
        }
        applyConfiguration(retryDelivery: true)
        if retryPending, let intent = unlockRetry.beginRecovery(enabled: settings.enabled,
                protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable) {
            BackgroundSyncDiagnostics.shared.record(.unlock)
            // What the locked phone could not send must not be skipped after a recent sync.
            handleObserver(completion: { _ in self.unlockRetry.finishRecovery() }, failed: false,
                           reason: .oxygenObserver, recordTrigger: false, intent: intent)
        }
    }

    private func recordOutcome(_ outcome: SyncOutcome, intent: BackgroundRetryIntent) {
        BackgroundSyncDiagnostics.shared.recordOutcome(outcome)
        unlockRetry.record(outcome, intent: intent)
    }

    private func execute(_ intent: BackgroundRetryIntent, reason: SyncReason, owner: UUID) async -> SyncOutcome {
        if let interval = intent.fullResync {
            return await SyncEngine.shared.syncFullDays(in: interval, reason: .dailyResync, owner: owner)
        }
        return await SyncEngine.shared.syncNow(reason: reason, owner: owner)
    }

    private func handleBGTask(_ task: BGTask, daily: Bool) {
        applyConfiguration(retryDelivery: true)
        let completion = BackgroundCompletion { task.setTaskCompleted(success: $0) }
        guard settings.enabled else { completion.finish(false); return }
        BackgroundSyncDiagnostics.shared.record(daily ? .dailyResync : .backgroundTask)
        let owner = UUID()
        let intent = daily ? BackgroundRetryIntent.daily(now: Date(), daysBack: Self.dailyResyncDaysBack) : BackgroundRetryIntent()
        let run = BackgroundSyncRun(operation: {
            await self.execute(intent, reason: .backgroundTask, owner: owner)
        }, cancel: { SyncEngine.shared.cancelCurrentSync(owner: owner) }, completion: { outcome in
            Self.shared.recordOutcome(outcome, intent: intent)
            completion.finish(outcome.wasAccepted)
        })
        task.expirationHandler = {
            Task { @MainActor in
                BackgroundSyncDiagnostics.shared.record(.expired)
                run.expire()
            }
        }
        run.start()
    }

    /// A silent push or the opened watch app. Someone waits for data, so this sync is
    /// not skipped after a recent one; a locked phone retries after the unlock.
    func handleSyncWake(from source: BackgroundSyncDiagnostics.Kind = .serverWake, completion: @escaping (Bool) -> Void) {
        let request = source == .watchWake ? BackgroundSyncDiagnostics.shared.watchAsked() : nil
        guard settings.enabled else {
            if let request { BackgroundSyncDiagnostics.shared.watchRequestEnded(request, .disabled) }
            completion(false)
            return
        }
        BackgroundSyncDiagnostics.shared.record(source)
        handleObserver(completion: completion, failed: false, reason: .backgroundTask, recordTrigger: false,
                       success: { outcome in
            guard let request else { return outcome.wasAccepted }
            BackgroundSyncDiagnostics.shared.watchRequestEnded(request, outcome)
            // The watch rereads the server also after a sync that failed halfway.
            return outcome.mayHaveReachedServer
        })
    }

    private func handleObserver(completion: @escaping (Bool) -> Void, failed: Bool, reason: SyncReason = .observer, recordTrigger: Bool = true,
                                intent: BackgroundRetryIntent = BackgroundRetryIntent(),
                                success: @escaping (SyncOutcome) -> Bool = { $0.wasAccepted }) {
        let acknowledgement = BackgroundCompletion(completion)
        if failed {
            BackgroundSyncDiagnostics.shared.record(.observerFailed)
            acknowledgement.finish(false)
            return
        }
        guard settings.enabled else { acknowledgement.finish(false); return }
        if recordTrigger { BackgroundSyncDiagnostics.shared.record(.observer) }
        let owner = UUID()
        var assertion: UIBackgroundTaskIdentifier = .invalid
        let run = BackgroundSyncRun(operation: {
            await self.execute(intent, reason: reason, owner: owner)
        }, cancel: { SyncEngine.shared.cancelCurrentSync(owner: owner) }, completion: { outcome in
            Self.shared.recordOutcome(outcome, intent: intent)
            OxygenWakeMark().syncEnded(outcome, reason: reason)
            // Acknowledge before giving back the remaining background time.
            acknowledgement.finish(success(outcome))
            if assertion != .invalid {
                UIApplication.shared.endBackgroundTask(assertion)
                assertion = .invalid
            }
        })
        assertion = UIApplication.shared.beginBackgroundTask(withName: "health-sync") {
            BackgroundSyncDiagnostics.shared.record(.expired)
            run.expire()
        }
        // HealthKit delivery itself provides execution time even if UIKit
        // declines an additional assertion. BG/HealthKit still control lifetime.
        run.start()
    }
}
