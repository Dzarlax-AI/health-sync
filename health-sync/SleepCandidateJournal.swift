import Foundation

/// The writer identity of this installation for one server account.
///
/// Every installation sends `sleep_candidates_v1`. The server decides per
/// profile (rollout mode off, prepare or serve) whether the candidates are
/// stored and whether they affect results. The app does not gate the upload.
struct SleepCandidateAuthorization: Equatable {
    /// Nights whose noon-to-noon window starts before this instant are not
    /// sent. The managed pilot already delivered history through the night
    /// ending 2026-11-21. A fresh journal would give those nights new candidate
    /// IDs and the server would hold two overlapping episodes for one night.
    static let historyFloor = Date(timeIntervalSince1970: 1_795_219_200) // 2026-11-21T00:00:00Z

    /// A packet the server did not acknowledge is retried at most once per
    /// confirmation period. The server may have the feature off for a profile.
    static let confirmationPeriod: TimeInterval = 24 * 3600

    let profileID: UUID
    let enrollment: UUID
    let confirmation: UUID
    let verifiedBundleOnly: Set<String>
    let allowNewJournal: Bool
    var revisionBound = false
    var observeConfirmedDeletions = false
    var earlyObservations = false
    var notBefore: Date? = nil

    /// The journal is partitioned by the endpoint and account scope,
    /// so packets never move to another server account. The enrollment is
    /// derived from the partition; the device-only Keychain marker written with
    /// the first journal survives a reinstall and reveals a recreated journal.
    static func automatic(for config: SyncConfiguration, now: Date = Date()) -> Self {
        let profile = uuid(SleepCandidateCapture.digest(["health-sleep-writer-v1", config.accountScope]))
        let partition = SleepCandidateJournal.partition(config.endpoint, profile)
        let enrollment = uuid(SleepCandidateCapture.digest(["health-sleep-enrollment-v1", partition]))
        let period = Int64((now.timeIntervalSince1970 / confirmationPeriod).rounded(.down))
        // A new key starts a new confirmation, so a packet held because the
        // old key was refused goes out at once.
        let confirmation = uuid(SleepCandidateCapture.digest(["health-sleep-confirmation-v1",
                                                              enrollment.uuidString, String(period)]
                                                             + (config.continuedScope == nil ? [] : [config.fingerprint])))
        return Self(profileID: profile, enrollment: enrollment, confirmation: confirmation,
                    verifiedBundleOnly: [], allowNewJournal: true, revisionBound: true,
                    observeConfirmedDeletions: true, earlyObservations: false, notBefore: historyFloor)
    }

    /// The one-time history read reaches back to the history floor, so nights
    /// that did not arrive before an update are still sent however late the
    /// update lands. It reads at least 30 and at most 90 days.
    static func historyReadStart(cutoff: Date, floor: Date?) -> Date {
        let day: TimeInterval = 86_400
        let usual = cutoff.addingTimeInterval(-30 * day)
        guard let floor else { return usual }
        return min(usual, max(floor, cutoff.addingTimeInterval(-90 * day)))
    }

    /// A stable UUID from a hex digest.
    static func uuid(_ digest: String) -> UUID {
        let hex = Array(digest.prefix(32))
        let text = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(hex[$0]) }.joined(separator: "-")
        return UUID(uuidString: text) ?? UUID()
    }
}

struct SleepCandidateLedger: Codable {
    struct Night: Codable {
        let input: SourcedSleepCandidate
        let sourceName: String
        let window: DateInterval

        var intervalIDs: Set<String> { Set(input.candidate.stages.map(\.id)) }
    }

    enum Hold: Codable, Equatable {
        case awaitingMode(confirmation: UUID)
        case recheckAcknowledgement
        case rejected(status: Int)
    }

    struct Pending: Codable {
        let packet: SleepCandidatePacket
        var early: Bool? = nil
        var attempts = 0
        var retryAt: Date?
        var hold: Hold?
        var reconciliationConfirmation: UUID?

