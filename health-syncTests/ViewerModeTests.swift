import Foundation
import Testing
import UIKit
@testable import health_sync

nonisolated struct PhoneDevice: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @concurrent @Sendable () async throws -> Void) async throws {
        try await ViewerMode.$deviceOverride.withValue(.phone) { try await function() }
    }
}

@Suite(PhoneDevice())
@MainActor
struct ViewerModeTests {
    private func settings(viewer: Bool) -> UserDefaultsSyncConfiguration {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set("https://example.test", forKey: "serverURL")
        defaults.set(viewer, forKey: ViewerMode.defaultsKey)
        return UserDefaultsSyncConfiguration(defaults: defaults, readAPIKey: { "test-key" })
    }

    @Test func settingTurnsOffEveryKindOfSyncButKeepsTheAccount() throws {
        let normal = try settings(viewer: false).snapshot()
        let viewer = try settings(viewer: true).snapshot()
        #expect(!normal.viewerOnly && normal.backgroundEnabled && normal.syncOnLaunch && normal.workoutsEnabled)
        #expect(viewer.viewerOnly && viewer.metricGroups.isEmpty)
        #expect(!viewer.workoutsEnabled && !viewer.backgroundEnabled && !viewer.syncOnLaunch)
        #expect(!settings(viewer: true).backgroundSettings.enabled)
        // The same account: saved upload progress survives the mode.
        #expect(viewer.fingerprint == normal.fingerprint)
    }

    @Test func padRequiresViewOnlyEvenBeforeSetup() throws {
        try ViewerMode.$deviceOverride.withValue(.pad) {
            let fresh = UserDefaults(suiteName: UUID().uuidString)!
            #expect(ViewerMode.isOn(in: fresh))
            #expect(UserDefaultsSyncConfiguration(defaults: fresh).viewerOnly)
            let provider = settings(viewer: false)
            let config = try provider.snapshot()
            #expect(config.viewerOnly && config.metricGroups.isEmpty)
            #expect(!provider.backgroundSettings.enabled && !config.backgroundEnabled)
            #expect(!config.workoutsEnabled && !config.syncOnLaunch)
            ViewerMode.$override.withValue(false) {
                ViewerMode.set(false)
                #expect(ViewerMode.isOn && !ViewerMode.pushEnabled)
                #expect(ViewerMode.allows(method: "GET"))
                #expect(!ViewerMode.allows(method: "POST"))
            }
        }
        #expect(!settings(viewer: false).viewerOnly)
    }

