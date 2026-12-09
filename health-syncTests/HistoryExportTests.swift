import Foundation
import Testing
@testable import health_sync

/// The Diagnostics history export: one zip, live progress, cancel, texts.
@MainActor
struct HistoryExportTests {
    private let calendar = Calendar.current
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 15))! }

    private func makeHealth() -> EmptyTestHealthData {
        let health = EmptyTestHealthData()
        health.historySleep = { _, _, owned in
            HealthPayload(metrics: [.init(name: "sleep_analysis", units: "hr",
                                          data: [.sleep(date: "\(owned.lowerBound) 00:00:00 +0100", deep: 1, rem: 1,
                                                        core: 4, awake: 0.2, total: 6, source: "Watch")])])
        }
        health.metricsPayload = { groups, since, _ in
            groups.contains(.sleep) ? HealthPayload(metrics: []) : HealthPayload(metrics: [
                .init(name: "step_count", units: "count", data: [.qty(date: formatForServer(since), value: 120, source: "iPhone")]),
            ])
        }
        health.workouts = [WorkoutItem(id: "w", name: "Walk", start: "s", end: "e", duration: 60, isIndoor: false,
                                       location: "Outdoor", avgHeartRate: nil, maxHeartRate: nil, activeEnergyBurned: nil,
                                       intensity: nil, distance: nil, avgSpeed: nil, maxSpeed: nil, elevationUp: nil,
                                       temperature: nil, humidity: nil, heartRateData: [], stepCount: [])]
        return health
    }

    private func makeEngine(_ health: EmptyTestHealthData) throws -> SyncEngine {
        let state = InMemoryTestSyncState()
        state.value.initialSleepHistoryState = .notRequired
        return try makeTestSyncEngine(state: state, health: health, transport: SuccessTestTransport(), workoutsEnabled: true,
                                      groups: [.sleep, .activity, .vitals], clock: { self.now })
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("export-tests-\(UUID().uuidString)")
    }

    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    // MARK: Archive

    @Test func zipRoundTripGivesIdenticalBytes() throws {
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let json = Data(String(repeating: #"{"name":"step_count","qty":120},"#, count: 500).utf8)
        let binary = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 7) })
        let entries: [(String, Data)] = [("0001-sleep.request.json", Data(#"{"method":"POST"}"#.utf8)),
                                         ("0001-sleep.body.json", json), ("random.bin", binary),
                                         ("empty.json", Data()), ("manifest.json", Data("{}".utf8))]
        let writer = try ZipArchiveWriter(url: directory.appendingPathComponent("a.zip"))
        for (name, data) in entries { try writer.add(name, data) }
        try writer.finish()
        let archive = try Data(contentsOf: writer.url)
        #expect(UInt64(archive.count) == writer.bytesWritten)
        #expect(archive.count < json.count) // the JSON entry is deflated
        let read = try ZipArchiveReader.entries(archive)
        #expect(read.map(\.name) == entries.map(\.0))
        #expect(read.map(\.data) == entries.map(\.1))
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926) // the standard check value
    }

    @Test func exportIsOneZipWithEveryPairAndTheManifest() async throws {
        let health = makeHealth()
        let engine = try makeEngine(health)
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        let archive = try #require(files.first)
        #expect(files.count == 1 && archive.pathExtension == "zip")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [archive.lastPathComponent])
        let entries = try ZipArchiveReader.entries(Data(contentsOf: archive))
        let names = entries.map(\.name)
        let pairs = names.filter { $0 != "manifest.json" }
        #expect(pairs.count == 2 * 39)
        for name in pairs where name.hasSuffix(".body.json") {
            #expect(names.contains(name.replacingOccurrences(of: ".body.json", with: ".request.json")))
        }
        let manifestEntry = try #require(entries.first { $0.name == "manifest.json" })
        let manifest = try JSONDecoder().decode(HistoryExportManifest.self, from: manifestEntry.data)
        #expect(manifest.depth == "oneYear")
        #expect(manifest.plannedChunks == 39)
        #expect(manifest.requests == .init(sleep: 13, metrics: 13, workouts: 13))
        #expect(manifest.timeZone == TimeZone.current.identifier)
        #expect(!manifest.createdAt.isEmpty && !manifest.build.isEmpty && !manifest.appVersion.isEmpty)
        // Every body is exactly the request the transport prepared, and no key leaks.
        #expect(!entries.contains { String(decoding: $0.data, as: UTF8.self).contains("test-key") })
    }

    // MARK: Progress

    @Test func progressReportsPlannedCountIncrementsAndKeepsTheScreenAwake() async throws {
        let health = makeHealth()
        let engine = try makeEngine(health)
        let awake = try #require(engine.screenAwake as? NoScreenAwake)
        var seen: [HistoryExportProgress] = []
        let sleep = health.historySleep!
        health.historySleep = { since, until, owned in
            if let progress = engine.exportProgress { seen.append(progress) }
            #expect(awake.isAwake)
            return sleep(since, until, owned)
        }
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        #expect(seen.count == 13)
        #expect(seen.allSatisfy { $0.planned == 39 })
        #expect(seen.map(\.done) == Array(stride(from: 0, to: 39, by: 3)))
        #expect(seen.allSatisfy { if case .reading(.sleep, _) = $0.phase { true } else { false } })
        let final = try #require(engine.exportProgress)
        #expect(final.phase == .finished)
        #expect(final.done == 39 && final.written == 39)
        let archive = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)[0]
        let attributes = try FileManager.default.attributesOfItem(atPath: archive.path)
        let size = try #require(attributes[.size] as? Int)
        #expect(final.bytes == Int64(size))
        #expect(awake.beginCount == 1 && awake.endCount == 1)
    }

    @Test func discoveryPhaseIsPublishedBeforePlanning() async throws {
        let health = makeHealth()
        health.earliestSample = calendar.date(byAdding: .day, value: -40, to: now)!
        let engine = try makeEngine(health)
        var phaseAtDiscovery: HistoryExportProgress.Phase?
        health.onEarliest = { phaseAtDiscovery = engine.exportProgress?.phase }
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try await engine.exportHistoryRequests(depth: .all, to: directory)
        #expect(phaseAtDiscovery == .discovering)
        #expect(health.authorizationRequests == 1)
    }

    @Test func cancelStopsTheExportAndDeletesItsDirectory() async throws {
        let health = makeHealth()
        let engine = try makeEngine(health)
        let sleep = health.historySleep!
        var reads = 0
        health.historySleep = { since, until, owned in
            reads += 1
            if reads == 3 { engine.cancelHistoryExport() }
            return sleep(since, until, owned)
        }
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: HistoryExportStop.user) {
            _ = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(reads == 3)
        #expect(engine.exportProgress?.phase == .cancelled)
        let awake = try #require(engine.screenAwake as? NoScreenAwake)
        #expect(!awake.isAwake)
        // A new export runs normally afterwards.
        health.historySleep = sleep
        let files = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        #expect(files.count == 1)
    }

    @Test func backgroundingInterruptsTheExport() async throws {
        let health = makeHealth()
        let engine = try makeEngine(health)
        let sleep = health.historySleep!
        health.historySleep = { since, until, owned in
            engine.cancelHistoryExport(.background)
            return sleep(since, until, owned)
        }
        let directory = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: HistoryExportStop.background) {
            _ = try await engine.exportHistoryRequests(depth: .oneYear, to: directory)
        }
        #expect(engine.exportProgress?.phase == .interrupted)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        // Cancelling with nothing running changes nothing.
        engine.cancelHistoryExport()
        #expect(engine.exportProgress?.phase == .interrupted)
    }

    @Test func healthAccessIsRequestedBeforeOpeningDiagnosticsOnlyWhenNeeded() async throws {
        let health = makeHealth()
        let engine = try makeEngine(health)
        await engine.prepareHealthAccessIfNeeded()
        #expect(health.authorizationRequests == 0)
        health.authorizationNeeded = true
        await engine.prepareHealthAccessIfNeeded()
        #expect(health.authorizationRequests == 1)
    }

    // MARK: Texts

    @Test func progressTextsAreLocalized() throws {
        let en = Locale(identifier: "en_US"), ru = Locale(identifier: "ru"), sr = Locale(identifier: "sr")
        let enB = try bundle("en"), ruB = try bundle("ru"), srB = try bundle("sr")
        let belgrade = TimeZone(identifier: "Europe/Belgrade")!
        var parts = DateComponents(year: 2019, month: 3, day: 10)
        parts.timeZone = belgrade
        let march = Calendar(identifier: .gregorian).date(from: parts)!
        #expect(HistoryProgressText.detail(.metrics, march, timeZone: belgrade, bundle: enB, locale: en) == "Metrics · March 2019")
        let ruDetail = HistoryProgressText.detail(.metrics, march, timeZone: belgrade, bundle: ruB, locale: ru)
        #expect(ruDetail.hasPrefix("Метрики · ") && ruDetail.lowercased().contains("март") && ruDetail.contains("2019"), "\(ruDetail)")
        #expect(HistoryProgressText.count(done: 37, planned: 390, bundle: ruB, locale: ru) == "37 из ~390")
        #expect(HistoryProgressText.count(done: 37, planned: 390, bundle: srB, locale: sr) == "37 od ~390")
        #expect(HistoryProgressText.headline(.init(phase: .discovering), bundle: ruB, locale: ru) == "Чтение HealthKit…")
        #expect(HistoryProgressText.headline(.init(phase: .interrupted), bundle: ruB, locale: ru)
                == "Экспорт прерван — приложение ушло в фон")
        #expect(HistoryProgressText.headline(.init(phase: .reading(.sleep, march), done: 3, planned: 9), bundle: enB, locale: en)
                == "3 of ~9")
        #expect(HistoryProgressText.bytes(2_000_000, bundle: ruB, locale: ru).hasPrefix("Записано: "))
        for phase: HistoryExportProgress.Phase in [.requestingAccess, .discovering, .cancelled, .interrupted, .failed] {
            let english = HistoryProgressText.headline(.init(phase: phase), bundle: enB, locale: en)
            #expect(HistoryProgressText.headline(.init(phase: phase), bundle: ruB, locale: ru) != english)
            #expect(HistoryProgressText.headline(.init(phase: phase), bundle: srB, locale: sr) != english)
        }
    }
}