        func canSend(confirmation: UUID, now: Date) -> Bool {
            switch hold {
            case .awaitingMode(let previous): return previous != confirmation
            case .recheckAcknowledgement, .rejected:
                return reconciliationConfirmation.map { $0 != confirmation } ?? false
            case nil: return retryAt.map { $0 <= now } ?? true
            }
        }
    }

    struct Review: Codable {
        var unknownZone = 0
        var incomplete = 0
        var ambiguousSource = 0
        var oversized = 0
        var retainedNights: Set<String> = []
        /// When these counters were computed. Optional so older journals decode.
        var reviewedAt: Date? = nil
        /// Rejected bundles with reasons, for hidden diagnostics. Optional so
        /// older journals decode.
        var rejectedSources: [String]? = nil
    }

    struct Acceptance: Codable {
        let packetID: String
        let serverID: Int64
        let acceptedAt: Date
    }

    static let maximumPending = 96
    /// Revisions above this bound are dropped oldest first. Withdrawals are kept.
    static let maximumRetainedPending = 4 * maximumPending

    let enrollment: UUID
    /// Set on a recreated journal (reinstall, lost file, new credential for an
    /// endpoint that already had a journal). Nights before it may already be on
    /// the server under another candidate ID, so they are never sent again.
    var historyFloor: Date?
    var endpointDigest: String?
    var lastAcceptance: Acceptance?
    var initialReadComplete = false
    var initialReadAttemptedAt: Date?
    var nights: [Night] = []
    var pending: [Pending] = []
    var review = Review()
    private var withdrawnIntervalIDs: Set<String>?
    var deletionEvidence: SleepDeletionEvidence?
    private var recentWithdrawnProofs: [String: Date]?
    /// Bundle-only source IDs known to belong to first-party Apple Health
    /// bundles (one bundle per device). They keep the managed pilot's
    /// `hk-source-v1-` ID, so the device-bound property cannot be read from the
    /// ID and is recorded here. Optional: older journals decode without it.
    private(set) var firstPartySourceIDs: Set<String>?
    /// The source eligibility rules this journal was built under. Version 2
    /// accepts first-party Apple Health sources. Older journals (nil) could
    /// mark the history read complete while every Apple night was rejected.
    private(set) var eligibilityVersion: Int?
    static let currentEligibilityVersion = 2

    init(enrollment: UUID) {
        self.enrollment = enrollment
        eligibilityVersion = Self.currentEligibilityVersion
    }

    /// A journal built under older eligibility rules repeats the one-time
    /// history read once, so nights rejected before are read again.
    /// Returns whether the ledger changed.
    mutating func upgradeEligibility() -> Bool {
        guard (eligibilityVersion ?? 0) < Self.currentEligibilityVersion else { return false }
        initialReadComplete = false
        initialReadAttemptedAt = nil
        eligibilityVersion = Self.currentEligibilityVersion
        return true
    }

    /// Revision-bound coverage, deletion evidence and withdrawals apply only to
    /// sources that name one device.
    func isDeviceBound(_ sourceID: String) -> Bool {
        SleepCandidateCapture.isDeviceBound(sourceID) || firstPartySourceIDs?.contains(sourceID) == true
    }

    mutating func noteFirstPartySources(_ ids: Set<String>) {
        let bundleOnly = ids.filter { !SleepCandidateCapture.isDeviceBound($0) }
        guard !bundleOnly.isEmpty, !bundleOnly.isSubset(of: firstPartySourceIDs ?? []) else { return }
        firstPartySourceIDs = (firstPartySourceIDs ?? []).union(bundleOnly)
    }

    func activeDeletionIDs(now: Date, readableSources: Set<String>? = nil) -> Set<String> {
        let floor = now.addingTimeInterval(-SleepDeletionEvidence.retention)
        return Set(nights.flatMap { night -> [String] in
            guard night.window.start >= floor,
                  isDeviceBound(night.input.sourceID),
                  readableSources?.contains(night.input.sourceID) ?? true,
                  (night.input.candidate.coverage != nil || night.input.candidate.observation != nil) else { return [] }
            return night.input.candidate.stages.filter { $0.end >= floor }.map(\.id)
        })
    }

