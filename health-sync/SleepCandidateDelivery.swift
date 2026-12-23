import Foundation
import OSLog

@MainActor
final class SleepCandidateDelivery {
    private let journal: SleepCandidateJournal
    private let transport: any SleepCandidateUploading
    private let authorization: (SyncConfiguration) -> SleepCandidateAuthorization?
    typealias ReadChanges = (Date, Data?) async throws -> SleepChangePage

    private let readChanges: ReadChanges?
    private var journalBusy = false
    private let log = Logger(subsystem: "health-sync", category: "sleep-candidates")

    /// Statuses with which the server refuses the packet itself. Only these
    /// split a packet or skip a single candidate.
    static let refusals: Set<Int> = [400, 409, 413, 422]

    init(journal: SleepCandidateJournal, transport: any SleepCandidateUploading,
         readChanges: ReadChanges? = nil, authorization: @escaping (SyncConfiguration) -> SleepCandidateAuthorization?) {
        self.journal = journal
        self.transport = transport
        self.readChanges = readChanges
        self.authorization = authorization
    }

    func authorized(for config: SyncConfiguration) -> SleepCandidateAuthorization? {
        guard config.metricGroups.contains(.sleep) else { return nil }
        return authorization(config)
    }

    func capture(_ capture: SleepCandidateCapture?, configuration: SyncConfiguration,
                 authorization: SleepCandidateAuthorization?, initial: Bool = false, notBefore: Date? = nil) {
        guard !journalBusy, let capture, let authorization,
              authorized(for: configuration) == authorization else { return }
        do {
            var ledger = try journal.load(endpoint: configuration.endpoint, authorization: authorization)
            try storeCapture(capture, ledger: &ledger, configuration: configuration,
                             authorization: authorization, initial: initial, notBefore: notBefore)
        } catch {
            log.error("Sleep candidate journal requires access or reconciliation")
        }
    }

    func captureWithDeletionEvidence(_ capture: SleepCandidateCapture?, configuration: SyncConfiguration,
                                     authorization: SleepCandidateAuthorization, sampleReadStartedAt: Date,
                                     initial: Bool = false, notBefore: Date? = nil,
                                     clock: () -> Date = Date.init, isCurrent: () -> Bool) async {
        guard let capture else { return }
        guard authorization.revisionBound, authorization.observeConfirmedDeletions, let readChanges else {
            self.capture(capture, configuration: configuration, authorization: authorization,
                         initial: initial, notBefore: notBefore)
            return
        }
        guard !journalBusy, authorized(for: configuration) == authorization, isCurrent() else { return }
        journalBusy = true
        defer { journalBusy = false }

        do {
            var ledger = try journal.load(endpoint: configuration.endpoint, authorization: authorization)
            // Known before deletion evidence is matched against stored nights.
            ledger.noteFirstPartySources(capture.firstPartySourceIDs)
            var captured = capture
            let scope = configuration.accountScope
            let fresh = SleepDeletionEvidence(fingerprint: scope, now: sampleReadStartedAt)
            var evidence = ledger.deletionEvidence.flatMap { $0.belongs(to: scope) ? $0 : nil } ?? fresh
            do {
                let known = ledger.activeDeletionIDs(now: sampleReadStartedAt)
                var caughtUp = false
                // An incomplete drain preserves cursor progress without acting on
                // a partial view of changes. The next sync continues the drain.
                for _ in 0..<4 {
                    let page = try await readChanges(evidence.start, evidence.anchor)
                    try Task.checkCancellation()
                    guard isCurrent(), authorized(for: configuration) == authorization else { return }
                    try evidence.apply(page, known: known, now: clock())
                    if page.isEmpty {
                        caughtUp = true
                        break
                    }
                }
                if caughtUp, capture.ambiguousSourceCount == 0 {
                    let readable = ledger.activeDeletionIDs(now: sampleReadStartedAt,
                                                            readableSources: capture.observedSourceIDs)
                    captured.confirmedDeletedIntervalIDs.formUnion(
                        evidence.confirmed(before: sampleReadStartedAt, known: readable)
                    )
                }
                ledger.deletionEvidence = evidence
            } catch SleepChangeFailure.invalidAnchor {
                ledger.deletionEvidence = fresh
            } catch is CancellationError {
                return
            } catch {
                // Keep the existing cursor. Missing or failed reads add no evidence.
                log.notice("Sleep deletion observation unavailable")
            }
            guard !Task.isCancelled, isCurrent(), authorized(for: configuration) == authorization else { return }
            try storeCapture(captured, ledger: &ledger, configuration: configuration,
                             authorization: authorization, initial: initial, notBefore: notBefore,
                             observedAt: clock())
        } catch {
            log.error("Sleep candidate journal requires access or reconciliation")
        }
    }

