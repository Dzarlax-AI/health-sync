import SwiftUI

/// "Upload history": a one-off, user-started upload of older HealthKit sleep
/// (and the allowlisted metrics) in 30-day chunks. Runs only while the app is
/// in the foreground; it pauses in the background and resumes on request.
struct HistoryUploadView: View {
    private let engine = SyncEngine.shared
    @State private var depth: HistoryDepth = .oneYear
    @State private var confirmCancel = false

    private var job: HistoryJobState? { engine.historyJob }

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                explanationCard
                if let job, !job.isFinished {
                    progressCard(job)
                } else {
                    if let job { resultCard(job) }
                    startCard
                }
            }
            .padding(.dsSpacing)
        }
        .background(Color.dsHorizonBackground)
        .scrollEdgeEffectStyle(.hard, for: .top)
        .navigationTitle("Upload history")
        .navigationBarTitleDisplayMode(.inline)
        .task { engine.refreshConfiguration() }
        .confirmationDialog("Stop the history upload?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Stop upload", role: .destructive) { engine.cancelHistoryUpload() }
        } message: {
            Text("Chunks already sent stay on the server. You can start again later.")
        }
    }

    private var explanationCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Label("Older nights for your scores", systemImage: "moon.zzz.fill")
                .font(.dsSubhead)
                .foregroundStyle(Color.dsHorizonText)
            Text("Sends older sleep nights and steps from Apple Health so the server can score past days. Workouts and other metrics are not included. Keep the app open: the upload pauses in the background.")
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Text("Depth")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
            Picker("Depth", selection: $depth) {
                Text("1 year").tag(HistoryDepth.oneYear)
                Text("3 years").tag(HistoryDepth.threeYears)
                Text("All available").tag(HistoryDepth.all)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("history-depth")
            Button("Start upload", systemImage: "icloud.and.arrow.up") {
                Task { await engine.startHistoryUpload(depth: depth) }
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(DSPrimaryButtonStyle())
            .disabled(engine.isUploadingHistory || engine.status == .notConfigured)
            .accessibilityIdentifier("history-start")
        }
        .padding(.dsSpacing)
        .dsCard()
    }

    private func progressCard(_ job: HistoryJobState) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Text(engine.isUploadingHistory ? "Uploading…" : "Paused")
                .font(.dsHeading)
                .foregroundStyle(Color.dsHorizonText)
            if job.sleepChunks > 0 {
                progressRow(title: "Sleep", done: job.finishedSleepChunks, total: job.sleepChunks)
            }
            if job.metricChunks > 0 {
                progressRow(title: "Steps", done: job.finishedMetricChunks, total: job.metricChunks)
            }
            if let failure = engine.historyFailure, !engine.isUploadingHistory {
                Text(verbatim: failure.message)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsDangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: .dsSpacing) {
                if engine.isUploadingHistory {
                    Button("Pause", systemImage: "pause.fill") { engine.pauseHistoryUpload() }
                        .buttonStyle(DSSecondaryButtonStyle())
                        .accessibilityIdentifier("history-pause")
                } else {
                    Button("Resume", systemImage: "play.fill") {
                        Task { await engine.resumeHistoryUpload() }
                    }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .accessibilityIdentifier("history-resume")
                }
                Button("Stop", systemImage: "xmark", role: .destructive) { confirmCancel = true }
                    .buttonStyle(DSSecondaryButtonStyle())
                    .accessibilityIdentifier("history-cancel")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
    }

    private func progressRow(title: LocalizedStringKey, done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            HStack {
                Text(title)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonText)
                Spacer()
                Text("Parts: \(done) of \(total)")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(Color.dsHorizonAccent)
        }
    }

    private func resultCard(_ job: HistoryJobState) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            switch job.status {
            case .completed:
                Label("History uploaded", systemImage: "checkmark.circle.fill")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsGood)
                Text("The server recalculates past days in the background. This can take a while.")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .incomplete:
                Label("History uploaded with gaps", systemImage: "exclamationmark.triangle.fill")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsDangerText)
                Text("The server did not store these days:")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: job.incompleteDates.joined(separator: ", "))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.dsHorizonText)
                    .textSelection(.enabled)
            case .cancelled:
                Label("Upload stopped", systemImage: "xmark.circle")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            case .serverUnsupported:
                Label("The server does not support history upload yet", systemImage: "server.rack")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsDangerText)
                    .fixedSize(horizontal: false, vertical: true)
                Text("The upload was stopped. Update the server, then start the upload again.")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .running, .paused:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
        .accessibilityIdentifier("history-result")
    }
}

#Preview {
    NavigationStack { HistoryUploadView() }
}