    func nextPendingIndex(allowEarly: Bool, confirmation: UUID, now: Date) -> Int? {
        if let index = pending.firstIndex(where: { $0.early != true }),
           pending[index].canSend(confirmation: confirmation, now: now) { return index }
        if allowEarly, let index = pending.firstIndex(where: { $0.early == true }),
           pending[index].canSend(confirmation: confirmation, now: now) { return index }
        return nil
    }

    // A successful read that omits samples does not establish deletion.
    /// Returns true when the queue bound evicted new nights so that the
    /// history read derives them again.
    @discardableResult
    mutating func collect(_ capture: SleepCandidateCapture, notBefore: Date? = nil,
                          revisionBound: Bool = false, boundedWithdrawals: Bool = false,
                          observedAt: Date = Date(), earlyObservations: Bool = false,
                          boundedHistory: Bool? = nil) throws -> Bool {
        noteFirstPartySources(capture.firstPartySourceIDs)
        let floor = observedAt.addingTimeInterval(-SleepDeletionEvidence.retention)
        if boundedWithdrawals {
            recentWithdrawnProofs = recentWithdrawnProofs?.filter { $0.value >= floor }
        }
        // The deletion window bounds only revisions and withdrawals of known
        // nights. A night the journal has never seen is sent whatever its age,
        // so a resync after a long outage still delivers the oldest nights.
        func covered(_ window: DateInterval, known: Bool = true) -> Bool {
            capture.contains(window) && (notBefore.map { window.start >= $0 } ?? true) &&
                (!known || !(boundedHistory ?? boundedWithdrawals) || window.start >= floor)
        }
        let previous = nights
        let episodes = capture.episodes.filter { episode in
            guard withdrawnIntervalIDs?.isDisjoint(with: episode.intervalIDs) ?? true else { return false }
            guard let recentWithdrawnProofs, !recentWithdrawnProofs.isEmpty else { return true }
            return !episode.intervalIDs.contains { recentWithdrawnProofs[Self.withdrawalProof($0)] != nil }
        }
        let observedIDs = episodes.map(\.intervalIDs)
        let previousIDs = previous.map(\.intervalIDs)
        let matches = episodes.indices.map { index in
            previous.indices.filter {
                let night = previous[$0]
                guard night.input.sourceID == episodes[index].sourceID else { return false }
                if !previousIDs[$0].isDisjoint(with: observedIDs[index]) { return true }
                return night.input.candidate.stages.contains { old in
                    old.kind.isAsleep && episodes[index].stages.contains {
                        $0.kind.isAsleep && $0.overlaps(old)
                    }
                }
            }
        }
        let matchCounts = Dictionary(grouping: matches.flatMap { $0 }, by: { $0 }).mapValues(\.count)
        var issues = Review(retainedNights: review.retainedNights)
        issues.ambiguousSource = capture.ambiguousSourceCount
        issues.rejectedSources = capture.rejectedSources
        issues.reviewedAt = observedAt
        for index in previous.indices where matchCounts[index] == nil && covered(previous[index].window) {
            issues.retainedNights.insert(previous[index].input.candidate.id)
        }

        let canObserveEarly = revisionBound && earlyObservations
        let readStart = max(capture.queryStart, notBefore ?? .distantPast, observedAt.addingTimeInterval(-72 * 3600))
        let readEnd = min(capture.queryEnd, observedAt)
        var changed: [SourcedSleepCandidate] = []
        var observations: [SourcedSleepCandidate] = []
        for index in episodes.indices {
            let episode = episodes[index]
            let matched = matches[index]
            let matchedIDs = matched.map { previous[$0].input.candidate.id }
            // Multiple matches indicate a split or merge. The v1 endpoint
            // cannot atomically replace the affected candidates.
            guard matched.count <= 1, matched.allSatisfy({ matchCounts[$0] == 1 }) else {
                issues.retainedNights.formUnion(matchedIDs)
                continue
            }
            guard let zone = episode.zone, let window = episode.coverage() else {
                issues.unknownZone += 1
                continue
            }
            let old = matched.first.map { previous[$0] }
            let fullWindow = covered(window, known: !matched.isEmpty) && matched.allSatisfy({ covered(previous[$0].window) })
            if !fullWindow, canObserveEarly, isDeviceBound(episode.sourceID),
               capture.ambiguousSourceCount == 0, old?.input.candidate.coverage == nil,
               readStart < readEnd, episode.stages.count <= SleepCandidatePacket.maximumStages,
               episode.stages.allSatisfy({ $0.start >= readStart && $0.end <= readEnd }) {
                let prior = old?.input.candidate
                // An incomplete read can extend an observation. Removing an
                // asleep interval requires independent deletion evidence.
                guard prior?.stages.filter({ $0.kind.isAsleep }).allSatisfy({ episode.stages.contains($0) }) ?? true,
                      prior?.observation.map({ observedAt > $0.observedAt }) ?? true else { continue }
                if prior?.stages == episode.stages && prior?.wakeZone == zone { continue }
                let proof = SleepCandidateObservation(start: readStart, end: readEnd, observedAt: observedAt)
                let input = SourcedSleepCandidate(sourceID: episode.sourceID,
                    candidate: .init(id: prior?.id ?? Self.stableID(episode),
                                     revision: (prior?.revision ?? 0) + 1, wakeZone: zone,
                                     stages: episode.stages, observation: proof))
                let night = Night(input: input, sourceName: episode.sourceName, window: window)
                if let oldIndex = matched.first { nights[oldIndex] = night }
                else { nights.append(night) }
                observations.append(input)
                continue
            }
            guard fullWindow,
                  !previous.indices.contains(where: {
                      let old = previous[$0]
                      return old.input.sourceID == episode.sourceID && matchCounts[$0] == nil &&
                          old.window.start < window.end && window.start < old.window.end
                  }) else {
                issues.incomplete += 1
                continue
            }
            guard episode.stages.count <= SleepCandidatePacket.maximumStages else {
                issues.oversized += 1
                continue
            }
            if let oldIndex = matched.first {
                let old = previous[oldIndex]
                // HealthKit can hide samples without exposing read authorization.
                // Require positive replacement evidence for each removed interval.
                guard old.input.candidate.stages.allSatisfy({ stage in
                    if observedIDs[index].contains(stage.id) { return true }
                    if revisionBound, isDeviceBound(episode.sourceID),
                       capture.ambiguousSourceCount == 0, capture.confirmedDeletedIntervalIDs.contains(stage.id) {
                        return true
                    }
                    let midpoint = stage.start.addingTimeInterval(stage.end.timeIntervalSince(stage.start) / 2)
                    return episode.stages.contains {
                        !previousIDs[oldIndex].contains($0.id) && $0.start <= midpoint && midpoint < $0.end &&
                        ($0.kind == stage.kind || ($0.kind.isAsleep && stage.kind.isAsleep))
                    }
                }) else {
                    issues.retainedNights.insert(old.input.candidate.id)
                    continue
                }
            }
            let prior = old?.input.candidate
            guard !revisionBound || isDeviceBound(episode.sourceID) else {
                issues.incomplete += 1
                continue
            }
            guard revisionBound || (prior?.coverage == nil && prior?.observation == nil) else { continue }
            let id = prior?.id ?? Self.stableID(episode)
            issues.retainedNights.remove(id)
            let identical = prior?.stages == episode.stages && prior?.wakeZone == zone &&
                (!revisionBound || prior?.coverage != nil)
            if identical {
                if let oldIndex = matched.first, let old, old.sourceName != episode.sourceName {
                    nights[oldIndex] = Night(input: old.input, sourceName: episode.sourceName, window: old.window)
                }
                continue
            }
            let version = (prior?.revision ?? 0) + 1
            let proofWindow = old.map {
                DateInterval(start: min(window.start, $0.window.start), end: max(window.end, $0.window.end))
            } ?? window
            let proof = revisionBound ? coverage(episode.sourceID, version, proofWindow, observedAt) : nil
            guard !revisionBound || (proof != nil && (prior?.coverage.map { observedAt > $0.observedAt } ?? true)) else {
                issues.incomplete += 1
                continue
            }
            let input = SourcedSleepCandidate(sourceID: episode.sourceID,
                candidate: SleepCandidate(id: id, revision: version, wakeZone: zone, stages: episode.stages, coverage: proof))
            let night = Night(input: input, sourceName: episode.sourceName, window: window)
            if let oldIndex = matched.first { nights[oldIndex] = night }
            else { nights.append(night) }
            changed.append(input)
        }
        if revisionBound {
            var withdrawnCandidates: Set<String> = []
            for index in previous.indices where matchCounts[index] == nil {
                let night = previous[index]
                let candidate = night.input.candidate
                let ids = Set(candidate.stages.filter { $0.kind.isAsleep }.map(\.id))
                guard isDeviceBound(night.input.sourceID),
                      !ids.isEmpty, ids.isSubset(of: capture.confirmedDeletedIntervalIDs),
                      capture.ambiguousSourceCount == 0,
                      let end = candidate.stages.filter({ $0.kind.isAsleep }).map(\.end).max(),
                      let zone = TimeZone(identifier: candidate.wakeZone) else { continue }
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = zone
                formatter.dateFormat = "yyyy-MM-dd"
                let wakeDate = formatter.string(from: end)
                let revision = candidate.revision + 1
                if let seen = candidate.observation {
                    guard canObserveEarly, observedAt > seen.observedAt, readStart < readEnd else { continue }
                    let proof = SleepCandidateObservation(start: readStart, end: readEnd, observedAt: observedAt,
                                                         deletedStageIDs: ids.sorted(), wakeDate: wakeDate)
                    observations.append(.init(sourceID: night.input.sourceID,
                        candidate: .init(id: candidate.id, revision: revision, wakeZone: candidate.wakeZone,
                                         stages: [], observation: proof)))
                } else {
                    guard covered(night.window),
                          let proof = coverage(night.input.sourceID, revision, night.window, observedAt),
                          candidate.coverage.map({ observedAt > $0.observedAt }) ?? true else { continue }
                    let withdrawal = SleepCandidateWithdrawal(wakeDate: wakeDate, previousRevision: candidate.revision)
                    changed.append(.init(sourceID: night.input.sourceID,
                        candidate: .init(id: candidate.id, revision: revision, wakeZone: candidate.wakeZone,
                                         stages: [], coverage: proof, withdrawal: withdrawal)))
                }
                issues.retainedNights.remove(candidate.id)
                withdrawnCandidates.insert(candidate.id)
                if boundedWithdrawals {
                    var proofs = recentWithdrawnProofs ?? [:]
                    for id in ids { proofs[Self.withdrawalProof(id)] = night.window.start }
                    guard proofs.count <= 4096 else { throw SleepChangeFailure.unavailable }
                    recentWithdrawnProofs = proofs
                } else {
                    withdrawnIntervalIDs = (withdrawnIntervalIDs ?? []).union(ids)
                }
            }
            nights.removeAll { withdrawnCandidates.contains($0.input.candidate.id) }
        }
        review = issues
        // New nights go into their own packets so the queue bound can evict
        // them without touching revisions or withdrawals.
        try enqueue(changed.filter(Self.isNewNight))
        try enqueue(changed.filter { !Self.isNewNight($0) })
        try enqueue(observations, early: true)
        return boundPending()
    }

