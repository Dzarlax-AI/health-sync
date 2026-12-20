import SwiftUI

/// "Upload data again": the single user-started upload screen. Up to 120 days
/// it runs the regular full resync (all metrics, sleep and workouts); longer
/// periods start the history job: the same full upload in 30-day chunks,
/// oldest first, while the app is in the foreground.
struct HistoryUploadView: View {
    private let engine = SyncEngine.shared
    @State private var depth: UploadDepth
    @State private var confirmCancel = false
    @State private var isResyncing = false
    @State private var resyncOutcome: SyncOutcome?

    private var job: HistoryJobState? { engine.historyJob }

    init(initialDepth: UploadDepth = .days7) {
        _depth = State(initialValue: initialDepth)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if let job, !job.isFinished {
                    progressCard(job)
                } else if isResyncing {
                    resyncProgressCard
                } else {
                    if let resyncOutcome {
                        resyncResultCard(resyncOutcome)
                    } else if let job {
                        resultCard(job)
                    }
                    // A Start that failed before creating a job (discovery).
                    if let failure = engine.historyFailure, !engine.isUploadingHistory, job.map({ $0.isFinished }) ?? true {
                        Text(verbatim: failure.localizedMessage)
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsDangerText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("history-start-failure")
                    }
                    startCard
                }
            }
            .padding(.dsSpacing)
            .readableDashboard()
        }
        .background(Color.dsHorizonBackground)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("Upload data again")
        .navigationBarTitleDisplayMode(.inline)
        .task { engine.refreshConfiguration() }
        .confirmationDialog("Stop the history upload?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Stop upload", role: .destructive) { engine.cancelHistoryUpload() }
        } message: {
            Text("Chunks already sent stay on the server. You can start again later.")
        }
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Picker("Period", selection: $depth) {
                Text("7 days").tag(UploadDepth.days7)
                Text("30 days").tag(UploadDepth.days30)
                Text("120 days").tag(UploadDepth.days120)
                Text("1 year").tag(UploadDepth.oneYear)
                Text("3 years").tag(UploadDepth.threeYears)
                Text("All time").tag(UploadDepth.all)
            }
            .pickerStyle(.menu)
            .tint(Color.dsHorizonAccent)
            .accessibilityIdentifier("upload-depth")
            Button("Start upload", systemImage: "icloud.and.arrow.up", action: start)
                .frame(maxWidth: .infinity)
                .buttonStyle(DSPrimaryButtonStyle())
                .disabled(engine.isSyncing || engine.isUploadingHistory || engine.isStartingHistory
                           || engine.status == .notConfigured)
                .accessibilityIdentifier("history-start")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
    }

    private func start() {
        resyncOutcome = nil
        if let days = depth.resyncDays {
            isResyncing = true
            Task {
                // The existing manual resync path, unchanged.
                resyncOutcome = await engine.syncFullDays(daysBack: days)
                isResyncing = false
            }
        } else if let historyDepth = depth.historyDepth {
            Task { await engine.startHistoryUpload(depth: historyDepth) }
        }
    }

    // MARK: Regular resync (up to 120 days)

    private var resyncProgressCard: some View {
        HStack(spacing: .dsSpacing) {
            ProgressView()
            Text("Uploading…")
                .font(.dsHeading)
                .foregroundStyle(Color.dsHorizonText)
            Spacer(minLength: 0)
        }
        .padding(.dsSpacing)
        .dsCard()
        .accessibilityIdentifier("resync-progress")
    }

    private func resyncResultCard(_ outcome: SyncOutcome) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            switch outcome {
            case .accepted, .acceptedNoData:
                Label("Data uploaded", systemImage: "checkmark.circle.fill")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsGood)
            case .partial(_, let failure), .deferred(let failure):
                Label("The upload did not finish", systemImage: "exclamationmark.triangle.fill")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsDangerText)
                Text(verbatim: failure.localizedMessage)
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .alreadyRunning:
                Label("A sync is already running. Try again when it finishes.", systemImage: "clock")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .locked, .disabled, .cancelled:
                Label("The upload did not finish", systemImage: "exclamationmark.triangle.fill")
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsDangerText)
                Text("See the sync log for details.")
                    .font(.dsBodySm)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
        .accessibilityIdentifier("resync-result")
    }

    // MARK: History job (more than 120 days)

    private func progressCard(_ job: HistoryJobState) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            Text(engine.isUploadingHistory ? "Uploading…" : "Paused")
                .font(.dsHeading)
                .foregroundStyle(Color.dsHorizonText)
            if job.sleepChunks > 0 {
                progressRow(title: "Sleep", done: job.finishedSleepChunks, total: job.sleepChunks)
            }
            if job.metricChunks > 0 {
                progressRow(title: "Metrics", done: job.finishedMetricChunks, total: job.metricChunks)
            }
            if let workouts = job.workoutChunks, workouts > 0 {
                progressRow(title: "Workouts", done: job.finishedWorkoutChunks, total: workouts)
            }
            // The chunk in flight: channel and month (same text as the export).
            if engine.isUploadingHistory, let head = job.queue.first {
                Text(verbatim: HistoryProgressText.detail(head.channel, head.start,
                                                          timeZone: job.calendar(fallback: .current).timeZone))
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .accessibilityIdentifier("history-progress-detail")
            }
            Text("Keep the app open: the upload pauses in the background.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure = engine.historyFailure, !engine.isUploadingHistory {
                Text(verbatim: failure.localizedMessage)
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
