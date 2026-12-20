import SwiftUI

/// Small, focused answer to "what does the sync pill mean?": what happened,
/// when the app tries again, whether the person has to do anything, and one
/// button to try now. Opened from the Today pill; it never takes the screen.
struct SyncStatusDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let engine = SyncEngine.shared
    /// Opens the Settings tab (server details or full sync details).
    let openSettings: () -> Void

    private var state: SyncUIState { SyncUIFixtures.state ?? engine.uiState }

    var body: some View {
        let summary = SyncStatusSummary(state: state)
        NavigationStack {
            ScrollView {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    content(summary, now: context.date)
                }
                .padding(.dsSpacing)
                .readableDashboard()
            }
            .background(Color.dsHorizonBackground)
            .navigationTitle("Data sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("sync-detail-done")
                }
            }
        }
        // Large text needs the room; otherwise the sheet stays small.
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("sync-detail-sheet")
    }

    private func content(_ summary: SyncStatusSummary, now: Date) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: .dsSpacingSm) {
                Image(systemName: icon(summary))
                    .foregroundStyle(tint(summary))
                    .accessibilityHidden(true)
                Text(verbatim: summary.headline)
                    .font(.dsSubhead)
                    .foregroundStyle(Color.dsHorizonText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("sync-detail-headline")
            }
            Text(verbatim: summary.explanation)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: .dsSpacingSm) {
                if let retryAt = summary.retryAt {
                    row(title: "Next attempt",
                        value: SyncStatusSummary.nextAttemptText(retryAt, now: now),
                        identifier: "sync-detail-next-attempt")
                } else if summary.isHealthy, let accepted = summary.lastAcceptedAt {
                    row(title: "Last sent",
                        value: DisplayFormat.relative(accepted, to: now),
                        identifier: "sync-detail-last-sent")
                }
                row(title: "Do I need to do anything?",
                    value: summary.whatToDo,
                    identifier: "sync-detail-what-to-do")
            }
            .padding(.dsSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()

            if !ViewerMode.isRequired { action(summary) }

            Button("All sync details", systemImage: "gearshape") {
                dismiss()
                openSettings()
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(DSSecondaryButtonStyle())
            .accessibilityIdentifier("sync-detail-open-settings")
        }
    }

    private func row(title: LocalizedStringKey, value: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: .dsSpacingXs) {
            Text(title)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
            Text(verbatim: value)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func action(_ summary: SyncStatusSummary) -> some View {
        switch summary.primaryAction {
        case .configure:
            Button("Open server settings", systemImage: "server.rack") {
                dismiss()
                openSettings()
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(DSPrimaryButtonStyle())
            .accessibilityIdentifier("sync-detail-action")
        case .retry:
            Button(engine.isSyncing ? "Retrying…" : "Try again now",
                   systemImage: "arrow.clockwise") {
                Task { _ = await engine.retryNow() }
            }
            .frame(maxWidth: .infinity)
            .buttonStyle(DSPrimaryButtonStyle())
            .disabled(engine.isSyncing || !summary.canSync)
            .accessibilityIdentifier("sync-detail-action")
        case .sync:
            if summary.status != .disabled {
                Button(engine.isSyncing ? "Syncing…" : "Sync now",
                       systemImage: "arrow.trianglehead.2.clockwise") {
                    Task { _ = await engine.syncNow() }
                }
                .frame(maxWidth: .infinity)
                .buttonStyle(DSPrimaryButtonStyle())
                .disabled(engine.isSyncing || !summary.canSync)
                .accessibilityIdentifier("sync-detail-action")
            }
        }
    }

    private func icon(_ summary: SyncStatusSummary) -> String {
        if summary.needsUserAction { return "exclamationmark.circle.fill" }
        if summary.retryAt != nil { return "clock.arrow.circlepath" }
        return summary.isHealthy ? "checkmark.circle.fill" : "pause.circle.fill"
    }

    private func tint(_ summary: SyncStatusSummary) -> Color {
        if summary.needsUserAction { return .dsDanger }
        if summary.retryAt != nil { return .dsWarn }
        return summary.isHealthy ? .dsGood : .dsHorizonTextSecondary
    }
}