    private static func isNewNight(_ input: SourcedSleepCandidate) -> Bool {
        let candidate = input.candidate
        return candidate.revision == 1 && candidate.withdrawal == nil && candidate.observation == nil
    }

    /// The server may keep the feature off for a long time. Above the bound
    /// the oldest packets that can be derived again from HealthKit are
    /// dropped: new nights (their nights leave the journal and the history
    /// read runs again, producing the same candidate ID and revision) and
    /// early observations. Revisions are dropped only above a hard bound.
    /// Withdrawals are never dropped: their night has left the journal, so
    /// nothing could regenerate them; they are bounded by the withdrawal proofs.
    private mutating func boundPending() -> Bool {
        guard pending.count > Self.maximumPending else { return false }
        var excess = pending.count - Self.maximumPending
        var forgotten: Set<String> = []
        var index = pending.startIndex
        while excess > 0, index < pending.endIndex {
            if pending[index].early == true {
                pending.remove(at: index)
                excess -= 1
            } else if let ids = rederivableNights(pending[index]) {
                forgotten.formUnion(ids)
                pending.remove(at: index)
                excess -= 1
            } else {
                index += 1
            }
        }
        if !forgotten.isEmpty {
            nights.removeAll { forgotten.contains($0.input.candidate.id) }
            initialReadComplete = false
        }
        var over = pending.count - Self.maximumRetainedPending
        guard over > 0 else { return !forgotten.isEmpty }
        pending.removeAll { item in
            guard over > 0, let parts = try? item.packet.candidates(),
                  parts.allSatisfy({ $0.candidate.withdrawal == nil }) else { return false }
            over -= 1
            return true
        }
        return !forgotten.isEmpty
    }

