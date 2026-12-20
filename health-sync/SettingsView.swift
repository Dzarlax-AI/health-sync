import SwiftUI
import UserNotifications

/// Destinations pushed from the Settings main screen.
enum SettingsRoute: Hashable {
    case account
    case notifications
    case data
    case uploadHistory
    case reports
    /// From the first-connection prompt: the same screen, preset to all time.
    case uploadAllHistory
}

struct SettingsView: View {
    @Environment(\.tabBarPlacement) private var placement
    var connectionRequest: UUID? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("health-sync.config-revision") private var configRevision = 0
    @AppStorage("notifyOnSync") private var notifyOnSync = false
    @AppStorage(PushNotificationConstants.enabledDefaultsKey) private var morningPushEnabled = false
    @ViewerSetting private var viewerMode

    @State private var path: [SettingsRoute] = SettingsFixtures.initialRoute.map { [$0] } ?? []
    @State private var apiKey = KeychainStore.apiKey ?? ""
    @State private var connectionState: ServerConnectionState = .idle
    @State private var account: UserSettings? = SettingsFixtures.account
    @State private var showServerDetails = false
    @State private var connectionProbeID = UUID()
    @State private var appliedServerEndpoint: String?
    @State private var pendingSignIn: DeviceSignIn.Outcome?
    @State private var diagnosticsTaps = DiagnosticsTapCounter()
    @State private var showDiagnostics = false
    @State private var diagnosticsOpenCount = 0

    private let engine = SyncEngine.shared