    private func storeCapture(_ capture: SleepCandidateCapture, ledger: inout SleepCandidateLedger,
                              configuration: SyncConfiguration, authorization: SleepCandidateAuthorization,
                              initial: Bool, notBefore requested: Date?, observedAt: Date = Date()) throws {
        let notBefore = [requested, authorization.notBefore, ledger.historyFloor].compactMap { $0 }.max()
        let evictedForReread = try ledger.collect(capture, notBefore: notBefore, revisionBound: authorization.revisionBound,
                           boundedWithdrawals: authorization.revisionBound && authorization.observeConfirmedDeletions,
                           observedAt: observedAt, earlyObservations: authorization.earlyObservations,
                           // The one-time history read may add nights older than the
                           // deletion window. They are sent once and never withdrawn.
                           boundedHistory: initial ? false : nil)
        let activeIDs = ledger.activeDeletionIDs(now: observedAt)
        ledger.deletionEvidence?.prune(known: activeIDs, now: observedAt)
        // A read that yields no accepted episode can be an authorization gap.
        if initial {
            ledger.initialReadAttemptedAt = observedAt
            let nights = ledger.nights
            // Nights evicted by the queue bound are derived again by a later read.
            ledger.initialReadComplete = !evictedForReread && capture.episodes.contains { episode in
                guard let window = episode.coverage(), capture.contains(window),
                      notBefore.map({ window.start >= $0 }) ?? true else { return false }
                return nights.contains {
                    $0.input.sourceID == episode.sourceID &&
                        $0.input.candidate.wakeZone == episode.zone &&
                        $0.input.candidate.stages == episode.stages
                }
            }
        }
        try journal.save(ledger, endpoint: configuration.endpoint, authorization: authorization)
        let review = ledger.review
        if review.unknownZone + review.incomplete + review.ambiguousSource + review.oversized + review.retainedNights.count > 0 {
            log.notice("Sleep candidate review: unknown zone \(review.unknownZone), incomplete window \(review.incomplete), ambiguous streams \(review.ambiguousSource), oversized \(review.oversized), retained nights \(review.retainedNights.count)")
        }
    }

    /// A history read without an accepted episode (no eligible source, or
    /// hidden read authorization) is repeated at most once per day.
    func needsInitialRead(_ configuration: SyncConfiguration, authorization: SleepCandidateAuthorization,
                          now: Date = Date()) -> Bool {
        do {
            let ledger = try journal.load(endpoint: configuration.endpoint, authorization: authorization)
            guard !ledger.initialReadComplete else { return false }
            return ledger.initialReadAttemptedAt.map { now.timeIntervalSince($0) >= 24 * 3600 || $0 > now } ?? true
        } catch {
            log.error("Sleep candidate journal requires access or reconciliation")
            return false
        }
    }