    /// The candidate IDs of a packet that holds only first revisions of
    /// nights the journal still keeps at that revision.
    private func rederivableNights(_ item: Pending) -> Set<String>? {
        guard item.early != true, let parts = try? item.packet.candidates(), !parts.isEmpty,
              parts.allSatisfy(Self.isNewNight) else { return nil }
        let ids = Set(parts.map(\.candidate.id))
        let kept = nights.filter { ids.contains($0.input.candidate.id) }
        guard kept.count == ids.count, kept.allSatisfy({ $0.input.candidate.revision == 1 }) else { return nil }
        return ids
    }

    /// A new night's candidate ID follows from its source and HealthKit
    /// sample IDs. A recreated journal then repeats the same identity, and the
    /// server rejects a changed copy of an accepted revision instead of
    /// storing a second, overlapping candidate.
    static func stableID(_ episode: SleepCandidateCapture.Episode) -> String {
        let digest = SleepCandidateCapture.digest(["health-sleep-candidate-v1", episode.sourceID] + episode.stages.map(\.id).sorted())
        return SleepCandidateAuthorization.uuid(digest).uuidString.lowercased()
    }

    private static func withdrawalProof(_ id: String) -> String {
        SleepCandidateCapture.digest(["withdrawn-sleep-v1", id])
    }