    private var visibleSyncState: SyncUIState {
        SyncUIFixtures.state ?? engine.uiState
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: .dsSpacingLg) {
                    if placement == .topBar { DomainPageHeader(title: String(localized: "Settings")) }
                    if !isServerConfigured { connectCallout }
                    if viewerMode {
                        viewerCard
                    } else {
                        if engine.showsHistoryPrompt { historyPromptCard }
                        uploadCard
                        notificationsCard
                        dataCard
                    }
                    accountCard
                    informationSection
                    versionFooter
                }
                .padding(.dsSpacing)
                .dsTabBarPadding()
                .readableDashboard()
            }
            .scrollDismissesKeyboard(.immediately)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(Color.dsHorizonBackground.ignoresSafeArea())
            .toolbar(placement == .topBar ? .hidden : .automatic, for: .navigationBar)
            .navigationTitle(placement == .topBar ? "" : String(localized: "Settings"))
            .toolbarTitleDisplayMode(.inlineLarge)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .account:
                    AccountServerView(
                        serverURL: $serverURL,
                        apiKey: $apiKey,
                        showDetails: $showServerDetails,
                        connectionState: $connectionState,
                        account: $account,
                        onTestConnection: testConnection,
                        onCommit: commitServerConfiguration,
                        onSignedIn: adoptSignIn
                    )
                case .reports:
                    ReportSettingsView(isServerConfigured: isServerConfigured) {
                        Task { await loadAccount() }
                    }
                case .notifications:
                    NotificationSettingsView(isServerConfigured: isServerConfigured)
                case .data:
                    DataSettingsView()
                case .uploadHistory:
                    HistoryUploadEntry()
                case .uploadAllHistory:
                    HistoryUploadEntry(initialDepth: .all)
                }
            }
            .task {
                appliedServerEndpoint = normalizedServerURL?.absoluteString
                if !isServerConfigured { showServerDetails = true }
                engine.refreshConfiguration()
                BackgroundSyncManager.shared.applyConfiguration()
                if SettingsFixtures.opensDiagnostics { showDiagnostics = true }
                if SettingsFixtures.account == nil { await loadAccount() }
            }
            .onChange(of: connectionRequest, initial: true) { _, request in
                if request != nil { openAccount() }
            }
            .onChange(of: serverURL) { _, _ in
                resetConnectionState()
            }
            .onChange(of: apiKey) { _, new in
                do {
                    try KeychainStore.shared.write(new)
                    invalidateConnection()
                    if let outcome = pendingSignIn, outcome.apiKey == new {
                        pendingSignIn = nil
                        finishSignIn(outcome)
                    }
                } catch {
                    connectionState = .failed(String(localized: "Unable to save API key"))
                }
            }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack { DiagnosticsView() }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: diagnosticsOpenCount)
        }
    }

    private func openAccount() {
        showServerDetails = true
        path = [.account]
    }

    // MARK: - Version

    /// Tapping the version five times within three seconds opens the hidden
    /// diagnostics screen.
    private var versionFooter: some View {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return Text("Version \(version) (\(build))")
            .font(.dsCaption)
            .foregroundStyle(Color.dsHorizonTextSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, .dsSpacingSm)
            .contentShape(Rectangle())
            .onTapGesture {
                guard diagnosticsTaps.register(at: Date()) else { return }
                diagnosticsOpenCount += 1
                // Ask for Health access here, before the sheet: the system
                // prompt then has a presenter, and the export never waits on it.
                Task {
                    await engine.prepareHealthAccessIfNeeded()
                    showDiagnostics = true
                }
            }
            .accessibilityIdentifier("settings-version")
    }

    // MARK: - Connect call to action

    /// First-run state: the server has to be connected before anything else
    /// on this screen is useful, so the call to action leads the screen.
    private var connectCallout: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            HStack(alignment: .top, spacing: .dsSpacing) {
                Image(systemName: "server.rack")
                    .font(.dsTitle)
                    .foregroundStyle(Color.dsAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: .dsSpacingXs) {
                    Text("Connect your server")
                        .font(.dsSubhead)
                        .foregroundStyle(Color.dsHorizonText)
                    Text("This app works with your own Health Dashboard server. It does not create an account or provide a hosted server.")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button("Connect server", systemImage: "server.rack", action: openAccount)
                .frame(maxWidth: .infinity)
                .buttonStyle(DSPrimaryButtonStyle())
                .accessibilityIdentifier("settings-connect-server")
        }
        .padding(.dsSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }

    // MARK: - Privacy & support

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Privacy & support")
            VStack(spacing: 0) {
                NavigationLink(destination: HealthPrivacyView()) {
                    informationRow("Privacy policy", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("settings-privacy-policy")
                Divider()
                NavigationLink(destination: HealthSupportView()) {
                    informationRow("Setup & support", systemImage: "questionmark.circle")
                }
                .accessibilityIdentifier("settings-support")
            }
            .buttonStyle(.plain)
            .padding(.horizontal, .dsSpacing)
            Text("For general wellness and personal tracking. Not a substitute for professional medical advice.")
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, .dsSpacing)
                .padding(.bottom, .dsSpacing)
        }
        .dsCard()
    }

    private func informationRow(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack(spacing: .dsSpacing) {
            // The leading glyph is dropped at accessibility sizes so the
            // title keeps the row width instead of breaking per syllable.
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(title)
                } else {
                    Label(title, systemImage: systemImage)
                }
            }
            .font(.dsBody)
            .foregroundStyle(Color.dsHorizonText)
            Spacer(minLength: .dsSpacingSm)
            Image(systemName: "chevron.right")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, .dsSpacingSm)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    // MARK: - Navigation cards

    private var notificationsCard: some View {
        NavigationLink(value: SettingsRoute.notifications) {
            SettingsLinkRow(systemImage: "bell", title: "Notifications", subtitle: notificationsSummary)
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("settings-notifications-link")
    }

    /// One-line state so the row says what is on without opening the screen.
    private var notificationsSummary: LocalizedStringKey {
        switch (morningPushEnabled, notifyOnSync) {
        case (true, true): "Push and sync alerts on"
        case (true, false): "Push alerts on"
        case (false, true): "Sync alerts on"
        case (false, false): "Off"
        }
    }

    private var dataCard: some View {
        NavigationLink(value: SettingsRoute.data) {
            SettingsLinkRow(systemImage: "slider.horizontal.3", title: "What to upload",
                            subtitle: "Metrics, workouts and background sync")
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("settings-data-link")
    }

    private var accountCard: some View {
        NavigationLink(value: SettingsRoute.account) {
            HStack(spacing: .dsSpacing) {
                ServerSummaryRow(serverURL: serverURL, apiKey: apiKey, state: connectionState,
                                 accountName: account?.username, identified: true)
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "chevron.right")
                        .font(.dsCaption.weight(.semibold))
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.dsSpacing)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("settings-account-link")
    }

    private func loadAccount(expectedProbeID: UUID? = nil) async {
        let requestURL = serverURL
        let requestKey = apiKey
        let loaded = try? await ServerClient.shared.userSettings()
        // Do not apply an answer for a previous endpoint/key to the current
        // settings screen after the user switches accounts.
        guard requestURL == serverURL, requestKey == apiKey,
              expectedProbeID == nil || expectedProbeID == connectionProbeID else { return }
        account = loaded
    }

    // MARK: - View only

    /// Replaces the upload, notification and data cards: none of them applies
    /// to a device that only shows the dashboard.
    private var viewerCard: some View {
        NavigationLink(value: SettingsRoute.account) {
            SettingsLinkRow(systemImage: "eye", title: "View only",
                            subtitle: ViewerMode.isRequired
                                ? "This iPad shows data from your server. Your iPhone sends the data."
                                : "This device shows the dashboard. It does not read Apple Health or send data.")
        }
        .buttonStyle(.plain)
        .dsCard()
        .accessibilityIdentifier("settings-viewer-mode")
    }

    // MARK: - Upload

    private var uploadCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "HealthKit upload")

            VStack(alignment: .leading, spacing: .dsSpacing) {
                DSAdaptiveRow(alignment: .top) {
                    Text("Upload status")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                } trailing: {
                    syncStatusBadge
                }
                .accessibilityElement(children: .combine)

                syncExplanation

                channelReceiptRow(title: "Metrics", channel: visibleSyncState.metrics, isWorkout: false)
                channelReceiptRow(title: "Workouts", channel: visibleSyncState.workouts, isWorkout: true)

                syncAction

                if let error = engine.lastError, syncSummary.cause == nil {
                    HStack(alignment: .top, spacing: .dsSpacingSm) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.dsDanger)
                            .accessibilityHidden(true)
                        Text(verbatim: SyncFailurePresentation.historyMessage(error))
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsDangerText)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, .dsSpacing)
            .padding(.top, .dsSpacingSm)
            .padding(.bottom, .dsSpacing)

            // Recent activity row: full-width tappable list-style row with
            // a divider above so it reads as an action, not floating text.
            Divider()
            NavigationLink(destination: SyncStatusView(onConfigure: openAccountFromStatus)) {
                uploadLinkRow(systemImage: "clock.arrow.circlepath", title: "Sync log")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sync-status-details")

            Divider()
            NavigationLink(value: SettingsRoute.uploadHistory) {
                uploadLinkRow(systemImage: "icloud.and.arrow.up", title: "Upload data again")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings-upload-history")
        }
        .dsCard()
    }

    /// One-time card after the first successful sync of a new account. It
    /// only opens the upload screen; nothing starts until the user taps Start.
    private var historyPromptCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacingSm) {
            Label("Upload history from HealthKit?", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                .font(.dsSubhead)
                .foregroundStyle(Color.dsHorizonText)
                .fixedSize(horizontal: false, vertical: true)
            Text("Send your earlier Apple Health data so past days have charts and scores. You choose the period on the next screen.")
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: .dsSpacing) {
                Button("Choose period") { path.append(.uploadAllHistory) }
                    .buttonStyle(DSPrimaryButtonStyle())
                    .accessibilityIdentifier("history-prompt-open")
                Button("Not now") { engine.dismissHistoryPrompt() }
                    .buttonStyle(DSSecondaryButtonStyle())
                    .accessibilityIdentifier("history-prompt-dismiss")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.dsSpacing)
        .dsCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history-prompt")
    }

    private func uploadLinkRow(systemImage: String, title: LocalizedStringKey) -> some View {
        HStack(spacing: .dsSpacing) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            Text(title)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .font(.dsCaption.weight(.semibold))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }

    private var syncSummary: SyncStatusSummary { SyncStatusSummary(state: visibleSyncState) }

    /// Plain-language reason and next attempt, so "Will retry" never stands
    /// alone without saying why and when.
    @ViewBuilder
    private var syncExplanation: some View {
        let summary = syncSummary
        if summary.cause != nil || summary.retryAt != nil {
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                Text(verbatim: summary.headline)
                    .font(.dsBodySm.weight(.medium))
                    .foregroundStyle(Color.dsHorizonText)
                Text(verbatim: summary.explanation)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let retryAt = summary.retryAt {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Next attempt: \(SyncStatusSummary.nextAttemptText(retryAt, now: context.date))")
                            .font(.dsCaption)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                    }
                }
                Text(verbatim: summary.whatToDo)
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-sync-explanation")
        }
    }

    @ViewBuilder
    private var syncStatusBadge: some View {
        DSStatusBadge(text: settingsStatusBadge(visibleSyncState.status),
                      status: settingsBadgeStatus(visibleSyncState.status))
    }

    private func channelReceiptRow(title: LocalizedStringKey,
                                   channel: SyncChannelSnapshot,
                                   isWorkout: Bool) -> some View {
        DSAdaptiveRow(alignment: .top, spacing: .dsSpacingSm) {
            VStack(alignment: .leading, spacing: .dsSpacingXs) {
                Text(title)
                    .font(.dsBodySm.weight(.medium))
                    .foregroundStyle(Color.dsHorizonText)
                if let acceptedAt = channel.lastAcceptedAt {
                    Text("Last accepted")
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                    RelativeTimeText(date: acceptedAt)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                } else {
                    Text("Never accepted")
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        } trailing: {
            if channel.acceptedCount > 0 {
                Text(uploadCount(channel.acceptedCount, isWorkout: isWorkout))
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.vertical, .dsSpacingXs)
    }

    private func uploadCount(_ count: Int, isWorkout: Bool) -> String {
        isWorkout ? String(localized: "\(count) workouts") : String(localized: "\(count) samples")
    }

    @ViewBuilder
    private var syncAction: some View {
        Group {
            switch visibleSyncState.primaryAction {
            case .configure:
                // The first-run call to action at the top of the screen
                // already leads here; do not offer the same button twice.
                if isServerConfigured {
                    Button("Connect server", systemImage: "server.rack", action: openAccount)
                }
            case .sync:
                Button(engine.isSyncing ? "Syncing…" : "Sync now",
                       systemImage: "arrow.trianglehead.2.clockwise") {
                    Task { _ = await engine.syncNow() }
                }
                .disabled(engine.isSyncing || !visibleSyncState.canSync)
            case .retry:
                Button(engine.isSyncing ? "Retrying…" : "Try again now",
                       systemImage: "arrow.clockwise") {
                    Task { _ = await engine.retryNow() }
                }
                .disabled(engine.isSyncing || !visibleSyncState.canSync)
            }
        }
        .frame(maxWidth: .infinity)
        .buttonStyle(DSPrimaryButtonStyle())
    }

    private func settingsStatusBadge(_ status: SyncStatus) -> LocalizedStringKey {
        switch status {
        case .notConfigured: return "Not configured"
        case .noData: return "No data"
        case .sending: return "Sending"
        case .accepted: return "Accepted"
        case .partial: return "Partly sent"
        case .retryPending: return "Will retry"
        case .error: return "Error"
        case .disabled: return "Disabled"
        }
    }

    private func settingsBadgeStatus(_ status: SyncStatus) -> DSStatusBadge.Status {
        switch status {
        case .accepted: return .good
        case .sending, .partial, .retryPending: return .warn
        case .error: return .danger
        case .notConfigured, .noData, .disabled: return .neutral
        }
    }


    // MARK: - Connection

    private var normalizedServerURL: URL? {
        UserDefaultsSyncConfiguration.normalizedEndpoint(serverURL)
    }

    private var isServerConfigured: Bool {
        ServerSummary.isConfigured(serverURL: serverURL, apiKey: apiKey)
    }

    private func openAccountFromStatus() {
        Task { @MainActor in
            await Task.yield()
            openAccount()
        }
    }

    /// The new key is already saved and checked. Every screen and the sync
    /// engine switch to it here, then the key it replaced is revoked.
    private func adoptSignIn(_ outcome: DeviceSignIn.Outcome) {
        pendingSignIn = outcome
        appliedServerEndpoint = normalizedServerURL?.absoluteString
        apiKey = outcome.apiKey // Continues in `onChange(of: apiKey)`.
    }

    private func finishSignIn(_ outcome: DeviceSignIn.Outcome) {
        testConnection()
        guard let old = outcome.replaced else { return }
        Task { try? await ServerClient.shared.revokeCurrentDevice(endpoint: old.endpoint, apiKey: old.key) }
    }

    private func testConnection() {
        commitServerConfiguration()
        let requestURL = serverURL
        let requestKey = apiKey
        let requestProbeID = connectionProbeID
        connectionState = .testing
        Task {
            let result = await engine.testConnection()
            guard requestURL == serverURL, requestKey == apiKey,
                  requestProbeID == connectionProbeID else { return }
            switch result {
            case .accepted:
                connectionState = .ok
                await loadAccount(expectedProbeID: requestProbeID)
                // The app is already foregrounded after a user has verified
                // a new endpoint. Start the normal, opt-in launch sync here
                // instead of making a new account wait for the next scene
                // activation (or press a second button) before its one-time
                // sleep-history job can begin.
                _ = await engine.syncAfterConnectionTest()
            case .failed(let failure):
                connectionState = .failed(failure.localizedMessage)
            }
        }
    }

    private func invalidateConnection() {
        resetConnectionState()
        configRevision &+= 1
        engine.refreshConfiguration()
        guard !ViewerMode.isRequired else { return }
        let pushEnabled = morningPushEnabled
        Task { await PushRegistrationManager.shared.handleConfigurationChanged(pushEnabled: pushEnabled) }
    }

    private func resetConnectionState() {
        connectionState = .idle
        account = SettingsFixtures.account
        connectionProbeID = UUID()
    }

    /// Reload the app-wide client only when the effective endpoint changes.
    /// Editing a URL is intentionally local UI state until it is committed.
    private func commitServerConfiguration() {
        let endpoint = normalizedServerURL?.absoluteString
        guard endpoint != appliedServerEndpoint else { return }
        appliedServerEndpoint = endpoint
        invalidateConnection()
    }
}

// MARK: - Subviews

struct SectionHeader: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title)
            .font(.dsSubhead)
            .foregroundStyle(Color.dsHorizonText)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, .dsSpacing)
            .padding(.top, .dsSpacing)
    }
}