    @Test func padRefusesPushRegistrationAndCleanup() async {
        await ViewerMode.$deviceOverride.withValue(.pad) {
            let endpoint = URL(string: "https://example.test")!
            let request = PushDeviceRegisterRequest(deviceID: "fixture", apnsToken: nil, apnsEnv: "sandbox",
                                                    bundleID: "test.fixture", locale: "en")
            await #expect {
                try await ServerClient.shared.registerPushDevice(request, endpoint: endpoint, apiKey: "fixture")
            } throws: {
                if case ServerError.viewerOnly = $0 { true } else { false }
            }
            await #expect {
                try await ServerClient.shared.deletePushDeviceBinding(deviceID: "fixture", bindingID: "fixture",
                                                                     endpoint: endpoint, apiKey: "fixture")
            } throws: {
                if case ServerError.viewerOnly = $0 { true } else { false }
            }
        }
    }

    @Test func engineNeitherReadsHealthNorUploads() async throws {
        let health = EmptyTestHealthData(), transport = SuccessTestTransport()
        health.metrics = [.init(name: "heart_rate", units: "bpm", data: [.avg(date: "fixture", value: 60, source: "fixture")])]
        let state = InMemoryTestSyncState(), provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(state: state, health: health, transport: transport, provider: provider)
        // Groups stay on here: the mode itself must stop the run.
        provider.value.viewerOnly = true
        let before = state.value

        for reason in [SyncReason.manual, .appActivation, .observer, .backgroundTask] {
            #expect(await engine.syncNow(reason: reason) == .disabled)
        }
        #expect(await engine.syncFullDays(reason: .dailyResync) == .disabled)
        #expect(await engine.syncAfterConnectionTest() == .disabled)
        await engine.startHistoryUpload(depth: .all)
        await engine.prepareHealthAccessIfNeeded()

        #expect(health.authorizationRequests == 0)
        #expect(health.fetches.isEmpty && health.workoutFetches.isEmpty && health.earliestScopes.isEmpty)
        #expect(transport.metricUploadCount == 0)
        #expect(state.value.requestedGeneration == before.requestedGeneration)

        provider.value.viewerOnly = false
        _ = await engine.syncNow()
        #expect(transport.metricUploadCount > 0)
    }

    @Test func healthAccessIsNotRequestedWithoutAnAccountOrAfterALateSwitch() async throws {
        let health = EmptyTestHealthData(), provider = TestSyncConfiguration()
        health.authorizationNeeded = true
        let engine = try makeTestSyncEngine(health: health, provider: provider)
        provider.value.viewerOnly = true
        provider.readError = .locked
        await engine.prepareHealthAccessIfNeeded()
        #expect(health.authorizationRequests == 0)

        // Turned on while the authorization status is being read.
        provider.value.viewerOnly = false
        health.onAuthorizationStatus = { @MainActor in provider.value.viewerOnly = true }
        await engine.prepareHealthAccessIfNeeded()
        #expect(health.authorizationRequests == 0)

        // Off: Diagnostics still asks, account or not.
        health.onAuthorizationStatus = nil
        provider.value.viewerOnly = false
        await engine.prepareHealthAccessIfNeeded()
        #expect(health.authorizationRequests == 1)
    }

    @Test func historyDiscoveryStopsWhenTheModeTurnsOnDuringAuthorization() async throws {
        let health = EmptyTestHealthData(), provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(health: health, provider: provider)
        health.onAuthorization = { @MainActor in provider.value.viewerOnly = true }
        await engine.startHistoryUpload(depth: .all)
        #expect(health.authorizationRequests == 1)
        #expect(health.earliestScopes.isEmpty)
    }

    @Test func modeKeepsAnUnfinishedResyncAndTheChosenGroups() throws {
        let state = InMemoryTestSyncState(), provider = TestSyncConfiguration()
        let engine = try makeTestSyncEngine(state: state, provider: provider)
        engine.refreshConfiguration()
        let start = Date(timeIntervalSince1970: 0), next = Date(timeIntervalSince1970: 500)
        state.value.fullResyncStart = start
        state.value.fullResyncProgress = .init(start: start, nextDay: next, sleepUploadedThrough: nil,
                                               request: nil, scannedBefore: nil)
        let normal = provider.value
        let groups = normal.metricGroups
        // As `UserDefaultsSyncConfiguration` builds it: the mode masks every group.
        provider.value = SyncConfiguration(endpoint: normal.endpoint, apiKey: normal.apiKey, fingerprint: normal.fingerprint,
                                           metricGroups: [], workoutsEnabled: false, backgroundEnabled: false,
                                           syncOnLaunch: false, interval: normal.interval,
                                           workoutHRTimeline: normal.workoutHRTimeline, viewerOnly: true)
        engine.viewerModeChanged()
        #expect(state.value.enabledMetricGroups == groups)
        provider.value = normal
        engine.viewerModeChanged()
        #expect(state.value.fullResyncProgress?.nextDay == next)
        #expect(state.value.deferredMetricGroupSince == nil)
        engine.stopForegroundTimer()
    }

    @Test func modeWinsOverALeftoverPushPreference() {
        ViewerMode.$override.withValue(true) { #expect(!ViewerMode.pushEnabled) }
    }

    @Test func onlyReadsMayLeaveTheDevice() {
        ViewerMode.$override.withValue(true) {
            #expect(ViewerMode.allows(method: "GET") && ViewerMode.allows(method: nil))
            for method in ["POST", "PUT", "PATCH", "DELETE", "post"] { #expect(!ViewerMode.allows(method: method)) }
        }
        ViewerMode.$override.withValue(false) { #expect(ViewerMode.allows(method: "POST")) }
    }

    @Test func serverClientRefusesWrites() async {
        await ViewerMode.$override.withValue(true) {
            await #expect { try await ServerClient.shared.answerInboxPrompt(promptID: "p", answer: "a") } throws: {
                if case ServerError.viewerOnly = $0 { true } else { false }
            }
        }
    }

    @Test func statusSaysViewOnlyInsteadOfAskingToTurnDataOn() {
        let off = SyncChannelSnapshot(status: .disabled, lastAcceptedAt: nil, pendingSince: nil, retryAt: nil,
                                      acceptedCount: 0, failure: nil)
        func summary(_ status: SyncStatus, viewer: Bool) -> SyncStatusSummary {
            SyncStatusSummary(state: SyncUIState(status: status, metrics: off, workouts: off,
                                                 primaryAction: .sync, canSync: true), viewerOnly: viewer)
        }
        #expect(summary(.disabled, viewer: true).headline != summary(.disabled, viewer: false).headline)
        #expect(summary(.disabled, viewer: true).whatToDo != summary(.disabled, viewer: false).whatToDo)
        // Without a server the person still has to connect one.
        #expect(summary(.notConfigured, viewer: true) == summary(.notConfigured, viewer: false))
    }
}