    private func coverage(_ sourceID: String, _ revision: Int, _ window: DateInterval,
                          _ observedAt: Date) -> SleepCandidateCoverage? {
        guard window.duration > 0, window.duration <= 72 * 3600, observedAt >= window.end else { return nil }
        return .init(sourceID: sourceID, revision: revision, start: window.start, end: window.end,
                     observedAt: observedAt)
    }

    private mutating func enqueue(_ candidates: [SourcedSleepCandidate], early: Bool = false) throws {
        var cursor = candidates.startIndex
        while cursor < candidates.endIndex {
            var end = min(cursor + SleepCandidatePacket.maximumCount, candidates.endIndex)
            while true {
                do {
                    let packet = try SleepCandidatePacket(candidates: Array(candidates[cursor..<end]))
                    pending.append(Pending(packet: packet, early: early ? true : nil))
                    break
                } catch where end - cursor > 1 {
                    end = cursor + (end - cursor) / 2
                }
            }
            cursor = end
        }
    }
}

final class SleepCandidateJournal {
    enum Failure: Error, Equatable { case requiresReconciliation }

    private let directory: URL
    private let enroll: @MainActor (String, UUID, Bool) throws -> Bool

    init(directory: URL? = nil, enroll: @escaping @MainActor (String, UUID, Bool) throws -> Bool = KeychainStore.confirmSleepCandidateEnrollment) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "health-sync/sleep-candidates-v1")
        self.enroll = enroll
    }

    func load(endpoint: URL, authorization: SleepCandidateAuthorization) throws -> SleepCandidateLedger {
        let name = Self.partition(endpoint, authorization.profileID)
        let url = directory.appending(path: name + ".json")
        do {
            var ledger = try JSONDecoder().decode(SleepCandidateLedger.self, from: Data(contentsOf: url))
            guard ledger.enrollment == authorization.enrollment,
                  try enroll(name, authorization.enrollment, false) else { throw Failure.requiresReconciliation }
            if ledger.upgradeEligibility() { try save(ledger, endpoint: endpoint, authorization: authorization) }
            return ledger
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            guard authorization.allowNewJournal else { throw Failure.requiresReconciliation }
            let endpointKey = SleepCandidateCapture.digest(["health-sleep-endpoint-v1", endpoint.absoluteString])
            var ledger = SleepCandidateLedger(enrollment: authorization.enrollment)
            ledger.endpointDigest = endpointKey
            if try enroll(name, authorization.enrollment, true) {
                // First journal of this partition on this device. A journal of
                // another credential for the same endpoint means a rotation.
                if hasJournal(for: endpointKey, except: name) { ledger.historyFloor = Date() }
            } else if try enroll(name, authorization.enrollment, false) {
                // The marker outlived the journal: reinstall or lost file.
                ledger.historyFloor = Date()
            } else {
                throw Failure.requiresReconciliation
            }
            try save(ledger, endpoint: endpoint, authorization: authorization)
            return ledger
        }
    }

    /// What the diagnostics screen shows. Unlike `load`, a peek never creates
    /// the journal file, its directory or the enrollment marker.
    struct Peek {
        let partition: String
        let fileExists: Bool
        let ledger: SleepCandidateLedger?
        let decodeFailed: Bool
        /// nil when the Keychain could not be read.
        let markerConfirmed: Bool?
    }

    func peek(endpoint: URL, authorization: SleepCandidateAuthorization) -> Peek {
        let name = Self.partition(endpoint, authorization.profileID)
        let url = directory.appending(path: name + ".json")
        let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        var ledger: SleepCandidateLedger?
        var decodeFailed = false
        if exists {
            do { ledger = try JSONDecoder().decode(SleepCandidateLedger.self, from: Data(contentsOf: url)) }
            catch { decodeFailed = true }
        }
        // `create: false` only compares an existing marker; it never adds one.
        let marker = try? enroll(name, authorization.enrollment, false)
        return Peek(partition: name, fileExists: exists, ledger: ledger,
                    decodeFailed: decodeFailed, markerConfirmed: marker)
    }

    private func hasJournal(for endpointKey: String, except name: String) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.contains { url in
            guard url.pathExtension == "json", url.deletingPathExtension().lastPathComponent != name,
                  let data = try? Data(contentsOf: url),
                  let other = try? JSONDecoder().decode(SleepCandidateLedger.self, from: data) else { return false }
            return other.endpointDigest == endpointKey
        }
    }

    func save(_ ledger: SleepCandidateLedger, endpoint: URL, authorization: SleepCandidateAuthorization) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let name = Self.partition(endpoint, authorization.profileID)
        try JSONEncoder().encode(ledger).write(to: directory.appending(path: name + ".json"),
                                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func partition(_ endpoint: URL, _ profileID: UUID) -> String {
        SleepCandidateCapture.digest([endpoint.absoluteString, profileID.uuidString])
    }
}