struct DSTextField: View {
    let label: LocalizedStringKey
    let placeholder: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
            // The visible caption is the field's label; the placeholder is
            // only a prompt, so VoiceOver no longer reads it as the name.
            TextField(text: $text, prompt: Text(placeholder)) { Text(label) }
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityLabel(Text(label))
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, .dsSpacingSm)
    }
}

struct DSSecureField: View {
    let label: LocalizedStringKey
    let placeholder: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.dsCaption)
                .foregroundStyle(Color.dsHorizonTextSecondary)
                .accessibilityHidden(true)
            SecureField(text: $text, prompt: Text(placeholder)) { Text(label) }
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityLabel(Text(label))
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, .dsSpacingSm)
    }
}

struct DSPickerRow: View {
    let label: LocalizedStringKey
    @Binding var selection: Int
    let options: [(Int, LocalizedStringKey)]

    var body: some View {
        DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
                .accessibilityHidden(true)
        } trailing: {
            // The visible caption is drawn separately; the hidden label
            // still names the control for VoiceOver.
            Picker(selection: $selection) {
                ForEach(options, id: \.0) { value, title in
                    Text(title).tag(value)
                }
            } label: {
                Text(label)
            }
            .labelsHidden()
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

struct DSToggleRow: View {
    let label: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    /// Metric rows supply their semantic colour. Rows without one use the
    /// neutral accent treatment, including its inverted on-state thumb.
    var color: Color? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                if let subtitle {
                    Text(subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        }
        .toggleStyle(DSSwitchStyle(
            onColor: color ?? .dsAccent,
            thumbOnColor: color == nil ? .dsAccentForeground : .dsControlThumb
        ))
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

/// Toggle row whose title and subtitle are server-localized text shown as-is
/// (never looked up in the strings catalog).
struct DSVerbatimToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.dsCaption)
                        .foregroundStyle(Color.dsHorizonTextSecondary)
                }
            }
        }
        .toggleStyle(DSSwitchStyle(onColor: .dsAccent, thumbOnColor: .dsAccentForeground))
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
    }
}

