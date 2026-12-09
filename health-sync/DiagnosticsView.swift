import SwiftUI
import UIKit

/// Hidden, read-only diagnostics. Opened by tapping the version footer in
/// Settings five times. Shows local state only; nothing here resets data.
struct DiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input: DiagnosticsInput?
    @State private var copied = false
    @State private var exportStatus: String?
    @State private var exportFiles: [URL] = []
    @State private var exporting = false
    private let engine = SyncEngine.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .dsSpacingLg) {
                actions
                historyExport
                if let input {
                    ForEach(DiagnosticsReportBuilder.sections(input), id: \.title) { section in
                        sectionView(section)
                    }
                }
                BackgroundDiagnosticsView()
            }
            .padding(.dsSpacing)
        }
        .background(Color.dsHorizonBackground)
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .task { refresh() }
        .onChange(of: engine.isSyncing) { _, syncing in
            if !syncing { refresh() }
        }
    }

    private var actions: some View {
        HStack(spacing: .dsSpacing) {
            Button(copied ? "Copied" : "Copy report", systemImage: "doc.on.doc") {
                refresh()
                guard let input else { return }
                UIPasteboard.general.string = DiagnosticsReportBuilder.plainText(input)
                copied = true
            }
            Button(engine.isSyncing ? "Syncing…" : "Sync now", systemImage: "arrow.trianglehead.2.clockwise") {
                Task {
                    _ = await engine.syncNow()
                    refresh()
                }
            }
            .disabled(engine.isSyncing)
        }
        .buttonStyle(.bordered)
        .tint(Color.dsHorizonAccent)
        .font(.dsCaption)
    }

    /// Writes the exact history requests (method, path, contract headers,
    /// body), workouts included, to files for a dry run on a database copy.
    /// Available in Release behind this hidden screen. Nothing is uploaded;
    /// the API key is never written.
    private var historyExport: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Menu {
                Button("1 year") { export(.oneYear) }
                Button("3 years") { export(.threeYears) }
                Button("All time") { export(.all) }
            } label: {
                Label(exporting ? "Exporting…" : "Export history requests", systemImage: "square.and.arrow.down")
            }
            .disabled(exporting)
            if let exportStatus {
                Text(verbatim: exportStatus)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .textSelection(.enabled)
            }
            if !exportFiles.isEmpty {
                ShareLink(items: exportFiles) { Label("Share export", systemImage: "square.and.arrow.up") }
            }
        }
        .buttonStyle(.bordered)
        .tint(Color.dsHorizonAccent)
        .font(.dsCaption)
    }

    private func export(_ depth: HistoryDepth) {
        exporting = true
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        // Temporary: the export holds health data and is only meant to be shared.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-export-\(stamp)", isDirectory: true)
        Task {
            do {
                let files = try await engine.exportHistoryRequests(depth: depth, to: directory)
                exportStatus = "\(files.count / 2) requests → \(directory.lastPathComponent)"
                exportFiles = files
            } catch {
                exportStatus = String(describing: error)
                exportFiles = []
            }
            exporting = false
        }
    }

    private func sectionView(_ section: DiagnosticsSection) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            Text(LocalizedStringKey(section.title))
                .font(.dsSubhead)
                .foregroundStyle(Color.dsHorizonText)
            ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                    Text(verbatim: row.label)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                    Spacer(minLength: .dsSpacingSm)
                    Text(verbatim: row.value)
                        .foregroundStyle(Color.dsHorizonText)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.system(.caption, design: .monospaced))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
    }

    private func refresh() {
        input = DiagnosticsCollector.collect(history: engine.history)
    }
}

/// Reads the local state the diagnostics screen shows without changing it.
@MainActor
enum DiagnosticsCollector {
    static func collect(history: [SyncEntry], defaults: UserDefaults = .standard,
                        bundle: Bundle = .main, now: Date = Date()) -> DiagnosticsInput {
        let info = bundle.infoDictionary ?? [:]
        let app = DiagnosticsInput.App(version: info["CFBundleShortVersionString"] as? String,
                                       build: info["CFBundleVersion"] as? String,
                                       gitRevision: info["GitRevision"] as? String,
                                       systemVersion: UIDevice.current.systemVersion,
                                       deviceModel: deviceModel())

        var server = DiagnosticsInput.Server(
            endpoint: UserDefaultsSyncConfiguration.normalizedEndpoint(defaults.string(forKey: "serverURL") ?? "")
        )
        var syncState: SyncPersistedState?
        var sleep: DiagnosticsInput.Sleep?
        do {
            let config = try UserDefaultsSyncConfiguration(defaults: defaults).snapshot()
            server.endpoint = config.endpoint
            server.fingerprint = config.fingerprint
            server.metricGroups = config.metricGroups
            server.workoutsEnabled = config.workoutsEnabled
            syncState = try? SyncStateStore().load(fingerprint: config.fingerprint)
            let writer = SleepCandidateAuthorization.automatic(for: config, now: now)
            sleep = .init(uploadEnabled: config.metricGroups.contains(.sleep), profileID: writer.profileID,
                          peek: SleepCandidateJournal().peek(endpoint: config.endpoint, authorization: writer))
        } catch APIKeyError.locked {
            server.configurationIssue = "keychain locked"
        } catch {
            server.configurationIssue = "not configured"
        }

        let push = DiagnosticsInput.Push(
            enabled: defaults.bool(forKey: PushNotificationConstants.enabledDefaultsKey),
            environment: APNsEnvironmentResolver.resolve()
        )
        return DiagnosticsInput(generatedAt: now, app: app, server: server, syncState: syncState,
                                history: history, sleep: sleep, push: push)
    }

    private static func deviceModel() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated + " (simulator)"
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