    func deliver(configuration: SyncConfiguration, clock: () -> Date,
                 isCurrent: () -> Bool) async {
        guard !journalBusy, let authorization = authorized(for: configuration) else { return }
        journalBusy = true
        defer { journalBusy = false }
        // Each lane keeps FIFO. An early failure cannot hold full coverage or
        // withdrawals behind it.
        for _ in 0..<4 {
            guard isCurrent(), !Task.isCancelled, authorized(for: configuration) == authorization else { return }
            do {
                var ledger = try journal.load(endpoint: configuration.endpoint, authorization: authorization)
                guard let index = ledger.nextPendingIndex(allowEarly: authorization.earlyObservations,
                                                          confirmation: authorization.confirmation, now: clock()) else { return }
                var next = ledger.pending[index]
                // A fresh operator confirmation allows rechecking the same
                // immutable bytes. Persist that decision before the request.
                next.hold = nil
                next.reconciliationConfirmation = nil
                next.attempts = min(next.attempts + 1, 10)
                next.retryAt = clock().addingTimeInterval(min(6 * 3600, pow(2, Double(next.attempts - 1)) * 60))
                ledger.pending[index] = next
                try journal.save(ledger, endpoint: configuration.endpoint, authorization: authorization)
                do {
                    let receipt = try await transport.uploadSleepCandidates(next.packet, configuration: configuration)
                    ledger.pending.remove(at: index)
                    ledger.lastAcceptance = .init(packetID: next.packet.id, serverID: receipt.id, acceptedAt: clock())
                } catch SleepCandidateAcknowledgementError.missing {
                    // The server has the feature off for this profile. Keep the
                    // packet and retry once the confirmation period rolls over.
                    ledger.pending[index].hold = .awaitingMode(confirmation: authorization.confirmation)
                    log.notice("Sleep candidate delivery is waiting for the server to accept candidates")
                } catch SleepCandidateAcknowledgementError.mismatched {
                    ledger.pending[index].hold = .recheckAcknowledgement
                    ledger.pending[index].reconciliationConfirmation = authorization.confirmation
                    log.error("Sleep candidate delivery requires acknowledgement reconciliation")
                } catch let SyncTransportError.http(status, retryAfter) {
                    if !Self.refusals.contains(status) {
                        // Anything but an explicit refusal (404 from a proxy or a
                        // deploy, 408, 429, 5xx) may be temporary. The journal
                        // already holds this revision, so a skipped packet could
                        // never be derived again: keep it and back off.
                        if let retryAfter, let retryAt = next.retryAt {
                            ledger.pending[index].retryAt = max(retryAt, retryAfter)
                        }
                    } else if let parts = try? next.packet.candidates(), parts.count > 1,
                              let singles = try? parts.map({ SleepCandidateLedger.Pending(packet: try SleepCandidatePacket(candidates: [$0]), early: next.early) }) {
                        // One candidate can make the server refuse the whole
                        // packet (for example a 409 on an accepted night). Retry
                        // each candidate alone so the others are still delivered.
                        ledger.pending.replaceSubrange(index...index, with: singles)
                        log.notice("Sleep candidate packet split after HTTP \(status)")
                    } else {
                        // A single refused candidate is skipped so later nights
                        // are not blocked; it is never resent.
                        ledger.pending.remove(at: index)
                        log.error("Sleep candidate packet skipped after HTTP \(status)")
                    }
                } catch SyncTransportError.unauthorized {
                    ledger.pending[index].hold = .awaitingMode(confirmation: authorization.confirmation)
                } catch SyncTransportError.network, SyncTransportError.cancelled, is CancellationError {
                    // The already-persisted packet and retry date survive cancellation.
                } catch {
                    ledger.pending[index].hold = .recheckAcknowledgement
                    ledger.pending[index].reconciliationConfirmation = authorization.confirmation
                    log.error("Sleep candidate delivery requires receipt reconciliation")
                }
                try journal.save(ledger, endpoint: configuration.endpoint, authorization: authorization)
                if ledger.pending.indices.contains(index), ledger.pending[index].packet.id == next.packet.id { return }
            } catch {
                log.error("Sleep candidate journal requires access or reconciliation")
                return
            }
        }
    }
}