/// Custom track colours are needed because iOS applies `.tint` to a native
/// switch's off-track. Keep the interaction a Button rather than a bare tap
/// gesture: it preserves an actionable accessibility element and announces
/// both the label and current state.
struct DSSwitchStyle: ToggleStyle {
    let onColor: Color
    let thumbOnColor: Color

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 12) {
                configuration.label
                Spacer()
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(configuration.isOn ? onColor : Color.dsSurface3)
                        .overlay(
                            // The off track needs 3:1 against the card.
                            Capsule().strokeBorder(
                                configuration.isOn ? Color.clear : Color.dsHorizonTextSecondary,
                                lineWidth: 1
                            )
                        )
                    Circle()
                        .fill(configuration.isOn ? thumbOnColor : Color.dsControlThumb)
                        .shadow(color: Color.dsControlThumbShadow, radius: 2, y: 1)
                        .padding(2)
                }
                .frame(width: 51, height: 31)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

#Preview {
    SettingsView()
}

// MARK: - Notification Preferences

struct NotificationPreferencesView: View {
    @State private var prefs: NotificationPreferencesResponse?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var isSaving = false
    @State private var saveNotice: String?
    @State private var saveIsError = false

    @State private var pushMorningReport = true
    @State private var pushEveningReport = true
    @State private var pushCheckins = true
    @State private var pushDaytimeUpdates = true
    @State private var pushDigestsNudges = true
    @State private var morningWeekdayHour = 8
    @State private var morningWeekendHour = 9
    @State private var eveningWeekdayHour = 20
    @State private var eveningWeekendHour = 21
    @State private var daytimeEnabled = false
    @State private var daytimeStartHour = 9
    @State private var daytimeEndHour = 21
    @State private var ruleModel = DaytimeRuleToggleModel()

    var body: some View {
        ScrollView {
            VStack(spacing: .dsSpacingLg) {
                if isLoading && prefs == nil {
                    ProgressView().accessibilityLabel("Loading")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, .dsSpacingXl)
                } else if let loadError, prefs == nil {
                    VStack(spacing: .dsSpacingSm) {
                        Text(verbatim: loadError)
                            .font(.dsBodySm)
                            .foregroundStyle(Color.dsHorizonTextSecondary)
                        Button("Try again") {
                            Task { await load() }
                        }
                        .buttonStyle(DSPrimaryButtonStyle())
                    }
                    .padding(.dsSpacing)
                    .dsCard()
                } else if let prefs {
                    Group {
                        channelsCard(prefs)
                        pushCategoriesCard
                        scheduleCard
                        daytimeRulesCard
                    }
                    .disabled(isSaving)

                    Button(isSaving ? "Saving…" : "Save preferences") {
                        Task { await save() }
                    }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(DSPrimaryButtonStyle())
                    .disabled(isSaving || ruleModel.isBusy)

                    if let saveNotice {
                        Text(verbatim: saveNotice)
                            .font(.dsBodySm)
                            .foregroundStyle(saveIsError ? Color.dsDangerText : Color.dsGoodText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.dsSpacing)
            .dsTabBarPadding()
            .readableDashboard()
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color.dsHorizonBackground)
        .navigationTitle("Notification preferences")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    private func channelsCard(_ prefs: NotificationPreferencesResponse) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Channels")
            VStack(spacing: 0) {
                statusRow(label: "Inbox", value: NotificationChannelPresentation.inbox(prefs))
                Divider().padding(.leading, .dsSpacing)
                statusRow(label: "iOS Push", value: NotificationChannelPresentation.push(prefs))
            }
        }
        .dsCard()
    }

    private func statusRow(label: LocalizedStringKey, value: String) -> some View {
        DSAdaptiveRow {
            Text(label)
                .font(.dsBody)
                .foregroundStyle(Color.dsHorizonText)
        } trailing: {
            Text(verbatim: value)
                .font(.dsBodySm)
                .foregroundStyle(Color.dsHorizonTextSecondary)
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var pushCategoriesCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "iOS push categories")
            VStack(spacing: 0) {
                DSToggleRow(label: "Morning report", isOn: $pushMorningReport)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Evening report", isOn: $pushEveningReport)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Check-ins & quick questions", isOn: $pushCheckins)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Daytime sleep & guidance updates", isOn: $pushDaytimeUpdates)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Weekly digests & notices", isOn: $pushDigestsNudges)
            }
        }
        .dsCard()
    }

    private var scheduleCard: some View {
        VStack(alignment: .leading, spacing: .dsSpacing) {
            SectionHeader(title: "Schedule")
            VStack(spacing: 0) {
                hourStepperRow(label: "Morning (weekday)", value: $morningWeekdayHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Morning (weekend)", value: $morningWeekendHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Evening (weekday)", value: $eveningWeekdayHour)
                Divider().padding(.leading, .dsSpacing)
                hourStepperRow(label: "Evening (weekend)", value: $eveningWeekendHour)
                Divider().padding(.leading, .dsSpacing)
                DSToggleRow(label: "Daytime updates", isOn: $daytimeEnabled)
                if daytimeEnabled {
                    Divider().padding(.leading, .dsSpacing)
                    hourStepperRow(label: "Daytime window start", value: $daytimeStartHour)
                    Divider().padding(.leading, .dsSpacing)
                    hourStepperRow(label: "Daytime window end", value: $daytimeEndHour)
                }
            }
        }
        .dsCard()
    }

    /// Per-rule daytime toggles. Titles and descriptions come from the server
    /// verbatim; the card is absent when an older server sends no rules.
    @ViewBuilder
    private var daytimeRulesCard: some View {
        if !ruleModel.rules.isEmpty {
            VStack(alignment: .leading, spacing: .dsSpacing) {
                SectionHeader(title: "Daytime update types")
                VStack(spacing: 0) {
                    ForEach(Array(ruleModel.rules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 { Divider().padding(.leading, .dsSpacing) }
                        DSVerbatimToggleRow(
                            title: rule.title,
                            subtitle: rule.description,
                            isOn: Binding(
                                get: { ruleModel.isEnabled(rule.id) },
                                set: { newValue in
                                    Task {
                                        await ruleModel.set(rule.id, enabled: newValue) {
                                            try await ServerClient.shared.updateNotificationPreferences($0)
                                        }
                                    }
                                }
                            )
                        )
                        .accessibilityIdentifier("daytime-rule-\(rule.id)")
                    }
                }
                Text("Choose which daytime updates you get. They only apply while daytime updates are on.")
                    .font(.dsCaption)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
                    .padding(.horizontal, .dsSpacing)
                    .padding(.bottom, 12)
                if let message = ruleModel.errorMessage {
                    Text(verbatim: message)
                        .font(.dsBodySm)
                        .foregroundStyle(Color.dsDangerText)
                        .padding(.horizontal, .dsSpacing)
                        .padding(.bottom, 12)
                }
            }
            .dsCard()
            .disabled(!daytimeEnabled || ruleModel.isBusy)
        }
    }

    private func hourStepperRow(label: LocalizedStringKey, value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...23) {
            HStack {
                Text(label)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsHorizonText)
                Spacer()
                Text(verbatim: DisplayFormat.hour(value.wrappedValue))
                    .font(.dsMono)
                    .foregroundStyle(Color.dsHorizonTextSecondary)
            }
        }
        .padding(.horizontal, .dsSpacing)
        .padding(.vertical, 10)
    }

    private func apply(_ loaded: NotificationPreferencesResponse) {
        prefs = loaded
        ruleModel.load(loaded.daytimeRules)
        pushMorningReport = loaded.pushMorningReport
        pushEveningReport = loaded.pushEveningReport
        pushCheckins = loaded.pushCheckins
        pushDaytimeUpdates = loaded.pushDaytimeUpdates
        pushDigestsNudges = loaded.pushDigestsNudges
        morningWeekdayHour = loaded.morningWeekdayHour
        morningWeekendHour = loaded.morningWeekendHour
        eveningWeekdayHour = loaded.eveningWeekdayHour
        eveningWeekendHour = loaded.eveningWeekendHour
        daytimeEnabled = loaded.daytimeEnabled
        daytimeStartHour = loaded.daytimeStartHour
        daytimeEndHour = loaded.daytimeEndHour
    }

    private func load() async {
        isLoading = true
        loadError = nil
        do {
            let loaded = try await ServerClient.shared.notificationPreferences()
            apply(loaded)
        } catch {
            loadError = DashboardError.make(error)?.message
        }
        isLoading = false
    }

    private func save() async {
        guard !isSaving else { return }
        // Serialized with rule toggles: rejected while a rule update is in
        // flight, and holds the gate so toggles cannot start mid-save.
        _ = await ruleModel.runExclusive { await performSave() }
    }

    private func performSave() async {
        isSaving = true
        saveNotice = nil
        saveIsError = false
        defer { isSaving = false }
        let req = NotificationPreferencesRequest(
            morningWeekdayHour: morningWeekdayHour,
            morningWeekendHour: morningWeekendHour,
            eveningWeekdayHour: eveningWeekdayHour,
            eveningWeekendHour: eveningWeekendHour,
            daytimeEnabled: daytimeEnabled,
            daytimeStartHour: daytimeStartHour,
            daytimeEndHour: daytimeEndHour,
            pushMorningReport: pushMorningReport,
            pushEveningReport: pushEveningReport,
            pushCheckins: pushCheckins,
            pushDaytimeUpdates: pushDaytimeUpdates,
            pushDigestsNudges: pushDigestsNudges
        )
        do {
            let updated = try await ServerClient.shared.updateNotificationPreferences(req)
            apply(updated)
            saveNotice = String(localized: "Notification preferences saved.")
        } catch {
            saveIsError = true
            saveNotice = error.localizedDescription
        }
    }
}
